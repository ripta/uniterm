import Darwin
import Foundation
import HelperHost
import LookupWire
import XCTest

@testable import LookupPool

/// A helper that does what a test says. A kill is only recorded, so it stands in for a process the
/// system will not end until the test reports its exit.
final class FakeHelper: LookupHelperLink, @unchecked Sendable {
  let processID: pid_t
  private let lock = NSLock()
  private var messages: [LookupAppMessage] = []
  private var killed = false
  private let events: @Sendable (HelperRead<LookupIncoming>) -> Void

  init(processID: pid_t, events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void) {
    self.processID = processID
    self.events = events
  }

  func send(_ message: LookupAppMessage) {
    lock.lock()
    defer { lock.unlock() }

    messages.append(message)
  }

  func kill() {
    lock.lock()
    defer { lock.unlock() }

    killed = true
  }

  var isKilled: Bool {
    lock.lock()
    defer { lock.unlock() }

    return killed
  }

  /// What was sent since the last call, the greeting left out.
  func take() -> [LookupAppMessage] {
    lock.lock()
    defer { lock.unlock() }

    defer { messages = [] }

    return messages.filter { if case .hello = $0 { false } else { true } }
  }

  func emit(_ event: HelperRead<LookupIncoming>) {
    events(event)
  }

  func reply(_ message: LookupHelperMessage) {
    events(.message(LookupIncoming(message: message)))
  }

  /// What a listing says before its entries.
  func folder(_ request: UInt64, at path: String = "/synthetic") {
    reply(.folder(request: request, realPath: LookupPath(path)))
  }

  func greet(version: UInt16 = LookupProtocol.version) {
    reply(.hello(version: version))
  }

  /// The end of a process that goes when it is told to.
  func exit() {
    emit(.closed)
    emit(.exited(SIGKILL))
  }
}

final class FakeStarter: LookupHelperStarting, @unchecked Sendable {
  private let lock = NSLock()
  private var made: [FakeHelper] = []
  private var refusing = false

  var helpers: [FakeHelper] {
    lock.lock()
    defer { lock.unlock() }

    return made
  }

  var refuses: Bool {
    get { lock.withLock { refusing } }
    set { lock.withLock { refusing = newValue } }
  }

  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    lock.lock()
    defer { lock.unlock() }

    if refusing { throw WireError.io(ENOENT) }

    let helper = FakeHelper(processID: pid_t(1000 + made.count), events: events)
    made.append(helper)

    return helper
  }
}

/// Time that moves only when a test moves it.
final class FakeClock: @unchecked Sendable {
  private struct Timer {
    let id: Int
    let due: Duration
    let body: @Sendable () -> Void
  }

  private let lock = NSLock()
  private var now = Duration.zero
  private var timers: [Timer] = []
  private var counter = 0

  var schedule: LookupSchedule {
    { delay, body in
      let id = self.lock.withLock {
        self.counter += 1
        self.timers.append(Timer(id: self.counter, due: self.now + delay, body: body))

        return self.counter
      }

      return { self.lock.withLock { self.timers.removeAll { $0.id == id } } }
    }
  }

  func advance(_ step: Duration) {
    let end = lock.withLock { now + step }

    while let timer = lock.withLock({ () -> Timer? in
      guard let next = timers.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) else {
        now = end
        return nil
      }

      now = next.due
      timers.removeAll { $0.id == next.id }

      return next
    }) {
      timer.body()
    }
  }
}

final class FakeMounts: @unchecked Sendable {
  private let lock = NSLock()
  private var volumes: [MountedVolume]?

  init(_ volumes: [MountedVolume]?) {
    self.volumes = volumes
  }

  var table: [MountedVolume]? {
    get { lock.withLock { volumes } }
    set { lock.withLock { volumes = newValue } }
  }
}

extension MountedVolume {
  static func fake(
    _ mountPoint: String, identifier: UInt64, type: String = "nfs", isLocal: Bool = false
  ) -> MountedVolume {
    MountedVolume(
      mountPoint: Data(mountPoint.utf8), source: Data("server:\(mountPoint)".utf8),
      fileSystemType: type, identifier: identifier, isLocal: isLocal)
  }

  static let root = fake("/", identifier: 1, type: "apfs", isLocal: true)
  static let data = fake("/System/Volumes/Data", identifier: 2, type: "apfs", isLocal: true)
  static let share = fake("/Volumes/share", identifier: 3)
  static let other = fake("/Volumes/other", identifier: 4)
}

