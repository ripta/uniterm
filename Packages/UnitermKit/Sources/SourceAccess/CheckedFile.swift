import Darwin
import Foundation
import LookupWire
import Synchronization

/// Which file a descriptor or a path holds.
public struct FileIdentity: Sendable, Equatable {
  public let device: UInt64
  public let inode: UInt64

  public init(device: UInt64, inode: UInt64) {
    self.device = device
    self.inode = inode
  }

  /// The device number is kept as the lookup wire carries it, as unsigned 32 bits.
  public init(_ info: stat) {
    self.init(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
  }

  /// What `path` holds now, with links followed, or nil when it cannot be looked at. It can block
  /// for as long as the path's mount takes to answer.
  public static func at(path: String) -> FileIdentity? {
    var info = stat()

    return stat(path, &info) == 0 ? FileIdentity(info) : nil
  }
}

/// A regular file that was checked and opened for one open, on its way to the viewer that reads it.
/// Its descriptor closes off the main thread once nothing holds `file`.
public final class CheckedFile: Sendable {
  /// What the helper read of the file as it opened it, so uniterm need not look at it again.
  public struct Facts: Sendable {
    public let size: Int
    public let modified: timespec

    /// The path the system gave for the open file, or nil when it gave none.
    public let realPath: String?

    public init(size: Int, modified: timespec, realPath: String?) {
      self.size = size
      self.modified = modified
      self.realPath = realPath
    }
  }

  public let file: LookupFile
  public let identity: FileIdentity

  /// Nil for a file that no helper's reply described.
  public let facts: Facts?

  /// Its place among the files held, given up with the object. A viewer that goes on reading keeps
  /// `file` alone, so a shown file takes no place.
  private let place: CheckedFileBudget.Place?

  public convenience init(file: LookupFile, identity: FileIdentity, facts: Facts? = nil) {
    self.init(file: file, identity: identity, facts: facts, place: nil)
  }

  fileprivate init(
    file: LookupFile, identity: FileIdentity, facts: Facts?, place: CheckedFileBudget.Place?
  ) {
    self.file = file
    self.identity = identity
    self.facts = facts
    self.place = place
  }
}

/// How many checked files are held between their look and their viewer's read. Each one is an open
/// descriptor, and a process may have 256 of them by default, so a large batch cannot keep all of
/// its files open while they wait their turn.
public final class CheckedFileBudget: Sendable {
  public static let standardLimit = 64

  private let limit: Int
  private let count = Mutex(0)

  public init(limit: Int = standardLimit) {
    self.limit = limit
  }

  /// How many files are held now.
  public var held: Int { count.withLock { $0 } }

  /// `checked` with a place among the files held, or nil past the limit. A file that gets none is
  /// let go, and looked at again when its viewer's turn comes.
  public func keep(_ checked: CheckedFile) -> CheckedFile? {
    let admitted = count.withLock { count in
      guard count < limit else { return false }

      count += 1

      return true
    }

    guard admitted else { return nil }

    return CheckedFile(
      file: checked.file, identity: checked.identity, facts: checked.facts, place: Place(self))
  }

  fileprivate final class Place: Sendable {
    private let budget: CheckedFileBudget

    init(_ budget: CheckedFileBudget) {
      self.budget = budget
    }

    deinit {
      budget.count.withLock { $0 -= 1 }
    }
  }
}

/// A file a viewer was asked to open again after its first file was let go, on a drive that does not
/// answer now.
public struct SourceUncheckedError: Error, Equatable, Sendable, LocalizedError {
  public let message: String

  /// Why, without the file's name, for a viewer that names the file itself.
  public let reason: String

  public init(file: URL, reason: String) {
    self.reason = reason
    message = "\u{201C}\(file.lastPathComponent)\u{201D} could not be checked. \(reason)"
  }

  public var errorDescription: String? { message }
}

/// What a check throws when it opens no file and knows why. `take()` still gives nil, so a viewer
/// that reads by the path goes on to do so, and a reader that never does gets `why`.
public struct SourceNoFile: Error {
  public let why: any Error

  public init(why: any Error) {
    self.why = why
  }
}

/// The file an open names, with what its viewer's first read reads it from.
///
/// The first read takes the checked file, so another file that takes the path in between is not what
/// the viewer shows. `take()` gives nothing after that, and nothing to a source made from a path
/// alone, and a viewer then reads by the path. A source made to read again asks a helper for every
/// read instead, and gives a file or throws.
public final class SourceFile: Sendable, Equatable {
  public static func == (lhs: SourceFile, rhs: SourceFile) -> Bool { lhs === rhs }

