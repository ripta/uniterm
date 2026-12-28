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
/// cannot open a different file by it.
///
/// Reading the descriptor is the holder's own work and has no bound here, so a holder on the main
/// thread reads it elsewhere.
public final class OpenedPath: @unchecked Sendable, Equatable {
  public enum Kind: Equatable, Sendable {
    case file(RegularFile.Info)
    case folder
  }

  public let kind: Kind

  private let lock = NSLock()

  /// The passed file, which closes off the main thread once nothing holds it, and its descriptor.
  private var passed: LookupFile?
  private var descriptor: Int32

  /// The content type a lookup helper gave for what it opened, or nil when it gave none.
  public package(set) var contentType: String?

  /// Which file or folder the helper opened.
  private let identity: FileIdentity

  /// The real path the helper gave for what it passed.
  private let passedRealPath: String?

  package let scope: ReadScope
  package let protected: ProtectedLocations

  /// The scope's directories with their links resolved and their volumes asked, as they were when
  /// the path was opened. The walk that opened it asked a lookup helper for them, so asking again
  /// later costs string work and one `F_GETPATH` on a descriptor that is already open.
  private let roots: [ScopedOpen.Root]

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

  /// Which file or folder was opened.
  public var openedIdentity: FileIdentity? {
    identity
  }

  /// The passed file, for a viewer's first read. Nil for a folder and once the descriptor was handed
  /// over.
  public var checkedFile: CheckedFile? {
    lock.withLock {
      guard case .file(let info) = kind, let passed else { return nil }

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

  /// Hands a descriptor over. The caller closes it.
  public func takeDescriptor() -> Int32 {
    lock.withLock {
      // The passed file closes its own, so the caller gets a copy to close.
      let taken = passed == nil ? -1 : fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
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
}

/// The rule for what may be opened inside the directories a program may read: how a path is matched
/// to them, what of it may be looked at, and what an opened descriptor must still be in.
///
/// It touches nothing. The walk that opens a path is the app's, which asks a lookup helper about one
/// name at a time and asks this rule about each name before it.
///
/// Anything outside the scope gets one error, `unavailable`. A path outside the scope, one that
/// does not exist, and one a link leads out through look the same.
package enum ScopedOpen {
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

  /// True when the open descriptor's real path lies in the resolved `roots` now.
  static func holds(descriptor: Int32, roots: [Root], protected: ProtectedLocations) -> Bool {
    guard let real = DescriptorPath.read(descriptor),
      let names = PathComparison.plainComponents(of: real)
    else { return false }

    return allows(names, roots: roots, protected: protected)
  }

  /// The names of a path to walk, with empty names and `.` dropped. `..` stays, since the walk
  /// takes each one itself.
  package static func names(of path: String) -> [String] {
    path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter {
      $0 != "."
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
