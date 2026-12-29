import Darwin
import Foundation
import HelperHost
import LookupTestSupport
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
  func folder(_ request: UInt64, at path: String = "/synthetic", isWatched: Bool = false) {
    reply(.folder(request: request, realPath: LookupPath(path), isWatched: isWatched))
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
  static let automount = fake("/System/Volumes/Data/home", identifier: 5, type: "autofs")
  static let automounted = fake("/System/Volumes/Data/home/u", identifier: 6)
}

/// What one lookup reported.
final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [LookupEvent] = []
  var ticket: LookupTicket?

  func add(_ event: LookupEvent) {
    lock.withLock { events.append(event) }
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
    case .finished(let answer): return describe(answer)
    }
  }

  static func describe(_ answer: LookupAnswer) -> String {
    switch answer {
    case .yes(.info(let info, let at)): return "yes \(info.kind) \(at.text ?? "?")"
    case .yes(.listed(let at)): return "yes listed \(at.text ?? "?")"
    case .yes(.watching(let at)): return "yes watching \(at.text ?? "?")"
    case .yes(.bookmark): return "yes bookmark"
    case .yes(.resolved): return "yes resolved"
    case .yes(.opened): return "yes opened"
    case .yes(.link(let at, let target)):
      return "yes link \(at.text ?? "?") -> \(String(decoding: target, as: UTF8.self))"
    case .yes(.reached(let at, let elsewhere)):
      return "yes reached \(at.text ?? "?") \(elsewhere)"
    case .yes(.unreached(let row, let code)): return "yes unreached \(row) \(code)"
    case .no(.posix(let code)): return "no \(code)"
    case .no(.notRegularFile(let kind)): return "no \(kind)"
    case .no(.otherFolder): return "no other folder"
    case .unchecked(.onDrive(let drive, let reason)): return "unchecked \(reason) on \(drive)"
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
    case .info(let request, _), .list(let request, _, _, _), .watch(let request, _, _),
      .openMember(let request, _, _),
      .makeBookmark(let request, _), .resolveBookmark(let request, _),
      .open(let request, _), .openHeld(let request, _), .withdraw(let request),
      .reach(let request, _, _):
      return request

    case .stop(let watch): return watch
    }
  }

  /// The kind of the message and its path, to compare without the request's number.
  var summary: String {
    func text(_ path: LookupPath) -> String { String(decoding: path.bytes, as: UTF8.self) }

    switch self {
    case .hello: return "hello"
    case .info(_, let path): return "info \(text(path))"
    case .list(_, _, let path, _): return "list \(text(path))"
    case .openMember(_, let path, _): return "open member \(text(path))"
    case .watch(_, _, let path): return "watch \(text(path))"
    case .stop: return "stop"
    case .makeBookmark(_, let path): return "makeBookmark \(text(path))"
    case .resolveBookmark: return "resolveBookmark"
    case .open(_, let path): return "open \(text(path))"
    case .openHeld(_, let path): return "openHeld \(text(path))"
    case .withdraw: return "withdraw"
    case .reach(_, let folder, let names): return "reach \(text(folder)) \(names.count)"
    }
  }
}

/// A pool over fake helpers, a fake clock, and a fake mount table.
final class Rig {
  let starter = FakeStarter()
  let clock = FakeClock()
  let mounts = FakeMounts([.root, .data, .share, .other])
  let pool: LookupPool

  init(
    limits: LookupPoolLimits = LookupPoolLimits(),
    bookmarkVolume: @escaping @Sendable (Data) -> LookupPath? = LookupPool.systemBookmarkVolume
  ) {
    pool = LookupPool(
      starter: starter, mounts: { [mounts] in mounts.table }, limits: limits,
      schedule: clock.schedule, bookmarkVolume: bookmarkVolume)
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
    _ path: String, watch: LookupWatchHandle? = nil, priority: LookupPriority = .normal
  ) -> Recorder {
    ask(.list(LookupPath(path)!, watch: watch), priority: priority)
  }

  func list(_ path: String, for asker: LookupAsker) -> Recorder {
    ask(.list(LookupPath(path)!, watch: nil), for: asker)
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
