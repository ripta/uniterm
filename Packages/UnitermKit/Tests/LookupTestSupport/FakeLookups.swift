import Darwin
import FileWatching
import Foundation
import HelperHost
import LookupPool
import LookupWire
import XCTest

/// What a fake listing reports before it ends.
public enum FakeListingEvent: Sendable {
  case opened(realPath: String?)
  case entries([LookupEntry])

  /// The helper's process ends here, and every call of it with it.
  case crash
}

/// One listing of a fake helper. It returns 0, or the `errno` it failed with. It may block, as a
/// drive that stopped answering would.
public typealias FakeListing =
  @Sendable (
    _ path: String, _ isCancelled: @escaping @Sendable () -> Bool,
    _ report: (FakeListingEvent) -> Void
  ) -> Int32

/// One `info` lookup of a fake helper. It may block too.
public typealias FakeInfo =
  @Sendable (_ path: String, _ followsLink: Bool) -> Result<
    LookupInfo, LookupFailure
  >

/// A lookup helper that answers from closures, so a test says what each folder holds. The pool in
/// front of it is the real one, with its places, priorities, and withdrawals.
public final class FakeLookups: LookupHelperStarting, @unchecked Sendable {
  private let list: FakeListing
  private let info: FakeInfo
  private let watching: FolderWatching?
  private let lock = NSLock()
  private var links: [Link] = []

  /// With no `watching`, no folder is watched.
  public init(
    list: @escaping FakeListing,
    info: @escaping FakeInfo = { path, _ in
      .success(FakeLookups.folder(path))
    }, watching: FolderWatching? = nil
  ) {
    self.list = list
    self.info = info
    self.watching = watching
  }

  /// How many helpers the pool has started.
  public var started: Int { lock.withLock { links.count } }

  /// How many of them are gone.
  public var ended: Int { lock.withLock { links }.filter(\.isGone).count }

  /// Ends every helper that runs, as a crash does. It returns once the pool has been told.
  public func crash() {
    for link in lock.withLock({ links }) { link.crash() }
  }

  /// A folder that is there.
  public static func folder(_ path: String, contentType: String? = nil) -> LookupInfo {
    found(path, .folder, contentType: contentType)
  }

  /// Anything that is there. Each path is a file of its own.
  public static func found(_ path: String, _ kind: LookupKind, contentType: String? = nil)
    -> LookupInfo
  {
    LookupInfo(
      kind: kind, linkTarget: nil, size: 0, device: 1,
      inode: UInt64(truncatingIfNeeded: path.hashValue), modifiedSeconds: 0,
      modifiedNanoseconds: 0, contentType: contentType)
  }

  public func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    let link = Link(list: list, info: info, watching: watching, events: events)

    lock.withLock { links.append(link) }
    link.reply(.hello(version: LookupProtocol.version))

