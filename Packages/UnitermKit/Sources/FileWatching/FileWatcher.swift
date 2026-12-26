import Darwin
import Foundation

/// How a watcher treats events and a path that is gone.
public struct WatchPolicy: Sendable, Equatable {
  /// Seconds of quiet before a change is delivered. Zero delivers every event at once.
  public var settle: Double

  /// The longest a continuous burst delays a delivery.
  public var ceiling: Double

  /// Watches the file's folder too. An editor's write-new-then-rename save, and a file or folder
  /// that is deleted and made again, show up there.
  public var watchesFolder: Bool

  /// How many times a path that cannot be watched is looked at again, or nil to look until the
  /// watcher stops.
  public var retryLimit: Int?

  /// Seconds between the first looks at a path that cannot be watched.
  public var retryInterval: Double

  /// The map viewer's watch: the file and its folder, and every event at once. A file that is
  /// removed is seen when it comes back, however long that takes.
  public static let map = WatchPolicy(
    settle: 0, ceiling: 0, watchesFolder: true, retryLimit: nil, retryInterval: 0.5)

  /// The document viewer's watch: the file and its folder, bursts merged, and a look at a missing
  /// path for as long as the pane lives.
  public static let document = WatchPolicy(
    settle: 0.15, ceiling: 1, watchesFolder: true, retryLimit: nil, retryInterval: 0.5)

  public init(
    settle: Double, ceiling: Double, watchesFolder: Bool, retryLimit: Int?, retryInterval: Double
  ) {
    self.settle = settle
    self.ceiling = ceiling
    self.watchesFolder = watchesFolder
    self.retryLimit = retryLimit
    self.retryInterval = retryInterval
  }
}

/// Calls back when a file is written, renamed, deleted, or put back.
///
/// An editor that saves by writing a new file and renaming it over the old one replaces the
/// watched file, so the watch moves to whatever file is at the path after each change. With
/// `watchesFolder`, the folder is watched too, and so is the folder of the file a link names when
/// that is another one. A change in a folder counts only when it changes what the path holds, so a
/// neighbor's change delivers nothing. When the path or a watched folder is gone, the watcher looks
/// again on a timer and delivers when the path is back.
///
/// The callback gets the path's signature at delivery, which says whether a file is there.
///
/// Every call that touches the path runs on a queue of the watcher's own, never on the main
/// thread. A path on a stalled network mount or an automount can block a `stat` or an `open`
/// indefinitely, and only that queue waits. Results come back to the main actor.
///
/// A watcher does not see a rename of a folder above the watched folder. The folder's descriptor
/// follows the moved folder, so the watch quietly watches the file at its new location. A manual
/// reload covers that case.
@MainActor
public final class FileWatcher {
  public let url: URL

  private let worker: WatchWorker
  private let onChange: @MainActor (FileSignature) -> Void
  private var coalescer: ChangeCoalescer?
  private var stopped = false

  public init(
    url: URL, policy: WatchPolicy = .map, scheduler: (any WatchScheduler)? = nil,
    onChange: @escaping @MainActor (FileSignature) -> Void
  ) {
    self.url = url
    self.onChange = onChange

    let worker = WatchWorker(url: url, policy: policy)
    self.worker = worker

    coalescer = ChangeCoalescer(
      settle: policy.settle, ceiling: policy.ceiling,
      scheduler: scheduler ?? DispatchWatchScheduler()
    ) { [weak self] in self?.deliver() }

    worker.signal = { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.noted() }
      }
    }

    worker.start()
  }

  deinit {
    worker.stop()
  }

  /// Returns once the watch is in place, so a caller that reads the file next sees every change
  /// after that read.
  public func whenArmed() async {
    await worker.whenArmed()
  }

  /// What the path holds now, looked at on the watcher's queue. A viewer that read a file it was
  /// handed open compares the two, since the path may have held another before the watch was armed.
  public func signature() async -> FileSignature {
    await worker.signature()
  }

  public func stop() {
    stopped = true
    coalescer?.cancel()
    worker.stop()
  }

  private func noted() {
    guard !stopped else { return }

    coalescer?.note()
  }

  private func deliver() {
    guard !stopped else { return }

    worker.sample { [weak self] signature in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, !self.stopped else { return }

          self.onChange(signature)
        }
      }
    }
  }
}

/// The watcher's file-system side. All of its state belongs to `queue`.
private final class WatchWorker: @unchecked Sendable {
  /// How many looks at a missing path come at `retryInterval` before the slower rate.
  private static let quickLooks = 10

  /// Seconds between looks after the quick ones, for a watcher that looks without a limit.
  private static let slowInterval = 5.0

  /// Called on `queue` when an event is worth noting. Set before `start`.
  var signal: @Sendable () -> Void = {}

  private let queue = DispatchQueue(label: "uniterm.file-watcher", qos: .utility)
  private let path: String
  private let folder: String
  private let policy: WatchPolicy
  private var fileSource: (any DispatchSourceFileSystemObject)?
  private var folderSource: (any DispatchSourceFileSystemObject)?
  private var targetFolder: String?
  private var targetSource: (any DispatchSourceFileSystemObject)?
  private var observed = FileSignature.missing
  private var retries = 0
  private var retryItem: DispatchWorkItem?
  private var stopped = false

