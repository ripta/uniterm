import AppKit
import ChildGuardWire
import DirectoryTestSupport
import ProcessInspection
import TerminalTestSupport
import Theme
import XCTest

@testable import TerminalSurface

/// Hands out registration IDs and keeps what the sessions told it.
private final class RecordingRegistrar: ChildRegistrar, @unchecked Sendable {
  private let lock = NSLock()
  private var registrations: [ChildRegistration] = []
  private var released: [UInt32] = []

  func register(leader: pid_t, startedMicroseconds: Int, kind: ChildKind) -> UInt32? {
    lock.lock()
    defer { lock.unlock() }

    let id = UInt32(registrations.count + 1)

    registrations.append(
      ChildRegistration(id: id, pid: leader, startedMicroseconds: startedMicroseconds, kind: kind))

    return id
  }

  func unregister(_ id: UInt32) {
    lock.lock()
    released.append(id)
    lock.unlock()
  }

  var seen: [ChildRegistration] {
    lock.lock()
    defer { lock.unlock() }

    return registrations
  }

  var dropped: [UInt32] {
    lock.lock()
    defer { lock.unlock() }

    return released
  }
}

/// Shows what a terminal session's leader is, so the host-death guard signals the right set of
/// processes. libghostty reports the leader's pid. The leader leads a session of its own, the shell
/// it starts is in that session and leads a group of its own, and an ordinary user process may
/// continue and end all of them. It also shows that each session tells its registrar when its
/// leader starts, and when the session closes.
@MainActor
final class SessionLeaderSignalTests: XCTestCase {
  private var sandbox: URL!
  private var engine: GhosttyTerminalEngine!
  private var pasteboard: NSPasteboard!
  private var window: NSWindow!
  private var registrar: RecordingRegistrar!

  override func setUp() async throws {
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-leader-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "home"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appending(path: "home/.zshrc"))

    registrar = RecordingRegistrar()
    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config"), home: sandbox.appending(path: "home"),
      pasteboard: pasteboard, registrar: registrar)

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    engine = nil
    pasteboard.releaseGlobally()
    window.close()
    try? FileManager.default.removeItem(at: sandbox)
  }

  /// Starts a shell and returns once the session's leader has a child.
  ///
  /// The session reports its leader once the fork returns. The leader makes its own session only
  /// after that, on its way to the exec of login. Until then it belongs to this process's session,
  /// and a list of its own session's members is empty. A child shows that login runs.
  private func startShell() async throws -> (any TerminalSession, TerminalProcessIdentity) {
    let home = sandbox.appending(path: "home", directoryHint: .isDirectory)
    let launch = TerminalLaunch.loginShell(
      workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path))
    let session = try engine.makeSession(
      launch: launch, clipboardPolicy: .interactive,
      area: TerminalArea(filling: window.contentView!))
    var identity: TerminalProcessIdentity?

    session.onEvent = { event in
      if case .processStarted(let value) = event { identity = value }
    }

    session.view.frame = window.contentView!.bounds
    window.contentView!.addSubview(session.view)

    let deadline = ContinuousClock.now + .seconds(20)

    while identity == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }

    let leader = try XCTUnwrap(identity, "the session never reported its child")

    while ProcessInspection.children(of: leader.pid).isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }

    XCTAssertFalse(
      ProcessInspection.children(of: leader.pid).isEmpty, "the leader never started a child")

    return (session, leader)
  }

  /// The leader is the session's own, and its shell is a member of the session. The guard reaches
  /// the shell through the session, since the shell leads a group of its own.
  func testTheLeaderLeadsASessionThatHoldsTheShell() async throws {
    let (session, identity) = try await startShell()
    let leader = identity.pid

    defer { session.close() }

    XCTAssertEqual(getsid(leader), leader)
    XCTAssertEqual(getpgid(leader), leader)
    XCTAssertNotEqual(getsid(leader), getsid(0))

    let member = try XCTUnwrap(
      ProcessInspection.children(of: leader).first, "the leader started no shell")

    XCTAssertEqual(getsid(member), leader)

    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: leader))
    let members = ProcessInspection.members(
      of: leader, scope: .session, recordedStartMicroseconds: started)

    XCTAssertTrue(members.contains { $0.pid == leader })
    XCTAssertTrue(members.contains { $0.pid == member })
  }

  /// The ordinary user that runs the app can stop, continue, and end the leader's whole session
  /// with signals. That includes `/usr/bin/login`, which libghostty runs first.
  func testAnOrdinaryProcessCanStopContinueAndEndTheWholeSession() async throws {
    let (session, identity) = try await startShell()
    let leader = identity.pid
    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: leader))

    defer { session.close() }

    for number in [SIGSTOP, SIGCONT] {
      signal(
        number,
        to: ProcessInspection.members(
          of: leader, scope: .session, recordedStartMicroseconds: started),
        leader: leader)
    }

    // Each kill can end another member, so a later member may be exiting when its turn comes.
    let members = ProcessInspection.members(
      of: leader, scope: .session, recordedStartMicroseconds: started)

    XCTAssertTrue(
      members.contains { $0.pid == leader }, "the leader \(leader) is not in its own session")

    let trail = signal(SIGKILL, to: members, leader: leader)

    let deadline = ContinuousClock.now + .seconds(10)

    while ProcessInspection.startTimeMicroseconds(of: leader) != nil,
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }

    XCTAssertNil(
      ProcessInspection.startTimeMicroseconds(of: leader),
      "the leader \(leader) outlived the kills. Results: \(trail.joined(separator: "; "))")
  }

  /// Signals each member in turn, fails for each one no signal reached, and returns what each did.
  ///
  /// A process that is exiting, whether by a signal or by itself, has lost its task before it reads
  /// as a zombie. That is a window where a signal may report `unreached` for a process that no
  /// signal could reach. The failure message records the order, each member's name, and its state
  /// right after its signal, to confirm or refute that.
  @discardableResult
  private func signal(_ number: Int32, to members: [ProcessMember], leader: pid_t) -> [String] {
    // Read before the first signal, since a process that has ended has no name left to read.
    let names = members.map { ProcessInspection.name(of: $0.pid) ?? "unnamed" }
    var trail: [String] = []

    for (member, name) in zip(members, names) {
      let result = ProcessInspection.signal(
        number, pid: member.pid, startedMicroseconds: member.startedMicroseconds)
      let startNow = ProcessInspection.startTimeMicroseconds(of: member.pid)
      let probe = Darwin.kill(member.pid, 0) == 0 ? "kill0=ok" : "kill0=errno \(errno)"

      trail.append(
        "pid \(member.pid) \(name) \(result), start read now \(startNow.map(String.init) ?? "nil") "
          + "against \(member.startedMicroseconds), \(probe)")

      XCTAssertNotEqual(
        result, .unreached,
        "signal \(number) did not reach \(member.pid). Members in order: "
          + "\(members.map { String($0.pid) }.joined(separator: ", ")). Leader \(leader). "
          + "Results so far: \(trail.joined(separator: "; ")). A start read of nil with kill0 "
          + "errno 3 means the member ended just after the signal. A matching start read means it "
          + "still ran as a live process.")
    }

    return trail
  }

  func testASessionRegistersItsLeaderAndDropsItWhenItCloses() async throws {
    let (session, identity) = try await startShell()
    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: identity.pid))

    XCTAssertEqual(
      registrar.seen,
      [
        ChildRegistration(
          id: 1, pid: identity.pid, startedMicroseconds: started, kind: .terminal)
      ])
    XCTAssertEqual(registrar.dropped, [])

    session.close()

    XCTAssertEqual(registrar.dropped, [1])
  }
}
