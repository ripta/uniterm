import Darwin
import Foundation
import LookupWire

/// Why a path was not opened inside a read scope.
public enum ScopedOpenError: Error, Equatable, Sendable {
  /// The path is outside the scope, in a protected place the scope leaves out, or leads out of the
  /// scope through a link, or the scope holds no usable directory. This one answer also covers
  /// every failure that a path outside the scope could have. The caller learns nothing about
  /// whether the path exists, what it is, or whether macOS would have allowed it.
  case unavailable

  /// Inside the scope, nothing is there.
  case missing

  /// Inside the scope, it is neither a regular file nor a folder.
  case unsupported

  /// Inside the scope, the system refused the read.
  case denied

  /// Inside the scope, the folder a member was stepped to in is no longer at its path.
  case otherFolder

  /// Inside the scope, links nested deeper than the walk follows.
  case tooManyLinks

  /// A lookup inside the scope, or of one of the scope's own folders, could not be completed, so
  /// the path is neither in nor out. The text says why, and it names no place outside the scope.
  case unchecked(String)

  /// The caller declared the power, but it does not stand for this run, as when the user allowed
  /// the run once. The caller knows its own grant, so this says nothing about any path.
  case notGranted

  /// The caller holds no read grant, and none waits for its answer or stands for it. The caller
  /// knows its own grant, so this says nothing about any path.
  case noGrant

  /// The caller's read grant ended while its run went on. The caller knows its own grant, so this
  /// says nothing about any path.
  case grantEnded
}

/// A file or folder opened inside a read scope.
///
/// The opened descriptor is the only way in. The path is not kept, so an applet that holds one
/// cannot open a different file by it. A folder opens its members through the scoped open again,
/// so a member that is a link out of the scope is refused like any other path.
///
/// Listing a folder and opening a member read the disk, so both are async and run off the calling
/// actor. Reading the descriptor is the holder's own work and has no bound here, so a holder on the
/// main thread reads it elsewhere.
public final class OpenedPath: @unchecked Sendable, Equatable {
  public enum Kind: Equatable, Sendable {
    case file(RegularFile.Info)
    case folder
  }

  public let kind: Kind

  private let lock = NSLock()

  /// What holds the descriptor: this object, or a file that a lookup helper passed, which closes
  /// off the main thread once nothing holds it.
  private var descriptor: Int32
  private var passed: LookupFile?

  /// The content type a lookup helper gave for what it opened, or nil when it gave none.
  public package(set) var contentType: String?

  /// Which file a helper opened, set for a passed one.
  private let identity: FileIdentity?

  /// The real path the helper gave for what it passed.
  private let passedRealPath: String?

  package let scope: ReadScope
  package let protected: ProtectedLocations

  /// The scope's directories with their links resolved and their volumes asked, as they were when
  /// the path was opened. The walk that opened it resolved them off the main thread, so asking
  /// again later costs string work and one `F_GETPATH` on a descriptor that is already open.
  private let roots: [ScopedOpen.Root]

  init(
    descriptor: Int32, kind: Kind, scope: ReadScope, protected: ProtectedLocations,
    roots: [ScopedOpen.Root]
  ) {
    self.descriptor = descriptor
    passed = nil
    contentType = nil
    identity = nil
    passedRealPath = nil
    self.kind = kind
    self.scope = scope
    self.protected = protected
    self.roots = roots
  }

  /// Takes a file or folder that a lookup helper opened and passed.
  package init(
    passed: LookupFile, kind: Kind, contentType: String?, identity: FileIdentity, realPath: String?,
    scope: ReadScope, protected: ProtectedLocations, roots: [ScopedOpen.Root]
  ) {
    passedRealPath = realPath
    self.passed = passed
    descriptor = passed.withDescriptor { $0 }
    self.contentType = contentType
    self.identity = identity
    self.kind = kind
    self.scope = scope
    self.protected = protected
    self.roots = roots
  }

  deinit {
    if passed == nil, descriptor >= 0 { Darwin.close(descriptor) }
  }