    return link
  }

  private final class Call: @unchecked Sendable {
    private let lock = NSLock()
    private var withdrawn = false

    var isWithdrawn: Bool { lock.withLock { withdrawn } }

    func withdraw() {
      lock.withLock { withdrawn = true }
    }
  }

  private final class Link: LookupHelperLink, @unchecked Sendable {
    let processID: pid_t = 999
    private let list: FakeListing
    private let info: FakeInfo
    private let events: @Sendable (HelperRead<LookupIncoming>) -> Void
    private let lock = NSLock()
    private var calls: [UInt64: Call] = [:]
    private let watching: FolderWatching?
    private var watchers: [UInt64: FolderWatcher] = [:]

    /// Only `replies` writes it, and `isGone` reads it under the lock.
    private var isDead = false

    var isGone: Bool { lock.withLock { isDead } }

    private let replies = DispatchQueue(label: "uniterm.test.fake-lookups.replies")
    private let work = DispatchQueue(
      label: "uniterm.test.fake-lookups.work", qos: .userInitiated, attributes: .concurrent)

    init(
      list: @escaping FakeListing, info: @escaping FakeInfo, watching: FolderWatching?,
      events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
    ) {
      self.list = list
      self.info = info
      self.watching = watching
      self.events = events
    }

    func reply(_ message: LookupHelperMessage) {
      replies.async {
        if !self.isDead { self.events(.message(LookupIncoming(message: message))) }
      }
    }

    func send(_ message: LookupAppMessage) {
      switch message {
      case .list(let request, let watch, let path):
        let watcher = watch == 0 ? nil : watcher(watch)

        run(request) { call in self.answer(request, watcher, Self.text(path), call) }

      case .info(let request, let path):
        run(request) { _ in
          switch self.info(Self.text(path), true) {
          case .success(let info): return .info(request: request, info: info)
          case .failure(let failure): return .failed(request: request, failure: failure)
          }
        }

      case .stop(let request):
        lock.withLock { watchers.removeValue(forKey: request) }?.stop()

      case .withdraw(let request):
        lock.withLock { calls[request] }?.withdraw()

      case .hello, .watch, .makeBookmark, .resolveBookmark, .open:
        break
      }
    }

    func kill() {
      replies.async { self.end() }
    }

    func crash() {
      replies.sync { end() }
    }

    /// Only `replies` runs it. A process that is gone watches nothing.
    private func end() {
      guard !isDead else { return }

      let running = lock.withLock {
        isDead = true

        defer { watchers = [:] }

        return Array(watchers.values)
      }

      for watcher in running { watcher.stop() }

      events(.closed)
      events(.exited(SIGKILL))
    }

    private func watcher(_ number: UInt64) -> FolderWatcher? {
      guard let watching else { return nil }

      return lock.withLock {
        if let watcher = watchers[number] { return watcher }

        // Handed on before it returns, so a test that advanced the watch's clock finds it sent.
        let watcher = FolderWatcher(watching) { [weak self] in
          guard let self else { return }

          replies.sync {
            if !isDead { events(.message(LookupIncoming(message: .changed(request: number)))) }
          }
        }
        watchers[number] = watcher

        return watcher
      }
    }

    private static func text(_ path: LookupPath) -> String {
      String(decoding: path.bytes, as: UTF8.self)
    }

    private func run(
      _ request: UInt64, _ body: @escaping @Sendable (Call) -> LookupHelperMessage
    ) {
      let call = Call()

      lock.withLock { calls[request] = call }

      work.async {
        let last = body(call)

        self.lock.withLock { self.calls[request] = nil }
        self.reply(call.isWithdrawn ? .withdrawn(request: request) : last)
      }
    }

    private func answer(
      _ request: UInt64, _ watcher: FolderWatcher?, _ path: String, _ call: Call
    ) -> LookupHelperMessage {
      var isOpen = false
      let isCancelled: @Sendable () -> Bool = { call.isWithdrawn }
      let failure = list(path, isCancelled) { event in
        switch event {
        case .opened(let realPath):
          isOpen = true
          let isWatched = realPath.map { watcher?.arm($0) ?? false } ?? false

          reply(
            .folder(
              request: request, realPath: realPath.flatMap { LookupPath($0) },
              isWatched: isWatched))

        case .entries(let entries):
          if !call.isWithdrawn { reply(.entries(request: request, entries: entries)) }

        case .crash:
          // What a dead process would have sent after this goes nowhere.
          kill()
        }
      }

      guard failure == 0 else { return .failed(request: request, failure: .posix(failure)) }

      // A real listing always names its folder first.
      if !isOpen {
        reply(
          .folder(
            request: request, realPath: LookupPath(path), isWatched: watcher?.arm(path) ?? false))
      }

      return .listed(request: request)
    }
  }
}

extension LookupPool {
  /// A pool whose one drive is answered by `helper`. It is never found stuck within a test, unless
  /// the test moves a clock of its own by `stuckAfter`.
  public static func fake(
    _ helper: FakeLookups, calls: Int = 8, isLocal: Bool = true,
    stuckAfter: Duration = .seconds(60),
    schedule: @escaping LookupSchedule = LookupPool.systemSchedule
  ) -> LookupPool {
    var limits = LookupPoolLimits()
    limits.callsPerDrive = calls
    limits.keptForTerminals = 0
    limits.stuckAfter = stuckAfter

    let root = MountedVolume(
      mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
      identifier: 1, isLocal: isLocal)

    return LookupPool(starter: helper, mounts: { [root] }, limits: limits, schedule: schedule)
  }

}

extension XCTestCase {
  /// A pool of real helpers, built beside the tests. `sent` sees each message on its way out.
  ///
  /// Its helpers are children of the test process, so they are ended and gone before the next test,
  /// which may need the process to have no other child.
  public func liveLookupPool(
    sent: @escaping @Sendable (LookupAppMessage) -> Void = { _ in }
  ) -> LookupPool {
    let pool = LookupPool(starter: RecordingStarter(sent: sent))

    addTeardownBlock {
      pool.endAll()

      let deadline = ContinuousClock.now + .seconds(10)

      while !pool.helperProcessIDs.isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(1))
      }

      XCTAssertEqual(pool.helperProcessIDs, [], "a lookup helper did not exit")
    }

    return pool
  }
}

private struct RecordingStarter: LookupHelperStarting {
  let sent: @Sendable (LookupAppMessage) -> Void

  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = (bundle ?? .main).bundleURL.deletingLastPathComponent()
    let starter = LookupHelperStarter(
      location: HelperLocation(url: products.appending(path: "LookupHelper")))

    return RecordingLink(base: try starter.start(events: events), sent: sent)
  }
}

private struct RecordingLink: LookupHelperLink {
  let base: any LookupHelperLink
  let sent: @Sendable (LookupAppMessage) -> Void

  var processID: pid_t { base.processID }

  func send(_ message: LookupAppMessage) throws {
    sent(message)
    try base.send(message)
  }

  func kill() {
    base.kill()
  }
}