  /// Looks at the path again and opens it, for a file that was let go. `again` is true when the
  /// user asks once more after a look that got no answer. Nil where no file can be opened, so the
  /// read goes by the path and says why.
  public typealias Check = @Sendable (_ again: Bool) async throws -> CheckedFile?

  /// The look of a source made to read again. Its type has no "read by the path" to answer.
  private typealias Reread = @Sendable (_ again: Bool) async throws -> CheckedFile

  private enum Held: Sendable {
    case nothing
    case file(CheckedFile)
    case check(Check)
    case failed(any Error)
  }

  private struct State: Sendable {
    var held: Held
    var identity: FileIdentity?

    /// Which file the last second look found, also when the file was let go.
    var seen: FileIdentity?

    /// What asks again, kept once a second look got no answer.
    var unanswered: Check?

    /// What the next look is told, true only for a source made for a user who asked again.
    var asksAtOnce: Bool

    /// Why there is no file, where that is known.
    var why: (any Error)?
  }

  public let url: URL

  /// Bounds the files that `lookAhead()` keeps open.
  private let budget: CheckedFileBudget?

  /// Set for a source made to read again.
  private let reread: Reread?

  private let state: Mutex<State>

  private init(
    _ url: URL, held: Held, budget: CheckedFileBudget?, asksAtOnce: Bool = false,
    reread: Reread? = nil, why: (any Error)? = nil
  ) {
    self.url = url
    self.budget = budget
    self.reread = reread
    state = Mutex(State(held: held, asksAtOnce: asksAtOnce, why: why))
  }

  /// A source to read by its path.
  public convenience init(_ url: URL) {
    self.init(url, held: .nothing, budget: nil)
  }

  /// A source to read by its path, for an open that already knows why it has no file.
  public convenience init(_ url: URL, without why: any Error) {
    self.init(url, held: .nothing, budget: nil, why: why)
  }

  public convenience init(_ url: URL, checked: CheckedFile) {
    self.init(url, held: .file(checked), budget: nil)
  }

  public convenience init(
    _ url: URL, budget: CheckedFileBudget? = nil, check: @escaping Check
  ) {
    self.init(url, held: .check(check), budget: budget)
  }

  /// A source for a later read of `url`, such as a reload. The helper of its drive opens it, so
  /// uniterm never opens it by the path, and `take()` gives a file or throws.
  public convenience init(
    _ url: URL, rereading folders: FolderAccess, asking ask: SourceAsk = SourceAsk(),
    budget: CheckedFileBudget? = nil
  ) {
    let reread: Reread = { again in
      var asked = ask
      asked.again = again

      switch await folders.open(url.path, asked) {
      case .success(let opening):
        guard let file = opening.file else {
          throw SourceAccessError.notARegularFile(
            path: url.path, kind: SourceAccessError.kind(of: S_IFDIR))
        }

        return CheckedFile(
          file: file, identity: opening.identity,
          facts: CheckedFile.Facts(
            size: opening.size, modified: opening.modified, realPath: opening.realPath))

      case .failure(.unchecked(_, let reason)):
        throw SourceUncheckedError(file: url, reason: reason)

      case .failure(let error):
        throw error
      }
    }

    self.init(
      url, held: .check({ try await reread($0) }), budget: budget, asksAtOnce: ask.again,
      reread: reread)
  }

  /// The source that a load which takes turns on a drive reads `file` from: `source`, where it
  /// still gives a file or knows why it gives none, and else one that has the helper of the drive
  /// open `file`. A file that was handed over open is the one read, wherever its path points now.
  public static func forReading(
    _ source: SourceFile?, at file: URL, through folders: FolderAccess,
    asking ask: SourceAsk = SourceAsk(), budget: CheckedFileBudget? = nil
  ) -> SourceFile {
    if let source {
      if source.whyNoFile != nil { return source }

      // A source made to read again gives a file at every call, of its own path alone.
      if source.isChecked, source.reread == nil || source.url.path == file.path { return source }
    }

    return SourceFile(file, rereading: folders, asking: ask, budget: budget)
  }

  /// Why `take()` gave no file, where that is known.
  var whyNoFile: (any Error)? { state.withLock { $0.why } }

  /// True for a source made from a path alone, and for one whose file was taken, where nothing says
  /// why there is no file.
  public var hasNothingToRead: Bool { !isChecked && whyNoFile == nil }

