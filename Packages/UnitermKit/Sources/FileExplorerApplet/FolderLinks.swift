import Foundation
import LookupPool
import LookupWire
import Synchronization

/// What the links of one folder lead to, for one visit of a tab. A listing follows no link, so each
/// is looked up here, by the helper of the drive it leads to, and takes its kind when that answers.
///
/// An answer is kept over a refresh, so a row does not turn back into a link while its drive is
/// asked again. A lookup still waiting is kept too, while the link itself is unchanged, since a new
/// one would leave the old one withdrawn and count its drive's helper as stuck.
///
/// Answers are gathered for a moment before they are told, so many links move their rows a few
/// times and not once each.
final class FolderLinks: Sendable {
  /// What a link leads to.
  enum Answer: Sendable, Equatable {
    case folder

    /// A directory that the catalog shows as a file.
    case package

    /// A file, or nothing that can be reached.
    case other
  }

  static let gather: Duration = .milliseconds(50)

  /// What tells that a link was changed since it was asked about.
  private struct Stamp: Equatable {
    var modified: Double?
    var size: Int64?

    init(of link: FolderEntry) {
      modified = link.modified
      size = link.linkSize
    }
  }

  private struct Pending {
    var stamp: Stamp
    var serial: Int
    var ticket: (any FolderTicket)?
  }

  /// What a link led to, and the link it was that did.
  private struct Known: Equatable {
    var stamp: Stamp
    var answer: Answer
  }

  private struct State {
    var known: [[UInt8]: Known] = [:]
    var pending: [[UInt8]: Pending] = [:]

    /// Moves with each change of `known`, so rows placed before it are told apart.
    var version = 0

    var serial = 0
    var isGathering = false
    var stopped = false
  }

  private let looking: any FolderLooking
  private let schedule: LookupSchedule

  /// Runs off the main thread, after answers that change what a link is known to lead to.
  private let onChange: @Sendable () -> Void

  private let state = Mutex(State())

  init(
    looking: any FolderLooking, schedule: @escaping LookupSchedule,
    onChange: @escaping @Sendable () -> Void
  ) {
    self.looking = looking
    self.schedule = schedule
    self.onChange = onChange
  }

  var version: Int { state.withLock { $0.version } }

  /// What is known of a link, unless the link was changed since it was asked about.
  private static func answer(for entry: FolderEntry, in known: [[UInt8]: Known]) -> Answer? {
    guard entry.isLink, let found = known[entry.nameBytes], found.stamp == Stamp(of: entry) else {
      return nil
    }

    return found.answer
  }

  /// Gives each link of `entries` what is known of it. The entries keep their places.
  func apply(to entries: inout [FolderEntry]) {
    let known = state.withLock { $0.known }

    guard !known.isEmpty else { return }

    for index in entries.indices {
      if let answer = Self.answer(for: entries[index], in: known) { entries[index].take(answer) }
    }
  }

  /// `sorted` with each link given what is known of it, and moved to its new place. A large folder
  /// is sorted and merged here, so it is not called on the main thread.
  func place(_ sorted: [FolderEntry]) -> [FolderEntry] {
    let known = state.withLock { $0.known }

    guard !known.isEmpty else { return sorted }

    var moved: [FolderEntry] = []
    var rest: [FolderEntry] = []
    rest.reserveCapacity(sorted.count)

    for entry in sorted {
      var next = entry

      if let answer = Self.answer(for: entry, in: known) { next.take(answer) }

      if next == entry {
        rest.append(entry)
      } else {
        moved.append(next)
      }
    }

    return moved.isEmpty ? sorted : FolderOrder.merging(rest, moved)
  }

  /// Asks what each link of `entries` leads to. `folder` is the real path of the folder that holds
  /// them.
  func look(up entries: [FolderEntry], in folder: LookupPath) {
    for entry in entries where entry.isLink {
      let name = entry.nameBytes
      let stamp = Stamp(of: entry)

      guard
        let path = LookupPath(bytes: folder.bytes + Data("/".utf8) + Data(name))
      else { continue }

      let (serial, replaced) = state.withLock { state -> (Int?, (any FolderTicket)?) in
        guard !state.stopped, state.pending[name]?.stamp != stamp else { return (nil, nil) }

        let replaced = state.pending[name]?.ticket
        state.serial += 1
        state.pending[name] = Pending(stamp: stamp, serial: state.serial)

        return (state.serial, replaced)
      }

      replaced?.withdraw()

      guard let serial else { continue }

      let ticket = looking.look(
        up: .info(path, followsLink: true), priority: .background
      ) { [weak self] event in
        if case .finished(let answer) = event { self?.answered(name, serial: serial, answer) }
      }

      let isStale = state.withLock { state -> Bool in
        if state.stopped { return true }

        if state.pending[name]?.serial == serial { state.pending[name]?.ticket = ticket }

        return false
      }

      if isStale { ticket.withdraw() }
    }
  }

  /// Forgets every name but those of `names`, and withdraws what still waits for them.
  func keep(_ names: Set<[UInt8]>) {
    let dropped = state.withLock { state -> [(any FolderTicket)?] in
      let gone = state.pending.filter { !names.contains($0.key) }

      for name in gone.keys { state.pending[name] = nil }

      state.known = state.known.filter { names.contains($0.key) }

      return gone.values.map(\.ticket)
    }

    for ticket in dropped { ticket?.withdraw() }
  }

  /// Withdraws every lookup for good, for a move away from the folder or a closed tab.
  func stop() {
    let dropped = state.withLock { state -> [(any FolderTicket)?] in
      state.stopped = true
      defer { state.pending = [:] }

      return state.pending.values.map(\.ticket)
    }

    for ticket in dropped { ticket?.withdraw() }
  }

  private func answered(_ name: [UInt8], serial: Int, _ answer: LookupAnswer) {
    let found: Answer

    switch answer {
    case .yes(.info(let info, _)) where info.kind == .folder:
      found = FolderCollector.isFolderType(info.contentType) ? .folder : .package

    case .yes, .no:
      found = .other

    // Nothing is concluded, and the next refresh asks again.
    case .unchecked:
      state.withLock { state in
        if state.pending[name]?.serial == serial { state.pending[name] = nil }
      }

      return
    }

    let gathers = state.withLock { state -> Bool in
      guard let asked = state.pending[name], asked.serial == serial else { return false }

      state.pending[name] = nil

      let known = Known(stamp: asked.stamp, answer: found)

      guard state.known[name] != known else { return false }

      state.known[name] = known
      state.version += 1

      guard !state.isGathering else { return false }

      state.isGathering = true

      return true
    }

    guard gathers else { return }

    _ = schedule(Self.gather) { [weak self] in
      guard let self else { return }

      let stopped = state.withLock { state in
        state.isGathering = false

        return state.stopped
      }

      if !stopped { onChange() }
    }
  }
}
