import Darwin
import FileWatching
import Foundation
import LookupPool
import LookupWire
import Synchronization

/// One state of a listing. Every snapshot holds all that was read so far, in order, so a reader may
/// skip any but the last.
struct FolderSnapshot: Sendable, Equatable {
  enum State: Sendable, Equatable {
    case reading
    case complete

    /// The `errno` of the failure. A failed listing holds no entries, so it never passes for a
    /// short or an empty folder.
    case failed(Int32)

    /// The folder could not be checked, so nothing is concluded about it.
    case unchecked(LookupUnchecked)
  }

  var state: State

  /// The real path of the folder the entries were read from.
  var realPath: String?

  var entries: [FolderEntry]

  /// How much the links had answered when the rows were given their places. A tab places them again
  /// once the links have answered more.
  var linksVersion = 0

  /// The bytes of every entry's name, for a complete listing. It is built with the listing, off the
  /// main thread, so a pick is pruned at the cost of the pick and not of the folder.
  var names: Set<[UInt8]> = []

  /// True when a refused folder is one that System Settings has a switch for.
  var settingApplies = false
}

/// What a check of a folder found, before a tab shows it.
enum FolderCheck: Sendable, Equatable {
  case folder

  /// Not there, or not a folder.
  case notFolder

  case unchecked(LookupUnchecked)

  /// Nobody wants the answer any more.
  case withdrawn
}

/// Where a check under way stands in line, which selecting its tab moves.
final class FolderCheckPlace: Sendable {
  private let state: Mutex<(first: Bool, ticket: (any FolderTicket)?)>

  init(first: Bool) {
    state = Mutex((first, nil))
  }

  var priority: LookupPriority { state.withLock { $0.first ? .first : .normal } }

  func setFirst(_ first: Bool) {
    let ticket = state.withLock { state in
      state.first = first

      return state.ticket
    }

    ticket?.setPriority(first ? .first : .normal)
  }

  /// Takes the lookup started at `priority`, and moves it when the check has moved since.
  func take(_ ticket: any FolderTicket, startedAt priority: LookupPriority) {
    state.withLock { $0.ticket = ticket }

    if self.priority != priority { ticket.setPriority(self.priority) }
  }
}

/// One listing under way.
struct FolderListingRequest: Sendable {
  /// The listing as it grows. The stream keeps only the newest snapshot, so a slow reader holds no
  /// backlog.
  let snapshots: AsyncStream<FolderSnapshot>

  /// Withdraws the listing. Cancelling the task that reads the snapshots does the same, once that
  /// task runs.
  let cancel: @Sendable () -> Void

  /// Moves a listing that waits for its drive ahead of those that are not first, or back among
  /// them.
  let setFirst: @Sendable (Bool) -> Void
}

/// Rows with the links placed among them, and how much the links had answered by then.
struct PlacedRows: Sendable {
  var rows: [FolderEntry]?
  var linksVersion: Int
}

/// Runs a piece of work away from the main thread. A test supplies its own, to hold the work.
typealias FolderPlacing = @Sendable (@escaping @Sendable () -> Void) -> Void

/// Lists folders through the lookup helpers. The app has one.
///
/// Nothing here looks at a folder. The helper of the folder's drive opens it and reads it, so a
/// drive that stops answering holds up only its own listings. Each drive's helper bounds how many
/// run at once, and those marked first, as the selected tab's is, go before the others that wait.
///
/// A listing also starts the watch of the folder, before the helper reads an entry, so no change
/// falls between the two. The helper holds the open folder until then. Starting a watch can block
/// as an open does, so it runs on threads of its own, a bounded number for each volume.
public final class FolderLister: Sendable {
  /// Says whether System Settings has a switch for a folder macOS refused.
  typealias SettingApplies = @Sendable (_ path: String) async -> Bool

  /// How long a drag waits for its files to answer. See `ExplorerTab.allowsDrag`.
  public static let defaultDragPatience: TimeInterval = 0.5

  /// How long a refusal waits to learn whether to name a setting. It names none past this, so a
  /// home folder on a drive that does not answer cannot hold the message back.
  static let settingBound: Duration = .seconds(1)