  /// Which file or folder was opened. Nil once the descriptor of one this process opened itself was
  /// handed over.
  public var openedIdentity: FileIdentity? {
    if let identity { return identity }

    var info = stat()
    let open = fileDescriptor

    return open >= 0 && fstat(open, &info) == 0 ? FileIdentity(info) : nil
  }

  /// The passed file, for a viewer's first read. Nil for a folder, for a path this process opened
  /// itself, and once the descriptor was handed over.
  public var checkedFile: CheckedFile? {
    lock.withLock {
      guard case .file(let info) = kind, let passed, let identity else { return nil }

      return CheckedFile(
        file: passed, identity: identity,
        facts: CheckedFile.Facts(
          size: info.size, modified: info.modified, realPath: passedRealPath))
    }
  }

  public static func == (lhs: OpenedPath, rhs: OpenedPath) -> Bool {
    lhs === rhs
  }

  /// The descriptor, still owned by this object. It is -1 once `takeDescriptor` ran.
  public var fileDescriptor: Int32 {
    lock.withLock { descriptor }
  }

  /// Hands the descriptor over. The caller closes it, and this object closes nothing.
  public func takeDescriptor() -> Int32 {
    lock.withLock {
      // A passed file closes its own, so the caller gets a copy to close.
      let taken = passed == nil ? descriptor : fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
      descriptor = -1
      passed = nil

      return taken
    }
  }

  /// The descriptor's own real path as the system reports it now, or nil once the descriptor was
  /// handed over. A caller that must name the file by path routes this one, which the scope check
  /// judged, and never the spelling it was asked for.
  public var realPath: String? {
    let open = fileDescriptor

    return open >= 0 ? DescriptorPath.read(open) : nil
  }

  /// True when `current` is the scope this path was opened under, and the descriptor's own real
  /// path lies in it right now. A grant that ended, or any other change to the scope, makes this
  /// false, so a command that waited for its turn under another grant is refused. A folder renamed
  /// out of the scope since the open does too.
  ///
  /// It does only string work and one `F_GETPATH` on the open descriptor, so the main thread may
  /// call it. It resolves nothing.
  public func isWithin(_ current: ReadScope?) -> Bool {
    guard let current, current == scope else { return false }

    let open = fileDescriptor

    return open >= 0 && ScopedOpen.holds(descriptor: open, roots: roots, protected: protected)
  }

  /// The names of a folder's members, sorted, at most `limit`. A file has none. A member whose
  /// name is not valid UTF-8 has no name to give and is left out. The listing reads the disk off
  /// the calling actor, since a folder can sit on a slow volume.
  @concurrent
  public func memberNames(limit: Int = 10_000) async -> [String] {
    listMembers(limit: limit)
  }

  /// Opens one member of a folder through the scoped open, so the same checks apply as to any
  /// other path. A name with a separator, `.`, or `..` is refused. The walk runs off the calling
  /// actor.
  @concurrent
  public func openMember(named name: String) async -> Result<OpenedPath, ScopedOpenError> {
    openMemberNow(named: name)
  }

  /// The same open as `openMember`, for a caller that already runs off the main actor, such as a
  /// slideshow's worker. It reads the disk, so the main thread must not call it.
  public func openMemberBlocking(named name: String) -> Result<OpenedPath, ScopedOpenError> {
    openMemberNow(named: name)
  }

  func listMembers(limit: Int = 10_000) -> [String] {
    guard case .folder = kind else { return [] }

    let copy = dup(fileDescriptor)

    guard copy >= 0, let directory = fdopendir(copy) else {
      if copy >= 0 { Darwin.close(copy) }

      return []
    }

    defer { closedir(directory) }

    // The duplicate shares the folder's file offset, so an earlier listing left it at the end.
    rewinddir(directory)

    var names: [String] = []

    while let entry = readdir(directory), names.count < limit {
      if let name = Self.memberName(entry), name != ".", name != ".." { names.append(name) }
    }

    return names.sorted()
  }

  static func memberName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
    let bytes = withUnsafeBytes(of: &entry.pointee.d_name) {
      Array($0.prefix(Int(entry.pointee.d_namlen)))
    }

