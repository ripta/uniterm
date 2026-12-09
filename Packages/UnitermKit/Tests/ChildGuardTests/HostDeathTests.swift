import ChildGuardWire
import Darwin
import Foundation
import HelperHost
import ProcessInspection
import XCTest

@testable import ChildGuard

/// What a fixture process printed, line by line. The fixture stands in for the app.
private final class Lines: @unchecked Sendable {
  private let condition = NSCondition()
  private var lines: [String] = []
  private var partial = ""

  func feed(_ data: Data) {
    condition.lock()
    partial += String(decoding: data, as: UTF8.self)

    while let newline = partial.firstIndex(of: "\n") {
      lines.append(String(partial[partial.startIndex..<newline]))
      partial = String(partial[partial.index(after: newline)...])
    }

    condition.broadcast()
    condition.unlock()
  }

  func wait(for prefix: String, timeout: TimeInterval) -> String? {
    let deadline = Date().addingTimeInterval(timeout)

    condition.lock()
    defer { condition.unlock() }

    while true {
      if let line = lines.first(where: { $0.hasPrefix(prefix) }) { return line }

      guard condition.wait(until: deadline) else { return nil }
    }
  }

  var all: [String] {
    condition.lock()
    defer { condition.unlock() }

    return lines
  }
}

/// A child the test started, in the group or session its kind gets.
private struct Child {
  let pid: pid_t
  let started: Int
  let kind: ChildKind

  var spec: String {
    "\(kind == .exec ? "exec" : "terminal"):\(pid):\(started)"
  }

  func members() -> [ProcessMember] {
    ProcessInspection.members(
      of: pid, scope: kind == .exec ? .group : .session, recordedStartMicroseconds: started)
  }
}

/// Kills a stand-in for the app with SIGKILL, as a crash or a force quit would, and shows that the
/// guard ends what the stand-in registered. Each child is a real process that does not watch its
/// parent, so only the guard can end it.
///
/// The guard's own grace is short here, so a run does not wait the two seconds the app waits. The
/// sweep's order and its bound are held by `ChildSweeperTests` with a clock the test controls.
///
/// Set `UNITERM_TEST_GUARD_OFF` to leave every child out of the registry. The tests that expect a
/// child to end then fail, which shows they could fail.
final class HostDeathTests: XCTestCase {
  private static let grace = 150

  private var children: [Child] = []
  private var fixtures: [Process] = []
  private var guards: [(pid: pid_t, started: Int)] = []

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() {
    for child in children {
      for member in child.members() {
        _ = ProcessInspection.signal(
          SIGKILL, pid: member.pid, startedMicroseconds: member.startedMicroseconds)
      }

      _ = kill(child.pid, SIGKILL)

      var status: Int32 = 0

      _ = waitpid(child.pid, &status, 0)
    }

    for fixture in fixtures where fixture.isRunning {
      kill(fixture.processIdentifier, SIGKILL)
      fixture.waitUntilExit()
    }

    for guardProcess in guards {
      _ = ProcessInspection.signal(
        SIGKILL, pid: guardProcess.pid, startedMicroseconds: guardProcess.started)
    }

    children = []
    fixtures = []
    guards = []
  }

  // MARK: Harness

  private static func product(_ name: String) -> URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = bundle?.bundleURL.deletingLastPathComponent() ?? URL(fileURLWithPath: ".")