  /// The most watches that start at once for one volume.
  static let armsPerVolume = 8

  /// The wait of a drag from any folder this lists. Only a UI test gives the app another.
  let dragPatience: TimeInterval

  private let looking: any FolderLooking
  private let settingApplies: SettingApplies
  private let watching: FolderWatching?
  private let schedule: LookupSchedule

  /// Runs the placing of a pane's links among its rows, off the main thread.
  private let placing: FolderPlacing

  /// Starts each lookup, since a start reads the mount table.
  private let starting = DispatchQueue(
    label: "dev.uniterm.file-explorer.lookups", qos: .userInitiated)

  private let arming = Mutex<[Data: OperationQueue]>([:])

  /// Holds what every listing still has to take in.
  private let taking = DispatchGroup()

  public convenience init(
    looking: LookupPool, dragPatience: TimeInterval = FolderLister.defaultDragPatience
  ) {
    self.init(looking: looking as any FolderLooking, watching: .system, dragPatience: dragPatience)
  }

  /// With no `watching`, no folder is watched.
  init(
    looking: any FolderLooking, settingApplies: SettingApplies? = nil,
    watching: FolderWatching? = nil,
    dragPatience: TimeInterval = FolderLister.defaultDragPatience,
    schedule: @escaping LookupSchedule = LookupPool.systemSchedule,
    placing: @escaping FolderPlacing = FolderLister.placeInBackground
  ) {
    self.looking = looking
    self.watching = watching
    self.dragPatience = dragPatience
    self.schedule = schedule
    self.placing = placing
    self.settingApplies =
      settingApplies ?? { path in
        guard let path = LookupPath(path) else { return false }

        return await FilesAndFolders.holds(path, looking: looking)
      }
  }

  static let placeInBackground: FolderPlacing = { work in
    DispatchQueue.global(qos: .userInitiated).async(execute: work)
  }

  /// A watch for one folder, which a listing that is given it starts. `onChange` runs off the main
  /// thread.
  func makeWatch(onChange: @escaping @Sendable () -> Void) -> FolderWatcher? {
    watching.map { FolderWatcher($0, onChange: onChange) }
  }

  /// What the links of one folder lead to, which each listing that is given it asks.
  func makeLinks(onChange: @escaping @Sendable () -> Void) -> FolderLinks {
    FolderLinks(looking: looking, schedule: schedule, onChange: onChange)
  }

  /// Places the links that have answered among `rows`, off the caller's actor. The rows are nil
  /// when none of them moves or changes.
  func place(_ rows: [FolderEntry], with links: FolderLinks) async -> PlacedRows {
    await withCheckedContinuation { continuation in
      placing {
        let version = links.version
        let placed = links.place(rows)

        continuation.resume(
          returning: PlacedRows(rows: placed == rows ? nil : placed, linksVersion: version))
      }
    }
  }

  /// What is at a path, as a folder to show. A cancelled task withdraws the check.
  ///
  /// Checks and listings start in the order they are asked for. The check runs on its caller's actor
  /// up to its first wait, so that order holds for it too.
  func check(
    _ path: String, place: FolderCheckPlace, isolation: isolated (any Actor)? = #isolation
  ) async -> FolderCheck {
    guard let asked = LookupPath(path) else { return .notFolder }

    let waiting = LookupWaiting()
    let answer = await withTaskCancellationHandler {
      await withCheckedContinuation(isolation: isolation) { continuation in
        waiting.set(continuation)

        starting.async { [looking] in
          let priority = place.priority
          let ticket = looking.look(up: .info(asked, followsLink: true), priority: priority) {
            if case .finished(let answer) = $0 { waiting.resume(answer) }
          }

          place.take(ticket, startedAt: priority)
          waiting.set { ticket.withdraw() }
        }
      }
    } onCancel: {
      waiting.cancel()
    }

    switch answer {
    case .yes(.info(let info, _)): return info.kind == .folder ? .folder : .notFolder
    case .yes, .no: return .notFolder
    case .unchecked(.withdrawn), .unchecked(.quitting): return .withdrawn
    case .unchecked(let reason): return .unchecked(reason)
    }
  }

