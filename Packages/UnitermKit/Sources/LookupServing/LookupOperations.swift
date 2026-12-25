import Darwin
import Dispatch
import FileWatching
import Foundation
import LookupWire
import UniformTypeIdentifiers

/// A watch under way.
public struct LookupWatch: Sendable {
  /// Ends it. It is called once.
  public let end: @Sendable () -> Void

  public init(end: @escaping @Sendable () -> Void) {
    self.end = end
  }
}

/// The calls that look at the file system. Every one can block for as long as a server takes to
/// answer. A test supplies its own, to record what was asked or to hold an answer back.
public protocol LookupOperations: Sendable {
  func info(_ path: LookupPath) -> Result<LookupInfo, LookupFailure>

  /// Gives the folder's names in batches, and returns nil once every one was given. It stops
  /// between two names once `wanted` says no, and returns nil then too.
  func list(
    _ path: LookupPath, wanted: () -> Bool, batch: ([LookupEntry]) -> Void
  ) -> LookupFailure?

  func watch(
    _ target: LookupWatchTarget, _ path: LookupPath, changed: @escaping @Sendable () -> Void
  ) -> Result<LookupWatch, LookupFailure>

  func makeBookmark(_ path: LookupPath) -> Result<Data, LookupFailure>

  func resolveBookmark(_ bookmark: Data) -> Result<(path: LookupPath, isStale: Bool), LookupFailure>

  /// Opens a regular file for reading. The caller owns the descriptor.
  func open(_ path: LookupPath) -> Result<Int32, LookupFailure>
}

/// The file system itself. Every path reaches it as its own bytes.
///
/// No lookup follows a link, at the end of a path or on the way to it, since a link can lead to a
/// drive that no longer answers. A link on the way fails the lookup with `ELOOP`, and a link at
/// the end is reported as itself by `info` and fails the others the same way. uniterm follows a
/// link one step at a time. Bookmarks are the exception, as each says.
public struct SystemLookups: LookupOperations {
  private static let events = DispatchQueue(label: "uniterm.lookup.file-events")

  /// The mount table, read without asking any server. A test supplies its own.
  var mounts: @Sendable () -> [MountedVolume]? = { MountTable.read() }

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

