import Foundation

/// What a tab's save writes share with the main actor, under one lock: which file the tab shows, and
/// whether the user stopped each save.
///
/// The writing thread asks `Ticket.mayReplace` as its last step before it replaces the file. The
/// main actor moves the file and stops a save under the same lock. So a stop or a change of file
/// either comes first and the file is not replaced, or comes too late and the write lands.
final class MapSaveGate: @unchecked Sendable {
  private let lock = NSLock()
  private var file: UInt64 = 0

  /// The tab now shows another file, or reads its own again. A save that started before does not
  /// replace anything.
  func fileChanged() {
    lock.withLock { file &+= 1 }
  }

  /// One save's share of the gate.
  final class Ticket: @unchecked Sendable {
    private let gate: MapSaveGate
    private var startFile: UInt64
    private var stopped = false

    init(_ gate: MapSaveGate) {
      self.gate = gate
      startFile = gate.lock.withLock { gate.file }
    }

    /// Takes the file the tab shows now as the one the save started from.
    func restart() {
      gate.lock.withLock { startFile = gate.file }
    }

    func stop() {
      gate.lock.withLock { stopped = true }
    }

    var isStopped: Bool { gate.lock.withLock { stopped } }

    /// True while the tab shows the file the save started from.
    var isCurrent: Bool { gate.lock.withLock { startFile == gate.file } }

    func mayReplace() -> Bool {
      gate.lock.withLock { !stopped && startFile == gate.file }
    }
  }
}

/// One save under way. Its result is apart from the work that produces it, so a stopped save ends
/// at once while a write of its own may stay parked on a mount that does not answer. Nothing waits
/// on that work.
@MainActor
final class MapSaveRun {
  let ticket: MapSaveGate.Ticket

  /// A Save As names a file of its own, so a Save never joins it.
  let isSaveAs: Bool

  /// The work, which a stop cancels. A question or panel of the save ends with it.
  var work: Task<Void, Never>?

  /// The read of the file the save waits for, which a stop or a close withdraws.
  var read: Task<MapOnDisk, Never>?

  /// The file a Save As wrote when it ended this save. A write already past its check still lands,
  /// and speaks of a file the tab no longer shows.
  var overtakenBy: String?

  /// True while the save waits for the folder its panel starts in. No other panel is asked for
  /// meanwhile, and a save that ends takes this with it.
  var waitsForFolder = false

  /// Ends the words that say the save waits for a drive, while they are told.
  private var waitOver: (@MainActor () -> Void)?

  private var result: Bool?
  private var waiters: [CheckedContinuation<Bool, Never>] = []

  init(gate: MapSaveGate, isSaveAs: Bool) {
    ticket = MapSaveGate.Ticket(gate)
    self.isSaveAs = isSaveAs
  }

  /// True when the edits are on disk, once the save ends.
  func value() async -> Bool {
    if let result { return result }

    return await withCheckedContinuation { waiters.append($0) }
  }

  /// Tells the save's wait through `say`, unless one is told already or the save has ended. One
  /// wait covers the whole save, from the read to the write.
  func waits(_ say: () -> @MainActor () -> Void) {
    guard result == nil, waitOver == nil else { return }

    waitOver = say()
  }

  /// Ends the words, as while the save waits for the user or for a read of its own bytes.
  func endWait() {
    waitOver?()
    waitOver = nil
  }

  /// Ends the save for everyone who waits. A second end does nothing.
  func end(_ outcome: Bool) {
    guard result == nil else { return }

    result = outcome
    endWait()

    let waiting = waiters

    waiters = []

    for waiter in waiting { waiter.resume(returning: outcome) }
  }
}