/// What one lookup reported.
final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [LookupEvent] = []
  var ticket: LookupTicket?

  func add(_ event: LookupEvent) {
    lock.withLock { events.append(event) }
  }

  /// The hold of each `opened` event, in order.
  var holds: [LookupHold] {
    lock.withLock {
      events.compactMap { if case .opened(_, let hold) = $0 { hold } else { nil } }
    }
  }

  var all: [String] {
    lock.withLock { events.map(Recorder.describe) }
  }

  static func describe(_ event: LookupEvent) -> String {
    switch event {
    case .opened: return "opened"
    case .entries(let entries):
      return
        "entries \(entries.map { String(decoding: $0.name, as: UTF8.self) }.joined(separator: ","))"
    case .restarted: return "restarted"
    case .watching: return "watching"
    case .changed: return "changed"
    case .watchLost(let loss): return "watchLost \(loss)"
    case .finished(let answer): return describe(answer)
    }
  }

  static func describe(_ answer: LookupAnswer) -> String {
    switch answer {
    case .yes(.info(let info, let at)): return "yes \(info.kind) \(at.text ?? "?")"
    case .yes(.listed(let at)): return "yes listed \(at.text ?? "?")"
    case .yes(.bookmark): return "yes bookmark"
    case .yes(.resolved): return "yes resolved"
    case .yes(.opened): return "yes opened"
    case .no(.posix(let code)): return "no \(code)"
    case .no(.notRegularFile(let kind)): return "no \(kind)"
    case .unchecked(let reason): return "unchecked \(reason)"
    }
  }
}

extension LookupInfo {
  static func fake(_ kind: LookupKind = .folder, target: String? = nil) -> LookupInfo {
    LookupInfo(
      kind: kind, linkTarget: target.map { Data($0.utf8) }, size: 0, device: 0, inode: 0,
      modifiedSeconds: 0, modifiedNanoseconds: 0, contentType: nil)
  }
}

extension LookupAppMessage {
  var request: UInt64 {
    switch self {
    case .hello: return 0
    case .info(let request, _), .list(let request, _, _), .watch(let request, _, _),
      .stop(let request), .makeBookmark(let request, _), .resolveBookmark(let request, _),
      .open(let request, _), .withdraw(let request), .proceed(let request):
      return request
    }
  }

  /// The kind of the message and its path, to compare without the request's number.
  var summary: String {
    func text(_ path: LookupPath) -> String { String(decoding: path.bytes, as: UTF8.self) }

    switch self {
    case .hello: return "hello"
    case .info(_, let path): return "info \(text(path))"
    case .list(_, _, let path): return "list \(text(path))"
    case .watch(_, _, let path): return "watch \(text(path))"
    case .stop: return "stop"
    case .makeBookmark(_, let path): return "makeBookmark \(text(path))"
    case .resolveBookmark: return "resolveBookmark"
    case .open(_, let path): return "open \(text(path))"
    case .withdraw: return "withdraw"
    case .proceed: return "proceed"
    }
  }
}

/// A pool over fake helpers, a fake clock, and a fake mount table.
final class Rig {
  let starter = FakeStarter()
  let clock = FakeClock()
  let mounts = FakeMounts([.root, .data, .share, .other])
  let pool: LookupPool

  init(limits: LookupPoolLimits = LookupPoolLimits()) {
    pool = LookupPool(
      starter: starter, mounts: { [mounts] in mounts.table }, limits: limits,
      schedule: clock.schedule)
  }

  func ask(
    _ lookup: Lookup, for asker: LookupAsker = .pane, priority: LookupPriority = .normal
  ) -> Recorder {
    let recorder = Recorder()

    recorder.ticket = pool.start(lookup, for: asker, priority: priority) { recorder.add($0) }
    pool.settle()

    return recorder
  }

  func info(_ path: String, for asker: LookupAsker = .pane) -> Recorder {
    ask(.info(LookupPath(path)!, followsLink: true), for: asker)
  }

  func list(
    _ path: String, _ listing: LookupListing = .plain, priority: LookupPriority = .normal
  ) -> Recorder {
    ask(.list(LookupPath(path)!, listing), priority: priority)
  }

  func list(_ path: String, for asker: LookupAsker) -> Recorder {
    ask(.list(LookupPath(path)!, .plain), for: asker)
  }

  var helpers: [FakeHelper] {
    pool.settle()

    return starter.helpers
  }

  func sent(_ helper: FakeHelper) -> [LookupAppMessage] {
    pool.settle()

    return helper.take()
  }

  func withdraw(_ recorder: Recorder) {
    recorder.ticket?.withdraw()
    pool.settle()
  }

  func advance(_ step: Duration) {
    clock.advance(step)
    pool.settle()
  }

  /// The helper a first lookup started, greeted.
  func greeted(_ index: Int) -> FakeHelper {
    let helper = helpers[index]
    helper.greet()
    pool.settle()

    return helper
  }
}