    return .success(
      LookupInfo(
        kind: kind, linkTarget: linkTarget, size: UInt64(clamping: found.st_size),
        device: UInt64(UInt32(bitPattern: found.st_dev)), inode: found.st_ino,
        modifiedSeconds: Int64(found.st_mtimespec.tv_sec),
        modifiedNanoseconds: UInt32(clamping: found.st_mtimespec.tv_nsec),
        contentType: kind == .regularFile || kind == .folder
          ? contentType(of: path, isFolder: kind == .folder) : nil))
  }

  public func list(
    _ path: LookupPath, wanted: () -> Bool, batch: ([LookupEntry]) -> Void
  ) -> LookupFailure? {
    let descriptor = path.withCString {
      Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else { return .posix(errno) }

    guard let stream = fdopendir(descriptor) else {
      let code = errno
      Darwin.close(descriptor)

      return .posix(code)
    }

    defer { closedir(stream) }

    var entries: [LookupEntry] = []
    var nameBytes = 0

    while true {
      guard wanted() else { return nil }

      errno = 0

      guard let next = readdir(stream) else {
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

      let isFull =
        entries.count >= LookupProtocol.maxBatchEntries
        || nameBytes + name.count > LookupProtocol.maxBatchNameBytes

      if isFull {
        batch(entries)
        entries = []
        nameBytes = 0
      }

      var kind = Self.kind(entryType: Int32(next.pointee.d_type))

      if kind == .unknown {
        var found = stat()
        let status = withUnsafeBytes(of: &next.pointee.d_name) {
          fstatat(
            descriptor, $0.baseAddress!.assumingMemoryBound(to: CChar.self), &found,
            AT_SYMLINK_NOFOLLOW)
        }

        if status == 0 { kind = Self.kind(mode: found.st_mode) }
      }

      entries.append(LookupEntry(name: name, kind: kind))
      nameBytes += name.count
    }

    if !entries.isEmpty { batch(entries) }

    return nil
  }

  public func watch(
    _ target: LookupWatchTarget, _ path: LookupPath, changed: @escaping @Sendable () -> Void
  ) -> Result<LookupWatch, LookupFailure> {
    switch target {
    case .folder: return watchFolder(path, changed: changed)
    case .file: return watchFile(path, changed: changed)
    }
  }

  /// The system's bookmark calls look a name up in its decomposed form, which on a volume that
  /// tells the two forms apart can name another file or none. So a bookmark is given out only once
  /// it leads back to the file it was made of.
  ///
  /// A link on the way is refused. Making and checking a bookmark follows by its nature, though, so
  /// for a path that ends in a link the system can look past it.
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
  /// itself, as it is stored.
  public func resolveBookmark(_ bookmark: Data)
    -> Result<(path: LookupPath, isStale: Bool), LookupFailure>
  {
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

    // Opened for events only, which needs no read access. A link is opened as itself.
    let descriptor = url.withUnsafeFileSystemRepresentation { name in
      name.map { Darwin.open($0, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC) } ?? -1
    }

    guard descriptor >= 0 else { return .failure(.posix(errno)) }

    defer { Darwin.close(descriptor) }

    var stored = [UInt8](repeating: 0, count: Int(PATH_MAX))

    guard stored.withUnsafeMutableBytes({ fcntl(descriptor, F_GETPATH, $0.baseAddress!) }) == 0
    else { return .failure(.posix(errno)) }

    guard let path = LookupPath(bytes: Data(stored.prefix { $0 != 0 })) else {
      return .failure(.posix(ENOENT))
    }

    return .success((path, isStale))
  }

  /// What a bookmark that was not followed says about its file. Only "no such file" says that the
  /// file is not there, and not when its volume is not mounted, which the system reports the same
  /// way. `EFTYPE` stands for a failure that says nothing about the file.
  static func bookmarkFailure(
    _ error: NSError, volume: String?, mounts: [MountedVolume]?
  ) -> LookupFailure {
    if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError,
      under.domain == NSPOSIXErrorDomain
    {
      return .posix(Int32(under.code))
    }

    guard error.domain == NSCocoaErrorDomain,
      error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
    else { return .posix(EFTYPE) }

    if let volume, let mounts, !mounts.contains(where: { $0.mountPoint == Data(volume.utf8) }) {
      return .posix(ENXIO)
    }

    return .posix(ENOENT)
  }

  public func open(_ path: LookupPath) -> Result<Int32, LookupFailure> {
    // Non-blocking, so a named pipe never holds the worker.
    let descriptor = path.withCString {
      Darwin.open($0, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else { return .failure(.posix(errno)) }

    var found = stat()

    guard fstat(descriptor, &found) == 0 else {
      let code = errno
      Darwin.close(descriptor)

      return .failure(.posix(code))
    }

    guard found.st_mode & S_IFMT == S_IFREG else {
      Darwin.close(descriptor)

      return .failure(.notRegularFile(Self.kind(mode: found.st_mode)))
    }

    return .success(descriptor)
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

  /// The stream itself follows by its nature. The path is checked to have no link first.
  private func watchFolder(_ path: LookupPath, changed: @escaping @Sendable () -> Void)
    -> Result<LookupWatch, LookupFailure>
  {
    var found = stat()

    // FSEvents starts a stream on a path that is not there, so the folder is looked at first.
    if let failure = Self.look(path, into: &found) { return .failure(failure) }

    switch found.st_mode & S_IFMT {
    case S_IFDIR: break
    case S_IFLNK: return .failure(.posix(ELOOP))
    default: return .failure(.posix(ENOTDIR))
    }

    guard let text = path.text else { return .failure(.posix(EILSEQ)) }

    guard let stream = FolderWatching.system.open(text, { _ in changed() }) else {
      return .failure(.posix(EIO))
    }

    return .success(LookupWatch(end: stream.end))
  }

  private func watchFile(_ path: LookupPath, changed: @escaping @Sendable () -> Void)
    -> Result<LookupWatch, LookupFailure>
  {
    let descriptor = path.withCString {
      Darwin.open($0, O_EVTONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else { return .failure(.posix(errno)) }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .extend, .attrib, .link, .rename, .delete, .revoke], queue: Self.events)

    source.setEventHandler(handler: changed)
    source.setCancelHandler { Darwin.close(descriptor) }
    source.activate()

    let watching = Cancellation(source: source)

    return .success(LookupWatch { watching.source.cancel() })
  }

  private struct Cancellation: @unchecked Sendable {
    let source: any DispatchSourceFileSystemObject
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
