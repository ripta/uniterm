import Darwin
import Dispatch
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
  }

  var state: State

  /// The real path of the folder the entries were read from.
  var realPath: String?

  var entries: [FolderEntry]

  /// True when a refused folder is one that System Settings has a switch for.
  var settingApplies = false
}

/// One listing under way.
struct FolderListingRequest: Sendable {
  /// The listing as it grows. The stream keeps only the newest snapshot, so a slow reader holds no
  /// backlog.
  let snapshots: AsyncStream<FolderSnapshot>

  /// Withdraws a listing that waits for a slot before this returns, and stops one that runs at its
  /// next entry. Cancelling the task that reads the snapshots does the same, once that task runs.
  let cancel: @Sendable () -> Void

  /// Moves a listing that waits for a slot ahead of those that are not first, or back among them.
  let setFirst: @Sendable (Bool) -> Void
}

/// Lists folders off the main thread, on a queue of the explorer's own.
///
/// A listing can park its thread for as long as a dead network mount or a permission prompt takes
/// to answer. At most `maximumInFlight` run at once, so parked listings cannot use up every thread.
/// A listing beyond the bound waits for a slot to free. Those marked first, as the selected tab's
/// is, go before the others, and otherwise they go in the order they arrived. One cancelled while it
/// waits leaves the line and never starts. One already in the kernel cannot be ended, and it stops
/// at its next entry. The app has one.
public final class FolderLister: Sendable {
  typealias Read =
    @Sendable (
      _ path: String, _ isCancelled: () -> Bool, _ report: (FolderReadEvent) -> Void
    ) -> Int32

  /// Says whether System Settings has a switch for a folder macOS refused.
  typealias SettingApplies = @Sendable (_ path: String) -> Bool

  public static let defaultMaximumInFlight = 8

  private final class Request: Sendable {
    let path: String
    let continuation: AsyncStream<FolderSnapshot>.Continuation
    let cancelled = Atomic<Bool>(false)
    let first: Atomic<Bool>

    init(path: String, first: Bool, continuation: AsyncStream<FolderSnapshot>.Continuation) {
      self.path = path
      self.first = Atomic(first)
      self.continuation = continuation
    }
  }

  private struct State {
    var running = 0
    var queued: [Request] = []
  }

  private let read: Read
  private let settingApplies: SettingApplies
  private let maximumInFlight: Int
  private let queue = DispatchQueue(
    label: "dev.uniterm.file-explorer.listing", qos: .userInitiated, attributes: .concurrent)
  private let state = Mutex(State())

  public convenience init() {
    self.init(read: { path, isCancelled, report in
      FolderReader.read(path, isCancelled: isCancelled, report: report)
    })
  }

  init(
    read: @escaping Read, maximumInFlight: Int = FolderLister.defaultMaximumInFlight,
    settingApplies: @escaping SettingApplies = { FilesAndFolders.holds($0) }
  ) {
    self.read = read
    self.settingApplies = settingApplies
    self.maximumInFlight = max(1, maximumInFlight)
  }

  func list(_ path: String, first: Bool = true) -> FolderListingRequest {
    let (stream, continuation) = AsyncStream.makeStream(
      of: FolderSnapshot.self, bufferingPolicy: .bufferingNewest(1))
    let request = Request(path: path, first: first, continuation: continuation)
    let cancel: @Sendable () -> Void = { [weak self] in
      request.cancelled.store(true, ordering: .relaxed)
      self?.withdraw(request)
      request.continuation.finish()
    }

    continuation.onTermination = { termination in
      if case .cancelled = termination { cancel() }
    }

    let start = state.withLock { state -> Bool in
      // A cancel that came before this lock found nothing to withdraw, so it is seen here.
      guard !request.cancelled.load(ordering: .relaxed) else { return false }

      guard state.running < maximumInFlight else {
        state.queued.append(request)
        return false
      }

      state.running += 1
      return true
    }

    if start { launch(request) }

    return FolderListingRequest(
      snapshots: stream, cancel: cancel,
      setFirst: { request.first.store($0, ordering: .relaxed) })
  }

  private func withdraw(_ request: Request) {
    state.withLock { state in
      state.queued.removeAll { $0 === request }
    }
  }

  private func launch(_ request: Request) {
    queue.async { [self] in
      run(request)
      finish()
    }
  }

  private func run(_ request: Request) {
    let isCancelled = { request.cancelled.load(ordering: .relaxed) }

    guard !isCancelled() else { return }

    var realPath: String?
    var entries: [FolderEntry] = []

    let failure = read(request.path, isCancelled) { event in
      switch event {
      case .opened(let opened):
        realPath = opened

      case .entries(let batch):
        entries = FolderOrder.merging(entries, batch)
        request.continuation.yield(
          FolderSnapshot(state: .reading, realPath: realPath, entries: entries))
      }
    }

    var last =
      failure == 0
      ? FolderSnapshot(state: .complete, realPath: realPath, entries: entries)
      : FolderSnapshot(state: .failed(failure), realPath: nil, entries: [])

    if failure == EPERM { last.settingApplies = settingApplies(realPath ?? request.path) }

    request.continuation.yield(last)
    request.continuation.finish()
  }

  private func finish() {
    let next = state.withLock { state -> Request? in
      guard !state.queued.isEmpty else {
        state.running -= 1
        return nil
      }

      let next = state.queued.firstIndex { $0.first.load(ordering: .relaxed) }

      return state.queued.remove(at: next ?? state.queued.startIndex)
    }

    if let next { launch(next) }
  }
}