    return DescriptorPath.decoded(bytes)
  }

  func openMemberNow(named name: String) -> Result<OpenedPath, ScopedOpenError> {
    guard case .folder = kind, !name.isEmpty, name != ".", name != "..", !name.contains("/"),
      !name.utf8.contains(0), let path = DescriptorPath.read(fileDescriptor)
    else { return .failure(.unavailable) }

    return ScopedOpen.open(
      path: (path == "/" ? "" : path) + "/" + name, in: scope, protected: protected)
  }
}

/// Opens a path a controller named, inside the directories it may read, and touches nothing else.
///
/// The walk keeps a folder open and goes one name at a time with `openat` and no following. Before
/// it looks at a name, it checks that the name's path still lies in the scope, so nothing outside
/// the scope is ever looked up. A link is followed by splicing its target into the walk, and a
/// target outside the scope ends the walk before any of it is looked up. Only a regular file or a
/// folder is opened, from what `fstatat` said, and the descriptor is judged again once it is open.
/// The open never blocks and never makes a terminal device the controlling terminal. At the end the
/// descriptor's own real path is checked against the scope again, so a rename that raced the walk
/// cannot widen it.
///
/// Anything outside the scope gets one error, `unavailable`. A path outside the scope, one that
/// does not exist, and one a link leads out through look the same.
public enum ScopedOpen {
  package static let maxLinks = 40

  /// A scope directory with its links resolved. The request is matched against it, and the walk
  /// starts in it.
  package struct Root: Sendable {
    package let written: [String]
    package let resolved: [String]
    package let resolvedPath: String
    package let comparison: PathComparison

    package init(
      written: [String], resolved: [String], resolvedPath: String, comparison: PathComparison
    ) {
      self.written = written
      self.resolved = resolved
      self.resolvedPath = resolvedPath
      self.comparison = comparison
    }
  }

  /// Whether `names` lie in one of the roots and in no protected place that the root leaves out. A
  /// walk asks it of each name before anything looks at the name.
  package static func allows(_ names: [String], roots: [Root], protected: ProtectedLocations)
    -> Bool
  {
    roots.contains { root in
      root.comparison.isInside(names, root.resolved)
        && protected.place(holding: names, strictlyInside: root.resolved) == nil
    }
  }

  /// Opens `path` read-only. The caller owns the result.
  public static func open(
    path: String, in scope: ReadScope, protected: ProtectedLocations = .current
  ) -> Result<OpenedPath, ScopedOpenError> {
    open(path: path, in: scope, protected: protected, afterLookup: nil)
  }

  /// `afterLookup` runs after a name was looked at and before it is opened. A test uses it to
  /// change the disk in that gap.
  static func open(
    path: String, in scope: ReadScope, protected: ProtectedLocations,
    afterLookup: ((String) -> Void)?
  ) -> Result<OpenedPath, ScopedOpenError> {
    guard path.hasPrefix("/"), !path.utf8.contains(0), path.utf8.count <= ReadScope.maxPathBytes
    else { return .failure(.unavailable) }

    let protected = protected.resolvingLinks()
    let roots = roots(of: scope, leavingOut: protected)

    guard !roots.isEmpty else { return .failure(.unavailable) }

    guard let start = start(of: names(of: path), roots: roots) else {
      return .failure(.unavailable)
    }

    return walk(
      from: start, roots: roots, scope: scope, protected: protected, afterLookup: afterLookup)
  }

  /// Opens the file `name` inside `folder`, below the folders in `relative`, and never leaves
  /// `folder`.
  ///
  /// `folder` is a canonical folder that the caller already holds: a plain absolute path with every
  /// link in it resolved. The walk starts there and resolves nothing in it. It refuses the open when
  /// the folder is no longer its own real path, as when a link replaced it. `relative` is the part of
  /// a base folder below `folder`, as names, and `name` is a relative path whose `..` and links are
  /// judged against `folder`, so the file's own path is never compared with the caller's spelling.
  ///
  /// A protected place below `folder` is refused before any name in it is looked up. Every failure
  /// is `unavailable` or `missing`, as in the other open.
  public static func open(
    relative: [String], name: String, underCanonical folder: String, comparison: PathComparison,
    protected: ProtectedLocations = .current
  ) -> Result<OpenedPath, ScopedOpenError> {
    open(
      relative: relative, name: name, underCanonical: folder, comparison: comparison,
      protected: protected, afterLookup: nil, afterCheck: nil)
  }