  /// Which file is held now or the last look found, so which drive a read of it goes to.
  var lookedIdentity: FileIdentity? {
    state.withLock { state in
      if case .file(let checked) = state.held { return checked.identity }

      return state.seen
    }
  }

  /// True until the first read takes a source that reads from a checked file, and always for one
  /// made to read again.
  public var isChecked: Bool {
    state.withLock { state in
      if case .nothing = state.held { return false }

      return true
    }
  }

  /// Which file `take()` gave, or nil when it gave none.
  public var identity: FileIdentity? { state.withLock { $0.identity } }

  /// True while the file has yet to be looked at again, so `lookAhead()` has something to do.
  public var needsLook: Bool {
    state.withLock { state in
      if case .check = state.held { return true }

      return false
    }
  }

  /// True once a second look got no answer, so the viewer has nothing to show and offers to try
  /// again.
  public var isUnanswered: Bool { state.withLock { $0.unanswered != nil } }

  /// The same open to ask again, or nil unless a second look got no answer. `atOnce` is true only
  /// when the user asked, by the rule on `LookupTicket.skipRestartWait()`.
  public func retried(atOnce: Bool) -> SourceFile? {
    guard let check = state.withLock({ $0.unanswered }) else { return nil }

    return SourceFile(
      url, held: .check(check), budget: budget, asksAtOnce: atOnce, reread: reread)
  }

  /// Makes the second look of a source that needs one, ahead of the read. A viewer calls it before
  /// it waits for its turn to read, so a drive that does not answer holds no other file's turn.
  ///
  /// The file it opens is kept for `take()`. A budget with no place left lets it go instead, and
  /// `take()` looks once more. A look that fails is kept, for `take()` to throw. A look that was
  /// cancelled leaves the source as it was.
  public func lookAhead() async {
    let (check, asksAtOnce): (Check?, Bool) = state.withLock { state in
      if case .check(let check) = state.held { return (check, state.asksAtOnce) }

      return (nil, false)
    }

    guard let check else { return }

    do {
      guard let found = try await check(asksAtOnce) else { return settle(.nothing) }

      state.withLock { $0.seen = found.identity }

      guard let budget else { return settle(.file(found)) }

      if let kept = budget.keep(found) { settle(.file(kept)) }
    } catch let none as SourceNoFile {
      state.withLock { $0.why = none.why }
      settle(.nothing)
    } catch {
      // A withdrawn lookup answers that nothing could be checked, which says nothing of the drive.
      if Task.isCancelled { return }

      state.withLock { $0.seen = nil }
      settle(.failed(error), unanswered: error is SourceUncheckedError ? check : nil)
    }
  }

  /// Records what `lookAhead()` found, unless a read has taken the source meanwhile.
  private func settle(_ held: Held, unanswered: Check? = nil) {
    state.withLock { state in
      guard case .check = state.held else { return }

      state.held = held
      state.unanswered = unanswered
    }
  }

  /// The file to read from, or nil to read by the path. A viewer calls it when its read starts,
  /// after any wait for its turn, so no file is held open while others are read.
  ///
  /// It gives the checked file once. A source made to read again gives one at every call and never
  /// nil. A cancelled call throws `CancellationError`.
  public func take() async throws -> CheckedFile? {
    let (current, asksAtOnce) = state.withLock { state in
      let current = state.held

      // A source made to read again goes back to looking, so its next call has a file to give.
      state.held = reread.map { reread in .check({ try await reread($0) }) } ?? .nothing

      return (current, state.asksAtOnce)
    }

    let file: CheckedFile?

    switch current {
    case .nothing: return nil
    case .file(let checked): file = checked
    case .failed(let error): throw error
    case .check(let check):
      do {
        file = try await check(asksAtOnce)
      } catch let none as SourceNoFile {
        state.withLock { $0.why = none.why }
        file = nil
      } catch {
        if Task.isCancelled {
          state.withLock { state in
            if case .nothing = state.held { state.held = .check(check) }
          }

          throw CancellationError()
        }

        if error is SourceUncheckedError { state.withLock { $0.unanswered = check } }

        throw error
      }
    }

    state.withLock { state in
      state.identity = file?.identity
      state.unanswered = nil

      // Only the look the user asked for skips a wait.
      if reread != nil {
        state.seen = file?.identity
        state.asksAtOnce = false
      }
    }

    return file
  }
}
