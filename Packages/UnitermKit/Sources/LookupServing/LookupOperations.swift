import Darwin
import Dispatch
import FileWatching
import Foundation
import LookupWire
import UniformTypeIdentifiers

/// The watch of the folder a tab shows. Its stream is started by `arm`, and one stream is kept
/// across listings of the same folder.
public struct LookupFolderWatch: Sendable {
  /// Watches the open folder at this real path. False when no stream could start. It can block for
  /// as long as the folder's mount takes to answer.
  public let arm: @Sendable (LookupPath) -> Bool

  /// Ends it for good. It returns at once.
  public let stop: @Sendable () -> Void

  public init(arm: @escaping @Sendable (LookupPath) -> Bool, stop: @escaping @Sendable () -> Void) {
    self.arm = arm
    self.stop = stop
  }
}

/// What `open` answered with.
public struct LookupOpenedFile: Sendable {
  public var facts: LookupOpenedFacts

  /// The open file, which the caller owns, or nil for a folder.
  public var descriptor: Int32?

  public init(facts: LookupOpenedFacts, descriptor: Int32?) {
    self.facts = facts
    self.descriptor = descriptor
  }
}

/// Where a bookmark led.
public struct LookupBookmarkTarget: Equatable, Sendable {
  public var path: LookupPath
  public var isStale: Bool

  /// Whether what was found is in a Trash.
  public var isInTrash: Bool

  public init(path: LookupPath, isStale: Bool, isInTrash: Bool) {
    self.path = path
    self.isStale = isStale
    self.isInTrash = isInTrash
  }
}

/// The calls that look at the file system. Every one can block for as long as a server takes to
/// answer. A test supplies its own, to record what was asked or to hold an answer back.
public protocol LookupOperations: Sendable {
  func info(_ path: LookupPath) -> Result<LookupInfo, LookupFailure>

  /// Opens the folder, gives the open folder's real path to `opened`, then its entries in batches,
  /// and returns nil once every one was given. It reads no name when `opened` says no, and stops
  /// between two names once `wanted` does, and returns nil then too. With `folder`, it reads none
  /// unless the open folder is that one.
  func list(
    _ path: LookupPath, of folder: LookupFolderID?, opened: (LookupPath?) -> Bool,
    wanted: () -> Bool, batch: ([LookupEntry]) -> Void
  ) -> LookupFailure?

  /// The watch of one name in its folder, which holds nothing yet. It looks at nothing. `retire`
  /// runs each close where nothing waits for it.
  func nameWatch(
    _ path: LookupPath,
    retire: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
    report: @escaping @Sendable (LookupNameEvent) -> Void
  ) -> LookupNameWatch

  /// A folder watch that has no stream yet. It looks at nothing.
  func folderWatch(changed: @escaping @Sendable () -> Void) -> LookupFolderWatch

  func makeBookmark(_ path: LookupPath) -> Result<Data, LookupFailure>

  func resolveBookmark(_ bookmark: Data) -> Result<LookupBookmarkTarget, LookupFailure>