  /// `afterCheck` runs between the check that the folder is its own real path and the open of it.
  /// A test uses it to swap the folder in that gap.
  static func open(
    relative: [String], name: String, underCanonical folder: String, comparison: PathComparison,
    protected: ProtectedLocations, afterLookup: ((String) -> Void)?,
    afterCheck: (() -> Void)?
  ) -> Result<OpenedPath, ScopedOpenError> {
    guard let canonical = PathComparison.plainComponents(of: folder),
      !name.isEmpty, !name.hasPrefix("/"), !name.utf8.contains(0),
      !relative.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("/") }),
      let scope = try? ReadScope(approved: [folder]),
      RealPath.of(folder) == .path(folder)
    else { return .failure(.unavailable) }

    afterCheck?()

    let root = Root(
      written: canonical, resolved: canonical, resolvedPath: folder, comparison: comparison)

    return walk(
      from: (root, relative + names(of: name)), roots: [root], scope: scope,
      protected: protected.resolvingLinks(), afterLookup: afterLookup)
  }

  private static func walk(
    from start: (root: Root, rest: [String]), roots: [Root], scope: ReadScope,
    protected: ProtectedLocations, afterLookup: ((String) -> Void)?
  ) -> Result<OpenedPath, ScopedOpenError> {
    func allowed(_ names: [String]) -> Bool {
      allows(names, roots: roots, protected: protected)
    }

    // The root is canonical, so its last name is never a link. A link swapped in since it was
    // resolved must not be followed, or the walk would start outside the scope.
    var directory = Darwin.open(
      start.root.resolvedPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

    guard directory >= 0 else { return .failure(.unavailable) }

    var tracked = start.root.resolved
    var queue = start.rest
    var links = 0
    var handedOver = false

    defer { if !handedOver { Darwin.close(directory) } }

    while !queue.isEmpty {
      let part = queue.removeFirst()

      if part == "." { continue }

      if part == ".." {
        let parent = Array(tracked.dropLast())

        guard !tracked.isEmpty, allowed(parent) else { return .failure(.unavailable) }

        let next = openat(directory, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

        guard next >= 0 else { return .failure(.unavailable) }

        Darwin.close(directory)
        directory = next
        tracked = parent
        continue
      }

      let candidate = tracked + [part]

      guard allowed(candidate) else { return .failure(.unavailable) }

      var entry = stat()

      guard fstatat(directory, part, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
        return .failure(failure(errno))
      }

      afterLookup?(part)

      switch entry.st_mode & S_IFMT {
      case S_IFLNK:
        links += 1

        guard links <= maxLinks else { return .failure(.tooManyLinks) }

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = readlinkat(directory, part, &buffer, Int(PATH_MAX))

        guard length > 0 else { return .failure(.unsupported) }

        let bytes = buffer[0..<length].map { UInt8(bitPattern: $0) }

        guard let target = DescriptorPath.decoded(bytes), !target.utf8.contains(0) else {
          return .failure(.unavailable)
        }

        let spliced = names(of: target)

        if target.hasPrefix("/") {
          guard let again = self.start(of: spliced, roots: roots) else {
            return .failure(.unavailable)
          }

          let root = Darwin.open(again.root.resolvedPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)

          guard root >= 0 else { return .failure(.unavailable) }

          Darwin.close(directory)
          directory = root
          tracked = again.root.resolved
          queue = again.rest + queue
        } else {
          queue = spliced + queue
        }

      case S_IFDIR:
        let next = openat(
          directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

        guard next >= 0 else { return .failure(failure(errno)) }

        Darwin.close(directory)
        directory = next
        tracked = candidate

      case S_IFREG:
        guard queue.allSatisfy({ $0 == "." }) else { return .failure(.missing) }

        let file = openat(
          directory, part, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC)

        guard file >= 0 else { return .failure(failure(errno)) }

        return finish(descriptor: file, scope: scope, protected: protected, roots: roots)

      default:
        return .failure(queue.allSatisfy { $0 == "." } ? .unsupported : .missing)
      }
    }

    handedOver = true

    return finish(descriptor: directory, scope: scope, protected: protected, roots: roots)
  }

  /// True when the open descriptor's real path lies in the resolved `roots` now.
  static func holds(descriptor: Int32, roots: [Root], protected: ProtectedLocations) -> Bool {
    guard let real = DescriptorPath.read(descriptor),
      let names = PathComparison.plainComponents(of: real)
    else { return false }

    return allows(names, roots: roots, protected: protected)
  }

  /// Judges an opened descriptor and keeps it, or closes it. It must be a regular file or a
  /// folder, and its own real path must lie in the scope.
  private static func finish(
    descriptor: Int32, scope: ReadScope, protected: ProtectedLocations, roots: [Root]
  ) -> Result<OpenedPath, ScopedOpenError> {
    var info = stat()

    guard fstat(descriptor, &info) == 0 else {
      Darwin.close(descriptor)

      return .failure(.unavailable)
    }

    let kind: OpenedPath.Kind

    switch info.st_mode & S_IFMT {
    case S_IFREG: kind = .file(.init(size: Int(info.st_size), modified: info.st_mtimespec))
    case S_IFDIR: kind = .folder
    default:
      Darwin.close(descriptor)

      return .failure(.unavailable)
    }

    guard holds(descriptor: descriptor, roots: roots, protected: protected) else {
      Darwin.close(descriptor)

      return .failure(.unavailable)
    }

    return .success(
      OpenedPath(
        descriptor: descriptor, kind: kind, scope: scope, protected: protected, roots: roots))
  }

  /// The names of a path to walk, with empty names and `.` dropped. `..` stays, since the walk
  /// takes each one itself.
  package static func names(of path: String) -> [String] {
    path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter {
      $0 != "."
    }
  }

  /// The scope's directories that exist, with their links resolved and their volumes asked. One
  /// whose real path is not valid UTF-8 is left out, so it grants nothing. So is one that now leads
  /// through a link the run may not follow.
  static func roots(
    of scope: ReadScope, leavingOut protected: ProtectedLocations? = nil,
    reading: RealPath.Reader = RealPath.system
  ) -> [Root] {
    scope.directories.compactMap { directory in
      guard let written = PathComparison.plainComponents(of: directory),
        let resolvedPath = RealPath.of(directory, reading: reading).value
      else { return nil }

      guard let resolved = PathComparison.plainComponents(of: resolvedPath) else { return nil }

      let comparison = PathComparison.ofVolume(at: resolvedPath)

      if let hold = scope.followed[directory] {
        var found = [directory: FolderResolution.onDisk(directory, reading: reading)]

        // The root is opened by the path resolved above, so that must be the one judged.
        guard found[directory]?.realPath == resolvedPath else { return nil }

        if let below = hold.below {
          found[below] = FolderResolution.onDisk(below, reading: reading)
        }

        guard FolderHold.holds(directory, to: hold, found: found, leavingOut: protected) else {
          return nil
        }
      }

      return Root(
        written: written, resolved: resolved, resolvedPath: resolvedPath, comparison: comparison)
    }
  }

  /// The root a path begins in, as written or with its links resolved, and what is left of the
  /// path after it. The longest match wins. A path that climbs inside the part a root names
  /// matches nothing.
  package static func start(of target: [String], roots: [Root]) -> (root: Root, rest: [String])? {
    var best: (root: Root, rest: [String])?
    var bestLength = -1

    for root in roots {
      for form in [root.written, root.resolved] {
        guard target.count >= form.count, !target[0..<form.count].contains(".."),
          root.comparison.isInside(target, form), form.count > bestLength
        else { continue }

        best = (root, Array(target[form.count...]))
        bestLength = form.count
      }
    }

    return best
  }

  package static func failure(_ code: Int32) -> ScopedOpenError {
    switch code {
    case ENOENT, ENOTDIR: return .missing
    case EACCES, EPERM: return .denied
    default: return .unavailable
    }
  }
}