  func list(
    _ path: String, first: Bool = true, watch: FolderWatcher? = nil, links: FolderLinks? = nil
  ) -> FolderListingRequest {
    let (stream, continuation) = AsyncStream.makeStream(
      of: FolderSnapshot.self, bufferingPolicy: .bufferingNewest(1))
    let listing = Listing(
      lister: self, first: first, watch: watch, links: links, continuation: continuation)

    continuation.onTermination = { termination in
      if case .cancelled = termination { listing.cancel() }
    }

    if let asked = LookupPath(path) {
      starting.async { listing.start(asked) }
    } else {
      continuation.yield(FolderSnapshot(state: .failed(ENOENT), realPath: nil, entries: []))
      continuation.finish()
    }

    return FolderListingRequest(
      snapshots: stream, cancel: { listing.cancel() }, setFirst: { listing.setFirst($0) })
  }

  /// Returns once every listing and check asked for so far has started its lookup, and what has
  /// reached a listing is taken in. Tests use it.
  func settle() {
    starting.sync {}
    taking.wait()
  }

  private func armingQueue(for volume: Data) -> OperationQueue {
    arming.withLock { queues in
      if let queue = queues[volume] { return queue }

      let queue = OperationQueue()
      queue.name = "dev.uniterm.file-explorer.watch-start"
      queue.qualityOfService = .userInitiated
      queue.maxConcurrentOperationCount = Self.armsPerVolume
      queues[volume] = queue

      return queue
    }
  }

  private func settingApplies(within path: String) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask { await self.settingApplies(path) }
      group.addTask {
        await self.pass(Self.settingBound)
        return false
      }

      let first = await group.next() ?? false
      group.cancelAll()

