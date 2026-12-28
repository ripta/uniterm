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
  public let file: LookupFile
  public let identity: FileIdentity

  /// Its place among the files held, given up with the object. A viewer that goes on reading keeps
  /// `file` alone, so a shown file takes no place.
  private let place: CheckedFileBudget.Place?

  public convenience init(file: LookupFile, identity: FileIdentity) {
    self.init(file: file, identity: identity, place: nil)
  }

  fileprivate init(file: LookupFile, identity: FileIdentity, place: CheckedFileBudget.Place?) {
    self.file = file
    self.identity = identity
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

    return CheckedFile(file: checked.file, identity: checked.identity, place: Place(self))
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

/// The file an open names, with what its viewer's first read reads it from.
///
/// The first read takes the checked file, so another file that takes the path in between is not what
/// the viewer shows. Every later read goes by the path, as does the first read of a source made from
/// a path alone.
public final class SourceFile: Sendable, Equatable {
  public static func == (lhs: SourceFile, rhs: SourceFile) -> Bool { lhs === rhs }

  /// Looks at the path again and opens it, for a file that was let go. `again` is true when the
  /// user asks once more after a look that got no answer. Nil where no file can be opened, so the
  /// read goes by the path and says why.
  public typealias Check = @Sendable (_ again: Bool) async throws -> CheckedFile?

  private enum Held: Sendable {
    case nothing
    case file(CheckedFile)
    case check(Check)
    case failed(any Error)
  }

  private struct State: Sendable {
    var held: Held
    var identity: FileIdentity?

    /// What asks again, kept once a second look got no answer.
    var unanswered: Check?
  }

  public let url: URL

  /// Bounds the files that `lookAhead()` keeps open.
  private let budget: CheckedFileBudget?

  /// What the next look is told, true only for a source made for a user who asked again.
  private let asksAtOnce: Bool

  private let state: Mutex<State>

  private init(_ url: URL, held: Held, budget: CheckedFileBudget?, asksAtOnce: Bool = false) {
    self.url = url
    self.budget = budget
    self.asksAtOnce = asksAtOnce
    state = Mutex(State(held: held))
  }

  /// A source to read by its path.
  public convenience init(_ url: URL) {
    self.init(url, held: .nothing, budget: nil)
  }

  public convenience init(_ url: URL, checked: CheckedFile) {
    self.init(url, held: .file(checked), budget: nil)
  }

  public convenience init(
    _ url: URL, budget: CheckedFileBudget? = nil, check: @escaping Check
  ) {
    self.init(url, held: .check(check), budget: budget)
  }

  /// True until the first read takes a source that reads from a checked file.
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

    return SourceFile(url, held: .check(check), budget: budget, asksAtOnce: atOnce)
  }

  /// Makes the second look of a source that needs one, ahead of the read. A viewer calls it before
  /// it waits for its turn to read, so a drive that does not answer holds no other file's turn.
  ///
  /// The file it opens is kept only while the budget has a place for it. Past that the file is let
  /// go, and `take()` looks once more. A look that fails is kept, for `take()` to throw.
  public func lookAhead() async {
    let check: Check? = state.withLock { state in
      if case .check(let check) = state.held { return check }

      return nil
    }

    guard let check else { return }

    do {
      guard let found = try await check(asksAtOnce) else { return settle(.nothing) }

      if let kept = budget?.keep(found) { settle(.file(kept)) }
    } catch {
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

  /// The file to read from, once, or nil to read by the path. A viewer calls it when its read
  /// starts, after any wait for its turn, so no file is held open while others are read.
  public func take() async throws -> CheckedFile? {
    let current = state.withLock { state in
      let current = state.held
      state.held = .nothing

      return current
    }

    let file: CheckedFile?

    switch current {
    case .nothing: return nil
    case .file(let checked): file = checked
    case .failed(let error): throw error
    case .check(let check):
      do {
        file = try await check(asksAtOnce)
      } catch {
        if error is SourceUncheckedError { state.withLock { $0.unanswered = check } }

        throw error
      }
    }

    state.withLock { $0.identity = file?.identity }

    return file
  }
}