  init(url: URL, policy: WatchPolicy) {
    path = url.path
    folder = url.deletingLastPathComponent().path
    self.policy = policy
  }

  func start() {
    queue.async {
      self.observed = FileSignature.of(path: self.path)
      self.arm()
    }
  }

  func stop() {
    queue.async {
      self.stopped = true
      self.retryItem?.cancel()
      self.retryItem = nil
      self.fileSource?.cancel()
      self.fileSource = nil
      self.folderSource?.cancel()
      self.folderSource = nil
      self.targetSource?.cancel()
      self.targetSource = nil
    }
  }

  func sample(_ done: @escaping @Sendable (FileSignature) -> Void) {
    queue.async {
      guard !self.stopped else { return }

      done(FileSignature.of(path: self.path))
    }
  }

  func signature() async -> FileSignature {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: FileSignature.of(path: self.path)) }
    }
  }

  func whenArmed() async {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume() }
    }
  }

  // MARK: Arming

  /// Whether the watch has what it needs. The folders are the anchor when they are watched, since
  /// they see the file come back. Otherwise the file is.
  private var isArmed: Bool {
    guard policy.watchesFolder else { return fileSource != nil }

    return folderSource != nil && (targetFolder == nil || targetSource != nil)
  }

  private func arm() {
    guard !stopped else { return }

    armFile()

    if policy.watchesFolder { armFolder() }

    if !isArmed { scheduleLook() }
  }

  private func armFile() {
    fileSource?.cancel()
    fileSource = makeSource(path: path) { [weak self] flags in self?.fileEvent(flags) }
  }

  private func armFolder() {
    folderSource?.cancel()
    folderSource = makeSource(path: folder) { [weak self] flags in self?.folderEvent(flags) }

    targetSource?.cancel()
    targetFolder = linkedFolder()
    targetSource = targetFolder.flatMap {
      makeSource(path: $0) { [weak self] flags in self?.folderEvent(flags) }
    }
  }

  /// The folder of the file the path links to, when the path is a link into another folder. The
  /// link's own folder sees nothing of a file that is removed there and made again. The target
  /// need not exist.
  private func linkedFolder() -> String? {
    var current = path

    // The bound ends a loop of links.
    for _ in 0..<32 {
      guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: current) else {
        break
      }

      current =
        next.hasPrefix("/")
        ? next : (current as NSString).deletingLastPathComponent + "/" + next
    }

    let parent = (current as NSString).deletingLastPathComponent

    return current == path || parent == folder ? nil : parent
  }

  private func makeSource(
    path: String, handler: @escaping @Sendable (DispatchSource.FileSystemEvent) -> Void
  ) -> (any DispatchSourceFileSystemObject)? {
    // O_NONBLOCK keeps the open from waiting on a named pipe that has no writer. A path can name a
    // pipe, since a viewer watches whatever the user opened.
    let descriptor = open(path, O_EVTONLY | O_NONBLOCK)

    guard descriptor >= 0 else { return nil }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: queue)

    source.setEventHandler { [weak source] in
      guard let source else { return }

      handler(source.data)
    }

    source.setCancelHandler { close(descriptor) }
    source.resume()

    return source
  }

  // MARK: Events

  private func fileEvent(_ flags: DispatchSource.FileSystemEvent) {
    guard !stopped else { return }

    if !flags.isDisjoint(with: [.delete, .rename]) { rearmFile() }

    observed = FileSignature.of(path: path)
    signal()
  }

  private func folderEvent(_ flags: DispatchSource.FileSystemEvent) {
    guard !stopped else { return }

    if !flags.isDisjoint(with: [.delete, .rename]) {
      arm()
      observed = FileSignature.of(path: path)
      signal()
      return
    }

    // A link pointed from one missing file to another keeps the same signature, so the folder it
    // names is compared on its own.
    if linkedFolder() != targetFolder { arm() }

    let current = FileSignature.of(path: path)

    guard current != observed else { return }

    // A link may name another folder now, so every source is made again.
    if !current.isSameFile(as: observed) { arm() }

    observed = current
    signal()
  }

  private func rearmFile() {
    armFile()

    if !isArmed { scheduleLook() }
  }

  // MARK: Looking for a path that is gone

  private func scheduleLook() {
    guard !stopped, retryItem == nil else { return }

    if let limit = policy.retryLimit, retries >= limit { return }

    let interval =
      retries < Self.quickLooks
      ? policy.retryInterval : max(policy.retryInterval, Self.slowInterval)

    retries += 1

    let item = DispatchWorkItem { [weak self] in self?.look() }

    retryItem = item
    queue.asyncAfter(deadline: .now() + interval, execute: item)
  }

  private func look() {
    retryItem = nil

    guard !stopped else { return }

    arm()

    guard isArmed else { return }

    retries = 0
    observed = FileSignature.of(path: path)
    signal()
  }
}