      return first
    }
  }

  /// Returns once `duration` has passed, or the task is cancelled.
  private func pass(_ duration: Duration) async {
    let (passed, pass) = AsyncStream.makeStream(of: Void.self)
    let cancel = schedule(duration) { pass.finish() }

    for await _ in passed {}

    cancel()
  }

  /// One listing, from its lookup to its last snapshot.
  private final class Listing: Sendable {
    private struct Control {
      var ticket: (any FolderTicket)?
      var isCancelled = false
      var first: Bool

      /// The path the listing was asked for.
      var asked: String?
    }

    /// What has arrived. Only `queue` changes it.
    private struct Collected {
      var collector = FolderCollector()
      var realPath: LookupPath?
      var entries: [FolderEntry] = []
      var isOpen = false

      /// The most entries a snapshot of this listing has held.
      var shown = 0

      /// How much the links had answered when `entries` were last placed.
      var linksVersion = 0
    }

    private let lister: FolderLister
    private let watch: FolderWatcher?
    private let links: FolderLinks?
    private let continuation: AsyncStream<FolderSnapshot>.Continuation
    private let control: Mutex<Control>
    private let collected = Mutex(Collected())

    /// Takes the events in order and off the pool's queue, which every lookup shares.
    private let queue = DispatchQueue(
      label: "dev.uniterm.file-explorer.listing", qos: .userInitiated)

    init(
      lister: FolderLister, first: Bool, watch: FolderWatcher?, links: FolderLinks?,
      continuation: AsyncStream<FolderSnapshot>.Continuation
    ) {
      self.lister = lister
      self.watch = watch
      self.links = links
      self.continuation = continuation
      control = Mutex(Control(first: first))
    }

    private var isCancelled: Bool { control.withLock { $0.isCancelled } }

    func start(_ path: LookupPath) {
      let (cancelled, first) = control.withLock { control in
        control.asked = path.text

        return (control.isCancelled, control.first)
      }

      guard !cancelled else { return }

      let ticket = lister.looking.look(
        up: .list(path, .held), priority: first ? .first : .normal
      ) { event in
        self.queue.async(group: self.lister.taking) { self.take(event) }
      }

      let after = control.withLock { control in
        control.ticket = ticket

        return (control.isCancelled, control.first)
      }

      if after.0 { ticket.withdraw() }
      if after.1 != first { ticket.setPriority(after.1 ? .first : .normal) }
    }

    func cancel() {
      let ticket = control.withLock { control in
        control.isCancelled = true

        return control.ticket
      }

      ticket?.withdraw()
      continuation.finish()
    }

    func setFirst(_ first: Bool) {
      let ticket = control.withLock { control in
        control.first = first

        return control.ticket
      }

      ticket?.setPriority(first ? .first : .normal)
    }

    private func take(_ event: LookupEvent) {
      guard !isCancelled else { return }

      switch event {
      case .opened(let realPath, let hold):
        open(realPath, hold)

      case .restarted:
        collected.withLock { $0.entries = [] }

      case .entries(let batch):
        add(batch)

      case .finished(let answer):
        finish(answer)

      case .watching, .changed, .watchLost:
        break
      }
    }

    private func open(_ realPath: LookupPath?, _ hold: LookupHold) {
      collected.withLock { collected in
        // A second one follows a crash, and the listing starts over.
        if collected.isOpen { collected.entries = [] }

        collected.isOpen = true
        collected.realPath = realPath
      }

      guard let watch, let realPath, let text = realPath.text else {
        hold.release()
        return
      }

      let volume = lister.looking.volume(of: realPath)?.mountPoint ?? Data()

      lister.armingQueue(for: volume).addOperation {
        if !self.isCancelled { watch.arm(text) }

        hold.release()
      }
    }

    private func add(_ batch: [LookupEntry]) {
      let (entries, snapshot, folder) = collected.withLock { collected in
        var entries = collected.collector.entries(batch)

        // The rows held keep their places, so only a link that answered since the last batch moves.
        if let links {
          let version = links.version

          if version != collected.linksVersion {
            collected.linksVersion = version
            collected.entries = links.place(collected.entries)
          }

          links.apply(to: &entries)
        }

        collected.entries = FolderOrder.merging(collected.entries, entries)

        // After a crash the rows on screen stay until the new read has as many.
        var snapshot: FolderSnapshot?

        if collected.entries.count > collected.shown {
          collected.shown = collected.entries.count
          snapshot = FolderSnapshot(
            state: .reading, realPath: collected.realPath?.text, entries: collected.entries,
            linksVersion: collected.linksVersion)
        }

        return (entries, snapshot, collected.realPath)
      }

      if let folder { links?.look(up: entries, in: folder) }
      if let snapshot { continuation.yield(snapshot) }
    }

    private func finish(_ answer: LookupAnswer) {
      let (realPath, entries) = collected.withLock { ($0.realPath, $0.entries) }

      switch answer {
      case .yes:
        // Read first, so an answer that comes while the rows are placed is placed again.
        let version = links?.version ?? 0
        var last = FolderSnapshot(
          state: .complete, realPath: realPath?.text,
          entries: links?.place(entries) ?? entries, linksVersion: version)
        last.names = Set(entries.lazy.map(\.rowKey))
        links?.keep(Set(entries.lazy.filter(\.isLink).map(\.nameBytes)))
        deliver(last)

      case .no(let failure):
        let code: Int32 =
          if case .posix(let code) = failure { code } else { ENOTDIR }
        links?.keep([])

        guard code == EPERM, let path = realPath?.text ?? asked else {
          deliver(FolderSnapshot(state: .failed(code), realPath: nil, entries: []))
          return
        }

        Task {
          var last = FolderSnapshot(state: .failed(code), realPath: nil, entries: [])
          last.settingApplies = await lister.settingApplies(within: path)
          deliver(last)
        }

      case .unchecked(.withdrawn), .unchecked(.quitting):
        continuation.finish()

      case .unchecked(let reason):
        links?.keep([])
        deliver(FolderSnapshot(state: .unchecked(reason), realPath: nil, entries: []))
      }
    }

    private var asked: String? { control.withLock { $0.asked } }

    private func deliver(_ last: FolderSnapshot) {
      continuation.yield(last)
      continuation.finish()
    }
  }
}
