import Darwin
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

  public init(
    list: @escaping FakeListing,
    info: @escaping FakeInfo = { path, _ in
      .success(FakeLookups.folder(path))
    }
  ) {
    self.list = list
    self.info = info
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
    let link = Link(list: list, info: info, events: events)

    link.reply(.hello(version: LookupProtocol.version))

    return link
  }

  private final class Call: @unchecked Sendable {
    private let lock = NSLock()
    private var withdrawn = false
    let proceeds = DispatchSemaphore(value: 0)

    var isWithdrawn: Bool { lock.withLock { withdrawn } }

    func withdraw() {
      lock.withLock { withdrawn = true }
      proceeds.signal()
    }
  }

  private final class Link: LookupHelperLink, @unchecked Sendable {
    let processID: pid_t = 999
    private let list: FakeListing
    private let info: FakeInfo
    private let events: @Sendable (HelperRead<LookupIncoming>) -> Void
    private let lock = NSLock()
    private var calls: [UInt64: Call] = [:]

    /// Only `replies` reads and writes it.
    private var isDead = false

    private let replies = DispatchQueue(label: "uniterm.test.fake-lookups.replies")
    private let work = DispatchQueue(
      label: "uniterm.test.fake-lookups.work", qos: .userInitiated, attributes: .concurrent)

    init(
      list: @escaping FakeListing, info: @escaping FakeInfo,
      events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
    ) {
      self.list = list
      self.info = info
      self.events = events
    }

    func reply(_ message: LookupHelperMessage) {
      replies.async {
        if !self.isDead { self.events(.message(LookupIncoming(message: message))) }
      }
    }

    func send(_ message: LookupAppMessage) {
      switch message {
      case .list(let request, let listing, let path):
        run(request) { call in self.answer(request, listing, Self.text(path), call) }

      case .info(let request, let path):
        run(request) { _ in
          switch self.info(Self.text(path), true) {
          case .success(let info): return .info(request: request, info: info)
          case .failure(let failure): return .failed(request: request, failure: failure)
          }
        }

      case .proceed(let request):
        lock.withLock { calls[request] }?.proceeds.signal()

      case .withdraw(let request):
        lock.withLock { calls[request] }?.withdraw()

      case .hello, .watch, .stop, .makeBookmark, .resolveBookmark, .open:
        break
      }
    }

    func kill() {
      replies.async {
        guard !self.isDead else { return }

        self.isDead = true
        self.events(.closed)
        self.events(.exited(SIGKILL))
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
      _ request: UInt64, _ listing: LookupListing, _ path: String, _ call: Call
    ) -> LookupHelperMessage {
      var isOpen = false
      let isCancelled: @Sendable () -> Bool = { call.isWithdrawn }
      let failure = list(path, isCancelled) { event in
        switch event {
        case .opened(let realPath):
          isOpen = true
          reply(.folder(request: request, realPath: realPath.flatMap { LookupPath($0) }))

          if listing == .held { _ = call.proceeds.wait(timeout: .now() + 30) }

        case .entries(let entries):
          if !call.isWithdrawn { reply(.entries(request: request, entries: entries)) }

        case .crash:
          // What a dead process would have sent after this goes nowhere.
          kill()
        }
      }

      guard failure == 0 else { return .failed(request: request, failure: .posix(failure)) }

      // A real listing always names its folder first.
      if !isOpen { reply(.folder(request: request, realPath: LookupPath(path))) }

      return .listed(request: request)
    }
  }
}

extension LookupPool {
  /// A pool whose one drive is answered by `helper`. It is never found stuck within a test.
  public static func fake(
    _ helper: FakeLookups, calls: Int = 8, isLocal: Bool = true
  ) -> LookupPool {
    var limits = LookupPoolLimits()
    limits.callsPerDrive = calls
    limits.keptForTerminals = 0
    limits.stuckAfter = .seconds(60)

    let root = MountedVolume(
      mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
      identifier: 1, isLocal: isLocal)

    return LookupPool(starter: helper, mounts: { [root] }, limits: limits)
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
