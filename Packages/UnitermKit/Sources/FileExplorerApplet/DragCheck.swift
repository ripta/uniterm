import Foundation
import LookupPool
import LookupWire
import Synchronization

/// Waits for a drag check to be done, until its deadline at the latest. A test supplies its own,
/// to say when the deadline has passed.
typealias DragWaiting = @Sendable (DispatchGroup, DispatchTime) -> Void

/// One look, by the lookup helpers, at whether the files a drag would carry still answer. AppKit
/// asks the disk about each as the drag starts, on the main thread, and a mount that stopped
/// answering would hold the whole app there.
///
/// The folder and its names are one lookup. Only a link or a mount point among them may lead to
/// another drive, so each of those is looked up on its own, by the helper of the drive it leads to.
///
/// The main thread waits for the answer, so nothing here or in the pool needs it. Lookups start and
/// answer on a queue of the check's own, and the deadline is fixed before the first of them starts.
final class DragCheck: Sendable {
  enum Result: Equatable, Sendable {
    /// Everything said something of itself, which may be that it is gone or refused.
    case answered

    /// These had not answered in time, or are on a drive already known not to.
    case late(Asked)

    /// This could not be looked at, so nothing is concluded about it.
    case unchecked(LookupUnchecked, Asked)
  }

  /// What a result is about: the folder, or rows of the drag by where they stand in it, in rising
  /// order.
  enum Asked: Equatable, Sendable {
    case folder
    case rows([Int])
  }

  static let systemWaiting: DragWaiting = { done, deadline in _ = done.wait(timeout: deadline) }

  private struct State {
    var tickets: [any FolderTicket] = []

    /// The folder, until it has answered, and after it the links and mount points that have not.
    var folderIsPending = true
    var rows: Set<Int> = []

    var result: Result?
    var isOver = false
  }

  private let looking: any FolderLooking
  private let names: [Data]
  private let waiting: DragWaiting
  private let deadline: DispatchTime

  /// A group, whose timed wait ends at its deadline. A semaphore's ran up to a sixth past it.
  private let done = DispatchGroup()

  private let state = Mutex(State())
  private let queue = DispatchQueue(
    label: "uniterm.file-explorer.drag-check", qos: .userInteractive)

  init(
    looking: any FolderLooking, folder: LookupPath, names: [Data], patience: TimeInterval,
    waiting: @escaping DragWaiting = DragCheck.systemWaiting
  ) {
    deadline = .now() + patience
    self.looking = looking
    self.names = names
    self.waiting = waiting
    done.enter()

    queue.async { [self] in
      start(.reach(in: folder, names: names)) { [self] answer in reached(answer) }
    }
  }

  /// Blocks the caller until the answer or the deadline, and then withdraws what has not answered,
  /// so a check that is stuck counts against its drive by the time the next one asks. It is called
  /// once.
  func wait() -> Result {
    waiting(done, deadline)

    let (result, tickets, isLate) = state.withLock { state in
      state.isOver = true

      let late = Result.late(state.folderIsPending ? .folder : .rows(state.rows.sorted()))
      let isLate = state.result == nil
      let result = state.result ?? late

      state.result = result
      defer { state.tickets = [] }

      return (result, state.tickets, isLate)
    }

    // A group may not be released while it is entered.
    if isLate { done.leave() }

    for ticket in tickets { ticket.withdraw() }

    return result
  }

  /// Returns once what has been answered is taken in. Tests use it.
  func settle() {
    queue.sync {}
  }

  /// Runs on `queue`. A drag has no pane that could show it waiting, so a drive already known not
  /// to answer refuses it at once.
  private func start(_ lookup: Lookup, answered: @escaping @Sendable (LookupAnswer) -> Void) {
    guard !state.withLock({ $0.isOver || $0.result != nil }) else { return }

    let ticket = looking.look(up: lookup, for: .noPane, priority: .drag) { [queue] event in
      guard case .finished(let answer) = event else { return }

      queue.async { answered(answer) }
    }

    let isOver = state.withLock { state in
      if !state.isOver { state.tickets.append(ticket) }

      return state.isOver
    }

    // The wait ended while this one started.
    if isOver { ticket.withdraw() }
  }

  private func reached(_ answer: LookupAnswer) {
    switch answer {
    case .yes(.reached(let folder, let elsewhere)):
      state.withLock { state in
        state.folderIsPending = false
        state.rows = Set(elsewhere)
      }

      guard !elsewhere.isEmpty else {
        finish(.answered)
        return
      }

      for row in elsewhere { look(at: row, in: folder) }

    case .yes(.unreached(let row, let code)):
      fail(.failed(code), .rows([row]))

    case .yes, .no:
      finish(.answered)

    case .unchecked(let reason):
      fail(reason, .folder)
    }
  }

  private func look(at row: Int, in folder: LookupPath) {
    let separator = folder.bytes.last == UInt8(ascii: "/") ? Data() : Data("/".utf8)

    guard let path = LookupPath(bytes: folder.bytes + separator + names[row]) else {
      fail(.failed(ENAMETOOLONG), .rows([row]))
      return
    }

    start(.info(path, followsLink: true)) { [self] answer in
      if case .unchecked(let reason) = answer {
        fail(reason, .rows([row]))
        return
      }

      let isLast = state.withLock { state in
        state.rows.remove(row)

        return state.rows.isEmpty
      }

      if isLast { finish(.answered) }
    }
  }

  private func fail(_ reason: LookupUnchecked, _ asked: Asked) {
    finish(reason.unnamed == .driveNotAnswering ? .late(asked) : .unchecked(reason, asked))
  }

  private func finish(_ result: Result) {
    let isFirst = state.withLock { state in
      guard state.result == nil else { return false }

      state.result = result

      return true
    }

    if isFirst { done.leave() }
  }
}
