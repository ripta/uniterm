import AppKit
import ChildGuardWire
import DirectoryTestSupport
import ProcessInspection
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
  private var savedEnvironment: [String: String?] = [:]

  override func setUp() async throws {
    continueAfterFailure = false
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-leader-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "home"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appending(path: "home/.zshrc"))

    for name in ["SHELL", "ZDOTDIR", "SSH_AUTH_SOCK", "SSH_ASKPASS", "MAKEFLAGS"] {
      savedEnvironment[name] = getenv(name).map { String(cString: $0) }
    }

    setenv("SHELL", "/bin/zsh", 1)
    setenv("ZDOTDIR", sandbox.appending(path: "home").path, 1)
    setenv("SSH_AUTH_SOCK", "", 1)
    unsetenv("SSH_ASKPASS")

    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let resources = package.appending(path: "Frameworks/GhosttyResources/ghostty")
    let helper = package.deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Support/ghostty-bin", directoryHint: .isDirectory)

    registrar = RecordingRegistrar()
    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    engine = try GhosttyTerminalEngine(
      configStore: TerminalConfigStore(directory: sandbox.appending(path: "config")),
      resourcesDirectory: resources, helperDirectory: helper, palette: .latte,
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

    for (name, value) in savedEnvironment {
      if let value {
        setenv(name, value, 1)
      } else {
        unsetenv(name)
      }
    }
  }

  private func startShell() async throws -> (any TerminalSession, TerminalProcessIdentity) {
    let home = sandbox.appending(path: "home", directoryHint: .isDirectory)
    let launch = TerminalLaunch.loginShell(
      workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path))
    let session = try engine.makeSession(launch: launch, clipboardPolicy: .interactive)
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

    return (session, try XCTUnwrap(identity, "the session never reported its child"))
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

    var shell: pid_t?
    let deadline = ContinuousClock.now + .seconds(20)

    while shell == nil, ContinuousClock.now < deadline {
      shell = ProcessInspection.children(of: leader).first
      try await Task.sleep(for: .milliseconds(25))
    }

    let member = try XCTUnwrap(shell, "the leader started no shell")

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
      for member in ProcessInspection.members(
        of: leader, scope: .session, recordedStartMicroseconds: started)
      {
        XCTAssertNotEqual(
          ProcessInspection.signal(
            number, pid: member.pid, startedMicroseconds: member.startedMicroseconds),
          .unreached, "signal \(number) did not reach \(member.pid)")
      }
    }

    // Each kill can end another member, so a later member may be exiting when its turn comes. A
    // process that is exiting has lost its task before it reads as a zombie, which is a window
    // where a signal may report `unreached` for a process that no signal could stop. The failure
    // message records the order and each member's state after its signal, to confirm or refute that.
    let members = ProcessInspection.members(
      of: leader, scope: .session, recordedStartMicroseconds: started)
    var trail: [String] = []

    for member in members {
      let result = ProcessInspection.signal(
        SIGKILL, pid: member.pid, startedMicroseconds: member.startedMicroseconds)
      let startNow = ProcessInspection.startTimeMicroseconds(of: member.pid)
      let probe = Darwin.kill(member.pid, 0) == 0 ? "kill0=ok" : "kill0=errno \(errno)"

      trail.append(
        "pid \(member.pid) \(result), start read now \(startNow.map(String.init) ?? "nil") "
          + "against \(member.startedMicroseconds), \(probe)")

      XCTAssertNotEqual(
        result, .unreached,
        "SIGKILL did not reach a session member. Members in order: "
          + "\(members.map { String($0.pid) }.joined(separator: ", ")). Leader \(leader). "
          + "Results so far: \(trail.joined(separator: "; ")). A start read of nil with kill0 "
          + "errno 3 means the member ended just after the signal. A matching start read means it "
          + "still ran as a live process.")
    }

    let deadline = ContinuousClock.now + .seconds(10)

    while ProcessInspection.startTimeMicroseconds(of: leader) != nil,
      ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }

    XCTAssertNil(ProcessInspection.startTimeMicroseconds(of: leader))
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
