import AppKit
import DirectoryTestSupport
import ProcessInspection
import ProcessTestSupport
import TerminalTestSupport
import Theme
import XCTest

@testable import TerminalSurface

/// Runs a real zsh through the session protocol, inside a window that is never shown.
///
/// These tests start real shells, so each costs about a second. A mock cannot prove what they
/// prove: that libghostty injects shell integration, that the integration's OSC 7 and OSC 133
/// reach the protocol, and that the running-state query follows the prompt.
@MainActor
final class TerminalSessionIntegrationTests: XCTestCase {
  private var sandbox: URL!
  private var resources: URL!
  private var helper: URL!
  private var engine: GhosttyTerminalEngine!

  /// The sessions' clipboard. It is private to the test, so another program's copy during a run
  /// cannot change what a test reads, and no test touches the user's clipboard.
  private var pasteboard: NSPasteboard!
  private var window: NSWindow!
  private var sessions: [any TerminalSession] = []
  private var baselineChildren: Set<pid_t> = []

  /// Folders whose permissions a test changed, restored in tearDown so the sandbox can be removed.
  private var restrictedFolders: [URL] = []

  override func setUp() async throws {
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-session-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "home"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "work"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "fallback-home"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appending(path: "home/.zshrc"))

    resources = TestTerminal.resources
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: resources.appending(path: "shell-integration").path),
      "run `make build` so Ghostty's resources exist")

    helper = TestTerminal.helper
    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: helper.appending(path: "ghostty").path),
      "uniterm's ghostty helper is missing or not executable")

    // The shell must not read the developer's dotfiles, which may prompt for an ssh passphrase.
    // The engine's base points ZDOTDIR at the sandbox and turns off the ssh agent and askpass.
    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config"), home: sandbox.appending(path: "home"),
      pasteboard: pasteboard)

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    baselineChildren = Set(children(of: getpid()))
  }

  override func tearDown() async throws {
    // A program a test starts can outlive its session. Everything the test process started since
    // setUp is ended, children first, so no test leaves an orphan.
    //
    // The tree is recorded before close(). libghostty reaps `login` when its session closes, and
    // its pid is then free. A signal goes only to a process that still has the recorded start time.
    let started = Set(children(of: getpid())).subtracting(baselineChildren)
    let stragglers = started.flatMap { recordTree(of: $0) }

    // A test that failed after it stopped a session leaves `login` stopped, and a stopped `login`
    // never acts on the hangup that close() sends. Nothing stays stopped past this point.
    continueTree(stragglers)

    for session in sessions {
      session.close()
    }
    sessions = []

    for folder in restrictedFolders {
      chmod(folder.path, 0o755)
    }
    restrictedFolders = []

    endTree(stragglers)
    engine = nil
    pasteboard.releaseGlobally()
    window.close()
    try? FileManager.default.removeItem(at: sandbox)
  }

  private func startShell(
    policy: TerminalClipboardPolicy = .interactive, replay: String? = nil,
    restoring: TerminalScrollback? = nil, environment: [String: String] = [:],
    in target: NSWindow? = nil
  ) throws -> any TerminalSession {
    let launch = TerminalLaunch.loginShell(
      workingDirectory: .testing(sandbox.appending(path: "work").path),
      fallbackDirectory: .testing(sandbox.appending(path: "fallback-home").path),
      environment: ["HOME": sandbox.appending(path: "home").path].merging(environment) { $1 },
      replay: restoring ?? replay.map { TerminalScrollback(text: $0) })
    let area = TerminalArea(filling: (target ?? window).contentView!)

    return host(
      try engine.makeSession(launch: launch, clipboardPolicy: policy, area: area), in: target)
  }

  /// The home that uniterm passes with a launch. It differs from the process's `HOME`, so a test
  /// can tell uniterm's home from the app's own.
  private var passedHome: URL {
    sandbox.appending(path: "fallback-home", directoryHint: .isDirectory)
  }

  private func startProgram(
    _ words: [String], in start: URL? = nil
  ) throws -> any TerminalSession {
    let launch = TerminalLaunch.program(
      words, workingDirectory: .testing((start ?? sandbox.appending(path: "work")).path),
      fallbackDirectory: .testing(passedHome.path))
    let area = TerminalArea(filling: window.contentView!)

    return host(
      try engine.makeSession(launch: launch, clipboardPolicy: .interactive, area: area))
  }

  private func host(
    _ session: any TerminalSession, in target: NSWindow? = nil
  ) -> any TerminalSession {
    sessions.append(session)

    let target = target ?? window!

    session.view.frame = target.contentView!.bounds
    target.contentView!.addSubview(session.view)
    session.setFocused(true)
    return session
  }

  private func waitUntil(
    _ description: String, timeout: Duration = .seconds(20), _ condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout

    while !condition() {
      if ContinuousClock.now > deadline {
        XCTFail(
          "timed out waiting for \(description). Screen:\n\(sessions.last.map(screen) ?? "")\n"
            + "Processes under the test:\n\(processesUnderTest())")
        throw CancellationError()
      }

      try await Task.sleep(for: .milliseconds(25))
    }
  }

  /// The processes under the test process, as `ps` lists them, with the machine's load averages.
  ///
  /// A session's child is `login`, which is setuid root, so this process cannot read its state. `ps`
  /// can. A `login` with no child stalled before it started the program. A child that is still the
  /// shell stalled in the shell. A program that is running wrote its output, so a missing screen
  /// then points at the terminal.
  private func processesUnderTest() -> String {
    let ps = Process()
    let output = Pipe()

    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "pid,ppid,stat,wchan,time,etime,command"]
    ps.standardOutput = output
    ps.standardError = FileHandle.nullDevice

    do {
      try ps.run()
    } catch {
      return "ps could not start: \(error)"
    }

    let listing = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()

    let rows = listing.split(separator: "\n").dropFirst().compactMap {
      line -> (pid: pid_t, parent: pid_t, line: Substring)? in
      let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)

      guard fields.count == 3, let pid = pid_t(fields[0]), let parent = pid_t(fields[1]) else {
        return nil
      }

      return (pid, parent, line)
    }

    var tree: Set<pid_t> = [getpid()]
    var size = 0

    while size != tree.count {
      size = tree.count
      tree.formUnion(rows.filter { tree.contains($0.parent) }.map(\.pid))
    }

    tree.subtract([getpid(), ps.processIdentifier])

    var loads = [Double](repeating: 0, count: 3)
    getloadavg(&loads, 3)

    let header = "load averages \(loads), pid ppid stat wchan time etime command"

    return ([header] + rows.filter { tree.contains($0.pid) }.map { String($0.line) })
      .joined(separator: "\n")
  }

  /// `send(text:)` pastes, and a shell does not run a pasted newline. Enter is a real key event.
  private func press(
    _ session: any TerminalSession, keyCode: UInt16, characters: String,
    modifiers: NSEvent.ModifierFlags = []
  ) throws {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))

      if type == .keyDown {
        session.view.keyDown(with: event)
      } else {
        session.view.keyUp(with: event)
      }
    }
  }

  private func run(_ command: String, in session: any TerminalSession) throws {
    session.send(text: command)
    try press(session, keyCode: 0x24, characters: "\r")
  }

  private func screen(_ session: any TerminalSession) -> String {
    session.view.accessibilityValue() as? String ?? ""
  }

  /// Catches shell integration that never reaches the protocol, and a running-state query that
  /// does not follow the prompt. The shell reports its directory with OSC 7, which starts at the
  /// first prompt. The query is false there, true while vim runs, and false again after vim quits.
  func testRunningStateFollowsThePromptAndVim() async throws {
    let session = try startShell()
    var directories: [String] = []
    session.onEvent = { event in
      if case .workingDirectoryChanged(let path?) = event { directories.append(path) }
    }

    try await waitUntil("the first prompt's working directory") { !directories.isEmpty }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let expected = sandbox.appending(path: "work").resolvingSymlinksInPath().path
    XCTAssertEqual(URL(fileURLWithPath: directories[0]).resolvingSymlinksInPath().path, expected)

    try run("vim -u NONE -N", in: session)
    try await waitUntil("vim's screen") {
      let text = self.screen(session)
      return text.contains("VIM - Vi IMproved")
        || text.split(separator: "\n").filter { $0.hasPrefix("~") }.count >= 3
    }

    try await Task.sleep(for: .milliseconds(500))
    XCTAssertTrue(session.isRunningSomething, "vim is up and the query says idle")

    try press(session, keyCode: 0x35, characters: "\u{1B}")
    try press(session, keyCode: 0x29, characters: ":", modifiers: .shift)
    try press(session, keyCode: 0x0C, characters: "q")
    try press(session, keyCode: 0x12, characters: "!", modifiers: .shift)
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the prompt after vim") { !session.isRunningSomething }
  }

  /// Catches OSC 133 marks that never arrive. The shell reports a finished command's exit status,
  /// and the working directory follows `cd`.
  func testCommandFinishedAndDirectoryChangeReachTheProtocol() async throws {
    let session = try startShell()
    var finished: [Int?] = []
    var directories: [String] = []
    session.onEvent = { event in
      switch event {
      case .commandFinished(let code, _): finished.append(code)
      case .workingDirectoryChanged(let path?): directories.append(path)
      default: break
      }
    }

    try await waitUntil("an idle prompt") { !session.isRunningSomething && !directories.isEmpty }

    try run("false", in: session)
    try await waitUntil("the exit status of false") { finished.contains(1) }

    try run("true", in: session)
    try await waitUntil("the exit status of true") { finished.contains(0) }

    let target = sandbox.appending(path: "home").resolvingSymlinksInPath().path
    try run("cd \(target)", in: session)
    try await waitUntil("OSC 7 after cd") {
      directories.contains { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == target }
    }
  }

  /// Catches a missing terminfo or a TERM other than xterm-ghostty. Also checks that the `ssh`
  /// wrapper from the `ssh-env` feature exists, and that a program started by ssh sees
  /// TERM=xterm-256color. The probe uses ssh's ProxyCommand, which runs locally with ssh's own
  /// environment, so no remote host is needed. A real host without the terminfo entry is not
  /// reachable from here.
  ///
  /// Ghostty's wrapper runs `$GHOSTTY_BIN_DIR/ghostty +ssh`, so this also catches a shell whose
  /// `GHOSTTY_BIN_DIR` is not uniterm's helper, whose `PATH` gained uniterm's executable directory,
  /// and a helper that stops forwarding the terminal variables. `ssh -G` prints the options the
  /// helper added without connecting.
  func testTermTerminfoAndSshFallback() async throws {
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(
      "echo \"T:$TERM:\"; infocmp xterm-ghostty >/dev/null && echo \"I:$((6*7)):\"", in: session)
    try await waitUntil("TERM and infocmp output") {
      let text = self.screen(session)
      return text.contains("T:xterm-ghostty:") && text.contains("I:42:")
    }

    try run("whence -w ssh", in: session)
    try await waitUntil("the ssh wrapper") { self.screen(session).contains("ssh: function") }

    try run(
      "ssh -F /dev/null -o BatchMode=yes -o ProxyCommand='echo \"PT:$TERM:\" >&2; exit 1' nowhere",
      in: session)
    try await waitUntil("the TERM that ssh passes on") {
      self.screen(session).contains("PT:xterm-256color:")
    }

    try run(
      "ssh -F /dev/null -G nowhere | grep -c '^sendenv TERM_PROGRAM' | sed 's/^/SE:/'", in: session)
    try await waitUntil("the forwarded variables") { self.screen(session).contains("SE:2") }

    let executableDirectory = Bundle.main.executableURL!.deletingLastPathComponent().path
    try run(
      #"[ "$GHOSTTY_BIN_DIR" = '\#(helper.path)' ] && echo "BD:$((6*7)):"; "#
        + #"case ":$PATH:" in *':\#(executableDirectory):'*) ;; *) echo "PA:$((5*5)):" ;; esac"#,
      in: session)
    try await waitUntil("the helper and PATH checks") {
      let text = self.screen(session)
      return text.contains("BD:42:") && text.contains("PA:25:")
    }
  }

  /// An engine whose pane command folder holds a `uniterm` that reports the `UNITERM_SOCKET` it
  /// ran with, and whose panes name `address`.
  private func useEngineWithCommand(
    shell: String = "/bin/zsh", address: String = "/test/uniterm.sock", name: String
  ) throws {
    let folder = try TestTerminal.makePaneCommandFolder(in: sandbox.appending(path: name))

    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config-\(name)"),
      home: sandbox.appending(path: "home"), shell: shell, paneCommandDirectory: folder,
      scriptAddress: address, pasteboard: pasteboard)
  }

  /// Catches a tab whose shell cannot find `uniterm`, and one whose `UNITERM_SOCKET` is missing.
  /// A login zsh finds the command through the pane command folder, and the command sees the
  /// address its pane was given.
  func testAZshTabRunsUnitermFromThePaneCommandFolder() async throws {
    try useEngineWithCommand(name: "zsh-plain")

    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run("uniterm", in: session)
    try await waitUntil("the command's output") {
      self.screen(session).contains("PC:42:/test/uniterm.sock")
    }
  }

  /// Catches a pane command folder lost to a startup file that sets `PATH` outright. Only the
  /// shell integration, which appends the folder again after the startup files, keeps the command
  /// found. A libghostty bump that changes the integration fails here.
  func testAZshTabWhoseStartupFileSetsPathOutrightStillRunsUniterm() async throws {
    try Data("export PATH=/usr/bin:/bin\n".utf8).write(to: sandbox.appending(path: "home/.zshrc"))
    try useEngineWithCommand(name: "zsh-outright")

    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(#"echo "PA:$((6*7)):$PATH""#, in: session)
    try await waitUntil("the PATH report") { self.screen(session).contains("PA:42:/usr/bin:/bin") }

    try run("uniterm", in: session)
    try await waitUntil("the command's output") {
      self.screen(session).contains("PC:42:/test/uniterm.sock")
    }
  }

  /// Catches a shell with no integration that loses the command. macOS's bash is version 3.2,
  /// which Ghostty's integration does not reach, so only the launch's `PATH` carries the folder.
  func testABashTabRunsUnitermFromThePaneCommandFolder() async throws {
    try useEngineWithCommand(shell: "/bin/bash", name: "bash")

    // With no integration the shell never reports a prompt, so there is no idle state to wait for.
    // The terminal holds the typed line until bash reads it.
    let session = try startShell()

    try run("uniterm", in: session)
    try await waitUntil("the command's output") {
      self.screen(session).contains("PC:42:/test/uniterm.sock")
    }
  }

  /// Catches a program launched directly, with no shell of uniterm's own around it, that cannot
  /// find the command. Such a launch gets only the launch's `PATH`.
  func testAProgramLaunchFindsUnitermInThePaneCommandFolder() async throws {
    try useEngineWithCommand(name: "program")

    let session = try startProgram(["uniterm"])
    try await waitUntil("the command's output") {
      self.screen(session).contains("PC:42:/test/uniterm.sock")
    }
  }

  /// Catches a resize that never reaches the shell. The shell's own `stty size` reports the grid.
  ///
  /// libghostty applies a resize to the pty 25 ms later, so a command typed right after the resize
  /// can still see the old size. The script waits for the SIGWINCH that the kernel sends once the
  /// size changes, and only then asks.
  func testShellSeesTheNewSize() async throws {
    let script = sandbox.appending(path: "winch-\(getpid()).sh")
    try """
    trap 'stty size | sed "s/^/S:/;s/ /x/"; kill "$pid"; exit' WINCH
    sleep 30 &
    pid=$!
    printf 'W:%s\\n' ready
    wait "$pid"
    """.write(to: script, atomically: true, encoding: .utf8)

    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let before = session.gridSize
    XCTAssertGreaterThan(before.columns, 20)

    try run("sh '\(script.path)'", in: session)
    try await waitUntil("the size watcher") { self.screen(session).contains("W:ready") }

    session.resize(to: CGSize(width: 400, height: 200))

    let after = session.gridSize
    XCTAssertLessThan(after.columns, before.columns)
    XCTAssertLessThan(after.rows, before.rows)

    let expected = "S:\(after.rows)x\(after.columns)"
    try await waitUntil("stty to report \(expected)") { self.screen(session).contains(expected) }
  }

  // MARK: Scrollback

  /// Catches a capture that reads only the visible rows. Output scrolls well past the screen, and
  /// the capture still holds its first line.
  func testScrollbackTextHoldsOutputThatScrolledOffTheScreen() async throws {
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(#"for i in $(seq 1 200); do echo "SB:$i:"; done"#, in: session)
    try await waitUntil("the last line") { self.screen(session).contains("SB:200:") }

    XCTAssertFalse(screen(session).contains("SB:1:\n"), "the first line is still on screen")

    let text = try XCTUnwrap(session.scrollbackText())
    XCTAssertTrue(text.contains("SB:1:\n"), "the capture lost the scrolled-off lines")
    XCTAssertTrue(text.contains("SB:200:\n"))
  }

  /// Catches a replay that loses shell integration, shows its text after the prompt, or leaks its
  /// variables and file. The shell reports its directory with OSC 7, which only integration does.
  /// The saved lines sit above the first prompt. The shell is a login shell, sees none of the
  /// launcher's variables, and the file is gone.
  func testAReplayShowsAboveThePromptAndKeepsShellIntegration() async throws {
    var directories: [String] = []
    let session = try startShell(replay: "EARLIER-ONE\nEARLIER-TWO\n")
    session.onEvent = { event in
      if case .workingDirectoryChanged(let path?) = event { directories.append(path) }
    }

    try await waitUntil("the first prompt's working directory") { !directories.isEmpty }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let lines = screen(session).split(separator: "\n", omittingEmptySubsequences: false)
    let saved = try XCTUnwrap(lines.firstIndex { $0.contains("EARLIER-TWO") }, "\(lines)")
    let prompt = try XCTUnwrap(lines.lastIndex { $0.contains("%") }, "\(lines)")
    XCTAssertEqual(lines.firstIndex { $0.contains("EARLIER-ONE") }, saved - 1)
    XCTAssertLessThan(saved, prompt)

    try run(
      #"echo "V:${UNITERM_REPLAY_FILE-unset}:${UNITERM_REPLAY_SHELL-unset}:$0:""#, in: session)
    try await waitUntil("the shell's report") {
      self.screen(session).contains("V:unset:unset:-zsh:")
    }

    let left = try FileManager.default.contentsOfDirectory(atPath: engine.replayDirectory.path)
    XCTAssertFalse(left.contains { $0.hasPrefix("replay-") }, "the replay file was kept: \(left)")
  }

  /// Catches a shell that starts without its saved output and tells nobody. A plain file sits where
  /// the replay folder goes, so the replay file cannot be written. The tab still opens, and the
  /// session hands the output back for its owner to keep.
  ///
  /// Cost: only a real engine writes the replay file, so only it shows what a failed write leaves.
  func testAReplayThatCannotBeWrittenIsHandedBackAndTheShellStillStarts() async throws {
    let folder = engine.replayDirectory

    try FileManager.default.createDirectory(
      at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: folder)
    try Data("in the way".utf8).write(to: URL(fileURLWithPath: folder.path))

    let session = try startShell(replay: "EARLIER-OUTPUT\n")

    XCTAssertEqual(session.undeliveredReplay?.text, "EARLIER-OUTPUT\n")

    try await waitUntil("an idle prompt") {
      !session.isRunningSomething && self.screen(session).contains("%")
    }

    XCTAssertFalse(screen(session).contains("EARLIER-OUTPUT"))

    let shown = try startShell()

    XCTAssertNil(shown.undeliveredReplay, "a launch with no replay handed one back")
  }

  /// Catches a quit right after a launch that loses the saved output. The launcher has not printed it
  /// yet, so the screen holds nothing. A start-up file of the launcher waits on a pipe, which stands
  /// in for a slow start.
  func testOutputStillBeingReplayedIsStillTheScrollback() async throws {
    let gate = sandbox.appending(path: "gate")
    XCTAssertEqual(mkfifo(gate.path, 0o600), 0)

    let wait = sandbox.appending(path: "wait.sh")
    try Data("unset BASH_ENV\nread -r _ < '\(gate.path)'\n".utf8).write(to: wait)

    let replay = TerminalScrollback(
      text: "% false\nEARLIER\n",
      commands: [
        TerminalSavedCommand(
          prompt: 0, input: [2], output: 8, end: 16, exitCode: 3, nanoseconds: 1, line: "false")
      ])
    let session = try startShell(restoring: replay, environment: ["BASH_ENV": wait.path])

    // A quit and a tab close read the commands too.
    XCTAssertEqual(session.scrollbackWithCommands(), replay)
    XCTAssertEqual(session.scrollbackText(), replay.text)

    DispatchQueue.global().async {
      let writer = FileHandle(forWritingAtPath: gate.path)
      try? writer?.write(contentsOf: Data("go\n".utf8))
      try? writer?.close()
    }

    // Once the replay is shown, the scrollback is the terminal's own text again.
    try await waitUntil("the replay and a prompt") {
      self.screen(session).contains("EARLIER") && !session.isRunningSomething
    }
    try run("echo AFTERWARDS", in: session)
    try await waitUntil("the command's output") {
      session.scrollbackText()?.contains("\nAFTERWARDS\n") == true
    }
  }

  /// Catches an engine that runs any shell but the one it was given: for a new shell, for a
  /// replay, or for a new shell after a palette change rebuilt its config. The given shell is a
  /// script no developer has as a login shell, so the test cannot pass on the developer's own
  /// shell.
  func testEveryShellRunsTheGivenShellForNewTabsReplaysAndAfterAPaletteChange() async throws {
    let (shell, noted) = try makeNotingShell()

    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config-given"),
      home: sandbox.appending(path: "home"), shell: shell.path, pasteboard: pasteboard)

    _ = try startShell()
    try await waitUntil("the given shell in a new tab") { noted().count == 1 }

    let replay = try startShell(replay: "EARLIER-GIVEN\n")
    try await waitUntil("the given shell in a replay") { noted().count == 2 }
    try await waitUntil("the replayed text") { self.screen(replay).contains("EARLIER-GIVEN") }

    try engine.apply(palette: .mocha)
    _ = try startShell()
    try await waitUntil("the given shell after a palette change") { noted().count == 3 }

    XCTAssertEqual(noted(), Array(repeating: shell.path, count: 3))
  }

  /// Catches an engine given no shell that picks from the process or from its unfiltered base. The
  /// base says uniterm was started from a terminal whose `SHELL` is the noting script. It also
  /// holds `GHOSTTY_MAC_LAUNCH_SOURCE=app`, which the scrub list removes. Read from the unfiltered
  /// base, that variable would mark a desktop start and pick the passwd shell. Read from the
  /// process, the developer's own `SHELL` would win.
  func testWithNoShellGivenTheEnginePicksFromItsFilteredBase() async throws {
    try XCTSkipIf(getppid() == 1, "a test process started by launchd always takes the passwd shell")

    let (shell, noted) = try makeNotingShell()
    var base = try TestTerminal.shellBase(home: sandbox.appending(path: "home"))
    base["TERM_PROGRAM"] = "uniterm-test-terminal"
    base["SHELL"] = shell.path
    base["GHOSTTY_MAC_LAUNCH_SOURCE"] = "app"

    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config-picked"),
      home: sandbox.appending(path: "home"), base: base, shell: nil, pasteboard: pasteboard)

    _ = try startShell()
    try await waitUntil("the base's shell in a new tab") { noted().count == 1 }

    XCTAssertEqual(noted(), [shell.path])
  }

  /// Writes a shell that notes its own path in a file and then waits, and returns it with a
  /// reader of the paths noted so far. The kernel runs a `#!` script with its path as `$0`, so the
  /// login name libghostty gives it does not show.
  private func makeNotingShell() throws -> (shell: URL, noted: () -> [String]) {
    let runs = sandbox.appending(path: "shell-runs")
    let shell = sandbox.appending(path: "bin/noting-shell")
    try FileManager.default.createDirectory(
      at: shell.deletingLastPathComponent(), withIntermediateDirectories: true)
    try """
    #!/bin/sh
    printf '%s\\n' "$0" >> '\(runs.path)'
    exec /bin/sh -c 'read x'

    """.write(to: shell, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(shell.path, 0o755), 0)

    let noted = {
      ((try? String(contentsOf: runs, encoding: .utf8)) ?? "").split(separator: "\n").map(
        String.init)
    }

    return (shell, noted)
  }

  /// Catches a pane that stays open after its shell ends.
  func testShellExitEmitsExited() async throws {
    let session = try startShell()
    var exited = false
    session.onEvent = { event in
      if case .exited = event { exited = true }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run("exit", in: session)
    try await waitUntil("the exit event") { exited }
    XCTAssertTrue(session.hasExited)
  }

  /// Catches font zoom that does not reach the surface. A bigger font fits fewer columns, and
  /// reset brings the grid back.
  func testFontZoomChangesTheGridAndResets() async throws {
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }
    let original = session.gridSize

    session.perform(.increaseFontSize)
    session.perform(.increaseFontSize)
    XCTAssertLessThan(session.gridSize.columns, original.columns)

    session.perform(.decreaseFontSize)
    session.perform(.decreaseFontSize)
    session.perform(.decreaseFontSize)
    XCTAssertGreaterThan(session.gridSize.columns, original.columns)

    session.perform(.resetFontSize)
    XCTAssertEqual(session.gridSize, original)
  }

  /// Catches copy, paste, and select all that do not work through the protocol.
  func testCopyPasteAndSelectAll() async throws {
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run("echo \"K:$((40+2)):\"", in: session)
    try await waitUntil("the marker") { self.screen(session).contains("K:42:") }

    pasteboard.clearContents()
    session.perform(.selectAll)
    session.perform(.copy)
    try await waitUntil("the copied text") {
      pasteboard.string(forType: .string)?.contains("K:42:") == true
    }

    pasteboard.clearContents()
    pasteboard.setString("echo \"P:$((6*7)):\"", forType: .string)
    session.perform(.paste)
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the pasted command's output") { self.screen(session).contains("P:42:") }
  }

  /// Catches OSC 9 and OSC 777 notifications that do not reach the protocol.
  func testNotificationsReachTheProtocol() async throws {
    let session = try startShell()
    var notes: [String] = []
    session.onEvent = { event in
      if case .notification(let title, let body) = event { notes.append("\(title)|\(body)") }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run("printf '\\033]9;nine-body\\a'", in: session)
    try await waitUntil("the OSC 9 notification") { !notes.isEmpty }

    try run("printf '\\033]777;notify;sevens-title;sevens-body\\a'", in: session)
    try await waitUntil("the OSC 777 notification") { notes.count >= 2 }

    XCTAssertTrue(notes.contains("|nine-body"), "got \(notes)")
    XCTAssertTrue(notes.contains("sevens-title|sevens-body"))
  }

  /// What a flood of `count` notifications left behind: the ones that reached the protocol, and the
  /// count of the ones libghostty dropped.
  private final class Tally {
    var notes: [String] = []
    var dropped = 0

    func take(_ event: TerminalEvent) {
      switch event {
      case .notification(let title, let body): notes.append("\(title)|\(body)")
      case .notificationsDropped(let count): dropped += count
      default: break
      }
    }
  }

  /// Floods `count` notifications, then prints `FLOOD:42:`. The marker is computed, so the typed
  /// command line never shows it.
  private static func flood(_ count: Int) -> String {
    "repeat \(count) printf '\\033]9;same\\a'; echo \"FLOOD:$((40+2)):\""
  }

  private static let floodDone = "FLOOD:42:"

  /// Catches libghostty's own limit coming back, which drops a repeat of the same text within five
  /// seconds with no record. The bar coalesces a repeat that is still on it. The history keeps
  /// both.
  func testTheSameNotificationTwiceReachesTheProtocolTwice() async throws {
    let session = try startShell()
    let tally = Tally()
    session.onEvent = { tally.take($0) }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run("printf '\\033]9;same\\a'; printf '\\033]9;same\\a'", in: session)
    try await waitUntil("both notifications") { tally.notes.count == 2 }

    XCTAssertEqual(tally.notes, ["|same", "|same"])
  }

  /// Catches a flood that reaches the protocol whole, and a drop that nothing counts. Every
  /// notification either arrives or is in a drop count. The count arrives once the terminal goes
  /// quiet, with no further notification to carry it.
  func testAFloodIsBoundedAndEveryDropIsCounted() async throws {
    let session = try startShell()
    let tally = Tally()
    session.onEvent = { tally.take($0) }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(Self.flood(300), in: session)
    try await waitUntil("the flood to end") { self.screen(session).contains(Self.floodDone) }
    try await waitUntil("the drop count") { tally.notes.count + tally.dropped == 300 }

    XCTAssertGreaterThan(tally.dropped, 0, "nothing was bounded")
    XCTAssertGreaterThan(tally.notes.count, 0, "everything was dropped")
    XCTAssertLessThanOrEqual(tally.notes.count, 24, "the bound let \(tally.notes.count) through")
  }

  /// Catches one terminal's flood that drops or delays another terminal's one-off notification.
  /// libghostty's old limit was shared by every terminal.
  func testAFloodInOneTerminalNeverDropsAnotherTerminalsNotification() async throws {
    let noisy = try startShell()
    let quiet = try startShell()
    let noisyTally = Tally()
    let quietTally = Tally()
    noisy.onEvent = { noisyTally.take($0) }
    quiet.onEvent = { quietTally.take($0) }
    try await waitUntil("an idle prompt") { !noisy.isRunningSomething && !quiet.isRunningSomething }

    try run(Self.flood(300), in: noisy)
    try run("printf '\\033]9;one-off\\a'", in: quiet)
    try await waitUntil("the one-off notification") { quietTally.notes == ["|one-off"] }

    XCTAssertEqual(quietTally.dropped, 0)
  }

  /// Catches the same loss across windows. A terminal in one window floods while a terminal in
  /// another window sends one notification. libghostty's old limit was shared by every terminal
  /// of the app, whatever window it sat in.
  func testAFloodInOneWindowNeverDropsAnotherWindowsNotification() async throws {
    let other = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in other.close() }

    let noisy = try startShell()
    let quiet = try startShell(in: other)
    let noisyTally = Tally()
    let quietTally = Tally()
    noisy.onEvent = { noisyTally.take($0) }
    quiet.onEvent = { quietTally.take($0) }
    try await waitUntil("an idle prompt") { !noisy.isRunningSomething && !quiet.isRunningSomething }

    try run(Self.flood(300), in: noisy)
    try run("printf '\\033]9;one-off\\a'", in: quiet)
    try await waitUntil("the one-off notification") { quietTally.notes == ["|one-off"] }

    XCTAssertEqual(quietTally.dropped, 0)
  }

  /// Catches a close that loses the count of a terminal flooding until it closes. The count is
  /// taken before the surface leaves libghostty's list and before the handler is cleared. Every
  /// notification arrived or is counted, whenever the report fires.
  func testAClosingFloodingTerminalReportsItsWholeCount() async throws {
    let session = try startShell()
    let tally = Tally()
    session.onEvent = { tally.take($0) }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(Self.flood(300), in: session)
    try await waitUntil("the flood to end") { self.screen(session).contains(Self.floodDone) }

    session.close()
    sessions.removeAll { $0 === session }

    XCTAssertEqual(tally.notes.count + tally.dropped, 300)
  }

  /// Catches a quit that loses a flooding terminal's count. A quit closes no terminal view, so the
  /// count is pulled while the session stays open. A later close reports nothing already reported.
  func testAQuitPullReportsTheWholeCountOnceAndKeepsTheSessionOpen() async throws {
    let session = try startShell()
    let tally = Tally()
    session.onEvent = { tally.take($0) }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try run(Self.flood(300), in: session)
    try await waitUntil("the flood to end") { self.screen(session).contains(Self.floodDone) }

    session.reportNotificationDrops()

    XCTAssertEqual(tally.notes.count + tally.dropped, 300)

    let reported = tally.dropped

    session.reportNotificationDrops()
    session.close()
    sessions.removeAll { $0 === session }

    XCTAssertEqual(tally.dropped, reported)
  }

  /// Catches an OSC 52 clipboard read that is answered before the user decides. The request waits.
  /// While it waits, the program receives nothing. An allowed request then sends the clipboard, and
  /// a denied one sends none of it.
  func testClipboardReadIsNeverAnsweredWithoutConfirmation() async throws {
    pasteboard.clearContents()
    pasteboard.setString("SECRET-CB", forType: .string)
    let encoded = Data("SECRET-CB".utf8).base64EncodedString()

    let session = try startShell()
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    // The shell reads the terminal's reply itself, so the output shows what the program received.
    let ask =
      "printf '\\033]52;c;?\\a'; IFS= read -rs -t 8 -d $'\\\\' reply; echo \"G:${reply#*;c;}:\""

    try run(ask, in: session)
    try await waitUntil("the clipboard request") { !requests.isEmpty }
    XCTAssertEqual(requests[0].kind, .read)

    try await Task.sleep(for: .seconds(1))
    XCTAssertTrue(session.isRunningSomething, "the program got its answer before confirmation")
    XCTAssertFalse(screen(session).contains(encoded), "the clipboard was sent before confirmation")

    requests[0].resolve(allow: false)
    try await waitUntil("the read to finish after a denial") { !session.isRunningSomething }
    XCTAssertFalse(screen(session).contains(encoded), "a denied read still sent the clipboard")

    try run(ask, in: session)
    try await waitUntil("the second request") { requests.count == 2 }
    requests[1].resolve(allow: true)
    try await waitUntil("the clipboard after confirmation") {
      self.screen(session).contains(encoded)
    }
  }

  /// Catches a Kitty clipboard read that is answered, or that asks the user, instead of being
  /// denied. Both a read for text and a read for the type names alone must get an `EPERM` status.
  /// The second kind reaches no confirm callback, so it proves the denial in the read callback.
  func testKittyClipboardReadsAreDenied() async throws {
    pasteboard.clearContents()
    pasteboard.setString("SECRET-KITTY", forType: .string)
    let encoded = Data("SECRET-KITTY".utf8).base64EncodedString()

    let session = try startShell()
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    // The payload names the MIME types, base64 encoded: "text/plain", then "." for the type names.
    let reads = [("T", "dGV4dC9wbGFpbg=="), ("L", "Lg==")]
    for (marker, payload) in reads {
      try run(
        "printf '\\033]5522;type=read;\(payload)\\a'; IFS= read -rs -t 8 -d $'\\a' reply; "
          + "echo \"\(marker):${reply#*status=}:\"", in: session)
      try await waitUntil("the \(marker) reply") {
        self.screen(session).contains("\(marker):EPERM:")
      }
    }

    XCTAssertTrue(requests.isEmpty, "a Kitty read asked the user")
    XCTAssertFalse(screen(session).contains(encoded), "a Kitty read received the clipboard")
  }

  /// Catches an OSC 52 write that asks the user, or that stops landing, now that `clipboard-write`
  /// is `ask`. It also catches a Kitty write that reaches the pasteboard instead of an `EPERM`.
  func testOSC52WritesLandAndKittyWritesAreDenied() async throws {
    pasteboard.clearContents()

    let session = try startShell()
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let osc52 = Data("WROTE-52".utf8).base64EncodedString()
    try run("printf '\\033]52;c;\(osc52)\\a'", in: session)
    try await waitUntil("the OSC 52 write") {
      pasteboard.string(forType: .string) == "WROTE-52"
    }

    // A Kitty write is a begin packet, a data packet for each MIME type, and an empty commit.
    let kitty = Data("WROTE-KITTY".utf8).base64EncodedString()
    try run(
      "printf '\\033]5522;type=write\\a\\033]5522;type=wdata:mime=dGV4dC9wbGFpbg==;\(kitty)\\a"
        + "\\033]5522;type=wdata\\a'; IFS= read -rs -t 8 -d $'\\a' reply; "
        + "echo \"W:${reply#*status=}:\"", in: session)
    try await waitUntil("the Kitty write reply") { self.screen(session).contains("W:EPERM:") }

    XCTAssertEqual(pasteboard.string(forType: .string), "WROTE-52")
    XCTAssertTrue(requests.isEmpty, "a clipboard write asked the user")
  }

  /// Catches a controlled session whose OSC 52 write lands without asking, a denial that still
  /// writes, and a session permission that does not cover the next write. The writes arrive
  /// through libghostty's own write callback, with its confirm flag set. A controlled read asks
  /// too, and its session permission answers the next read without asking.
  func testAControlledSessionAsksBeforeOSC52WritesAndReads() async throws {
    pasteboard.clearContents()
    pasteboard.setString("BEFORE", forType: .string)

    let session = try startShell(policy: TerminalClipboardPolicy(controlled: true, generation: 1))
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    func write(_ text: String) throws {
      try run("printf '\\033]52;c;\(Data(text.utf8).base64EncodedString())\\a'", in: session)
    }

    try write("W-DENIED")
    try await waitUntil("the first write request") { requests.count == 1 }
    XCTAssertEqual(requests[0].kind, .write)
    XCTAssertTrue(requests[0].offersSession)
    requests[0].resolve(.deny)

    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(pasteboard.string(forType: .string), "BEFORE", "a denied write landed")

    try write("W-ONCE")
    try await waitUntil("the second write request") { requests.count == 2 }
    requests[1].resolve(.allowOnce)
    try await waitUntil("the write allowed once") {
      pasteboard.string(forType: .string) == "W-ONCE"
    }

    try write("W-SESSION")
    try await waitUntil("a write after allow once to ask again") { requests.count == 3 }
    requests[2].resolve(.allowForSession)
    try await waitUntil("the write allowed for the session") {
      pasteboard.string(forType: .string) == "W-SESSION"
    }

    try write("W-FREE")
    try await waitUntil("a write the session covers") {
      pasteboard.string(forType: .string) == "W-FREE"
    }
    XCTAssertEqual(requests.count, 3, "a write the session covers asked again")

    let encoded = Data("W-FREE".utf8).base64EncodedString()
    let ask =
      "printf '\\033]52;c;?\\a'; IFS= read -rs -t 8 -d $'\\\\' reply; echo \"G:${reply#*;c;}:\""

    try run(ask, in: session)
    try await waitUntil("the read request") { requests.count == 4 }
    XCTAssertEqual(requests[3].kind, .read)
    XCTAssertTrue(requests[3].offersSession)
    requests[3].resolve(.allowForSession)
    try await waitUntil("the read allowed for the session") {
      self.screen(session).contains("G:\(encoded)")
    }

    try run(ask.replacingOccurrences(of: "G:", with: "H:"), in: session)
    try await waitUntil("a read the session covers") {
      self.screen(session).contains("H:\(encoded)")
    }
    XCTAssertEqual(requests.count, 4, "a read the session covers asked again")
  }

  /// Catches a program that floods a controlled session with OSC 52 writes and queues one prompt
  /// for each. While a write's prompt waits, every later write is denied at once, with no prompt,
  /// and none of them reaches the clipboard. Once the prompt is answered, the next write asks.
  func testAFloodOfControlledWritesAsksOnceAndChangesNothing() async throws {
    pasteboard.clearContents()
    pasteboard.setString("BEFORE-FLOOD", forType: .string)

    let session = try startShell(policy: TerminalClipboardPolicy(controlled: true, generation: 1))
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let flood = (1...20).map { "\\033]52;c;\(Data("FLOOD-\($0)".utf8).base64EncodedString())\\a" }

    try run("printf '\(flood.joined())'; echo FLOOD-$((1 + 1))-DONE", in: session)
    try await waitUntil("the flood to finish") { self.screen(session).contains("FLOOD-2-DONE") }
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertEqual(requests.count, 1, "a flood of writes queued a prompt for each")
    XCTAssertEqual(pasteboard.string(forType: .string), "BEFORE-FLOOD")

    guard requests.count == 1 else { throw CancellationError() }

    requests[0].resolve(.deny)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(pasteboard.string(forType: .string), "BEFORE-FLOOD")

    try run("printf '\\033]52;c;\(Data("AFTER".utf8).base64EncodedString())\\a'", in: session)
    try await waitUntil("a write after the answer to ask") { requests.count == 2 }
    requests[1].resolve(.deny)
  }

  /// Catches an answer that releases data or writes after the session's policy changed under it,
  /// or after the session closed. A pending write and a pending read are each answered allow once
  /// after the change, and neither the clipboard nor the program gets anything.
  func testAPendingClipboardAnswerIsStaleAfterAPolicyChangeOrAClose() async throws {
    pasteboard.clearContents()
    pasteboard.setString("SECRET-STALE", forType: .string)

    let session = try startShell(policy: TerminalClipboardPolicy(controlled: true, generation: 1))
    var requests: [TerminalClipboardRequest] = []
    session.onEvent = { event in
      if case .clipboardRequest(let request) = event { requests.append(request) }
    }
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let encoded = Data("SECRET-STALE".utf8).base64EncodedString()
    let ask =
      "printf '\\033]52;c;?\\a'; IFS= read -rs -t 8 -d $'\\\\' reply; echo \"G:${reply#*;c;}:\""

    try run(ask, in: session)
    try await waitUntil("the read request") { requests.count == 1 }

    session.setClipboardPolicy(TerminalClipboardPolicy(controlled: false, generation: 2))
    requests[0].resolve(.allowOnce)

    try await waitUntil("the read to finish after a stale answer") {
      !session.isRunningSomething
    }
    XCTAssertFalse(screen(session).contains(encoded), "a stale read sent the clipboard")

    let written = Data("W-STALE".utf8).base64EncodedString()

    session.setClipboardPolicy(TerminalClipboardPolicy(controlled: true, generation: 3))
    try run("printf '\\033]52;c;\(written)\\a'", in: session)
    try await waitUntil("the write request") { requests.count == 2 }

    session.setClipboardPolicy(TerminalClipboardPolicy(controlled: true, generation: 4))
    requests[1].resolve(.allowOnce)

    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(
      pasteboard.string(forType: .string), "SECRET-STALE", "a stale write landed")

    try run("printf '\\033]52;c;\(written)\\a'", in: session)
    try await waitUntil("the write request before the close") { requests.count == 3 }

    session.close()
    requests[2].resolve(.allowOnce)

    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(
      pasteboard.string(forType: .string), "SECRET-STALE",
      "an answer after the session closed wrote the clipboard")
  }

  /// Catches libghostty bindings that survive in the generated config. With them, Cmd-Z, Cmd-W,
  /// Cmd-T, Cmd-D, and Cmd-Q would be taken by the terminal before uniterm's menu.
  func testBuiltInBindingsAreCleared() throws {
    let session = try startShell()
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    let keys: [(UInt16, Character)] = [
      (0x06, "z"), (0x0D, "w"), (0x11, "t"), (0x02, "d"), (0x0C, "q"),
    ]
    for (code, character) in keys {
      XCTAssertFalse(
        view.isLibraryBinding(keyCode: code, character: character, mods: .command),
        "Cmd-\(character) is still a libghostty binding")
    }
  }

  private var configFile: URL {
    sandbox.appending(path: "config/ghostty-\(getpid()).conf")
  }

  /// Catches a palette change that never reaches a running surface. The engine writes the new
  /// config, and libghostty announces that it applied it to the surface. The announcement stops
  /// when the `ghostty_app_update_config` call is removed.
  ///
  /// What this cannot prove is the color on screen, since libghostty has no call to read a
  /// surface's colors. That stays a check for the user.
  func testPaletteChangeReachesTheConfigFileAndTheRunningSurface() async throws {
    let session = try startShell()
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    let latte = try String(contentsOf: configFile, encoding: .utf8)
    XCTAssertTrue(latte.contains("background = #eff1f5"))

    let before = view.configChangeCount
    try engine.apply(palette: .mocha)

    let mocha = try String(contentsOf: configFile, encoding: .utf8)
    XCTAssertTrue(mocha.contains("background = #1e1e2e"))
    XCTAssertFalse(mocha.contains("background = #eff1f5"))
    try await waitUntil("the surface to apply the Mocha config") { view.configChangeCount > before }

    let afterMocha = view.configChangeCount
    try engine.apply(palette: .latte)
    try await waitUntil("the surface to apply the Latte config") {
      view.configChangeCount > afterMocha
    }
    XCTAssertTrue(try String(contentsOf: configFile, encoding: .utf8).contains("#eff1f5"))
  }

  /// An equal palette is skipped, so the surface is not told twice.
  func testApplyingTheSamePaletteTwiceDoesNotReloadTheSurface() async throws {
    let session = try startShell()
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    try engine.apply(palette: .latte)
    try await Task.sleep(for: .milliseconds(300))

    XCTAssertEqual(view.configChangeCount, 0)
  }

  /// The direct children of a process, by pid. The unused tail of the buffer stays zero.
  private func children(of parent: pid_t) -> [pid_t] {
    var buffer = [pid_t](repeating: 0, count: 256)
    let result = proc_listchildpids(parent, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
    return result > 0 ? Array(buffer.prefix { $0 > 0 }) : []
  }

  /// The tree under `root`, each member recorded in one pass with its start time. A child counts
  /// only while its parent is still the member that listed it, so a pid taken over between the
  /// listing and the read is left out.
  ///
  /// `login` is setuid root, so the system gives no audit token for it and its signal goes by pid.
  private func recordTree(of root: pid_t) -> [TreeMember] {
    guard let rootRecord = ProcessRecord(pid: root) else { return [] }

    var found = [rootRecord]
    var members = [TreeMember(record: rootRecord, path: signalPath(of: root))]
    var index = 0

    while index < found.count {
      let parent = found[index].pid

      for child in children(of: parent) where !found.contains(where: { $0.pid == child }) {
        guard let record = ProcessRecord(pid: child),
          ProcessInspection.parent(of: child)?.pid == parent
        else { continue }

        found.append(record)
        members.append(TreeMember(record: record, path: signalPath(of: child)))
      }

      index += 1
    }

    return members
  }

  /// The tree under `root` once `sleep` is in it. The session reads busy as soon as the shell
  /// starts the command, which can be before the shell forks, so the busy flag alone does not
  /// mean the child exists.
  private func treeHoldingSleep(under root: pid_t) async throws -> [TreeMember] {
    var members: [TreeMember] = []

    try await waitUntil("sleep to show under the shell") {
      members = recordTree(of: root)

      return members.contains {
        ProcessInspection.executablePath(of: $0.record.pid)?.hasSuffix("/sleep") == true
      }
    }

    return members
  }

  private func signalPath(of pid: pid_t) -> ExpectedSignalPath {
    ProcessInspection.executablePath(of: pid)?.hasSuffix("/login") == true ? .pid : .token
  }

  /// Continues every member that is still the recorded process. A member that is gone is skipped.
  ///
  /// This runs in teardowns, where a test has already ended. It checks no signal path, since a
  /// member that a test left in an odd state must not fail a teardown that only wants it running.
  private func continueTree(_ members: [TreeMember]) {
    for member in members {
      _ = ProcessInspection.signal(
        SIGCONT, pid: member.record.pid, startedMicroseconds: member.record.startedMicroseconds)
    }
  }

  /// Catches a continue that leaves a member of a stopped session stopped, which the teardown
  /// relies on to let `close()` and the kill reach `login`. It stops the tree as the stopped-session
  /// test does and expects the continue to wake every member. It cannot show that a failing test
  /// reaches the teardown, which no passing test does.
  func testContinuingAStoppedSessionsTreeLeavesNoMemberStopped() async throws {
    let before = Set(children(of: getpid()))
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let child = try XCTUnwrap(
      Set(children(of: getpid())).subtracting(before).first, "the session's child was not found")

    try run("sleep 1000", in: session)

    let members = try await treeHoldingSleep(under: child)
    defer { endTree(members) }

    for member in members {
      ProcessSender.signal(SIGSTOP, member.record, expecting: member.path)
    }

    // `login` is setuid root, and the system will not describe it to this process. Its state is
    // read from the members that it does describe, which the same group signal reaches.
    let readable = members.filter { $0.path == .token }

    XCTAssertFalse(readable.isEmpty, "no member of the tree can be read")

    try await waitUntil("every readable member to stop") {
      readable.allSatisfy { ProcessSender.isStopped($0.record.pid) }
    }

    continueTree(members)

    try await waitUntil("every readable member to run again") {
      readable.allSatisfy { !ProcessSender.isStopped($0.record.pid) }
    }
  }

  /// Catches a teardown that expects the wrong signal path for the processes under `login`. The
  /// teardown ends them after `close()` has already reaped `login`, so it never sends a live
  /// signal to `login` itself. This test sends the harmless SIGCONT to each live member through the
  /// path the teardown expects, so a system that changes what it allows fails here and not only
  /// when a leaked process needs ending.
  func testEachMemberOfTheSessionsTreeTakesTheSignalPathTheTeardownExpects() async throws {
    let before = Set(children(of: getpid()))
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let login = try XCTUnwrap(
      Set(children(of: getpid())).subtracting(before).first, "the session's child was not found")

    // The shell counts to 200,000 before it forks, so the session reads busy well before `sleep`
    // is in the tree. A test that read the tree on the busy flag alone failed here every time.
    try run("i=0; while [ $i -lt 200000 ]; do i=$((i+1)); done; sleep 1000", in: session)

    let members = try await treeHoldingSleep(under: login)
    defer { endTree(members) }

    XCTAssertGreaterThan(members.count, 2, "no sleep under the shell")
    XCTAssertEqual(members.first?.path, .pid, "`login` is expected to take the pid path")

    for member in members {
      XCTAssertTrue(
        ProcessSender.signal(SIGCONT, member.record, expecting: member.path),
        "\(member.record.pid) was not reached")
    }
  }

  /// Guards the main thread against a hung close. libghostty hangs the child up with SIGHUP and
  /// loops until the child it tracks is gone. A shell that ignores SIGHUP might keep that loop
  /// running for good, and the free runs on the main thread.
  ///
  /// The trace found no hang. libghostty tracks `login(1)`, which exits on SIGHUP, so `close()`
  /// returns at once. The shell and its `sleep` survive, as `nohup` work does after any terminal
  /// closes. This test passed before any change and stays as a guard. A rescue kills the tree
  /// after 8 seconds so that a regression cannot hang the suite. The test ends the tree itself.
  func testCloseReturnsWhenTheChildIgnoresSIGHUP() async throws {
    let before = Set(children(of: getpid()))
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let child = try XCTUnwrap(
      Set(children(of: getpid())).subtracting(before).first, "the session's child was not found")

    try run("trap '' HUP; sleep 1000", in: session)

    let members = try await treeHoldingSleep(under: child)
    XCTAssertGreaterThan(members.count, 2, "no sleep under the shell")
    defer { endTree(members) }

    let rescue = DispatchWorkItem { endTree(members) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: rescue)

    let started = ContinuousClock.now
    session.close()
    rescue.cancel()
    let elapsed = ContinuousClock.now - started

    XCTAssertLessThan(elapsed, .seconds(3), "close() blocked the main thread for \(elapsed)")
  }

  /// Guards the main thread against a hung close when the whole session is stopped, as
  /// `kill -STOP -<group>` leaves it. libghostty hangs `login(1)` up and loops until it is gone,
  /// and a stopped `login` never acts on the hangup. Closing must continue the group first. A
  /// rescue continues the group after 8 seconds so that a regression cannot hang the suite.
  ///
  /// Stopping only the shell does not hang the close, since `login` is not stopped. This test cannot
  /// prove the app's own close path beyond the session.
  func testCloseReturnsWhenTheWholeSessionIsStopped() async throws {
    let before = Set(children(of: getpid()))
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let child = try XCTUnwrap(
      Set(children(of: getpid())).subtracting(before).first, "the session's child was not found")

    try run("sleep 1000", in: session)

    let members = try await treeHoldingSleep(under: child)
    defer { endTree(members) }

    // The teardown block runs after a failure too. It continues the three processes, then ends
    // them, so no failure between the stop and the close leaves a stopped session behind.
    addTeardownBlock { @MainActor [self] in
      continueTree(members)
      endTree(members)
    }

    for member in members {
      ProcessSender.signal(SIGSTOP, member.record, expecting: member.path)
    }

    let rescue = DispatchWorkItem { @Sendable in
      for member in members { ProcessSender.signal(SIGCONT, member.record, expecting: member.path) }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: rescue)

    let started = ContinuousClock.now
    session.close()
    rescue.cancel()
    let elapsed = ContinuousClock.now - started

    XCTAssertLessThan(elapsed, .seconds(3), "close() blocked the main thread for \(elapsed)")
  }

  /// Catches a close that hangs while the program floods title changes. The reader then waits for
  /// room in the app's mailbox, which only the main thread empties. While it waits, nothing reads
  /// the terminal, the child cannot finish exiting, and the free on the main thread waits for the
  /// child.
  func testCloseReturnsWhileAProgramFloodsTitles() throws {
    try assertCloseReturns(whileRunning: "while :; do printf '\\033]0;t\\007'; done") {
      if case .titleChanged = $0 { true } else { false }
    }
  }

  /// Catches the same hang through the terminal's own mailbox. Each query makes the reader queue a
  /// reply for the IO thread, which stops taking replies once it starts to end the child.
  func testCloseReturnsWhileAProgramFloodsQueries() throws {
    try assertCloseReturns(whileRunning: "while :; do printf '\\033[c'; done")
  }

  /// Closes a session whose program floods the terminal, after the main thread was busy long enough
  /// for every queue behind it to fill. `arrived` picks an event that shows the flood got through.
  ///
  /// A hung close never returns, so the test ends only when the runner's time limit aborts the
  /// process. No rescue can help. The reader waits inside libghostty, and ending the program does
  /// not wake it.
  private func assertCloseReturns(
    whileRunning script: String, arrived: ((TerminalEvent) -> Bool)? = nil
  ) throws {
    let before = Set(children(of: getpid()))
    let session = try startProgram(["/bin/sh", "-c", script])
    var arrivals = 0
    session.onEvent = { if arrived?($0) == true { arrivals += 1 } }

    RunLoop.main.run(until: .now + 1)

    let child = try XCTUnwrap(
      Set(children(of: getpid())).subtracting(before).first, "the session's child was not found")
    let members = recordTree(of: child)
    defer { endTree(members) }

    XCTAssertGreaterThan(members.count, 1, "the program is not running")
    if arrived != nil { XCTAssertGreaterThan(arrivals, 0, "the flood never arrived") }

    Thread.sleep(forTimeInterval: 2)

    let started = ContinuousClock.now
    session.close()
    let elapsed = ContinuousClock.now - started

    XCTAssertLessThan(elapsed, .seconds(3), "close() blocked the main thread for \(elapsed)")
  }

  /// Catches a spawned shell that cannot use the home folder, as a sandbox would force. The shell
  /// writes a file under `$HOME`, reads it back, and the file is removed.
  func testShellCanReadAndWriteHome() async throws {
    let name = ".uniterm-test-\(UUID().uuidString)"
    let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: name)
    defer { try? FileManager.default.removeItem(at: file) }

    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let token = "wrote-\(UUID().uuidString.prefix(8))"
    try run(
      "printf %s \(token) > \"$HOME/\(name)\" && echo \"H:$(cat \"$HOME/\(name)\"):\"", in: session)
    try await waitUntil("the file's contents") { self.screen(session).contains("H:\(token):") }

    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), token)
  }

  /// The path `pwd -P` prints. Foundation's `resolvingSymlinksInPath` drops a leading `/private`,
  /// which `pwd -P` keeps, so this asks the C library.
  private func physical(_ url: URL) -> String {
    realpath(url.path, nil).map { pointer in
      defer { free(pointer) }
      return String(cString: pointer)
    } ?? url.path
  }

  /// Where a probe's shell is expected to start.
  private struct Placement {
    /// What `$PWD` must equal, as the child's environment holds it.
    var pwd: String

    /// What `pwd -P` must print. A symlink in the temporary folder's path makes it differ from `pwd`.
    var physical: String
  }

  /// Starts `/bin/sh` in `start` with the passed home as the fallback, and reports four things on
  /// one line: whether `$PWD` and the physical working directory are the expected ones, whether
  /// `$HOME` is still the app's own, and whether the passed home appears in the environment
  /// anywhere other than `PWD`. The shell then waits for a line, so the report stays on screen.
  private func startPlacementProbe(
    in start: URL, expecting placement: Placement
  ) throws -> any TerminalSession {
    let script = """
      printf 'R:%s:%s:%s:%s:\\n' \\
        "$([ "$PWD" = "$1" ] && echo pwd-yes || echo pwd-no)" \\
        "$([ "$(pwd -P)" = "$2" ] && echo phys-yes || echo phys-no)" \\
        "$([ "$HOME" = "$3" ] && echo home-yes || echo home-no)" \\
        "$([ "$(env | grep -v '^PWD=' | grep -cF -- "$4")" = 0 ] && echo env-clean || echo env-leak)"
      printf 'PWD=%s\\nPHYS=%s\\nHOME=%s\\n' "$PWD" "$(pwd -P)" "$HOME"
      read x
      """

    return try startProgram(
      [
        "/bin/sh", "-c", script, "sh", placement.pwd, placement.physical,
        String(cString: getenv("HOME")), passedHome.path,
      ], in: start)
  }

  private func assertPlacement(
    of session: any TerminalSession, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitUntil("the placement report") { self.screen(session).contains("R:") }

    XCTAssertTrue(
      screen(session).contains("R:pwd-yes:phys-yes:home-yes:env-clean:"),
      "the shell did not start where expected. Screen:\n\(screen(session))", file: file, line: line)
  }

  /// Catches a surface creation that opens the start directory. The folder has execute permission
  /// and no read permission, so an open for reading fails and an existence check and a chdir both
  /// pass. libghostty used to open it at surface creation, drop it on the failure, and start the
  /// shell in the app's own directory. With no open there, the shell starts in the folder.
  ///
  /// This cannot show that no other call touches the directory. See SurfaceCreationFileCallTests.
  func testASearchOnlyDirectoryStartsTheShellSinceSurfaceCreationOpensNothing() async throws {
    try XCTSkipIf(geteuid() == 0, "root reads every folder, so the open cannot fail")

    let folder = sandbox.appending(path: "search-only", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    restrictedFolders.append(folder)
    XCTAssertEqual(chmod(folder.path, 0o100), 0)

    let session = try startPlacementProbe(
      in: folder,
      expecting: Placement(pwd: folder.path, physical: physical(folder)))

    try await assertPlacement(of: session)
  }

  /// Catches an IO-thread access check that falls back to the app's own directory. A start
  /// directory that does not exist fails libghostty's check, and the shell must start in the home
  /// uniterm passed. That home differs from the process's `HOME`, which stays unchanged, and it
  /// appears in the child's environment only as `PWD`.
  func testAStartDirectoryGoneByTheIOThreadCheckStartsInThePassedHome() async throws {
    let gone = sandbox.appending(path: "never-created", directoryHint: .isDirectory)

    let session = try startPlacementProbe(
      in: gone,
      expecting: Placement(
        pwd: passedHome.path, physical: physical(passedHome)))

    try await assertPlacement(of: session)
  }

  /// Catches a child that ignores a failed `chdir`. A folder with mode 0600 passes libghostty's
  /// existence check, and the child's `chdir` fails with EACCES. The shell must start in the
  /// passed home, with `PWD` naming it, instead of in the app's own directory with a stale `PWD`.
  func testADirectoryTheChildCannotEnterFallsBackToThePassedHomeBeforeExec() async throws {
    try XCTSkipIf(geteuid() == 0, "root enters every folder, so the chdir cannot fail")

    let folder = sandbox.appending(path: "no-search", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    restrictedFolders.append(folder)
    XCTAssertEqual(chmod(folder.path, 0o600), 0)

    let session = try startPlacementProbe(
      in: folder,
      expecting: Placement(
        pwd: passedHome.path, physical: physical(passedHome)))

    try await assertPlacement(of: session)
  }

  /// Catches an undocumented outcome when the passed home cannot be entered either. The shell
  /// starts in `/`, and `PWD` is `/`. It never starts in the app's own directory.
  func testWhenThePassedHomeCannotBeEnteredTheShellStartsInRoot() async throws {
    try FileManager.default.removeItem(at: passedHome)

    let session = try startPlacementProbe(
      in: sandbox.appending(path: "never-created", directoryHint: .isDirectory),
      expecting: Placement(pwd: "/", physical: "/"))

    try await assertPlacement(of: session)
  }

  /// Catches a passed home that leaks into the child. A normal start in a folder that exists keeps
  /// that folder as `PWD`, leaves `HOME` alone, and puts the passed home in no variable.
  func testThePassedHomeStaysOutOfANormalStartsEnvironment() async throws {
    let work = sandbox.appending(path: "work", directoryHint: .isDirectory)

    let session = try startPlacementProbe(
      in: work,
      expecting: Placement(pwd: work.path, physical: physical(work)))

    try await assertPlacement(of: session)
  }

  /// Catches a real key path that drops the apostrophe. keyCode 39 then Space types an apostrophe
  /// on US and on US Extended, where the apostrophe is a dead key that Space completes. The
  /// events go through `keyDown` and the text input system, as typing does.
  func testApostropheTypedThroughKeyDownReachesTheShell() async throws {
    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    try press(session, keyCode: 39, characters: "'")
    try press(session, keyCode: 49, characters: " ")

    try await waitUntil("an apostrophe at the prompt") { self.screen(session).contains("% '") }
  }

  /// Catches a surface that drops or mangles a Command key that no menu item takes. Such a key is
  /// terminal input. A program that turns on the kitty keyboard protocol reads Command-J as `j`
  /// with the super bit, `CSI 106 ; 9 u`. A legacy program reads nothing for it.
  ///
  /// The surface's `performKeyEquivalent` declines the key, as it does for any Command key, so the
  /// menu can take it first. This cannot prove that the window's menu takes no Command-J.
  func testAnUnclaimedCommandKeyReachesAKittyProgramAndNotALegacyOne() async throws {
    for (mode, enable, expected) in [("kitty", #"\033[>1u"#, "\u{1B}[106;9u"), ("legacy", "", "")] {
      let output = sandbox.appending(path: "keys-\(mode)")
      let session = try startProgram([
        "/bin/sh", "-c",
        #"printf '\#(enable)'; stty raw -echo min 0 time 30; printf 'R:ready'; "#
          + #"dd bs=64 count=1 of="$1" 2>/dev/null"#,
        "sh", output.path,
      ])
      let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
      var exited = false
      session.onEvent = { event in
        if case .exited = event { exited = true }
      }

      try await waitUntil("the \(mode) program to read") {
        self.screen(session).contains("R:ready")
      }

      let commandJ = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "j",
          charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38))
      XCTAssertFalse(view.performKeyEquivalent(with: commandJ), "the surface claimed Command-J")

      try press(session, keyCode: 38, characters: "j", modifiers: .command)
      try await waitUntil("the \(mode) program to end") { exited }

      let read = try String(contentsOf: output, encoding: .utf8)
      XCTAssertEqual(read, expected, "the \(mode) program read \(Array(read.unicodeScalars))")
    }
  }

  /// The menu reaches the terminal with a nil target, so AppKit finds `copy:` and the others on
  /// the first responder and asks `validateMenuItem` whether to enable them. This drives that path
  /// in-process.
  func testMenuActionsReachTheFocusedTerminal() async throws {
    let session = try startShell()
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    XCTAssertTrue(window.makeFirstResponder(view))
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let copyItem = NSMenuItem(
      title: "Copy", action: #selector(TerminalMenuActions.copy(_:)), keyEquivalent: "c")
    XCTAssertFalse(view.validateMenuItem(copyItem), "Copy is enabled with nothing selected")

    try run("echo \"M:$((6*7)):\"", in: session)
    try await waitUntil("the marker") { self.screen(session).contains("M:42:") }

    XCTAssertTrue(view.tryToPerform(#selector(TerminalMenuActions.selectAll(_:)), with: nil))
    XCTAssertTrue(view.validateMenuItem(copyItem), "Copy is disabled with a selection")

    pasteboard.clearContents()
    XCTAssertTrue(view.tryToPerform(#selector(TerminalMenuActions.copy(_:)), with: nil))
    try await waitUntil("the copied text") {
      pasteboard.string(forType: .string)?.contains("M:42:") == true
    }

    pasteboard.clearContents()
    pasteboard.setString("echo \"V:$((5*9)):\"", forType: .string)
    XCTAssertTrue(view.tryToPerform(#selector(TerminalMenuActions.paste(_:)), with: nil))
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the pasted command's output") { self.screen(session).contains("V:45:") }

    // On a 1x display one step can round to the same cell width, so the font grows by two.
    let columns = session.gridSize.columns
    for _ in 0..<2 {
      XCTAssertTrue(
        view.tryToPerform(#selector(TerminalMenuActions.increaseTerminalFontSize(_:)), with: nil))
    }
    XCTAssertLessThan(session.gridSize.columns, columns)
    XCTAssertTrue(
      view.tryToPerform(#selector(TerminalMenuActions.resetTerminalFontSize(_:)), with: nil))
    XCTAssertEqual(session.gridSize.columns, columns)

    XCTAssertTrue(
      view.tryToPerform(#selector(TerminalMenuActions.clearTerminalScreen(_:)), with: nil))
    try await waitUntil("the cleared screen") { !self.screen(session).contains("M:42:") }
  }

  // MARK: Tabs and program mode

  /// Catches a second session that shares the first one's tty, which tabs must never do. Two shells
  /// report different terminal devices. A foreground `cat` in the first makes only the first read
  /// as running, since the query is per session.
  func testTwoSessionsAreIndependentTerminals() async throws {
    let first = try startShell()
    let second = try startShell()
    try await waitUntil("two idle prompts") {
      !first.isRunningSomething && !second.isRunningSomething
    }

    try run("echo \"Y:$(tty):\"", in: first)
    try run("echo \"Y:$(tty):\"", in: second)

    let pattern = #"Y:(/dev/ttys\d+):"#
    try await waitUntil("both devices") {
      self.firstMatch(pattern, in: self.screen(first)) != nil
        && self.firstMatch(pattern, in: self.screen(second)) != nil
    }

    let one = try XCTUnwrap(firstMatch(pattern, in: screen(first)))
    let two = try XCTUnwrap(firstMatch(pattern, in: screen(second)))
    XCTAssertNotEqual(one, two)

    try run("cat", in: first)
    try await waitUntil("cat to run in the first session") { first.isRunningSomething }

    try run("echo \"Z:$((6*7)):\"", in: second)
    try await waitUntil("the second session's own command to finish") {
      self.screen(second).contains("Z:42:") && !second.isRunningSomething
    }
    XCTAssertTrue(first.isRunningSomething, "the first session stopped reading as running")
  }

  private func firstMatch(_ pattern: String, in text: String) -> String? {
    guard let expression = try? NSRegularExpression(pattern: pattern),
      let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text)
    else { return nil }

    return String(text[range])
  }

  /// Catches program mode that runs a shell instead of the program, or that rewrites its
  /// arguments. Also catches a pane that waits for a key after its program ends. The program
  /// prints its arguments, which hold a space, an apostrophe, a semicolon, a glob, and a variable
  /// name. None of them may be interpreted. The program reads a line, so it is running until
  /// Return. Once it ends, the exit event arrives with no further key, and libghostty's own
  /// "Press any key" text never appears.
  func testProgramRunsWithItsArgumentsIntactAndEndsWithoutAKey() async throws {
    let session = try startProgram([
      "/bin/sh", "-c", #"printf 'A:%s:%s:%s:\n' "$1" "$2" "$3"; read x"#, "sh",
      "two words", "it's;*", "$HOME",
    ])
    var exited = false
    session.onEvent = { event in
      if case .exited = event { exited = true }
    }

    try await waitUntil("the arguments") {
      self.screen(session).contains("A:two words:it's;*:$HOME:")
    }
    XCTAssertTrue(session.isRunningSomething, "a program waiting for input reads as idle")

    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the exit event") { exited }

    XCTAssertFalse(self.screen(session).contains("Press any key"), self.screen(session))
  }

  /// Catches a program that ends at once leaving the pane open. libghostty treats a command that
  /// ends within 250 ms of launch as failed, and waits for a key under its own error text. The
  /// exit event arrives anyway, and the text never appears.
  func testAProgramThatEndsAtOnceEndsWithoutAKey() async throws {
    let session = try startProgram(["/usr/bin/true"])
    var exited = false
    session.onEvent = { event in
      if case .exited = event { exited = true }
    }

    try await waitUntil("the exit event") { exited }

    XCTAssertFalse(self.screen(session).contains("Press any key"), self.screen(session))
  }

  /// Catches a program launch that loses Ghostty's TERM, or an ssh launch that keeps it. A plain
  /// program sees xterm-ghostty. An ssh program, by name or by path, hands xterm-256color to the
  /// process that ssh starts. The probe is ssh's ProxyCommand, which runs locally with ssh's own
  /// environment, so no remote host is needed. A real host without the terminfo entry is not
  /// reachable from here.
  func testProgramModeKeepsGhosttyTermExceptForSsh() async throws {
    let plain = try startProgram(["/bin/sh", "-c", #"echo "T:$TERM:"; read x"#])
    try await waitUntil("the plain program's TERM") {
      self.screen(plain).contains("T:xterm-ghostty:")
    }

    // ssh runs the proxy command as `exec <command>`, so only the echo runs and ssh then fails
    // within 250 ms. libghostty adds an error screen below the output, which keeps the echo line.
    let probe = #"ProxyCommand=echo "PT:$TERM:" >&2"#

    for ssh in ["ssh", "/usr/bin/ssh"] {
      let session = try startProgram(
        [ssh, "-F", "/dev/null", "-o", "BatchMode=yes", "-o", probe, "nowhere"])

      try await waitUntil("the TERM that \(ssh) passes on") {
        self.screen(session).contains("PT:xterm-256color:")
      }
      XCTAssertFalse(screen(session).contains("PT:xterm-ghostty:"), ssh)
    }
  }

  /// Catches a shell that inherits noise or another Ghostty's resources, and one that reports
  /// libghostty's name. The engine's base holds `MAKEFLAGS` and a `GHOSTTY_RESOURCES_DIR` that
  /// points nowhere, as a uniterm started from `make` inside Ghostty would. The shell sees no
  /// `MAKEFLAGS`, the start's own resources directory, and `TERM_PROGRAM=uniterm` with uniterm's
  /// version.
  ///
  /// Under `make`, this process's own environment holds `MAKELEVEL` and others the scrub list
  /// names, and they stay in it. Only the engine's filter keeps them from the shell.
  func testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity() async throws {
    var base = try TestTerminal.shellBase(home: sandbox.appending(path: "home"))
    base["MAKEFLAGS"] = "-j8"
    base["GHOSTTY_RESOURCES_DIR"] = "/nonexistent/other-ghostty"

    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config-env"), home: sandbox.appending(path: "home"),
      base: base, pasteboard: pasteboard)

    let session = try startShell()
    try await waitUntil("an idle prompt") { !session.isRunningSomething }

    let version = TerminalIdentity.bundleVersion
    try run(
      #"echo "TP:$TERM_PROGRAM:$TERM_PROGRAM_VERSION:"; echo "MF:${MAKEFLAGS-unset}:"; "#
        + #"[ "$GHOSTTY_RESOURCES_DIR" = '\#(resources.path)' ] && echo "RD:$((6*7)):""#,
      in: session)

    try await waitUntil("the environment report") {
      let text = self.screen(session)
      return text.contains("TP:uniterm:\(version):") && text.contains("MF:unset:")
        && text.contains("RD:42:")
    }
  }

  /// Catches a wrong claim about program launches. libghostty picks shell integration from the
  /// first word of the command. uniterm single-quotes every word, so the word never reads as
  /// `zsh` and integration stays off, whether the program is given by name or by path. A swapped
  /// `ZDOTDIR` would show that integration reached a program the user typed.
  func testAProgramLaunchOfZshGetsNoShellIntegration() async throws {
    for command in [["/bin/zsh", "-f"], ["zsh", "-f"]] {
      let session = try startProgram(command)

      try run(
        #"case "$ZDOTDIR" in *shell-integration*) echo "ZI:$((6*7)):yes";; *) echo "ZI:$((6*7)):no";; esac"#,
        in: session)

      try await waitUntil("the ZDOTDIR report of \(command[0])") {
        self.screen(session).contains("ZI:42:")
      }
      XCTAssertTrue(screen(session).contains("ZI:42:no"), "\(command): integration applied")
    }
  }

  /// Catches a backend patch that reports no child, or reports some other process, such as the
  /// pty's foreground group. The event names a direct child of this process, and that child is
  /// `login`, the session root a shell runs under.
  func testProcessStartedEventReportsTheDirectChild() async throws {
    try await assertReportsLogin(try startShell())
  }

  /// Catches the same for program mode, where libghostty spawns `login` for the program too.
  func testProcessStartedEventReportsTheDirectChildInProgramMode() async throws {
    try await assertReportsLogin(try startProgram(["/bin/sleep", "30"]))
  }

  /// Catches an OSC 7 from another host that libghostty adopts as the working directory, and one
  /// it drops with no word to the embedder. The report names its host, and the directory stays.
  func testAnOSC7ForAnotherHostReportsItsHostAndKeepsTheDirectory() async throws {
    let session = try startShell()
    var hosts: [String] = []
    var directories: [String] = []
    session.onEvent = { event in
      switch event {
      case .remoteHostReported(let host): hosts.append(host)
      case .workingDirectoryChanged(let path?): directories.append(path)
      default: break
      }
    }

    try await waitUntil("an idle prompt") { !session.isRunningSomething && !directories.isEmpty }

    try run("printf '\\033]7;file://remote.example.invalid/etc/remote-only\\007'", in: session)
    try await waitUntil("the remote host report") { !hosts.isEmpty }

    XCTAssertEqual(hosts, ["remote.example.invalid"])
    XCTAssertFalse(
      directories.contains { $0.contains("remote-only") }, "the remote path was adopted")
    XCTAssertFalse(
      session.workingDirectory?.contains("remote-only") ?? false, "the remote path was adopted")
  }

  /// Moves the pointer onto a cell of the session's grid, or clicks there, as the user does with
  /// Command held.
  private func point(
    _ session: any TerminalSession, row: Int, column: Int, type: NSEvent.EventType,
    modifiers: NSEvent.ModifierFlags = .command
  ) throws {
    let grid = session.gridSize
    let size = session.view.frame.size
    let x = size.width / CGFloat(grid.columns) * (CGFloat(column) + 0.5)
    let fromTop = size.height / CGFloat(grid.rows) * (CGFloat(row) + 0.5)
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: size.height - fromTop), modifierFlags: modifiers,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1))

    switch type {
    case .leftMouseDown: session.view.mouseDown(with: event)
    case .leftMouseUp: session.view.mouseUp(with: event)
    case .leftMouseDragged: session.view.mouseDragged(with: event)
    default: session.view.mouseMoved(with: event)
    }
  }

  /// Catches a hover that reports a hyperlink's text in place of its target, a click that is not
  /// reported to the embedder, and libghostty joining clicked relative text to the working
  /// directory and checking it on disk. The relative file exists in the shell's directory, so an
  /// unpatched libghostty would hand the embedder its absolute path.
  ///
  /// The last row is an OSC 8 link whose text is itself a web address. libghostty also finds web
  /// addresses in plain text, and the hover and the click must still report the link's target.
  func testCommandHoverAndClickReportTheLinkTextAsPrinted() async throws {
    let session = try startShell()
    let work = sandbox.appending(path: "work")

    try FileManager.default.createDirectory(
      at: work.appending(path: "sub"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: work.appending(path: "sub/file.txt"))

    var hovers: [String?] = []
    var opens: [String] = []
    var directories = 0
    session.onEvent = { event in
      switch event {
      case .linkHovered(let text): hovers.append(text)
      case .linkOpenRequested(let text?): opens.append(text)
      case .workingDirectoryChanged: directories += 1
      default: break
      }
    }

    try await waitUntil("an idle prompt") { !session.isRunningSomething && directories > 0 }

    let absolute = work.appending(path: "sub/file.txt").path

    try run(
      "printf '\\033[H\\033[2J%s\\n%s\\n\\033]8;;file:///etc/hosts\\033\\\\LINKTEXT\\033]8;;\\033\\\\\\n%s\\n"
        + "\\033]8;;https://example.com/real\\033\\\\https://example.com/shown\\033]8;;\\033\\\\\\n' "
        + "\(absolute) sub/file.txt https://example.com/x",
      in: session)
    try await waitUntil("the printed lines") { self.screen(session).contains("example.com/shown") }

    // The absolute path is longer than a row, so it wraps and the other lines start below it.
    let columns = session.gridSize.columns
    let below = (absolute.count + columns - 1) / columns

    let rows: [(row: Int, expected: String)] = [
      (0, absolute), (below, "sub/file.txt"), (below + 1, "file:///etc/hosts"),
      (below + 2, "https://example.com/x"), (below + 3, "https://example.com/real"),
    ]

    for (row, expected) in rows {
      hovers = []
      opens = []

      // libghostty reports a hover once the pointer has moved across cells, so the pointer keeps
      // moving until the report arrives.
      var column = 3

      do {
        try await waitUntil("the hover over row \(row)", timeout: .seconds(10)) {
          column = column == 3 ? 4 : 3
          try? self.point(session, row: row, column: column, type: .mouseMoved)
          return hovers.compactMap { $0 }.last == expected
        }
      } catch {
        XCTFail("row \(row) expected \(expected), hovers were \(hovers)")
        throw error
      }

      try point(session, row: row, column: 3, type: .leftMouseDown)
      try point(session, row: row, column: 3, type: .leftMouseUp)
      try await waitUntil("the click on row \(row), saw \(opens)", timeout: .seconds(5)) {
        !opens.isEmpty
      }
      XCTAssertEqual(opens, [expected], "row \(row)")
    }

    try point(session, row: 10, column: 3, type: .mouseMoved)
    try await waitUntil("the pointer leaving the link") { hovers.last == .some(nil) }
  }

  /// Catches a closed session's queued exit reaching the session that reuses its address.
  ///
  /// libghostty queues each surface's messages for the main thread. The allocator often gives a
  /// freed surface's address to the next surface, as when a REPL restarts. A stale exit would end
  /// the new session's REPL, and libghostty would close it on the next key press.
  ///
  /// The main thread does not yield until the second session exists, so libghostty cannot drain
  /// the first session's exit before then. That exit is queued ahead of the second session's
  /// start, so it has had its turn once the start arrives.
  ///
  /// A pair whose second surface lands at another address proves nothing. The test makes another
  /// pair, and skips only when none of five pairs reuses an address.
  func testAClosedSessionsQueuedExitNeverReachesTheSessionThatReusesItsAddress() async throws {
    var reused: (any TerminalSession)?

    for _ in 0..<5 {
      let second = try startSecondAfterAQueuedExit()

      if second.reusedAddress {
        reused = second.session

        break
      }

      second.session.close()
    }

    guard let second = reused else {
      throw XCTSkip("no second surface reused the first's address, so nothing was proved")
    }

    var events: [String] = []

    second.onEvent = { event in
      switch event {
      case .exited: events.append("exited")
      case .processStarted: events.append("started")
      default: break
      }
    }

    try await waitUntil("the second session's start") { events.contains("started") }

    XCTAssertEqual(events, ["started"], "the second session got the first session's exit")
  }

  /// Starts a session whose program ends at once, waits on this thread until libghostty has reaped
  /// its child, closes it, and starts a second session. Nothing yields the main thread meanwhile.
  private func startSecondAfterAQueuedExit() throws -> (
    session: any TerminalSession, reusedAddress: Bool
  ) {
    let before = Set(children(of: getpid()))
    let first = try startProgram(["/usr/bin/true"])
    let deadline = ContinuousClock.now + .seconds(10)
    var login: pid_t?

    // libghostty reaps its child on its IO thread and queues the exit right after. Once the child
    // is gone, freeing the surface joins that thread, so the exit is in the queue on return.
    while ContinuousClock.now < deadline {
      let current = Set(children(of: getpid())).subtracting(before)

      if login == nil { login = current.first }

      if let login, !current.contains(login) { break }

      sched_yield()
    }

    let reaped = try XCTUnwrap(login, "the first session never started a child")

    XCTAssertFalse(children(of: getpid()).contains(reaped), "the first session's child never ended")

    let freed = try XCTUnwrap(Self.address(of: first), "the first session has no surface")

    first.close()

    let second = try startProgram(["/bin/sleep", "30"])

    return (second, Self.address(of: second) == freed)
  }

  /// The libghostty surface a session draws, read by reflection, so the view exports nothing for
  /// the test.
  private static func address(of session: any TerminalSession) -> UnsafeMutableRawPointer? {
    Mirror(reflecting: session).children.first { $0.label == "surface" }
      .flatMap { $0.value as? UnsafeMutableRawPointer }
  }

  /// A program the terminal starts must lead a process group of its own. A REPL's helper is such a
  /// program, and a group stop sent to a group it shared with this process would stop the app.
  /// The program is stopped and continued through the guarded group call, so the test also proves
  /// the group holds what it started.
  func testAProgramStartedInATerminalLeadsItsOwnGroupAndStopsAsOne() async throws {
    let session = try startProgram(["/bin/sh", "-c", "/bin/sleep 30 & wait"])
    var reported: TerminalProcessIdentity?

    session.onEvent = { event in
      if case .processStarted(let identity) = event { reported = identity }
    }

    try await waitUntil("the processStarted event") { reported != nil }

    let leader = try XCTUnwrap(reported).pid
    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: leader))

    defer {
      _ = ProcessInspection.signalGroup(SIGCONT, leader: leader, startedMicroseconds: started)
      _ = ProcessInspection.signalGroup(SIGKILL, leader: leader, startedMicroseconds: started)
    }

    // The event arrives once the fork returns. The child leaves this process's group only after that,
    // on its way to the exec of login. A child of its own shows that login runs, so the group is set.
    try await waitUntil("login's child") { !children(of: leader).isEmpty }

    XCTAssertEqual(ProcessInspection.processGroup(of: leader), leader)
    XCTAssertNotEqual(leader, getpgrp())
    XCTAssertTrue(ProcessInspection.leadsItsOwnGroup(leader))

    XCTAssertEqual(
      ProcessInspection.signalGroup(SIGSTOP, leader: leader, startedMicroseconds: started), .byPid)

    try await waitUntil("the group to read as stopped") {
      ProcessInspection.isStopped(pid: leader) == true
        && children(of: leader).allSatisfy { ProcessInspection.isStopped(pid: $0) == true }
    }

    XCTAssertEqual(
      ProcessInspection.signalGroup(SIGCONT, leader: leader, startedMicroseconds: started), .byPid)

    try await waitUntil("the group to read as running") {
      ProcessInspection.isStopped(pid: leader) == false
    }
  }

  /// Catches a pane that sends text to the child while it takes no input, and one that stays deaf
  /// afterwards. The program is `cat`, which shows what it reads. Text sent while input is off never
  /// reaches it. The same text sent once input is on does. Key events, paste, and composed text
  /// share the same gate in the view, which a unit test cannot drive without a keyboard.
  func testASessionThatTakesNoInputSendsNothingToTheChild() async throws {
    let session = try startProgram(["/bin/cat"])
    var started = false

    session.onEvent = { event in
      if case .processStarted = event { started = true }
    }

    try await waitUntil("the program to start") { started }

    session.acceptsInput = false
    session.send(text: "SILENTWORD\n")

    // Cost: this 500 ms wait proves a negative. A child that was sent nothing shows nothing, and no
    // event marks the output that never came.
    try await Task.sleep(for: .milliseconds(500))

    XCTAssertFalse(
      screen(session).contains("SILENTWORD"), "text reached a pane that takes no input")

    session.acceptsInput = true
    session.send(text: "HEARDWORD\n")

    try await waitUntil("the child to echo the text") { screen(session).contains("HEARDWORD") }
    XCTAssertFalse(screen(session).contains("SILENTWORD"))
  }

  /// A wheel event with pixel deltas, the way a trackpad sends it. A positive `dy` scrolls up.
  private func wheel(_ dy: Int32) throws -> NSEvent {
    let event = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0,
        wheel3: 0))
    return try XCTUnwrap(NSEvent(cgEvent: event))
  }

  /// Catches a scroll that reaches the child while the pane takes no input. In the alternate
  /// screen, libghostty turns a scroll into cursor keys and writes them to the pty. The program is
  /// `cat -v`, and the tty echoes each cursor key as `^[[A`.
  ///
  /// The marker sent once input is on bounds the check. The pty keeps its writes in order, so a
  /// cursor key written before the marker would show before it.
  ///
  /// The second half catches a fix that drops the alternate scroll for every pane. With input on,
  /// the same scroll still writes cursor keys.
  func testAScrollInTheAlternateScreenWritesNothingWhileInputIsOff() async throws {
    let session = try startProgram([
      "/bin/sh", "-c", "printf '\\033[?1049h'; echo ALTUP; exec cat -v",
    ])
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    try await waitUntil("the alternate screen") { screen(session).contains("ALTUP") }

    session.acceptsInput = false
    XCTAssertFalse(view.acceptsInput)

    for _ in 0..<5 { view.scrollWheel(with: try wheel(40)) }

    session.acceptsInput = true
    session.send(text: "MARKWORD\n")

    try await waitUntil("the child to echo the marker") { screen(session).contains("MARKWORD") }
    XCTAssertFalse(
      screen(session).contains("^[["), "a scroll wrote cursor keys to a pane that takes no input")

    for _ in 0..<5 { view.scrollWheel(with: try wheel(40)) }

    try await waitUntil("the scroll to reach a pane that takes input") {
      screen(session).contains("^[[A")
    }
  }

  /// Catches a scroll that writes a mouse report while the pane takes no input. The child asks to
  /// hear the mouse in SGR form, so a scroll is reported as `ESC [ < 64 ; x ; y M`, which the tty
  /// echoes as `^[[<`. The view sends every scroll to libghostty, so only libghostty's no-write
  /// check stands between the scroll and the report.
  ///
  /// The second half proves the child really hears the mouse: with input on, the scroll is
  /// reported.
  func testAScrollWritesNoMouseReportWhileInputIsOff() async throws {
    let session = try startProgram([
      "/bin/sh", "-c", "printf '\\033[?1000h\\033[?1006h'; echo MOUSEON; exec cat -v",
    ])
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    try await waitUntil("the mouse modes") { screen(session).contains("MOUSEON") }

    // libghostty reports a scroll only when the pointer is over a cell. Mode 1000 reports no
    // motion, so placing the pointer writes nothing.
    try point(session, row: 2, column: 2, type: .mouseMoved, modifiers: [])

    session.acceptsInput = false

    for _ in 0..<5 { view.scrollWheel(with: try wheel(40)) }

    session.acceptsInput = true
    session.send(text: "MARKWORD\n")

    try await waitUntil("the child to echo the marker") { screen(session).contains("MARKWORD") }
    XCTAssertFalse(
      screen(session).contains("^[[<"),
      "a scroll wrote a mouse report to a pane that takes no input")

    for _ in 0..<5 { view.scrollWheel(with: try wheel(40)) }

    try await waitUntil("the scroll to be reported to a pane that takes input") {
      screen(session).contains("^[[<")
    }
  }

  /// A child at a shell prompt that takes clicks. It prints the prompt marks with `click_events`,
  /// so libghostty writes a click on the prompt line to the pty as `ESC [ < 0 ; x ; y M`. The child
  /// never asks to hear the mouse. The tty echoes what it reads, so a click shows as `^[[<`.
  ///
  /// The child draws its prompt once, so it marks the prompt `redraw=0`. Without that, libghostty
  /// erases the prompt on a resize and waits for a shell to draw it again.
  private func startClickablePrompt(
    then rest: String = "exec cat -v"
  ) async throws -> (session: any TerminalSession, row: Int) {
    let session = try startProgram([
      "/bin/sh", "-c",
      "printf '\\033]133;A;redraw=0;click_events=1\\033\\\\prompt> \\033]133;B\\033\\\\'; \(rest)",
    ])

    try await waitUntil("the prompt") { screen(session).contains("prompt>") }

    // `login` may print a line above the prompt, and a click above the prompt writes nothing.
    let lines = screen(session).split(separator: "\n", omittingEmptySubsequences: false)
    let row = try XCTUnwrap(lines.firstIndex { $0.contains("prompt>") })

    return (session, row)
  }

  /// A left click on one cell with no modifier. The pointer is placed first, since libghostty
  /// reads the click's cell from the last motion.
  private func click(_ session: any TerminalSession, row: Int, column: Int) throws {
    try point(session, row: row, column: column, type: .mouseMoved, modifiers: [])
    try point(session, row: row, column: column, type: .leftMouseDown, modifiers: [])
    try point(session, row: row, column: column, type: .leftMouseUp, modifiers: [])
  }

  /// Catches a timed-out wait whose report leaves out the session's processes. The report must name
  /// both `login`, which only `ps` can read, and the program under it.
  func testATimedOutWaitWouldNameTheSessionsProcesses() async throws {
    _ = try await startClickablePrompt()

    // The command lines of `login` and the shell hold the whole script, `cat -v` and `printf` both.
    try await waitUntil("the report to name the program that replaced its shell") {
      processesUnderTest().split(separator: "\n").contains {
        $0.hasSuffix(" cat -v") && !$0.contains("printf")
      }
    }

    let report = processesUnderTest()

    XCTAssertTrue(report.contains("login"), report)
    XCTAssertTrue(report.contains("load averages"), report)
  }

  /// Catches a prompt fixture whose prompt a resize erases. libghostty clears a marked prompt when
  /// the terminal resizes, for the shell to draw again, and this child never does. The window sizes
  /// a new session as its child starts, so that resize can land after the prompt. This test resizes
  /// after the prompt on purpose.
  func testAResizeLeavesTheClickablePromptOnScreen() async throws {
    let (session, _) = try await startClickablePrompt(
      then: "trap 'stty size | sed \"s/^/S:/;s/ /x/\"' WINCH; while :; do sleep 0.05; done")

    session.resize(to: CGSize(width: 400, height: 200))

    let size = session.gridSize
    let expected = "S:\(size.rows)x\(size.columns)"

    try await waitUntil("stty to report \(expected)") { screen(session).contains(expected) }

    XCTAssertTrue(screen(session).contains("prompt>"), screen(session))
  }

  /// Proves the prompt fixture: with input on, a click on the prompt line is written to the child.
  /// Without this, the next test could pass because the fixture never takes a click.
  func testAClickOnAPromptIsWrittenWhileInputIsOn() async throws {
    let (session, row) = try await startClickablePrompt()

    try click(session, row: row, column: 12)

    try await waitUntil("the click to reach a pane that takes input") {
      screen(session).contains("^[[<")
    }
  }

  /// Catches a click that writes to a pane that takes no input. The child has not asked to hear
  /// the mouse, so the view lets the click through for selection, and only libghostty stands
  /// between the click and the prompt's click event.
  func testAClickOnAPromptWritesNothingWhileInputIsOff() async throws {
    let (session, row) = try await startClickablePrompt()

    session.acceptsInput = false

    try click(session, row: row, column: 12)

    session.acceptsInput = true
    session.send(text: "MARKWORD\n")

    try await waitUntil("the child to echo the marker") { screen(session).contains("MARKWORD") }
    XCTAssertFalse(
      screen(session).contains("^[["),
      "a click wrote to a pane that takes no input. Screen: \(screen(session))")
  }

  /// Catches a fix that drops every click while input is off. A drag across the prompt still
  /// selects text, so Copy is offered.
  func testADragStillSelectsTextWhileInputIsOff() async throws {
    let (session, row) = try await startClickablePrompt()
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    let copyItem = NSMenuItem(
      title: "Copy", action: #selector(TerminalMenuActions.copy(_:)), keyEquivalent: "c")

    session.acceptsInput = false

    XCTAssertFalse(view.validateMenuItem(copyItem), "Copy is enabled with nothing selected")

    try point(session, row: row, column: 1, type: .mouseMoved, modifiers: [])
    try point(session, row: row, column: 1, type: .leftMouseDown, modifiers: [])
    try point(session, row: row, column: 6, type: .leftMouseDragged, modifiers: [])
    try point(session, row: row, column: 6, type: .leftMouseUp, modifiers: [])

    XCTAssertTrue(view.validateMenuItem(copyItem), "the drag selected nothing")
  }

  /// A click and a drag on a child that hears the mouse write no report while input is off. This
  /// passed before libghostty refused the report itself, since the view checks first. It pins the
  /// rule and cannot show the window between the view's check and libghostty's lock.
  ///
  /// The second half proves the child really hears the mouse: with input on, the click is reported.
  func testAClickWritesNoMouseReportWhileInputIsOff() async throws {
    let session = try startProgram([
      "/bin/sh", "-c", "printf '\\033[?1003h\\033[?1006h'; echo MOUSEON; exec cat -v",
    ])

    try await waitUntil("the mouse modes") { screen(session).contains("MOUSEON") }

    session.acceptsInput = false

    try click(session, row: 2, column: 2)
    try point(session, row: 2, column: 6, type: .leftMouseDragged, modifiers: [])

    session.acceptsInput = true
    session.send(text: "MARKWORD\n")

    try await waitUntil("the child to echo the marker") { screen(session).contains("MARKWORD") }
    XCTAssertFalse(
      screen(session).contains("^[[<"),
      "a click wrote a mouse report to a pane that takes no input")

    try click(session, row: 2, column: 2)

    try await waitUntil("the click to be reported to a pane that takes input") {
      screen(session).contains("^[[<")
    }
  }

  /// Catches a fix that drops every wheel while input is off. Outside the alternate screen a
  /// scroll only moves the view over the scrollback, and writes nothing, so it still works.
  func testAScrollStillMovesTheScrollbackWhileInputIsOff() async throws {
    let session = try startProgram([
      "/bin/sh", "-c",
      "i=1; while [ $i -le 300 ]; do echo ROW-$i-END; i=$((i+1)); done; exec cat",
    ])
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    try await waitUntil("the last row") { screen(session).contains("ROW-300-END") }
    XCTAssertFalse(screen(session).contains("ROW-1-END"))

    session.acceptsInput = false

    let up = try wheel(400)

    try await waitUntil("the scroll to reach the first row") {
      view.scrollWheel(with: up)
      return screen(session).contains("ROW-1-END")
    }
  }

  /// Waits for the session's identity event, then checks the PID it names: a direct child of
  /// this process, running `login`, and started at the second the event reports.
  private func assertReportsLogin(
    _ session: any TerminalSession, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    var reported: TerminalProcessIdentity?

    session.onEvent = { event in
      if case .processStarted(let identity) = event { reported = identity }
    }

    try await waitUntil("the processStarted event") { reported != nil }

    let identity = try XCTUnwrap(reported, file: file, line: line)

    XCTAssertTrue(
      children(of: getpid()).contains(identity.pid), "the PID is not a direct child", file: file,
      line: line)

    // The child is setuid-root login, which proc_pidinfo refuses for this user, so read it with
    // sysctl.
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, identity.pid]
    var info = kinfo_proc()
    var command = ""

    // processStarted can arrive between the fork and the child's exec of login. Until that exec,
    // the child still carries this process's name, so the read waits for it. A child that is not
    // login never takes the name, and still fails below.
    let deadline = ContinuousClock.now + .seconds(10)

    repeat {
      var size = MemoryLayout<kinfo_proc>.size

      guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else {
        return XCTFail("no process info", file: file, line: line)
      }

      command = withUnsafeBytes(of: info.kp_proc.p_comm) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }

      if command == "login" { break }

      try await Task.sleep(for: .milliseconds(10))
    } while ContinuousClock.now < deadline

    XCTAssertEqual(command, "login", "the direct child is not login", file: file, line: line)
    XCTAssertEqual(
      Int(info.kp_proc.p_starttime.tv_sec), identity.started, "the start time is not the child's",
      file: file, line: line)
  }
}

/// A process of a session's tree, with the path its signal is expected to take.
private struct TreeMember: Sendable {
  let record: ProcessRecord
  let path: ExpectedSignalPath
}

/// Ends each member of a recorded tree, children first. A member that has already gone is fine.
private func endTree(_ members: [TreeMember]) {
  for member in members.reversed() {
    ProcessSender.signal(SIGKILL, member.record, expecting: member.path)
  }
}