  /// Opens a regular file for reading, and says what it is, from the open descriptor. A folder is
  /// answered with its facts and no descriptor. Anything else is refused, and never waited for.
  func open(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure>

  /// As `open`, but a folder is opened for reading and comes with its descriptor.
  func openHeld(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure>

  /// Opens the regular file that `path` names, through an open of its parent that has to be
  /// `folder`. A parent that is another folder, or that is gone, is `otherFolder`.
  func openMember(_ path: LookupPath, of folder: LookupFolderID)
    -> Result<LookupOpenedFile, LookupFailure>

  /// The first link a path passes through, or nil when none is found. It follows no link, looks at
  /// no mount point, and looks past no name that a call on the whole path would not have walked.
  func link(on path: LookupPath) -> LookupLink?

  /// Looks at a folder and then at each of `names` in it, following nothing. Each must answer, and
  /// a name that is gone or refused has. It returns where the links and mount points stand in
  /// `names`, in rising order. It stops between two names once `wanted` says no.
  func reach(_ folder: LookupPath, names: [Data], wanted: () -> Bool)
    -> Result<[Int], LookupReachFailure>
}

/// The file system itself. Every path reaches it as its own bytes.
///
/// No lookup follows a link, at the end of a path or on the way to it, since a link can lead to a
/// drive that no longer answers. A link on the way fails the lookup with `ELOOP`, and a link at
/// the end is reported as itself by `info` and fails the others the same way. uniterm follows a
/// link itself. Bookmarks are the exception, as each says.
public struct SystemLookups: LookupOperations {
  /// The mount table, read without asking any server. A test supplies its own.
  var mounts: @Sendable () -> [MountedVolume]? = { MountTable.read() }

  /// `readdir`, which a test replaces to fail part way.
  var nextEntry: @Sendable (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>? = {
    readdir($0)
  }

  /// `fstatat` wherever a name is looked at beside others, which a test replaces to record what was
  /// looked at.
  var status: @Sendable (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32) -> Int32 =
    {
      fstatat($0, $1, $2, $3)
    }

  /// Opens a resolved bookmark's file for events only, which needs no read access, and opens a
  /// link as itself. A test refuses it, as a folder that the helper may not open would.
  var openFound: @Sendable (URL) -> Result<Int32, LookupFailure> = { url in
    let descriptor = url.withUnsafeFileSystemRepresentation { name in
      name.map { Darwin.open($0, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC) } ?? -1
    }

    return descriptor >= 0 ? .success(descriptor) : .failure(.posix(errno))
  }

  /// Runs once a watch of a name holds what it watches, before it handles any event. A test makes a
  /// change there.
  var beforeReady: @Sendable () -> Void = {}

  /// Opens a watched name in its folder, which a test replaces to refuse it.
  var openWatched: @Sendable (Int32, UnsafePointer<CChar>, Int32) -> Int32 = { openat($0, $1, $2) }

  /// Runs what a watch does after a wait. Tests run it themselves.
  var later: @Sendable (Duration, DispatchQueue, @escaping @Sendable () -> Void) -> Void = {
    delay, queue, work in
    let (seconds, attoseconds) = delay.components
    let nanoseconds = Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000)

    queue.asyncAfter(deadline: .now() + .nanoseconds(nanoseconds), execute: work)
  }

  /// Closes what a watch of a name held, which a test replaces to hold a close back.
  var closeWatched: @Sendable (Int32) -> Void = { _ = Darwin.close($0) }

  public init() {}

  public func info(_ path: LookupPath) -> Result<LookupInfo, LookupFailure> {
    var found = stat()

    if let failure = Self.look(path, into: &found) { return .failure(failure) }

    let kind = Self.kind(mode: found.st_mode)
    var linkTarget: Data?

    if kind == .link {
      switch Self.target(of: path) {
      case .success(let target): linkTarget = target
      case .failure(let failure): return .failure(failure)
      }
    }

    let type =
      kind == .regularFile || kind == .folder
      ? contentType(of: path, isFolder: kind == .folder) : nil

    return .success(Self.info(kind, found, linkTarget: linkTarget, contentType: type))
  }

  private static func info(
    _ kind: LookupKind, _ found: stat, linkTarget: Data? = nil, contentType: String?
  ) -> LookupInfo {
    LookupInfo(
      kind: kind, linkTarget: linkTarget, size: UInt64(clamping: found.st_size),
      device: UInt64(UInt32(bitPattern: found.st_dev)), inode: found.st_ino,
      modifiedSeconds: Int64(found.st_mtimespec.tv_sec),
      modifiedNanoseconds: UInt32(clamping: found.st_mtimespec.tv_nsec),
      contentType: contentType, mode: UInt32(found.st_mode), ownerID: found.st_uid,
      groupID: found.st_gid)
  }

  public func list(
    _ path: LookupPath, of expected: LookupFolderID?, opened: (LookupPath?) -> Bool,
    wanted: () -> Bool, batch: ([LookupEntry]) -> Void
  ) -> LookupFailure? {
    let descriptor = path.withCString {
      Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else {
      let code = errno

      if expected != nil, code == ENOENT || code == ENOTDIR { return .otherFolder }

      return .posix(code)
    }

    if let expected, let failure = Self.check(descriptor, is: expected) {
      Darwin.close(descriptor)

      return failure
    }

    guard let stream = fdopendir(descriptor) else {
      let code = errno
      Darwin.close(descriptor)

      return .posix(code)
    }

    defer { closedir(stream) }

    let realPath = Self.path(of: descriptor)

    guard opened(realPath) else { return nil }

    let folder = realPath ?? path
    var mounted = mountNames(in: folder)
    var entries: [LookupEntry] = []
    var batchBytes = 0

    while true {
      guard wanted() else { return nil }

      errno = 0

      guard let next = nextEntry(stream) else {
        let code = errno

        if code != 0 { return .posix(code) }

        break
      }

      let length = Int(next.pointee.d_namlen)
      let name = withUnsafeBytes(of: &next.pointee.d_name) { Data($0.prefix(length)) }

      if name == Data(".".utf8) || name == Data("..".utf8) { continue }

      // A name past the bound would be refused by the reader, and cutting it would name another
      // file, so the listing fails instead.
      guard name.count <= LookupProtocol.maxNameBytes else { return .posix(ENAMETOOLONG) }

      // Even a look at a mount point asks the mounted server, so nothing touches one.
      let isMountPoint = mounted.contains { MountPaths.sameName($0, name) }
      let entry: LookupEntry?

      if isMountPoint {
        entry = LookupEntry(name: name, kind: .folder)
      } else {
        entry = self.entry(
          name, type: Int32(next.pointee.d_type), in: descriptor, folder: folder)
      }

      guard let entry else { continue }

      let size = name.count + (entry.contentType?.utf8.count ?? 0)
      let isFull =
        entries.count >= LookupProtocol.maxBatchEntries
        || batchBytes + size > LookupProtocol.maxBatchNameBytes

      if isFull {
        batch(entries)
        entries = []
        batchBytes = 0

        // A drive can be mounted while a large folder is read.
        mounted = mountNames(in: folder)
      }

      entries.append(entry)
      batchBytes += size
    }

    if !entries.isEmpty { batch(entries) }

    return nil
  }

  private func mountNames(in folder: LookupPath) -> [Data] {
    MountPaths.names(mountedIn: folder.bytes, volumes: mounts() ?? [])
  }

  /// What a listed name is, with no link followed. Nil for a name removed since the folder named
  /// it. One that cannot be looked at is still listed, with the kind the folder gave and no details,
  /// so a folder that can be listed but not searched never looks empty.
  private func entry(
    _ name: Data, type: Int32, in descriptor: Int32, folder: LookupPath
  ) -> LookupEntry? {
    var terminated = name.map { CChar(bitPattern: $0) }
    terminated.append(0)

    var found = stat()
    let failed = terminated.withUnsafeBufferPointer {
      status(descriptor, $0.baseAddress!, &found, AT_SYMLINK_NOFOLLOW)
    }

    guard failed == 0 else {
      guard errno != ENOENT else { return nil }

      return LookupEntry(name: name, kind: Self.kind(entryType: type))
    }

    let kind = Self.kind(mode: found.st_mode)
    var contentType: String?

    if kind == .folder, let child = LookupPath(bytes: folder.bytes + Data("/".utf8) + name) {
      contentType = self.contentType(of: child, isFolder: true)
    }

    return LookupEntry(
      name: name, kind: kind,
      details: LookupEntryDetails(
        size: UInt64(clamping: found.st_size), modifiedSeconds: Int64(found.st_mtimespec.tv_sec),
        modifiedNanoseconds: UInt32(clamping: found.st_mtimespec.tv_nsec)),
      contentType: contentType)
  }

  /// The path the system gives for an open file.
  private static func path(of descriptor: Int32) -> LookupPath? {
    var stored = [UInt8](repeating: 0, count: Int(PATH_MAX))

    guard stored.withUnsafeMutableBytes({ fcntl(descriptor, F_GETPATH, $0.baseAddress!) }) == 0
    else { return nil }

    return LookupPath(bytes: Data(stored.prefix { $0 != 0 }))
  }

  public func nameWatch(
    _ path: LookupPath,
    retire: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
    report: @escaping @Sendable (LookupNameEvent) -> Void
  ) -> LookupNameWatch {
    let watcher = NameWatcher(path, calls: self, retire: retire, report: report)

    return LookupNameWatch(arm: { watcher.arm() }, stop: { watcher.stop() })
  }

  /// The stream follows by its nature. The path it is given is that of a folder already open with no
  /// link followed. Events are filtered and merged here, so only a change that matters is reported.
  public func folderWatch(changed: @escaping @Sendable () -> Void) -> LookupFolderWatch {
    let watcher = FolderWatcher(.system, onChange: changed)

    return LookupFolderWatch(
      arm: { path in
        guard let text = path.text else { return false }

        return watcher.arm(text)
      }, stop: { watcher.stop() })
  }

  /// The system's bookmark calls look a name up in its decomposed form, which on a volume that
  /// tells the two forms apart can name another file or none. So a bookmark is given out only once
  /// it leads back to the file it was made of.
  ///
  /// A link on the way is refused. A path that ends in a link gets a bookmark of the link.
  public func makeBookmark(_ path: LookupPath) -> Result<Data, LookupFailure> {
    guard path.text != nil else { return .failure(.posix(EILSEQ)) }

    var found = stat()

    if let failure = Self.look(path, into: &found) { return .failure(failure) }

    let url = Self.url(path, isFolder: found.st_mode & S_IFMT == S_IFDIR)
    let data: Data

    do {
      data = try url.bookmarkData(
        options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    } catch {
      return .failure(.posix(EIO))
    }

    guard data.count <= LookupProtocol.maxBookmarkBytes else { return .failure(.posix(E2BIG)) }

    switch resolveBookmark(data) {
    case .failure(let failure):
      return .failure(failure)

    case .success(let resolved):
      var reached = stat()

      if let failure = Self.look(resolved.path, into: &reached) { return .failure(failure) }

      guard reached.st_dev == found.st_dev, reached.st_ino == found.st_ino else {
        return .failure(.posix(ENOTSUP))
      }

      return .success(data)
    }
  }

  /// Follows by its nature. The system finds the file wherever it now is, through any link, and on
  /// any drive.
  ///
  /// The system names what it found in decomposed form, so the name is read back from the file
  /// itself, as it is stored. A file that may not be opened keeps the system's name, so uniterm
  /// still learns where it is, and that it is in a Trash.
  public func resolveBookmark(_ bookmark: Data) -> Result<LookupBookmarkTarget, LookupFailure> {
    var isStale = false

    let url: URL

    do {
      url = try URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
        bookmarkDataIsStale: &isStale)
    } catch {
      // The volume's path is read from the bookmark itself, which asks no file system.
      let stored = URL.resourceValues(forKeys: [.volumeURLKey], fromBookmarkData: bookmark)

      return .failure(
        Self.bookmarkFailure(
          error as NSError, volume: stored?.volume?.path, mounts: mounts()))
    }

    // Judged before the open, which the system can refuse for a file in a Trash.
    let isInTrash = Self.isInTrash(url)

    switch openFound(url) {
    case .success(let descriptor):
      defer { Darwin.close(descriptor) }

      guard let path = Self.path(of: descriptor) else {
        return .failure(.posix(ENOENT))
      }

      return .success(LookupBookmarkTarget(path: path, isStale: isStale, isInTrash: isInTrash))

    case .failure(.posix(let code)) where code == EACCES || code == EPERM:
      guard let path = Self.path(of: url) else { return .failure(.posix(code)) }

      return .success(LookupBookmarkTarget(path: path, isStale: isStale, isInTrash: isInTrash))

    case .failure(let failure):
      return .failure(failure)
    }
  }

  /// The name is looked at first. It answers for a Trash the process may not read. The system is
  /// then asked, which knows a Trash by any other name.
  private static func isInTrash(_ url: URL) -> Bool {
    if TrashNames.holds(url.pathComponents) { return true }

    var relationship = FileManager.URLRelationship.other

    do {
      try FileManager.default.getRelationship(
        &relationship, of: .trashDirectory, in: [], toItemAt: url)
    } catch {
      return false
    }

    return relationship == .contains
  }

  private static func path(of url: URL) -> LookupPath? {
    url.withUnsafeFileSystemRepresentation { name in
      name.flatMap { LookupPath(bytes: Data(bytes: $0, count: strlen($0))) }
    }
  }

  /// What a bookmark that was not followed says about its file. Only "no such file" says that the
  /// file is not there, and not when its volume is not mounted, which the system reports the same
  /// way. A bookmark that the system cannot read leads nowhere whatever any drive does, and
  /// `EILSEQ` says so. `EFTYPE` stands for a failure that says nothing about the file.
  static func bookmarkFailure(
    _ error: NSError, volume: String?, mounts: [MountedVolume]?
  ) -> LookupFailure {
    if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError,
      under.domain == NSPOSIXErrorDomain
    {
      return .posix(Int32(under.code))
    }

    guard error.domain == NSCocoaErrorDomain else { return .posix(EFTYPE) }

    if error.code == NSFileReadCorruptFileError { return .posix(EILSEQ) }

    guard error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError else {
      return .posix(EFTYPE)
    }

    if let volume, let mounts, !mounts.contains(where: { $0.mountPoint == Data(volume.utf8) }) {
      return .posix(ENXIO)
    }

    return .posix(ENOENT)
  }

  /// The name is looked at first, so what is a FIFO, a socket, or a device by then is not opened,
  /// since opening one can block or have effects. A name swapped between the look and the open is
  /// still opened, without blocking, and then judged again from its descriptor.
  ///
  /// A folder that may not be searched is answered from the look at its name, with no real path.
  public func open(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure> {
    open(path, holdingFolder: false)
  }

  public func openHeld(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure> {
    open(path, holdingFolder: true)
  }

  public func openMember(_ path: LookupPath, of expected: LookupFolderID)
    -> Result<LookupOpenedFile, LookupFailure>
  {
    let bytes = path.bytes

    guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")),
      slash < bytes.index(before: bytes.endIndex),
      let parent = LookupPath(bytes: slash == bytes.startIndex ? Data("/".utf8) : bytes[..<slash])
    else { return .failure(.posix(EINVAL)) }

    let name = bytes[bytes.index(after: slash)...].map { CChar(bitPattern: $0) } + [0]

    // Opened for search, which asks no right to read it, since the name is already known.
    let folder = parent.withCString {
      Darwin.open($0, O_EXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard folder >= 0 else {
      let code = errno

      return .failure(code == ENOENT || code == ENOTDIR ? .otherFolder : .posix(code))
    }

    defer { Darwin.close(folder) }

    if let failure = Self.check(folder, is: expected) { return .failure(failure) }

    var found = stat()
    let looked = name.withUnsafeBufferPointer {
      status(folder, $0.baseAddress!, &found, AT_SYMLINK_NOFOLLOW)
    }

    guard looked == 0 else { return .failure(.posix(errno)) }

    let named = Self.kind(mode: found.st_mode)

    switch named {
    case .regularFile: break
    case .link: return .failure(.posix(ELOOP))
    default: return .failure(.notRegularFile(named))
    }

    let descriptor = name.withUnsafeBufferPointer {
      openat(folder, $0.baseAddress!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else { return .failure(.posix(errno)) }

    return opened(descriptor, at: path, holdingFolder: false)
  }

  /// Nil when the open folder is the one expected.
  private static func check(_ descriptor: Int32, is expected: LookupFolderID) -> LookupFailure? {
    var found = stat()

    guard fstat(descriptor, &found) == 0 else { return .posix(errno) }

    let same =
      UInt64(UInt32(bitPattern: found.st_dev)) == expected.device && found.st_ino == expected.inode

    return same ? nil : .otherFolder
  }

  private func open(_ path: LookupPath, holdingFolder: Bool)
    -> Result<LookupOpenedFile, LookupFailure>
  {
    var found = stat()
    let looked = path.withCString {
      status(AT_FDCWD, $0, &found, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY)
    }

    guard looked == 0 else { return .failure(.posix(errno)) }

    let named = Self.kind(mode: found.st_mode)

    switch named {
    case .regularFile, .folder: break
    case .link: return .failure(.posix(ELOOP))
    default: return .failure(.notRegularFile(named))
    }

    // A folder is opened for search, which asks no right to read it, unless the caller is to read it.
    let access =
      named == .folder ? (holdingFolder ? O_RDONLY : O_EXEC) | O_DIRECTORY : O_RDONLY
    let descriptor = path.withCString {
      Darwin.open($0, access | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else {
      // A folder that turned into a file since the look, which another try sees.
      if named == .folder, errno == ENOTDIR { return .failure(.posix(EAGAIN)) }

      guard named == .folder, !holdingFolder, errno == EACCES || errno == EPERM else {
        return .failure(.posix(errno))
      }

      let info = Self.info(
        named, found, contentType: contentType(of: path, isFolder: true))

      return .success(
        LookupOpenedFile(facts: LookupOpenedFacts(info: info, realPath: nil), descriptor: nil))
    }

    return opened(descriptor, at: path, holdingFolder: holdingFolder)
  }

  /// Judges what was opened from the descriptor itself, which it takes over.
  private func opened(_ descriptor: Int32, at path: LookupPath, holdingFolder: Bool)
    -> Result<LookupOpenedFile, LookupFailure>
  {
    var opened = stat()
    let code: Int32? = fstat(descriptor, &opened) == 0 ? nil : errno
    let kind = Self.kind(mode: opened.st_mode)
    var failure = code.map { LookupFailure.posix($0) }

    if failure == nil, kind != .regularFile, kind != .folder {
      failure = .notRegularFile(kind)
    }

    if let failure {
      Darwin.close(descriptor)

      return .failure(failure)
    }

    var facts = facts(of: descriptor, opened, at: path)
    facts.passesFolder = kind == .folder && holdingFolder

    guard kind == .regularFile || holdingFolder else {
      Darwin.close(descriptor)

      return .success(LookupOpenedFile(facts: facts, descriptor: nil))
    }

    // A reader expects a file that blocks, and one that is kept elsewhere fails a read that may not.
    _ = fcntl(descriptor, F_SETFL, 0)

    return .success(LookupOpenedFile(facts: facts, descriptor: descriptor))
  }

  /// What the descriptor says of its file. The content type is asked of the system by name, so it is
  /// given only while the name asked about still leads to that file. The path the descriptor gives
  /// is not used for it, since it can be another name of the file, which nobody asked about.
  private func facts(of descriptor: Int32, _ opened: stat, at path: LookupPath)
    -> LookupOpenedFacts
  {
    let kind = Self.kind(mode: opened.st_mode)
    var type = contentType(of: path, isFolder: kind == .folder)
    var again = stat()

    if Self.look(path, into: &again) != nil || again.st_dev != opened.st_dev
      || again.st_ino != opened.st_ino
    {
      type = nil
    }

    return LookupOpenedFacts(
      info: Self.info(kind, opened, contentType: type), realPath: Self.path(of: descriptor),
      isCaseSensitive: fpathconf(descriptor, _PC_CASE_SENSITIVE) != 0)
  }

  /// Looks at each name of a path in turn, up to the first link, so no link is followed. Every name
  /// before it was walked by the call that was refused for it.
  ///
  /// A mount point is a folder, so it is never looked at, and a path that goes through more than
  /// one drive, or under an automount, is not searched.
  public func link(on path: LookupPath) -> LookupLink? {
    let names = MountPaths.components(path.bytes)

    guard !names.contains(Data("..".utf8)), let volumes = mounts(),
      !MountPaths.passesNestedMounts(path.bytes, volumes: volumes),
      !MountPaths.passesAutomount(path.bytes, volumes: volumes)
    else { return nil }

    var prefix = Data()

    for (index, name) in names.enumerated() {
      prefix.append(UInt8(ascii: "/"))
      prefix.append(name)

      if MountPaths.isMountPoint(prefix, volumes: volumes) { continue }

      guard let here = LookupPath(bytes: prefix) else { return nil }

      var found = stat()
      let looked = here.withCString {
        status(AT_FDCWD, $0, &found, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY)
      }

      guard looked == 0 else { return nil }

      guard Self.kind(mode: found.st_mode) == .link else { continue }

      guard case .success(let target) = Self.target(of: here) else { return nil }

      return LookupLink(name: index, target: target)
    }

    return nil
  }

  /// The folder is not opened, since one that can be searched and not read would fail to.
  public func reach(_ folder: LookupPath, names: [Data], wanted: () -> Bool)
    -> Result<[Int], LookupReachFailure>
  {
    var found = stat()

    if let failure = Self.look(folder, into: &found) {
      return .failure(LookupReachFailure(failure: failure))
    }

    switch Self.kind(mode: found.st_mode) {
    case .folder: break
    case .link: return .failure(LookupReachFailure(failure: .posix(ELOOP)))
    default: return .failure(LookupReachFailure(failure: .posix(ENOTDIR)))
    }

    // Even a look at a mount point asks the mounted server, so nothing touches one.
    let mounted = mountNames(in: folder)
    var elsewhere: [Int] = []

    for (index, name) in names.enumerated() {
      guard wanted() else { break }

      if mounted.contains(where: { MountPaths.sameName($0, name) }) {
        elsewhere.append(index)
        continue
      }

      guard let path = LookupPath(bytes: folder.bytes + Data("/".utf8) + name) else {
        return .failure(LookupReachFailure(row: index, failure: .posix(EINVAL)))
      }

      let failed = path.withCString {
        status(AT_FDCWD, $0, &found, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY)
      }

      if failed == 0 {
        if Self.kind(mode: found.st_mode) == .link { elsewhere.append(index) }
      } else {
        // A loop here is a link that has come onto the folder's path, which uniterm follows.
        let failure = LookupFailure.posix(errno)

        if errno == ELOOP { return .failure(LookupReachFailure(failure: failure)) }

        if !failure.isAnswer { return .failure(LookupReachFailure(row: index, failure: failure)) }
      }
    }

    return .success(elsewhere)
  }

  /// What is at a path, with no link followed.
  private static func look(_ path: LookupPath, into found: inout stat) -> LookupFailure? {
    let status = path.withCString {
      fstatat(AT_FDCWD, $0, &found, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY)
    }

    return status == 0 ? nil : .posix(errno)
  }

  /// What a link says it leads to, as its own bytes.
  private static func target(of path: LookupPath) -> Result<Data, LookupFailure> {
    // `readlink` would follow a link on the way, so the link is opened as itself instead.
    let descriptor = path.withCString {
      Darwin.open($0, O_SYMLINK | O_NOFOLLOW_ANY | O_CLOEXEC)
    }

    guard descriptor >= 0 else { return .failure(.posix(errno)) }

    defer { Darwin.close(descriptor) }

    var target = [UInt8](repeating: 0, count: LookupProtocol.maxPathBytes + 1)
    let length = target.withUnsafeMutableBytes {
      freadlink(descriptor, $0.baseAddress!.assumingMemoryBound(to: CChar.self), $0.count)
    }

    guard length > 0 else { return .failure(.posix(length < 0 ? errno : EIO)) }

    guard length <= LookupProtocol.maxPathBytes else { return .failure(.posix(ENAMETOOLONG)) }

    return .success(Data(target.prefix(length)))
  }

  /// A URL that holds the path's own bytes. `URL(fileURLWithPath:)` would decompose them.
  private static func url(_ path: LookupPath, isFolder: Bool) -> URL {
    path.withCString {
      URL(fileURLWithFileSystemRepresentation: $0, isDirectory: isFolder, relativeTo: nil)
    }
  }

  private func contentType(of path: LookupPath, isFolder: Bool) -> String? {
    guard path.text != nil else { return nil }

    let values = try? Self.url(path, isFolder: isFolder).resourceValues(forKeys: [.contentTypeKey])

    guard let identifier = values?.contentType?.identifier,
      identifier.utf8.count <= LookupProtocol.maxTypeBytes
    else { return nil }

    return identifier
  }

  static func kind(mode: mode_t) -> LookupKind {
    switch mode & S_IFMT {
    case S_IFREG: return .regularFile
    case S_IFDIR: return .folder
    case S_IFLNK: return .link
    case S_IFIFO: return .fifo
    case S_IFCHR: return .characterDevice
    case S_IFBLK: return .blockDevice
    case S_IFSOCK: return .socket
    default: return .unknown
    }
  }

  private static func kind(entryType: Int32) -> LookupKind {
    switch entryType {
    case DT_REG: return .regularFile
    case DT_DIR: return .folder
    case DT_LNK: return .link
    case DT_FIFO: return .fifo
    case DT_CHR: return .characterDevice
    case DT_BLK: return .blockDevice
    case DT_SOCK: return .socket
    default: return .unknown
    }
  }
}