    return products.appendingPathComponent(name)
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool
  ) {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        XCTFail("timed out waiting for \(what)")

        return
      }

      usleep(5_000)
    }
  }

  private func isGone(_ pid: pid_t) -> Bool {
    ProcessInspection.startTimeMicroseconds(of: pid) == nil
  }

  /// Starts `/bin/sh -c script`, as a group leader for an exec child or a session leader for a
  /// terminal child. The shell stays a child of the test, which reaps it.
  private func spawn(_ kind: ChildKind, _ script: String) throws -> Child {
    var attributes: posix_spawnattr_t?
    var actions: posix_spawn_file_actions_t?

    posix_spawnattr_init(&attributes)
    posix_spawn_file_actions_init(&actions)

    defer {
      posix_spawnattr_destroy(&attributes)
      posix_spawn_file_actions_destroy(&actions)
    }

    var flags = Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)

    switch kind {
    case .exec:
      posix_spawnattr_setpgroup(&attributes, 0)
      flags |= Int32(POSIX_SPAWN_SETPGROUP)

    case .terminal:
      flags |= Int32(POSIX_SPAWN_SETSID)
    }

    posix_spawnattr_setflags(&attributes, Int16(flags))

    for standard in Int32(0)...2 {
      posix_spawn_file_actions_addopen(&actions, standard, "/dev/null", O_RDWR, 0)
    }

    let words = ["/bin/sh", "-c", script]
    let argv = words.map { strdup($0) } + [nil]
    let envp = [strdup("PATH=/usr/bin:/bin"), nil]

    defer { for pointer in argv + envp { free(pointer) } }

    var pid: pid_t = 0
    let status = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp)

    XCTAssertEqual(status, 0, "sh did not start")

    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: pid))
    let child = Child(pid: pid, started: started, kind: kind)

    children.append(child)

    return child
  }

  // Every script ends by itself after two minutes, so a test that aborts leaks nothing for long.
  private static let running = "n=0; while [ $n -lt 120 ]; do sleep 1; n=$((n+1)); done"
  private static let stubborn =
    "trap '' TERM HUP; n=0; while [ $n -lt 120 ]; do sleep 1; n=$((n+1)); done"
  private static let holder = "sleep 120 & wait"

  /// A leader that starts a member in a group of its own, which ignores the hangup the way a
  /// `nohup` job does.
  private static let ignoringMember =
    #"perl -e 'if (!fork) { setpgrp(0, 0); $SIG{HUP} = "IGNORE"; exec "sleep", "120" } wait'"#

  /// Waits until the shell has started a process of its own, so the test acts on a real tree.
  private func waitForMember(of child: Child) {
    waitUntil("a process inside the child's \(child.kind)") { child.members().count >= 2 }
  }

  private func stop(_ pid: pid_t, wholeGroup: Bool = false) {
    if wholeGroup { killpg(pid, SIGSTOP) } else { kill(pid, SIGSTOP) }

    waitUntil("pid \(pid) to read as stopped") { ProcessInspection.isStopped(pid: pid) == true }
  }

  private struct Fixture {
    let process: Process
    let lines: Lines
    let guardPID: pid_t
  }

  /// Starts the stand-in with every child registered, and waits for its ready line. A child that
  /// carries an action, such as `skip`, is passed with it.
  private func startFixture(_ specs: [String], flags: [String] = []) throws -> Fixture {
    let off = ProcessInfo.processInfo.environment["UNITERM_TEST_GUARD_OFF"] != nil
    let process = Process()
    let output = Pipe()
    let lines = Lines()

    process.executableURL = Self.product("ChildGuardHostFixture")
    process.arguments =
      [Self.product("ChildGuardHelper").path, String(Self.grace)]
      + specs.map { off ? $0.split(separator: ":").prefix(3).joined(separator: ":") + ":skip" : $0 }
      + flags
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice

    output.fileHandleForReading.readabilityHandler = { handle in
      let data = handle.availableData

      if data.isEmpty { handle.readabilityHandler = nil } else { lines.feed(data) }
    }

    try process.run()
    fixtures.append(process)

    guard let ready = lines.wait(for: "ready", timeout: 30) else {
      XCTFail("the stand-in never said ready: \(lines.all)")

      throw CancellationError()
    }

    let guardPID = try XCTUnwrap(pid_t(ready.split(separator: " ").last ?? ""))

    recordGuard(guardPID)

    return Fixture(process: process, lines: lines, guardPID: guardPID)
  }

  private func recordGuard(_ pid: pid_t) {
    if let started = ProcessInspection.startTimeMicroseconds(of: pid) {
      guards.append((pid, started))
    }
  }

  private func killHost(_ fixture: Fixture) {
    kill(fixture.process.processIdentifier, SIGKILL)
    fixture.process.waitUntilExit()
  }

  /// The guard exits on its own once it has swept.
  private func assertGuardLeavesNothingBehind(_ fixture: Fixture) {
    waitUntil("the guard to exit") { isGone(fixture.guardPID) }
  }

  // MARK: Children end

  func testARunningExecDriverEndsWhenTheHostIsKilled() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the exec group to end") { isGone(child.pid) && child.members().isEmpty }
    assertGuardLeavesNothingBehind(fixture)
  }

  func testAnExecDriverThatIgnoresTermStillEndsWhenTheHostIsKilled() throws {
    let child = try spawn(.exec, Self.stubborn)

    waitForMember(of: child)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the stubborn exec group to end") { isGone(child.pid) && child.members().isEmpty }
    assertGuardLeavesNothingBehind(fixture)
  }

  func testAStoppedExecGroupEndsWhenTheHostIsKilled() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)
    stop(child.pid, wholeGroup: true)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the stopped exec group to end") { isGone(child.pid) && child.members().isEmpty }
    assertGuardLeavesNothingBehind(fixture)
  }

  func testAStoppedTerminalLeaderAndMembersThatTakeTheHangupEndWhenTheHostIsKilled() throws {
    let child = try spawn(.terminal, Self.holder)

    waitForMember(of: child)
    stop(child.pid)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the terminal session to end") { isGone(child.pid) && child.members().isEmpty }
    assertGuardLeavesNothingBehind(fixture)
  }

  /// A REPL's helper is a member of its terminal's session, and uniterm stops it with SIGSTOP. The
  /// session is registered through its leader, so the stopped member must end with it.
  func testAStoppedMemberOfATerminalSessionEndsWhenTheHostIsKilled() throws {
    let child = try spawn(.terminal, Self.holder)

    waitForMember(of: child)

    func sleeper() -> pid_t? {
      ProcessInspection.children(of: child.pid).first { ProcessInspection.name(of: $0) == "sleep" }
    }

    waitUntil("the session's sleep to run") { sleeper() != nil }

    let member = try XCTUnwrap(sleeper())

    stop(member)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the stopped member to end") { isGone(member) && child.members().isEmpty }
    assertGuardLeavesNothingBehind(fixture)
  }

  /// A member that ignores the hangup survives, as it does when the app quits in order. Only the
  /// leader's own group is forced to end. Catches a sweep that kills the whole session.
  func testAMemberThatIgnoresTheHangupSurvivesWhileTheLeaderEnds() throws {
    let child = try spawn(.terminal, Self.ignoringMember)

    func ignorer() -> pid_t? {
      ProcessInspection.children(of: child.pid).first { ProcessInspection.name(of: $0) == "sleep" }
    }

    waitUntil("the member to run") { ignorer() != nil }

    let member = try XCTUnwrap(ignorer())

    stop(child.pid)

    let fixture = try startFixture([child.spec])

    killHost(fixture)

    waitUntil("the stopped leader to end") { isGone(child.pid) }
    assertGuardLeavesNothingBehind(fixture)

    XCTAssertFalse(isGone(member), "a member that ignores the hangup was killed")
    XCTAssertEqual(getsid(member), child.pid, "the member is not in the leader's session")
  }

  func testEveryKindEndsInOneSweep() throws {
    let exec = try spawn(.exec, Self.running)
    let terminal = try spawn(.terminal, Self.holder)

    waitForMember(of: exec)
    waitForMember(of: terminal)
    stop(terminal.pid)

    let fixture = try startFixture([exec.spec, terminal.spec])

    killHost(fixture)

    waitUntil("both children to end") {
      isGone(exec.pid) && exec.members().isEmpty && isGone(terminal.pid)
        && terminal.members().isEmpty
    }

    assertGuardLeavesNothingBehind(fixture)
  }

  // MARK: Children stay

  /// With no registration the same run leaves the child alone. It is the control that shows the
  /// tests above fail without the guard.
  func testAChildThatWasNeverRegisteredOutlivesTheHost() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)

    let fixture = try startFixture(["\(child.spec):skip"])

    killHost(fixture)
    assertGuardLeavesNothingBehind(fixture)

    XCTAssertFalse(isGone(child.pid), "an unregistered child ended with the host")
  }

  func testAnOrderlyStandDownSignalsNothing() throws {
    let exec = try spawn(.exec, Self.stubborn)
    let terminal = try spawn(.terminal, Self.holder)

    waitForMember(of: exec)
    waitForMember(of: terminal)
    stop(terminal.pid)

    let fixture = try startFixture([exec.spec, terminal.spec], flags: ["--stand-down"])

    fixture.process.waitUntilExit()
    assertGuardLeavesNothingBehind(fixture)

    XCTAssertFalse(isGone(exec.pid), "a stand-down ended an exec child")
    XCTAssertFalse(isGone(terminal.pid), "a stand-down ended a terminal child")
    XCTAssertEqual(ProcessInspection.isStopped(pid: terminal.pid), true)
  }

  func testAChildThatWasUnregisteredOutlivesTheHost() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)

    let fixture = try startFixture(["\(child.spec):unregister"])

    killHost(fixture)
    assertGuardLeavesNothingBehind(fixture)

    XCTAssertFalse(isGone(child.pid), "an unregistered child ended with the host")
  }

  /// The registration names a leader that started earlier than the process holding the pid now.
  /// The pid was recycled, so the process holding it is not the registered child.
  func testARecycledLeaderIsNeverSignalled() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)

    let fixture = try startFixture(["exec:\(child.pid):\(child.started - 5_000_000)"])

    killHost(fixture)
    assertGuardLeavesNothingBehind(fixture)

    XCTAssertFalse(isGone(child.pid), "a recycled pid was signalled")
    XCTAssertGreaterThanOrEqual(child.members().count, 2)
  }

  // MARK: The guard

  func testTheGuardRunsInASessionOfItsOwn() throws {
    let child = try spawn(.exec, Self.running)
    let fixture = try startFixture([child.spec])
    let host = fixture.process.processIdentifier

    XCTAssertEqual(getsid(fixture.guardPID), fixture.guardPID)
    XCTAssertNotEqual(getsid(fixture.guardPID), getsid(host))
    XCTAssertNotEqual(getpgid(fixture.guardPID), getpgid(host))

    killHost(fixture)
    assertGuardLeavesNothingBehind(fixture)
  }

  func testAGuardThatDiesWhileTheHostLivesIsReplacedAndStillGuards() throws {
    let child = try spawn(.exec, Self.running)

    waitForMember(of: child)

    let fixture = try startFixture([child.spec])

    kill(fixture.guardPID, SIGKILL)

    guard let again = fixture.lines.wait(for: "respawned", timeout: 30) else {
      return XCTFail("the guard was not started again: \(fixture.lines.all)")
    }

    let replacement = try XCTUnwrap(pid_t(again.split(separator: " ").last ?? ""))

    recordGuard(replacement)

    XCTAssertNotEqual(replacement, fixture.guardPID)

    killHost(fixture)

    waitUntil("the exec group to end") { isGone(child.pid) && child.members().isEmpty }
    waitUntil("the replacement guard to exit") { isGone(replacement) }
  }

  // MARK: The client

  func testAClientWithNoGuardRunsUnguardedAndSaysSo() {
    let client = ChildGuardClient(location: HelperLocation(url: nil))

    XCTAssertFalse(client.isGuarding)
    XCTAssertNil(client.register(leader: 4242, startedMicroseconds: 1, kind: .exec))
  }

  /// The app calls `register` on its main queue. A guard that never reads its socket fills the
  /// socket's buffer, and a write then blocks. The calls must return at once all the same. Catches a
  /// client that writes under its lock on the caller's thread.
  func testRegisterNeverBlocksOnAGuardThatDoesNotRead() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "guard-deaf-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let script = directory.appendingPathComponent("deaf-guard")

    try "#!/bin/sh\nexec sleep 120\n".write(to: script, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(script.path, 0o755), 0)

    let client = ChildGuardClient(location: HelperLocation(url: script))

    waitUntil("the deaf guard to start") { client.helperPID != nil }

    let helper = try XCTUnwrap(client.helperPID)
    let helperStarted = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: helper))

    defer {
      _ = ProcessInspection.signal(SIGKILL, pid: helper, startedMicroseconds: helperStarted)
    }

    let begun = ContinuousClock.now

    for index in 0..<20_000 {
      _ = client.register(leader: 99_000, startedMicroseconds: 1 + index, kind: .exec)
    }

    XCTAssertLessThan(ContinuousClock.now - begun, .seconds(1), "register waited on the guard")

    client.standDown()
  }

  func testAClientNeverRegistersTheAppsOwnGroupOrSessionOrInit() {
    XCTAssertFalse(ChildGuardClient.mayGuard(leader: getpgrp(), kind: .exec))
    XCTAssertFalse(ChildGuardClient.mayGuard(leader: getsid(0), kind: .terminal))
    XCTAssertFalse(ChildGuardClient.mayGuard(leader: 1, kind: .exec))
    XCTAssertFalse(ChildGuardClient.mayGuard(leader: 0, kind: .terminal))
    XCTAssertTrue(ChildGuardClient.mayGuard(leader: getpid() + 1, kind: .exec))
  }
}
