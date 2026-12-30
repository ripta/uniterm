import AppKit
import DirectoryTestSupport
import TerminalTestSupport
import Theme
import XCTest

@testable import TerminalSurface

/// Runs commands in real shells and reads them back through the session protocol.
///
/// The patch's own tests prove its bookkeeping from bytes. These prove what those cannot: that each
/// shell's patched integration script writes the marks, with the token, and that the numbers, the
/// results, and the text reach uniterm's types.
@MainActor
final class TerminalCommandTests: XCTestCase {
  private var sandbox: URL!
  private var home: URL!
  private var pasteboard: NSPasteboard!
  private var window: NSWindow!
  private var sessions: [any TerminalSession] = []
  private var engines: [GhosttyTerminalEngine] = []

  override func setUp() async throws {
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-commands-\(UUID().uuidString)", directoryHint: .isDirectory)
    home = sandbox.appending(path: "home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try write("", to: ".zshrc")

    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    for session in sessions { session.close() }
    sessions = []
    engines = []
    pasteboard.releaseGlobally()
    window.close()
    try? FileManager.default.removeItem(at: sandbox)
  }

  // MARK: Each shell

  func testZshReportsItsCommands() async throws { try await assertReportsCommands(.zsh) }
  func testBashReportsItsCommands() async throws { try await assertReportsCommands(.bash) }
  func testFishReportsItsCommands() async throws { try await assertReportsCommands(.fish) }
  func testElvishReportsItsCommands() async throws { try await assertReportsCommands(.elvish) }

  /// Catches a script that writes no mark, a mark without the token, a wrong exit code, or a command
  /// line that holds the prompt. It also catches a prompt with nothing typed that counts as a
  /// command, and a result that moves to another command.
  ///
  /// Then it shows a file that holds marks of its own, once the shell's marks have proved the token.
  /// None of them may change a command. A child's environment must hold no token, and an exported
  /// prompt must not carry one.
  private func assertReportsCommands(_ shell: TestShell) async throws {
    let forged = "\u{1B}]133;D;9\u{07}\u{1B}]133;A\u{07}fake \u{1B}]133;C\u{07}forged\n"
    try write(forged, to: "forged")

    // An exported prompt reaches every program, with whatever marks the script put in it.
    if shell == .zsh || shell == .bash {
      try write("export PS1='ready> '\n", to: shell == .zsh ? ".zshrc" : ".bash_profile")
    }

    let session = try startShell(shell)
    let first = try await prompt(of: session)

    XCTAssertNil(session.commands()?.lastFinished)

    let hello = try await run("/bin/echo 'hello  there'", in: session)
    XCTAssertGreaterThanOrEqual(hello.number.rawValue, first.rawValue)
    XCTAssertEqual(hello.exitCode, 0)
    XCTAssertEqual(try text(.line, of: hello.number, in: session), "/bin/echo 'hello  there'")
    XCTAssertEqual(try text(.output, of: hello.number, in: session), "hello  there\n")

    let failed = try await run("/bin/sh -c 'sleep 0.4; exit 7'", in: session)
    XCTAssertEqual(failed.exitCode, 7)
    XCTAssertGreaterThanOrEqual(failed.duration, .milliseconds(300))
    XCTAssertLessThan(failed.duration, .seconds(15))

    let idle = try await prompt(of: session)
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("a new prompt after an empty line") {
      guard let last = session.commands()?.visible.last else { return false }
      return last.state == .prompt && last.number != idle
    }
    XCTAssertEqual(session.commands()?.lastFinished, failed)
    XCTAssertThrowsError(try text(.line, of: idle, in: session)) {
      XCTAssertEqual($0 as? TerminalCommandReadError, .lineUnknown)
    }

    let shown = try await run("/bin/cat '\(home.path)/forged'", in: session)
    XCTAssertEqual(shown.exitCode, 0)
    XCTAssertEqual(try text(.output, of: shown.number, in: session), "fake forged\n")

    let listed = try await run("/usr/bin/env", in: session)
    let environment = try text(.output, of: listed.number, in: session)
    XCTAssertTrue(environment.contains("GHOSTTY_SHELL_FEATURES="), environment)
    XCTAssertFalse(environment.contains("GHOSTTY_SHELL_INTEGRATION_TOKEN"), environment)
    XCTAssertFalse(environment.contains("token="), environment)
    if shell == .zsh || shell == .bash {
      XCTAssertTrue(environment.contains("PS1="), environment)
    }

    let numbers = session.commands()?.visible.map(\.number.rawValue) ?? []
    XCTAssertEqual(numbers, numbers.sorted())
    XCTAssertEqual(Set(numbers).count, numbers.count)
  }

  /// Catches a token that two tabs share, and one that a shell without integration receives.
  func testEachShellGetsATokenOfItsOwn() async throws {
    let home = try XCTUnwrap(self.home)
    var tokens: [String] = []

    for name in ["one", "two"] {
      let session = try startShell(.zsh)
      _ = try await prompt(of: session)
      _ = try await run("print -r -- $_ghostty_token > '\(home.path)/\(name)'", in: session)
      tokens.append(try String(contentsOf: home.appending(path: name), encoding: .utf8))
    }

    XCTAssertNotEqual(tokens[0], tokens[1])
    for token in tokens {
      XCTAssertNotNil(token.wholeMatch(of: /;token=[0-9a-f]{32}\n/), token)
    }

    let plain = try start(
      .program(
        ["/bin/sh", "-c", "/usr/bin/env; echo DONE"], workingDirectory: .testing(home.path),
        fallbackDirectory: .testing(home.path)), shell: "/bin/zsh")
    try await waitUntil("the program's environment") { screen(plain).contains("DONE") }
    XCTAssertFalse(screen(plain).contains("INTEGRATION_TOKEN"), screen(plain))
  }

  /// Pins that whatever runs before the script can see the token, since only the script takes it out
  /// of the environment. These are two examples. fish runs the user's own `conf.d` files first. An
  /// elvish whose `rc.elv` does not load the module never runs the script at all, and every mark is
  /// then taken as it comes.
  func testAProgramStartedBeforeTheScriptSeesTheToken() async throws {
    let conf = home.appending(path: ".config/fish/conf.d", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: conf, withIntermediateDirectories: true)
    try write("/usr/bin/env > '\(home.path)/early'\n", to: ".config/fish/conf.d/early.fish")

    let fish = try startShell(.fish)
    _ = try await prompt(of: fish)
    let early = try String(contentsOf: home.appending(path: "early"), encoding: .utf8)
    XCTAssertTrue(early.contains("GHOSTTY_SHELL_INTEGRATION_TOKEN="), early)

    let elvish = try start(
      .loginShell(workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: TestShell.elvish.install(home: home, loadsIntegration: false))
    try await waitUntil("a prompt") { !screen(elvish).isEmpty }
    try enter("env | grep -c SHELL_INTEGRATION_TOKEN=; echo DO'NE'", in: elvish)
    try await waitUntil("the count") { screen(elvish).contains("DONE") }
    XCTAssertTrue(screen(elvish).contains("\n1\n"), screen(elvish))
    XCTAssertEqual(elvish.commands()?.hasMarks, false)
  }

  /// Catches a bash prompt that hands the token to every program. With `promptvars` off, bash cannot
  /// look the token up as it draws, so the prompt variables hold it, and an exported one is in each
  /// child's environment. `set -a` exports whatever the script assigns.
  ///
  /// Such a prompt loses its export. It keeps it with `promptvars` on, where the prompt holds only
  /// the name of the token's variable. `testBashReportsItsCommands` covers that.
  func testAnExportedBashPromptNeverCarriesTheToken() async throws {
    for extra in ["", "set -a\n"] {
      try write(
        "\(extra)shopt -u promptvars\nexport PS0='' PS1='ready> ' PS2='more> '\n",
        to: ".bash_profile")

      let session = try startShell(.bash)
      _ = try await prompt(of: session)

      for change in ["true", "PS1='again> '; export PS1"] {
        _ = try await run(change, in: session)
        let listed = try await run("/usr/bin/env", in: session)
        let environment = try text(.output, of: listed.number, in: session)
        XCTAssertTrue(environment.contains("GHOSTTY_SHELL_FEATURES="), environment)
        XCTAssertNil(environment.firstMatch(of: /token=[0-9a-f]{32}/), environment)
        XCTAssertFalse(environment.contains("\nPS1="), environment)
      }
    }
  }

  /// Catches the same leak from a prompt of two lines that holds its line break as it is, where the
  /// script adds a mark with the token after the break. It also catches such a prompt recording no
  /// command, or reading one back with the prompt in front once bash draws the last line again.
  func testAnExportedBashPromptOfTwoLinesNeverCarriesTheToken() async throws {
    for extra in ["", "set -a\n"] {
      try write(
        "\(extra)shopt -u promptvars\nexport PS1=$'top line\\nready> '\n", to: ".bash_profile")

      let session = try startShell(.bash)
      _ = try await prompt(of: session)

      session.resize(to: CGSize(width: 500, height: 400))
      try await settle { screen(session).hashValue }
      try await waitUntil("the prompt drawn again") {
        screen(session).hasSuffix("ready> ") || screen(session).hasSuffix("ready>")
      }

      for change in ["true", "PS1=$'again\\nready> '; export PS1"] {
        let changed = try await run(change, in: session)
        XCTAssertEqual(try text(.line, of: changed.number, in: session), change)

        let listed = try await run("/usr/bin/env", in: session)
        XCTAssertEqual(try text(.line, of: listed.number, in: session), "/usr/bin/env")
        let environment = try text(.output, of: listed.number, in: session)
        XCTAssertTrue(environment.contains("GHOSTTY_SHELL_FEATURES="), environment)
        XCTAssertNil(environment.firstMatch(of: /token=[0-9a-f]{32}/), environment)
        XCTAssertFalse(environment.contains("\nPS1="), environment)
      }
    }
  }

  // MARK: Prompts

  /// Catches a bash prompt that writes the name of the token's variable in its marks, and a script
  /// that never marks a command's start. With `promptvars` off, bash expands no variable in a
  /// prompt, and runs nothing from `PS0`.
  func testBashMarksItsPromptWithoutPromptVariables() async throws {
    try write("shopt -u promptvars\nPS1='ready> '\n", to: ".bash_profile")

    let session = try startShell(.bash)
    _ = try await prompt(of: session)

    let result = try await run("(exit 3)", in: session)
    XCTAssertEqual(result.exitCode, 3)
    XCTAssertEqual(try text(.line, of: result.number, in: session), "(exit 3)")

    // Turned on again, a prompt marks itself the usual way.
    _ = try await run("shopt -s promptvars", in: session)
    let after = try await run("(exit 4)", in: session)
    XCTAssertEqual(try text(.line, of: after.number, in: session), "(exit 4)")
  }

  /// Catches a command line read back with part of the prompt in front, in bash after a resize. A
  /// theme such as starship puts a real line break in `PS1`, and bash redraws only the last line of
  /// the prompt, which then has no mark of its own.
  func testABashPromptOfTwoLinesReadsItsCommandAfterAResize() async throws {
    try write("PS1=$'top line\\nready> '\n", to: ".bash_profile")

    let session = try startShell(.bash)
    _ = try await prompt(of: session)

    for width in [500, 700, 420] {
      session.resize(to: CGSize(width: width, height: 400))

      // bash draws the last line of the prompt again, once the new size reaches it.
      try await settle { screen(session).hashValue }
      try await waitUntil("the prompt drawn again") {
        screen(session).hasSuffix("ready> ") || screen(session).hasSuffix("ready>")
      }
    }

    let result = try await run("/bin/echo again", in: session)
    XCTAssertEqual(
      try text(.line, of: result.number, in: session), "/bin/echo again", screen(session))
    XCTAssertEqual(try text(.output, of: result.number, in: session), "again\n")
  }

  /// Catches a script that puts a mark inside a command substitution that holds a line break, which
  /// breaks the prompt's syntax. Such a prompt gets no mark at its line breaks.
  func testABashPromptWithALineBreakInASubstitutionStillDraws() async throws {
    try write("PS1=$'$(printf top\\n)\\nready> '\n", to: ".bash_profile")

    let session = try startShell(.bash)
    _ = try await prompt(of: session)

    let result = try await run("/bin/echo again", in: session)
    XCTAssertEqual(result.exitCode, 0)
    XCTAssertTrue(screen(session).contains("top\nready> "), screen(session))
    XCTAssertFalse(screen(session).contains("syntax error"), screen(session))
  }

  /// Catches a script that writes no mark of its own when a prompt framework's mark is already in
  /// the prompt. The framework's mark has no token, so nothing would be numbered.
  func testAPromptFrameworksMarkDoesNotReplaceTheScripts() async throws {
    try write(
      """
      precmd_functions+=(theme)
      theme() { PS1=$'%{\\e]133;A\\a%}theme> %{\\e]133;B\\a%}' }

      """, to: ".zshrc")

    let session = try startShell(.zsh)
    _ = try await prompt(of: session)

    for code in 1...3 {
      let result = try await run("(exit \(code))", in: session)
      XCTAssertEqual(result.exitCode, code)
      XCTAssertEqual(try text(.line, of: result.number, in: session), "(exit \(code))")
    }
  }

  /// Catches a right prompt read as part of the command line, and a theme that draws its prompt
  /// again counted as a new command. The prompt has two lines, and a resize makes zsh redraw it.
  func testARedrawnPromptWithARightSideIsOneCommand() async throws {
    try write(
      "PS1=$'top line\\nready> '\nRPROMPT=right\nTRAPWINCH() { zle && zle reset-prompt }\n",
      to: ".zshrc")

    let session = try startShell(.zsh)
    let number = try await prompt(of: session)

    for width in [500, 700, 420] {
      session.resize(to: CGSize(width: width, height: 400))
      let columns = session.gridSize.columns
      try await waitUntil("the prompt drawn for \(columns) columns") {
        screen(session).split(separator: "\n").contains { $0.hasSuffix("right") }
      }
      XCTAssertEqual(session.commands()?.visible.last?.number, number)
    }

    let result = try await run("true", in: session)
    XCTAssertEqual(result.number, number)
    XCTAssertEqual(try text(.line, of: number, in: session), "true")
  }

  /// Catches bash's second mark for one prompt, or a continuation prompt, counted as a command. It
  /// also catches a line of more than one row that loses its later rows.
  func testAContinuedLineInBashIsOneCommand() async throws {
    let session = try startShell(.bash)
    let number = try await prompt(of: session)

    session.send(text: "echo one \\")
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the continuation prompt") { screen(session).contains("\n> ") }
    XCTAssertEqual(session.commands()?.visible.last?.number, number)

    let result = try await run("two", in: session)
    XCTAssertEqual(result.number, number)
    XCTAssertEqual(try text(.output, of: number, in: session), "one two\n")
    XCTAssertEqual(session.commands()?.visible.count, 2)
  }

  // MARK: Rows

  /// Catches a command whose rows are lost, or whose text changes, when a resize reflows them. The
  /// output has a blank row and a row that wraps.
  func testAReflowKeepsEachCommandsRows() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)

    let long = String(repeating: "0123456789", count: 9)
    let output = "top\n\n\(long)\n\nend\n"
    let result = try await run("print 'top\\n\\n\(long)\\n\\nend'", in: session)
    let after = try await run("(exit 4)", in: session)

    for width in [300, 800, 420] {
      session.resize(to: CGSize(width: width, height: 400))
      _ = try await prompt(of: session)

      XCTAssertEqual(try text(.output, of: result.number, in: session), output, "\(width)")

      let commands = try XCTUnwrap(session.commands()).visible
      let shown = try XCTUnwrap(commands.first { $0.number == result.number })
      let lines = screen(session).split(separator: "\n", omittingEmptySubsequences: false)

      // The text leaves out blank rows at the top of the view, so only distances compare.
      let top = try XCTUnwrap(lines.firstIndex(of: "top"))
      let end = try XCTUnwrap(lines.lastIndex(of: "end"))
      let next = try XCTUnwrap(lines.firstIndex { $0.hasSuffix("(exit 4)") })
      let below = try XCTUnwrap(commands.first { $0.number == after.number })
      XCTAssertEqual(end - top, shown.output.count - 1, "\(width)")
      XCTAssertEqual(next - top, below.line.lowerBound - shown.output.lowerBound, "\(width)")
      XCTAssertEqual(shown.result.exitCode, 0)
      XCTAssertEqual(commands.first { $0.number == after.number }?.result, after)

      for (above, below) in zip(commands, commands.dropFirst()) {
        XCTAssertEqual(above.rows.upperBound, below.rows.lowerBound, "\(width)")
      }
    }
  }

  /// Catches a result that moves to another command once scrollback drops the oldest, and a dropped
  /// command that still reads. The command that fills the scrollback loses its own prompt and is
  /// still found by the rows that are left. The output is read in pieces.
  func testTrimmingDropsTheOldestCommandsOnly() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)

    let oldest = try await run("(exit 3)", in: session)
    let large = try await run("seq 400000; (exit 5)", in: session, timeout: .seconds(120))
    let newest = try await run("(exit 6)", in: session)

    for part in [TerminalCommandPart.line, .output] {
      XCTAssertThrowsError(try text(part, of: oldest.number, in: session)) {
        XCTAssertEqual($0 as? TerminalCommandReadError, .gone)
      }
    }

    XCTAssertEqual(large.exitCode, 5)
    XCTAssertEqual(session.commands()?.lastFinished, newest)

    let commands = try XCTUnwrap(session.commands()).visible
    let shown = try XCTUnwrap(commands.first { $0.number == large.number })
    XCTAssertEqual(shown.result, large)
    XCTAssertFalse(shown.startsInView)

    // What is left of the command is at the top of the scrollback, and its prompt is not.
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    XCTAssertTrue(view.bindingAction("scroll_to_top"))
    try await waitUntil("the top") { session.commands()?.visible.last?.number == large.number }
    XCTAssertEqual(session.commands()?.visible.map(\.startsInView), [false])

    let start = try session.readCommand(large.number, part: .output, from: nil, maxRows: 1000)
    XCTAssertTrue(start.isTrimmed)
    XCTAssertNotNil(start.next)

    let rows = try text(.output, of: large.number, in: session).split(separator: "\n")
    XCTAssertEqual(rows.last, "400000")
    XCTAssertEqual(rows.compactMap { Int($0) }, Array((400_001 - rows.count)...400_000))
  }

  /// Catches a command that survives a clear or a reset, at its old place or at the top of the
  /// screen, and a number given out a second time.
  ///
  /// The `clear` that macOS brings only scrolls the screen into scrollback, so its command must
  /// leave the view and still read right. The other two erase scrollback as well.
  func testAClearAndAResetEndTheirCommands() async throws {
    let session = try startShell(.zsh)
    var last = try await prompt(of: session)

    for (clear, erases) in [
      ("/usr/bin/clear", false), ("printf '\\033[H\\033[2J\\033[3J'", true),
      ("printf '\\033c'", true),
    ] {
      let before = try await run("echo text", in: session)
      XCTAssertEqual(before.number, last)

      let clearing = try await run(clear, in: session)
      last = try await prompt(of: session)

      XCTAssertLessThan(before.number.rawValue, clearing.number.rawValue)
      XCTAssertLessThan(clearing.number.rawValue, last.rawValue)
      XCTAssertFalse(
        session.commands()?.visible.contains { $0.number == before.number } ?? true, clear)

      if erases {
        XCTAssertThrowsError(try text(.output, of: before.number, in: session), clear) {
          XCTAssertEqual($0 as? TerminalCommandReadError, .gone)
        }
      } else {
        XCTAssertEqual(try text(.output, of: before.number, in: session), "text\n")
      }
    }

    session.perform(.clearScreen)
    try await waitUntil("the menu's clear") {
      session.commands()?.visible.map(\.state) == [.prompt]
    }
  }

  // MARK: Jumps

  /// Catches a jump that lands on the wrong prompt or leaves it out of sight, one from a command on
  /// screen that does not go past it, and one that stops at a mark a file drew. It also catches a
  /// jump that types into the shell.
  func testJumpsGoFromPromptToPrompt() async throws {
    try write("\u{1B}]133;A\u{07}fake \u{1B}]133;C\u{07}forged\n", to: "forged")

    let session = try startShell(.zsh)
    let first = try await prompt(of: session)
    XCTAssertNil(session.jumpToCommand(.next, from: first), "no prompt lies below the only one")

    let long = try await run("seq 60", in: session)
    let shown = try await run("/bin/cat '\(home.path)/forged'; seq 60", in: session)
    let short = try await run("true", in: session)
    let idle = try await prompt(of: session)

    func atTop(_ number: TerminalCommandNumber) -> Bool {
      let commands = session.commands()?.visible
      return commands?.first?.number == number && commands?.first?.startsInView == true
    }

    // With nothing to go from at the bottom, back is the newest command that ran, and forward is
    // nowhere.
    XCTAssertNil(session.jumpToCommand(.next, from: nil))
    XCTAssertEqual(session.jumpToCommand(.previous, from: nil), short.number)
    XCTAssertEqual(session.jumpToCommand(.previous, from: short.number), shown.number)
    XCTAssertTrue(atTop(shown.number), "\(String(describing: session.commands()))")
    XCTAssertEqual(session.jumpToCommand(.previous, from: shown.number), long.number)
    XCTAssertTrue(atTop(long.number))
    XCTAssertNil(session.jumpToCommand(.previous, from: long.number))
    XCTAssertTrue(atTop(long.number), "a jump with nowhere to go moved the view")

    // Scrolled up with nothing to go from, a jump starts at the top of the view.
    XCTAssertEqual(session.jumpToCommand(.next, from: nil), shown.number)
    XCTAssertEqual(session.jumpToCommand(.previous, from: nil), long.number)

    XCTAssertEqual(session.jumpToCommand(.next, from: long.number), shown.number)
    XCTAssertTrue(atTop(shown.number))

    // The last two prompts are near enough the bottom to stay where they are.
    XCTAssertEqual(session.jumpToCommand(.next, from: shown.number), short.number)
    let resting = session.commands()?.visible.map(\.rows)
    XCTAssertEqual(session.jumpToCommand(.next, from: short.number), idle)
    XCTAssertEqual(session.commands()?.visible.map(\.rows), resting)
    XCTAssertNil(session.jumpToCommand(.next, from: idle))
    XCTAssertEqual(session.jumpToCommand(.previous, from: idle), short.number)

    let after = try await run("echo after", in: session)
    XCTAssertEqual(try text(.line, of: after.number, in: session), "echo after")
  }

  /// Catches a first jump back that passes every command on screen for one scrolled out of sight,
  /// and a count of the commands started that stands still.
  func testAJumpFromTheBottomReachesACommandOnScreen() async throws {
    let session = try startShell(.zsh)
    let idle = try await prompt(of: session)
    XCTAssertNil(session.jumpToCommand(.previous, from: nil), "\(idle) has run nothing")

    let first = try await run("true", in: session)
    let started = try XCTUnwrap(session.commands()).startedCount
    let second = try await run("echo two", in: session)
    XCTAssertEqual(session.commands()?.startedCount, started + 1)

    XCTAssertEqual(session.jumpToCommand(.previous, from: nil), second.number)
    XCTAssertEqual(session.jumpToCommand(.previous, from: second.number), first.number)
  }

  /// Catches a jump that moves the view under a full screen program, and one in a tab whose shell
  /// marks nothing.
  func testAJumpGoesNowhereWithoutMarksOrOnTheAlternateScreen() async throws {
    let plain = try start(
      .program(
        ["/bin/sh", "-c", "seq 200; echo DONE; exec sleep 600"],
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    try await waitUntil("the program's output") { screen(plain).contains("DONE") }

    let resting = screen(plain)
    XCTAssertNil(plain.jumpToCommand(.previous, from: nil))
    XCTAssertNil(plain.jumpToCommand(.next, from: nil))
    XCTAssertEqual(screen(plain), resting)

    let session = try startShell(.zsh)
    _ = try await prompt(of: session)
    let done = try await run("true", in: session)
    try enter("printf '\\033[?1049h'; read key; printf '\\033[?1049l'", in: session)
    try await waitUntil("the alternate screen") { session.commands()?.isAlternateScreen == true }

    XCTAssertNil(session.jumpToCommand(.previous, from: nil))
    XCTAssertNil(session.jumpToCommand(.previous, from: done.number))
  }

  /// Measures what a jump costs on the main thread over a full scrollback: with prompts far apart,
  /// and from the top of a long run of text that came before the first prompt, as a noisy
  /// `.zshrc` leaves. The bound is loose, and the numbers are printed to be recorded.
  func testAJumpOverAFullScrollbackStaysQuick() async throws {
    var slowest = Duration.zero

    func timed(
      _ session: any TerminalSession, _ direction: TerminalCommandJump
    ) -> TerminalCommandNumber? {
      let start = ContinuousClock.now
      let landed = session.jumpToCommand(direction, from: nil)
      let cost = start.duration(to: .now)
      slowest = max(slowest, cost)
      print("jump cost: \(direction) \(cost)")

      return landed
    }

    // The scroll runs on the terminal's own thread, so it is waited for.
    func scrollToTop(
      _ session: any TerminalSession, until there: (TerminalCommands) -> Bool
    ) async throws {
      let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
      XCTAssertTrue(view.bindingAction("scroll_to_top"))
      try await waitUntil("the top") { session.commands().map(there) == true }
    }

    try write("seq 200000\n", to: ".zshrc")
    let noisy = try startShell(.zsh)
    let only = try await prompt(of: noisy)
    try await scrollToTop(noisy) { $0.visible.isEmpty }
    XCTAssertEqual(timed(noisy, .next), only)

    try write("", to: ".zshrc")
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)
    let oldest = try await run("true", in: session)
    _ = try await run("seq 400000", in: session, timeout: .seconds(120))

    // The scrollback dropped the first command, so the only prompts left are at the bottom.
    XCTAssertThrowsError(try text(.output, of: oldest.number, in: session))
    try await scrollToTop(session) { $0.visible.map(\.startsInView) == [false] }
    XCTAssertNil(timed(session, .previous))
    XCTAssertNotNil(timed(session, .next))

    XCTAssertLessThan(slowest, .milliseconds(500))
  }

  // MARK: Restore

  func testZshRestoresItsCommands() async throws { try await assertRestoresCommands(.zsh) }
  func testBashRestoresItsCommands() async throws { try await assertRestoresCommands(.bash) }
  func testFishRestoresItsCommands() async throws { try await assertRestoresCommands(.fish) }
  func testElvishRestoresItsCommands() async throws { try await assertRestoresCommands(.elvish) }

  /// Catches a restore that loses a command, its rows, its code, its duration, its line, or its
  /// output, and one that leaves it out of reach of a jump or a copy. It also catches a replayed
  /// command that reports a finish, as if it ran again.
  private func assertRestoresCommands(_ shell: TestShell) async throws {
    let path = try shell.install(home: home)
    let first = try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: path)
    _ = try await prompt(of: first)

    var results: [TerminalCommandResult] = []
    for command in ["/bin/echo one", "/usr/bin/printf 'two\\n\\nfour\\n'", "/bin/sh -c 'exit 3'"] {
      results.append(try await run(command, in: first))
    }

    // fish marks its prompt before it draws it, and a prompt with no text is not saved.
    try await waitUntil("the drawn prompt") {
      (first.commands()?.visible.last?.firstRowTextEnd ?? 0) > 0
    }

    let rows = try XCTUnwrap(first.commands()).visible.map(\.rows.count)
    let lines = try results.map { try text(.line, of: $0.number, in: first) }
    let outputs = try results.map { try text(.output, of: $0.number, in: first) }

    let saved = try XCTUnwrap(first.scrollbackWithCommands())
    XCTAssertEqual(saved.commands.count, 4, "three commands and the idle prompt: \(saved)")
    XCTAssertNil(saved.commands.last?.output)
    first.close()

    var finishes = 0
    let second = try restore(saved, shell: path)
    second.onEvent = { event in
      if case .commandFinished = event { finishes += 1 }
    }
    // What a shell prints before its first prompt, as fish prints its greeting, takes a number of its
    // own, so the count of commands in view differs by shell.
    try await waitUntil("the restored commands and a new prompt") {
      guard let commands = second.commands(), !second.isRunningSomething else { return false }
      return commands.visible.count > 4 && commands.visible.last?.state == .prompt
    }

    let restored = try XCTUnwrap(second.commands())
    let commands = Array(restored.visible.prefix(3))
    XCTAssertEqual(commands.map(\.state), [.finished, .finished, .finished])
    XCTAssertEqual(commands.map(\.result.exitCode), [0, 0, 3])
    XCTAssertEqual(commands.map(\.result.duration), results.map(\.duration))
    XCTAssertEqual(commands.map(\.rows.count), Array(rows.prefix(3)))
    XCTAssertEqual(restored.visible[3].state, .prompt)
    XCTAssertEqual(restored.lastFinished?.exitCode, 3)
    XCTAssertEqual(restored.lastFinished?.duration, results[2].duration)
    XCTAssertEqual(try commands.map { try text(.line, of: $0.number, in: second) }, lines)
    XCTAssertEqual(try commands.map { try text(.output, of: $0.number, in: second) }, outputs)

    XCTAssertEqual(second.jumpToCommand(.previous, from: nil), commands[2].number)
    XCTAssertEqual(second.jumpToCommand(.previous, from: commands[2].number), commands[1].number)

    let line = await second.copyCommand(commands[0].number, part: .line).value
    XCTAssertEqual(line, .copied(trimmed: false))
    XCTAssertEqual(pasteboard.string(forType: .string), "/bin/echo one")
    let output = await second.copyCommand(commands[1].number, part: .output).value
    XCTAssertEqual(output, .copied(trimmed: false))
    XCTAssertEqual(pasteboard.string(forType: .string), "two\n\nfour")

    // The new shell's own command goes on from there, and only it reports a finish.
    XCTAssertEqual(finishes, 0)
    let after = try await run("/bin/echo after", in: second)
    XCTAssertEqual(after.exitCode, 0)
    try await waitUntil("its finish") { finishes == 1 }
  }

  /// Catches a command still running at the save that comes back running, or with a code, and an
  /// idle prompt that comes back with a result.
  func testACommandRunningAtTheSaveComesBackClosedWithNoCode() async throws {
    let path = try TestShell.zsh.install(home: home)
    let first = try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: path)
    _ = try await prompt(of: first)
    try enter("echo begun; sleep 600", in: first)
    try await waitUntil("its output") {
      first.commands()?.visible.last?.state == .running && screen(first).contains("\nbegun")
    }

    let saved = try XCTUnwrap(first.scrollbackWithCommands())
    XCTAssertEqual(saved.commands.map(\.exitCode), [nil])
    XCTAssertNotNil(saved.commands.first?.output)
    first.close()

    let second = try restore(saved, shell: path)
    _ = try await prompt(of: second)

    let command = try XCTUnwrap(second.commands()?.visible.first)
    XCTAssertEqual(command.state, .finished)
    XCTAssertNil(command.result.exitCode)
    XCTAssertEqual(try text(.output, of: command.number, in: second), "begun\n")
    XCTAssertNil(second.commands()?.lastFinished?.exitCode)
  }

  /// Catches a restored command that takes in what the next session writes before its first prompt,
  /// at the save after that. A command still running at a quit comes back as the last one, with
  /// nothing but the next session's own output below it.
  func testTwoRestoresKeepACommandsRowsItsOwn() async throws {
    let path = try TestShell.zsh.install(home: home)
    let first = try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: path)
    _ = try await prompt(of: first)
    try enter("echo begun; sleep 600", in: first)
    try await waitUntil("its output") {
      first.commands()?.visible.last?.state == .running && screen(first).contains("\nbegun")
    }
    let saved = try XCTUnwrap(first.scrollbackWithCommands())
    first.close()

    try write("echo greeting\n", to: ".zshrc")
    let second = try restore(saved, shell: path)
    _ = try await prompt(of: second)
    XCTAssertTrue(screen(second).contains("greeting"), screen(second))
    let again = try XCTUnwrap(second.scrollbackWithCommands())
    second.close()

    try write("", to: ".zshrc")
    let third = try restore(again, shell: path)
    _ = try await prompt(of: third)

    let command = try XCTUnwrap(third.commands()?.visible.first)
    XCTAssertEqual(try text(.output, of: command.number, in: third), "begun\n")
    XCTAssertEqual(command.rows.count, 2, "\(screen(third))")
  }

  /// Catches a command line that fills its mark and is lost in libghostty, with the command's start.
  func testALongCommandLineReachesARestoredCommand() async throws {
    let line = String(repeating: "a", count: ScrollbackReplay.lineLimit)
    let session = try restore(
      TerminalScrollback(
        text: "$ a\n",
        commands: [TerminalSavedCommand(prompt: 0, output: 4, end: 4, exitCode: 1, line: line)]),
      shell: TestShell.zsh.install(home: home))
    _ = try await prompt(of: session)

    let command = try XCTUnwrap(session.commands()?.visible.first)
    XCTAssertEqual(command.result.exitCode, 1)
    XCTAssertEqual(try text(.line, of: command.number, in: session), line)
  }

  /// Catches a restore that switches the token filter off or leaves a program's marks in force, so a
  /// file that holds marks could add a command to a restored tab.
  func testAFileOfMarksChangesNothingAfterARestore() async throws {
    try write("\u{1B}]133;D;9\u{07}\u{1B}]133;A\u{07}fake \u{1B}]133;C\u{07}forged\n", to: "forged")
    let path = try TestShell.zsh.install(home: home)
    let session = try restore(savedByHand(), shell: path)
    _ = try await prompt(of: session)

    let shown = try await run("/bin/cat forged", in: session)

    XCTAssertEqual(shown.exitCode, 0)
    XCTAssertEqual(try text(.output, of: shown.number, in: session), "fake forged\n")
    // The restored command, the new session's login lines, which belong to no command, the cat, and
    // the prompt.
    XCTAssertEqual(session.commands()?.visible.map(\.result.exitCode), [3, nil, 0, nil])
    XCTAssertEqual(
      session.commands()?.visible.map(\.state), [.finished, .prompt, .finished, .prompt])
  }

  /// Catches a replay that switches the token filter on for a shell that never sends the token. zsh
  /// takes the token from the environment, and then becomes fish, whose marks have none.
  func testAShellWithoutTheTokenKeepsItsMarksAfterARestore() async throws {
    let fish = try TestShell.fish.install(home: home)
    try write("exec '\(fish)'\n", to: ".zshrc")

    let session = try restore(savedByHand(), shell: TestShell.zsh.install(home: home))
    _ = try await prompt(of: session)
    let failed = try await run("/bin/sh -c 'exit 7'", in: session)

    XCTAssertEqual(failed.exitCode, 7)
    XCTAssertEqual(session.commands()?.visible.first?.result.exitCode, 3)
  }

  /// Catches a nonce that reaches the shell, its start-up files, or what it starts. Such a program
  /// could write marks that count, for as long as the replay lasts.
  func testTheReplaysNonceReachesNoEnvironment() async throws {
    let nonce = "0123456789abcdef0123456789abcdef"
    try write("env > \"$HOME/at-start-up\"\n", to: ".zshrc")
    let session = try restore(savedByHand(), shell: TestShell.zsh.install(home: home), nonce: nonce)
    _ = try await prompt(of: session)
    XCTAssertEqual(session.commands()?.visible.first?.result.exitCode, 3, "the replay ran")

    let listed = try await run("/usr/bin/env; /bin/ps -E -ww -p $$", in: session)
    let seen = try text(.output, of: listed.number, in: session)
    let atStartUp = try String(contentsOf: home.appending(path: "at-start-up"), encoding: .utf8)

    XCTAssertTrue(seen.contains("HOME="), seen)
    for environment in [seen, atStartUp] {
      XCTAssertFalse(environment.contains(nonce), environment)
      XCTAssertFalse(environment.contains("REPLAY"), environment)
    }

    // The shell's first mark ended the replay, so a mark with the nonce is a program's now.
    let forged = try await run("printf '\\033]133;D;9;replay=\(nonce)\\007'", in: session)
    XCTAssertEqual(forged.exitCode, 0)
  }

  /// Catches a shell with no integration that gets no commands back, or keeps showing the replay as
  /// its scrollback after it is over.
  func testAShellWithNoMarksStillGetsItsCommandsBack() async throws {
    let session = try restore(savedByHand(), shell: "/bin/bash")
    try await waitUntil("the replayed command") {
      session.commands()?.visible.first?.result.exitCode == 3
    }
    try enter("echo AFTERWARDS", in: session)

    try await waitUntil("output after the replay") {
      session.scrollbackText()?.contains("\nAFTERWARDS") == true
    }

    // What the shell writes is not the restored command's, so no stripe runs beside it.
    XCTAssertEqual(session.commands()?.visible.first?.rows.count, 2)
  }

  /// Catches marks read from the alternate screen, whose text they do not fit.
  func testTheAlternateScreensTextIsSavedWithNoCommands() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)
    _ = try await run("true", in: session)

    try enter("printf '\\033[?1049hFULL'; sleep 600", in: session)
    try await waitUntil("the alternate screen") {
      session.commands()?.isAlternateScreen == true && screen(session).contains("FULL")
    }

    let saved = try XCTUnwrap(session.scrollbackWithCommands())
    XCTAssertTrue(saved.text.contains("FULL"), saved.text)
    XCTAssertEqual(saved.commands, [])
  }

  /// Measures what a save costs on the main thread, as a quit pays it for each tab: over a full
  /// scrollback with few commands, and with a command on every other row. The bound is loose, and
  /// the numbers are printed to be recorded.
  func testSavingAFullScrollbackStaysQuick() async throws {
    var slowest = Duration.zero

    func timed(_ session: any TerminalSession, _ label: String) -> TerminalScrollback? {
      var saved: TerminalScrollback?
      var costs: [Duration] = []

      for _ in 0..<5 {
        let start = ContinuousClock.now
        saved = session.scrollbackWithCommands()
        costs.append(start.duration(to: .now))
      }

      let start = ContinuousClock.now
      _ = session.scrollbackText()
      let textAlone = start.duration(to: .now)

      costs.sort()
      slowest = max(slowest, costs[4])
      print(
        "save cost: \(label): median \(costs[2]), most \(costs[4]), text alone \(textAlone), "
          + "\(saved?.commands.count ?? 0) commands, \(saved?.text.utf8.count ?? 0) bytes")

      return saved
    }

    // What a session's start pays on the main thread to show that output again.
    func timedRestore(_ saved: TerminalScrollback, _ label: String) throws {
      var start = ContinuousClock.now
      let prepared = try XCTUnwrap(ScrollbackText.prepared(saved))
      let preparing = start.duration(to: .now)

      start = .now
      let composed = ScrollbackReplay.compose(
        prepared, nonce: "0123456789abcdef0123456789abcdef")
      let composing = start.duration(to: .now)

      slowest = max(slowest, preparing + composing)
      print(
        "restore cost: \(label): prepared \(preparing), compose \(composing), "
          + "\(composed.utf8.count) bytes")
    }

    let session = try startShell(.zsh)
    _ = try await prompt(of: session)
    _ = try await run("seq 400000", in: session, timeout: .seconds(120))
    try timedRestore(XCTUnwrap(timed(session, "one long output")), "one long output")

    // Marks with no token, from a program in a tab whose shell has not marked yet.
    let program = try start(
      .program(
        [
          "/bin/sh", "-c",
          "awk 'BEGIN { for (i = 0; i < 30000; i++) printf "
            + "\"\\033]133;A\\007$ \\033]133;B\\007c\\n\\033]133;C\\007o\\n\\033]133;D;0\\007\" }'; "
            + "echo DONE; sleep 600",
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    try await waitUntil("the commands", timeout: .seconds(120)) { screen(program).contains("DONE") }
    let saved = try XCTUnwrap(timed(program, "many commands"))
    XCTAssertGreaterThan(saved.commands.count, 10_000)
    try timedRestore(saved, "many commands")

    XCTAssertLessThan(slowest, .seconds(1))
  }

  /// Saved output as an earlier session would hand it over: one failed command and its output.
  private func savedByHand() -> TerminalScrollback {
    TerminalScrollback(
      text: "% false\nfailed\n",
      commands: [
        TerminalSavedCommand(
          prompt: 0, input: [2], output: 8, end: 15, exitCode: 3, nanoseconds: 2_500_000_000,
          line: "false")
      ])
  }

  // MARK: Copies

  /// Catches a wrapped line copied with breaks in it, blank lines left at the end, and a line that
  /// holds the prompt.
  func testACopyPutsACommandsTextOnTheClipboard() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)

    let long = String(repeating: "0123456789", count: 30)
    let result = try await run("print 'one\\n\\n\(long)\\n\\n\\n'", in: session)

    let output = await session.copyCommand(result.number, part: .output).value
    XCTAssertEqual(output, .copied(trimmed: false))
    XCTAssertEqual(pasteboard.string(forType: .string), "one\n\n\(long)")

    let line = await session.copyCommand(result.number, part: .line).value
    XCTAssertEqual(line, .copied(trimmed: false))
    XCTAssertEqual(
      pasteboard.string(forType: .string), "print 'one\\n\\n\(long)\\n\\n\\n'")
  }

  /// Catches Copy Command Line reading the prompt, or nothing, in a shell that sends its line and in
  /// one whose line is read from the grid.
  func testEachShellsLineCopies() async throws {
    for shell in TestShell.allCases {
      let session = try startShell(shell)
      _ = try await prompt(of: session)
      let result = try await run("/bin/echo 'hello  there'", in: session)

      let outcome = await session.copyCommand(result.number, part: .line).value
      XCTAssertEqual(outcome, .copied(trimmed: false), "\(shell)")
      XCTAssertEqual(pasteboard.string(forType: .string), "/bin/echo 'hello  there'", "\(shell)")
    }
  }

  /// Catches a command with nothing to copy that empties the clipboard or writes a blank string: one
  /// that printed nothing, one whose output is only blank lines, and a prompt that ran nothing.
  func testACommandWithNothingToCopyWritesNothing() async throws {
    let session = try startShell(.zsh)
    let idle = try await prompt(of: session)
    pasteboard.clearContents()
    pasteboard.setString("before", forType: .string)

    for part in [TerminalCommandPart.line, .output] {
      let outcome = await session.copyCommand(idle, part: part).value
      XCTAssertEqual(outcome, part == .line ? .lineUnknown : .nothingToCopy, "\(part)")
    }

    for command in ["true", "print '\\n\\n'"] {
      let result = try await run(command, in: session)
      let outcome = await session.copyCommand(result.number, part: .output).value
      XCTAssertEqual(outcome, .nothingToCopy, command)
    }

    XCTAssertEqual(pasteboard.string(forType: .string), "before")
  }

  /// Catches text printed after a command ends copied with its output, and a job notice printed
  /// while the next command still runs left out of it. zsh prints such a notice before the end mark.
  func testTextAfterTheEndIsNotPartOfTheOutput() async throws {
    let program = try start(
      .program(
        [
          "/bin/sh", "-c",
          "printf '\\033]133;A\\007$ \\033]133;B\\007x\\r\\n\\033]133;C\\007out\\r\\n"
            + "\\033]133;D;0\\007late notice\\r\\n\\033]133;A\\007$ \\033]133;B\\007'; exec sleep 600",
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    try await waitUntil("both prompts") { program.commands()?.visible.count == 2 }
    let first = try XCTUnwrap(program.commands()?.visible.first)
    XCTAssertTrue(screen(program).contains("late notice"))

    let outcome = await program.copyCommand(first.number, part: .output).value
    XCTAssertEqual(outcome, .copied(trimmed: false))
    XCTAssertEqual(pasteboard.string(forType: .string), "out")

    let shell = try startShell(.zsh)
    _ = try await prompt(of: shell)
    let result = try await run("sleep 0.1 & sleep 1", in: shell)
    let noticed = await shell.copyCommand(result.number, part: .output).value
    XCTAssertEqual(noticed, .copied(trimmed: false))
    XCTAssertTrue(
      pasteboard.string(forType: .string)?.contains("done") == true,
      pasteboard.string(forType: .string) ?? "nothing")
  }

  /// Catches a copy that reaches the replayed text of an earlier session, which holds no command. The
  /// text reads like a prompt, a typed line, and its output, marks and all. The replay drops the
  /// marks' control characters, so what is left must stay out of every command's line and output.
  func testACopyNeverReachesReplayedText() async throws {
    let replay =
      "\u{1B}]133;A\u{07}% \u{1B}]133;B\u{07}echo replayed\n\u{1B}]133;C\u{07}replayed output\n"
      + "\u{1B}]133;D;0\u{07}% \n"
    let session = try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path),
        replay: TerminalScrollback(text: replay)),
      shell: TestShell.zsh.install(home: home))
    try await waitUntil("the replayed text") { screen(session).contains("replayed output") }
    let first = try await prompt(of: session)

    // A command that prints nothing sits right below the replay.
    let silent = try await run("true", in: session)
    let spoken = try await run("echo here", in: session)
    XCTAssertEqual(silent.number, first)
    pasteboard.clearContents()

    var copied: [String] = []

    for raw in 0...spoken.number.rawValue + 3 {
      for part in [TerminalCommandPart.line, .output] {
        let number = TerminalCommandNumber(rawValue: raw)
        let outcome = await session.copyCommand(number, part: part).value

        guard outcome == .copied(trimmed: false) || outcome == .copied(trimmed: true) else {
          continue
        }

        copied.append(pasteboard.string(forType: .string) ?? "")
      }
    }

    XCTAssertEqual(copied, ["true", "echo here", "here"])
  }

  /// Catches a copy that holds another command's text, repeats or skips rows, or gives up, when the
  /// view scrolls on, a program takes the alternate screen, and the size changes between two pieces.
  /// The copy is held after its first piece, so each change lands in the middle of it.
  func testOutputScrollingOnAndAResizeBetweenPiecesDoNotChangeACopy() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)

    let long = String(repeating: "abcdefghij", count: 12)
    let printed = try await run(
      "for i in {1..40}; do print -r -- \"$i \(long)\"; done", in: session)
    let expected = (1...40).map { "\($0) \(long)" }.joined(separator: "\n")

    let reader = try PausingReader(of: session)
    let copier = TerminalCommandCopier(pasteboard: pasteboard, chunkRows: 7)
    let copying = copier.copy(printed.number, part: .output, from: reader)

    await reader.paused()
    for width in [300, 640] {
      session.resize(to: CGSize(width: width, height: 400))
      _ = try await prompt(of: session)
    }
    _ = try await run("seq 500", in: session)
    try enter("printf '\\033[?1049h'; print taken; read key", in: session)
    try await waitUntil("the alternate screen") { session.commands()?.isAlternateScreen == true }
    reader.resume()

    let outcome = await copying.value

    XCTAssertEqual(outcome, .copied(trimmed: false))
    XCTAssertEqual(pasteboard.string(forType: .string), expected)
  }

  /// Catches a copy of a running command that never ends, chasing output printed faster than it is
  /// read.
  func testACopyOfAFloodingCommandEnds() async throws {
    let session = try startShell(.zsh)
    let number = try await prompt(of: session)
    try enter("yes", in: session)
    try await waitUntil("the flood") { screen(session).contains("y\ny\ny") }

    let ended = expectation(description: "the copy ends")
    let copying = session.copyCommand(number, part: .output)
    var outcome: TerminalCommandCopyOutcome?
    let waiting = Task {
      outcome = await copying.value
      ended.fulfill()
    }

    await fulfillment(of: [ended], timeout: 60)
    waiting.cancel()

    // Either the rows that were there are copied, or the flood pushed every one out first.
    XCTAssertTrue(
      outcome == .gone || outcome == .copied(trimmed: false) || outcome == .copied(trimmed: true),
      "\(String(describing: outcome))")

    // A line that goes on with no newline has no row the output could end after.
    let endless = try startShell(.zsh)
    let line = try await prompt(of: endless)
    try enter("yes | tr -d '\\n'", in: endless)
    try await waitUntil("the line") { screen(endless).contains("yyyy") }

    let copy = expectation(description: "the copy of the line ends")
    let reading = endless.copyCommand(line, part: .output)
    var read: TerminalCommandCopyOutcome?
    let second = Task {
      read = await reading.value
      copy.fulfill()
    }

    await fulfillment(of: [copy], timeout: 60)
    second.cancel()

    XCTAssertTrue(
      read == .gone || read == .copied(trimmed: false) || read == .copied(trimmed: true),
      "\(String(describing: read))")
  }

  // MARK: The right button

  /// Catches a right-click that opens the menu over a program that asked for the mouse, one that
  /// never reaches that program, and a Control-click that opens a menu rather than pressing the left
  /// button. A tab whose program asked for nothing shows that such a right-click does ask.
  func testARightClickGoesToAProgramThatReportsTheMouse() async throws {
    for reports in [false, true] {
      let mode = reports ? "printf '\\033[?1000h\\033[?1006h'; " : ""
      let session = try start(
        .program(
          ["/bin/sh", "-c", "stty raw -echo; \(mode)printf 'READY\\r\\n'; exec cat -v"],
          workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
        shell: "/bin/zsh")
      var asked = 0
      session.onContextMenu = { _ in
        asked += 1
        return true
      }
      try await waitUntil("the program") { screen(session).contains("READY") }

      try click(.right, on: session)

      if reports {
        try await waitUntil("the right press") { screen(session).contains("[<2;") }
      }

      XCTAssertEqual(asked, reports ? 0 : 1, "reports \(reports)")
      asked = 0

      try click(.left, modifiers: .control, on: session)

      if reports {
        // A left button with Control is button 16.
        try await waitUntil("the left press") { screen(session).contains("[<16;") }
      }

      XCTAssertEqual(asked, 0, "a Control-click asked for a menu, reports \(reports)")
    }
  }

  private enum Button {
    case left
    case right
  }

  /// A press and a release in the middle of the view, after the pointer's position.
  private func click(
    _ button: Button, modifiers: NSEvent.ModifierFlags = [], on session: any TerminalSession
  ) throws {
    let types: [NSEvent.EventType] =
      button == .left
      ? [.mouseMoved, .leftMouseDown, .leftMouseUp]
      : [.mouseMoved, .rightMouseDown, .rightMouseUp]

    for type in types {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: 100, y: 100), modifierFlags: modifiers, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .mouseMoved ? 0 : 1))

      switch type {
      case .mouseMoved: session.view.mouseMoved(with: event)
      case .leftMouseDown: session.view.mouseDown(with: event)
      case .leftMouseUp: session.view.mouseUp(with: event)
      case .rightMouseDown: session.view.rightMouseDown(with: event)
      default: session.view.rightMouseUp(with: event)
      }
    }
  }

  /// Catches a surface freed under a copy that is reading it, and a write after the tab closed.
  func testClosingTheSessionDuringACopyWritesNothing() async throws {
    // The second size holds the whole output in one piece. No later read can then notice the close,
    // so only the write's own check keeps the text off the clipboard.
    for rows in [7, TerminalCommandCopier.chunkRows] {
      let session = try startShell(.zsh)
      _ = try await prompt(of: session)
      let printed = try await run("seq 200", in: session)

      let reader = try PausingReader(of: session)
      let copier = TerminalCommandCopier(pasteboard: pasteboard, chunkRows: rows)
      pasteboard.clearContents()
      pasteboard.setString("before", forType: .string)
      let copying = copier.copy(printed.number, part: .output, from: reader)

      await reader.paused()
      session.close()
      reader.resume()

      let outcome = await copying.value
      XCTAssertEqual(outcome, .closed, "\(rows) rows")
      XCTAssertEqual(pasteboard.string(forType: .string), "before", "\(rows) rows")

      let late = await session.copyCommand(printed.number, part: .output).value
      XCTAssertEqual(late, .closed)
    }

    // Without a pause the close meets the read wherever it is, while a flood still fills the grid.
    // A copy may also finish first, and then its write is right.
    for round in 0..<12 {
      let flooding = try startShell(.zsh)
      let number = try await prompt(of: flooding)
      try enter("yes", in: flooding)
      try await waitUntil("the flood") { screen(flooding).contains("y\ny\ny") }

      pasteboard.clearContents()
      pasteboard.setString("before", forType: .string)
      let unwritten = pasteboard.changeCount

      let copying = TerminalCommandCopier(pasteboard: pasteboard, chunkRows: 1 + round * 50)
        .copy(number, part: .output, from: try PausingReader(of: flooding, pauses: false))
      if round.isMultiple(of: 2) { await Task.yield() }

      // A copy writes on the main actor, and nothing suspends between this read and the close. So it
      // says whether the write came first.
      let wroteFirst = pasteboard.changeCount != unwritten
      flooding.close()

      let outcome = await copying.value
      if wroteFirst {
        guard case .copied = outcome else {
          XCTFail("round \(round) wrote, then said \(outcome)")
          continue
        }
      } else {
        XCTAssertTrue(outcome == .closed || outcome == .gone, "round \(round): \(outcome)")
        XCTAssertEqual(pasteboard.changeCount, unwritten, "round \(round)")
        XCTAssertEqual(pasteboard.string(forType: .string), "before", "round \(round)")
      }
    }
  }

  /// Measures what a copy of the largest output costs: each piece's hold on the terminal's lock,
  /// the longest wait of the main thread while the copy runs, and the clipboard write. The numbers are
  /// printed to be recorded.
  ///
  /// It is a measurement, and its bounds catch only a gross stall. A copy read on the main thread
  /// takes a few milliseconds here, which no bound can tell from a slow machine.
  /// `TerminalCommandCopierTests.testEveryPieceIsReadOffTheMainThread` proves where the pieces are
  /// read.
  func testALargeOutputCopiesWithoutHoldingTheMainThread() async throws {
    let session = try startShell(.zsh)
    _ = try await prompt(of: session)
    let large = try await run("seq 400000", in: session, timeout: .seconds(120))

    var slowestPiece = Duration.zero
    var position: TerminalCommandReadPosition?
    var pieces = 0
    repeat {
      let start = ContinuousClock.now
      let piece = try session.readCommand(
        large.number, part: .output, from: position, maxRows: TerminalCommandCopier.chunkRows)
      slowestPiece = max(slowestPiece, start.duration(to: .now))
      position = piece.next
      pieces += 1
    } while position != nil

    var longestGap = Duration.zero
    var done = false
    let ticking = Task { @MainActor in
      var last = ContinuousClock.now
      while !done {
        await Task.yield()
        longestGap = max(longestGap, last.duration(to: .now))
        last = .now
      }
    }

    let began = ContinuousClock.now
    let outcome = await session.copyCommand(large.number, part: .output).value
    let whole = began.duration(to: .now)
    done = true
    await ticking.value

    XCTAssertEqual(outcome, .copied(trimmed: true))
    let text = try XCTUnwrap(pasteboard.string(forType: .string))
    let rows = text.split(separator: "\n")
    XCTAssertEqual(rows.last, "400000")
    XCTAssertEqual(rows.compactMap { Int($0) }, Array((400_001 - rows.count)...400_000))

    let writing = ContinuousClock.now
    pasteboard.clearContents()
    XCTAssertTrue(pasteboard.setString(text, forType: .string))
    let write = writing.duration(to: .now)

    print(
      "copy cost: \(text.utf8.count) bytes, \(rows.count) rows, \(pieces) pieces, slowest piece "
        + "\(slowestPiece), whole copy \(whole), longest main-thread gap \(longestGap), "
        + "clipboard write \(write)")

    XCTAssertLessThan(slowestPiece, .milliseconds(250))
    XCTAssertLessThan(longestGap, .milliseconds(500))
  }

  /// Measures the one piece that the row count does not bound: the first piece of an output of only
  /// blank lines, which walks them all to find where the output starts, and a command line that
  /// fills the scrollback. The numbers are printed to be recorded.
  func testTheUnboundedPartsOfAReadStayQuick() async throws {
    let cases: [(String, TerminalCommandPart, String)] = [
      (
        "blank output", .output,
        "printf '\\033]133;A\\007$ \\033]133;B\\007x\\r\\n\\033]133;C\\007'; "
          + "awk 'BEGIN { for (i = 0; i < 200000; i++) print \"\" }'; echo DONE; exec sleep 600"
      ),
      (
        "long line", .line,
        "printf '\\033]133;A\\007$ \\033]133;B\\007'; "
          + "awk 'BEGIN { for (i = 0; i < 400000; i++) printf \"x\" }'; echo; "
          + "printf '\\033]133;C\\007'; echo DONE; exec sleep 600"
      ),
    ]

    for (name, part, script) in cases {
      let session = try start(
        .program(
          ["/bin/sh", "-c", script], workingDirectory: .testing(home.path),
          fallbackDirectory: .testing(home.path)), shell: "/bin/zsh")
      try await waitUntil("the output of \(name)", timeout: .seconds(120)) {
        screen(session).contains("DONE")
      }
      let number = try XCTUnwrap(session.commands()?.visible.last?.number, name)

      let start = ContinuousClock.now
      let piece = try? session.readCommand(
        number, part: part, from: nil, maxRows: TerminalCommandCopier.chunkRows)
      let cost = start.duration(to: .now)

      print("read cost: \(name), \(piece?.text.utf8.count ?? -1) bytes in \(cost)")
      XCTAssertNotNil(piece, name)
      XCTAssertLessThan(cost, .milliseconds(500), name)
    }
  }

  // MARK: Changes

  /// The `commandsChanged` events of one session, and what the session said on the last one.
  @MainActor
  private final class Reports {
    private(set) var count = 0
    private(set) var last: TerminalCommands?

    init(_ session: any TerminalSession) {
      session.onEvent = { [unowned self, unowned session] in
        guard case .commandsChanged = $0 else { return }

        count += 1
        last = session.commands()
      }
    }

    func forget() {
      count = 0
      last = nil
    }
  }

  /// Makes one change, and waits for a report of it that shows what the session settles on.
  ///
  /// Nothing may change by itself between the reset and the change, or the wait would miss it. So a
  /// command here ends on a key press, not after a time.
  private func expectReport(
    of what: String, in session: any TerminalSession, to reports: Reports,
    showing expected: (TerminalCommands) -> Bool = { _ in true }, after change: () throws -> Void
  ) async throws {
    try await settle { reports.count }
    reports.forget()
    try change()
    try await waitUntil("a report of \(what)") { reports.last.map(expected) ?? false }

    try await settle { reports.count }
    XCTAssertEqual(reports.last?.visible.map(\.rows), session.commands()?.visible.map(\.rows), what)
    XCTAssertEqual(
      reports.last?.visible.map(\.startsInView), session.commands()?.visible.map(\.startsInView),
      what)
    XCTAssertEqual(
      reports.last?.visible.map(\.state), session.commands()?.visible.map(\.state), what)
    XCTAssertEqual(reports.last?.lastFinished, session.commands()?.lastFinished, what)
  }

  /// Catches a change that is not reported: a command that starts or ends, a view that scrolls by
  /// the wheel or by a key press, a clear, and a reset. Each wait starts from no event at all.
  func testEachChangeIsReported() async throws {
    let session = try startShell(.zsh)
    let reports = Reports(session)

    _ = try await prompt(of: session)
    _ = try await run("seq 200", in: session)
    let last = try await run("seq 200", in: session)

    try await expectReport(
      of: "a start", in: session, to: reports,
      showing: { $0.visible.last?.state == .running },
      after: { try enter("read -rs go", in: session) })
    try await expectReport(
      of: "an end", in: session, to: reports,
      showing: { $0.lastFinished != last && $0.visible.last?.state == .prompt },
      after: { try press(session, keyCode: 0x24, characters: "\r") })
    _ = try await prompt(of: session)

    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 2500, wheel2: 0,
        wheel3: 0
      ).flatMap(NSEvent.init(cgEvent:)))
    try await expectReport(of: "a wheel scroll", in: session, to: reports) {
      view.scrollWheel(with: wheel)
    }
    try await expectReport(of: "a key press that scrolls down", in: session, to: reports) {
      try press(session, keyCode: 0, characters: "a")
    }

    // The shell waits in a program that prints nothing, so it draws no prompt after either.
    try press(session, keyCode: 0x33, characters: "\u{7F}")
    for action in ["clear_screen", "reset"] {
      _ = try await run("seq 3", in: session)
      try enter("/bin/sh -c 'read go'", in: session)
      try await waitUntil("the program") { session.commands()?.visible.last?.state == .running }

      let before = session.commands()?.visible.count ?? 0
      try await expectReport(
        of: action, in: session, to: reports, showing: { $0.visible.count < before },
        after: { view.bindingAction(action) })

      try press(session, keyCode: 0x24, characters: "\r")
      _ = try await prompt(of: session)
    }
  }

  /// Catches a scroll or a jump that moves the view with no report. One output fills the view
  /// before and after the scroll by a row, so only the command's first row tells the two apart.
  func testEachWayToMoveTheViewIsReported() async throws {
    let session = try startShell(.zsh)
    let reports = Reports(session)
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)

    _ = try await prompt(of: session)
    let first = try await run("seq 1000 1200", in: session)
    let second = try await run("seq 2000 2200", in: session)

    func shows(_ number: TerminalCommandNumber, start: Bool) -> (TerminalCommands) -> Bool {
      {
        $0.visible.count == 1 && $0.visible[0].number == number
          && $0.visible[0].startsInView == start
      }
    }

    for (action, expected) in [
      ("jump_to_prompt:-1", shows(second.number, start: true)),
      ("scroll_page_lines:1", shows(second.number, start: false)),
      ("scroll_page_lines:-1", shows(second.number, start: true)),
      ("scroll_to_top", { $0.visible.first?.number == first.number }),
      ("scroll_to_row:100", shows(first.number, start: false)),
      ("scroll_to_bottom", { $0.visible.last?.state == .prompt }),
    ] {
      try await expectReport(
        of: action, in: session, to: reports, showing: expected,
        after: { XCTAssertTrue(view.bindingAction(action)) })
    }

    // The search thread moves the view, to a match that is out of sight.
    XCTAssertTrue(view.bindingAction("search:1005"))
    try await expectReport(
      of: "a search", in: session, to: reports,
      showing: { $0.visible.first?.number == first.number },
      after: { XCTAssertTrue(view.bindingAction("navigate_search:next")) })
    view.bindingAction("end_search")

    // The selection reaches past the bottom, so moving its end home scrolls up to it.
    view.bindingAction("scroll_to_bottom")
    try await waitUntil("the bottom") { session.commands()?.visible.last?.state == .prompt }
    session.perform(.selectAll)
    try await expectReport(
      of: "a selection's end", in: session, to: reports,
      showing: { $0.visible.first?.number == first.number },
      after: { XCTAssertTrue(view.bindingAction("adjust_selection:home")) })

    view.bindingAction("scroll_to_bottom")
    try await waitUntil("the bottom") { session.commands()?.visible.last?.state == .prompt }
    try await expectReport(
      of: "a scroll to the selection", in: session, to: reports,
      showing: { $0.visible.first?.number == first.number },
      after: { XCTAssertTrue(view.bindingAction("scroll_to_selection")) })
  }

  /// Catches a reflow with no report. The program that runs draws nothing when the size changes,
  /// and the shell under it is not at a prompt, so no output comes that would cause a report.
  func testAReflowAloneIsReported() async throws {
    let session = try startShell(.zsh)
    let reports = Reports(session)
    _ = try await prompt(of: session)

    let long = String(repeating: "0123456789", count: 9)
    try enter("echo \(long); /bin/sh -c 'read go'", in: session)
    try await waitUntil("the output") {
      session.commands()?.visible.last?.state == .running && screen(session).contains("\n0123")
    }
    let wide = try XCTUnwrap(session.commands()?.visible.last)

    try await expectReport(
      of: "a reflow", in: session, to: reports,
      showing: { $0.visible.last.map { $0.output.count > wide.output.count } ?? false },
      after: { session.resize(to: CGSize(width: 300, height: 400)) })
    XCTAssertEqual(session.commands()?.visible.last?.state, .running)
  }

  /// Catches a reflow with no report when it leaves every row with the command it had. A line of one
  /// and a half times the width takes two rows before and after, and only the end of its first row
  /// moves. The command that runs under it is silent, as above.
  func testAReflowThatMovesOnlyTheEndOfARowIsReported() async throws {
    let session = try startShell(.zsh)
    let reports = Reports(session)
    _ = try await prompt(of: session)

    let sized = try await run("echo $COLUMNS", in: session)
    let columns = try XCTUnwrap(
      Int(try text(.output, of: sized.number, in: session).trimmingCharacters(in: .newlines)))
    let line = ": " + String(repeating: "x", count: columns * 3 / 2)
    let long = try await run(line, in: session)
    try enter("/bin/sh -c 'read go'", in: session)
    try await waitUntil("the silent command") {
      session.commands()?.visible.last?.state == .running
    }

    func first(_ commands: TerminalCommands) -> TerminalCommand? {
      commands.visible.first { $0.number == long.number }
    }

    let narrow = try XCTUnwrap(session.commands())
    XCTAssertEqual(first(narrow)?.firstRowTextEnd, columns)

    try await expectReport(
      of: "a reflow of the same rows", in: session, to: reports,
      showing: { (first($0)?.firstRowTextEnd ?? 0) > columns },
      after: { session.resize(to: CGSize(width: 880, height: 400)) })
    XCTAssertEqual(session.commands()?.visible.map(\.rows), narrow.visible.map(\.rows))
    XCTAssertEqual(
      session.commands()?.visible.map(\.startsInView), narrow.visible.map(\.startsInView))
  }

  /// Catches a program that takes the alternate screen, or gives it back, with no report, or with
  /// more than one. It also catches a report, or a command, that comes from the alternate screen.
  /// The program scrolls that screen and writes marks there.
  func testTheAlternateScreenIsReportedOnceEachWay() async throws {
    let session = try start(
      .program(
        [
          "/bin/sh", "-c",
          """
          stty -echo
          printf '\\033]133;A\\007$ \\033]133;B\\007x\\r\\n\\033]133;C\\007out\\r\\n'
          read go; printf '\\033[?1049h'; read go
          printf '\\033]133;D;1\\007\\033]133;A\\007$ \\033]133;C\\007'
          i=0; while [ $i -lt 200 ]; do echo row$i; i=$((i+1)); done
          printf ALT-DONE; read go; printf '\\033[?1049l'; read go
          """,
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    let reports = Reports(session)
    try await waitUntil("the command") { session.commands()?.visible.count == 1 }

    try await expectReport(
      of: "the alternate screen", in: session, to: reports, showing: { $0.isAlternateScreen },
      after: { try press(session, keyCode: 0x24, characters: "\r") })
    XCTAssertEqual(reports.last?.visible, [])
    XCTAssertEqual(reports.last?.hasMarks, true)
    XCTAssertEqual(reports.count, 1)

    reports.forget()
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the alternate screen's rows") { screen(session).contains("ALT-DONE") }
    try await settle { reports.count }
    XCTAssertEqual(reports.count, 0)

    try await expectReport(
      of: "the primary screen", in: session, to: reports, showing: { !$0.isAlternateScreen },
      after: { try press(session, keyCode: 0x24, characters: "\r") })
    XCTAssertEqual(reports.count, 1)

    let commands = try XCTUnwrap(session.commands()).visible
    XCTAssertEqual(commands.count, 1)
    XCTAssertTrue(try text(.output, of: commands[0].number, in: session).hasPrefix("out\n"))
  }

  // MARK: Beside the grid

  /// Catches stripes placed by a grid the terminal does not draw: a padding or a cell size that
  /// differs from what the session says, before and after a text size change. It also catches a
  /// size change that sends no report when it leaves each row with its command.
  func testTheGridGeometryMatchesWhatIsDrawn() async throws {
    let session = try start(
      .program(
        ["/bin/sh", "-c", "printf '\\033[4;1H\\033[48;2;255;0;0m \\033[0m'; exec sleep 600"],
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    let reports = Reports(session)

    try await assertRed(atColumn: 0, row: 3, in: session)
    let before = try XCTUnwrap(session.gridGeometry)

    try await settle { reports.count }
    reports.forget()
    session.perform(.increaseFontSize)
    session.perform(.increaseFontSize)
    session.perform(.increaseFontSize)

    try await waitUntil("a taller cell") {
      (session.gridGeometry?.cellSize.height ?? 0) > before.cellSize.height
    }
    try await waitUntil("a report of the text size") { reports.count > 0 }
    try await assertRed(atColumn: 0, row: 3, in: session)
  }

  /// Waits for the frame to be red across the middle of one cell, where the geometry puts it, and
  /// not red in the cells above and below.
  private func assertRed(
    atColumn column: Int, row: Int, in session: any TerminalSession
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    var seen = ""

    while ContinuousClock.now < deadline {
      let frame = await withCheckedContinuation { continuation in
        session.captureFrame { continuation.resume(returning: $0) }
      }

      if case .success(let frame) = frame, let geometry = session.gridGeometry {
        let scale = CGFloat(frame.image.width) / session.view.bounds.width
        let x = geometry.origin.x + (CGFloat(column) + 0.5) * geometry.cellSize.width

        func isRed(atY y: CGFloat) -> Bool {
          let pixel = pixel(of: frame.image, x: Int(x * scale), y: Int(y * scale))

          return pixel.red > 200 && pixel.green < 60 && pixel.blue < 60
        }

        let top = geometry.top(ofRow: row)
        let height = geometry.cellSize.height
        let found = [
          isRed(atY: top - 1.5), isRed(atY: top + 1), isRed(atY: top + height - 1),
          isRed(atY: top + height + 1.5),
        ]

        if found == [false, true, true, false] { return }

        seen = "\(found) with \(geometry)"
      }

      try await Task.sleep(for: .milliseconds(50))
    }

    XCTFail("row \(row) is not drawn where the geometry says: \(seen)")
  }

  private func pixel(of image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
    var bytes = [UInt8](repeating: 0, count: 4)

    bytes.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)

      context?.draw(
        image,
        in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
    }

    return (bytes[0], bytes[1], bytes[2])
  }

  /// Catches a press forwarded from beside the view that lands where the pointer was last seen, or
  /// nowhere, so a drag that starts in the gutter selects from the wrong row or not at all.
  func testADragFromBesideTheViewSelectsFromTheFirstColumn() async throws {
    let session = try start(
      .program(
        ["/bin/sh", "-c", "printf '\\033[2J\\033[Hfirst\\r\\nabcdefgh\\r\\nlast'; exec sleep 600"],
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    try await waitUntil("the text") { screen(session).contains("last") }

    let geometry = try XCTUnwrap(session.gridGeometry)
    let row = geometry.top(ofRow: 1) + geometry.cellSize.height / 2
    let y = session.view.frame.height - row
    let end = geometry.origin.x + 3.9 * geometry.cellSize.width

    func forward(_ type: NSEvent.EventType, x: CGFloat) throws {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseUp ? 0 : 1))

      session.forwardMouse(event)
    }

    try forward(.leftMouseDown, x: -5)
    try forward(.leftMouseDragged, x: end)
    try forward(.leftMouseUp, x: end)
    session.perform(.copy)

    try await waitUntil("the copy") { pasteboard.string(forType: .string) != nil }
    XCTAssertEqual(pasteboard.string(forType: .string), "abcd")
  }

  /// Pins why the applet asks for the commands when one finishes. A command that ends while a
  /// program holds the alternate screen sends no change of the commands, and its result is in them
  /// all the same.
  func testACommandThatEndsOnTheAlternateScreenReportsOnlyThatItFinished() async throws {
    let session = try start(
      .program(
        [
          "/bin/sh", "-c",
          """
          stty -echo
          printf '\\033]133;A\\007$ \\033]133;B\\007x\\r\\n\\033]133;C\\007out\\r\\n'
          read go; printf '\\033[?1049h'; read go
          printf '\\033]133;D;7\\007'; read go
          """,
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    var changes = 0
    var finished: [Int?] = []

    session.onEvent = {
      switch $0 {
      case .commandsChanged: changes += 1
      case .commandFinished(let code, _): finished.append(code)
      default: break
      }
    }
    try await waitUntil("the command") { session.commands()?.visible.count == 1 }
    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the alternate screen") {
      session.commands()?.isAlternateScreen == true
    }
    try await settle { changes }
    changes = 0

    try press(session, keyCode: 0x24, characters: "\r")
    try await waitUntil("the end") { !finished.isEmpty }
    try await settle { changes }

    XCTAssertEqual(finished, [7])
    XCTAssertEqual(changes, 0)
    XCTAssertEqual(session.commands()?.lastFinished?.exitCode, 7)
  }

  /// Catches a wheel over the gutter that leaves the pointer in the view. With Command held, the
  /// link in the first column would stay shown after the pointer is gone.
  func testAWheelFromBesideTheViewLeavesNoLinkHovered() async throws {
    let session = try start(
      .program(
        [
          "/bin/sh", "-c",
          "printf '\\033[2J\\033[Hhttps://example.com/beside'; exec sleep 600",
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    var hovered: [String?] = []

    session.onEvent = {
      if case .linkHovered(let link) = $0 { hovered.append(link) }
    }
    try await waitUntil("the link") { screen(session).contains("beside") }

    let geometry = try XCTUnwrap(session.gridGeometry)
    let y = session.view.frame.height - (geometry.origin.y + geometry.cellSize.height / 2)
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))

    // An event of no window reads its location from the screen, counted from the top there.
    wheel.location = CGPoint(x: -5, y: (NSScreen.screens.first?.frame.height ?? 0) - y)
    wheel.flags = .maskCommand

    let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
    XCTAssertEqual(event.locationInWindow.x, -5, accuracy: 0.5)
    XCTAssertEqual(event.locationInWindow.y, y, accuracy: 0.5)

    session.forwardMouse(event)

    try await waitUntil("the link's hover") {
      hovered.contains("https://example.com/beside")
    }
    try await waitUntil("its end") { hovered.last == .some(nil) }
  }

  /// Catches a Command-click on the gutter that opens the link in the first column. A forwarded
  /// press lands there, so the link would open without its target ever having been shown.
  ///
  /// The click on the second link, inside the view, shows that such a click does open one.
  func testACommandClickFromBesideTheViewOpensNoLink() async throws {
    let session = try start(
      .program(
        [
          "/bin/sh", "-c",
          "printf '\\033[2J\\033[Hhttps://example.com/beside\\r\\n\\r\\nhttps://example.com/inside'; "
            + "exec sleep 600",
        ], workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: "/bin/zsh")
    var opened: [String] = []
    var events = 0

    session.onEvent = {
      events += 1
      if case .linkOpenRequested(let link?) = $0 { opened.append(link) }
    }
    try await waitUntil("the links") { screen(session).contains("inside") }

    let geometry = try XCTUnwrap(session.gridGeometry)

    func click(row: Int, x: CGFloat, send: (NSEvent) -> Void) throws {
      let y =
        session.view.frame.height - geometry.top(ofRow: row) - geometry.cellSize.height / 2

      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1))

        send(event)
      }
    }

    try click(row: 0, x: -5) { session.forwardMouse($0) }
    try await settle { events }

    XCTAssertEqual(opened, [], "a click beside the view opened a link")

    try click(row: 2, x: geometry.origin.x + geometry.cellSize.width * 3) { event in
      if event.type == .leftMouseDown {
        session.view.mouseMoved(with: event)
        session.view.mouseDown(with: event)
      } else {
        session.view.mouseUp(with: event)
      }
    }
    try await waitUntil("the link inside the view") {
      opened.last == "https://example.com/inside"
    }
  }

  // MARK: Helpers

  private func write(_ text: String, to name: String) throws {
    try Data(text.utf8).write(to: home.appending(path: name))
  }

  private func startShell(_ shell: TestShell) throws -> any TerminalSession {
    try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path)),
      shell: shell.install(home: home))
  }

  /// A session that shows saved output first, as a restored or reopened tab does.
  private func restore(
    _ scrollback: TerminalScrollback, shell: String, nonce: String? = nil
  ) throws -> any TerminalSession {
    try start(
      .loginShell(
        workingDirectory: .testing(home.path), fallbackDirectory: .testing(home.path),
        replay: scrollback),
      shell: shell, nonce: nonce)
  }

  private func start(
    _ launch: TerminalLaunch, shell: String, nonce: String? = nil
  ) throws -> any TerminalSession {
    let engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config-\(engines.count)"), home: home, shell: shell,
      pasteboard: pasteboard)
    if let nonce { engine.makeReplayNonce = { nonce } }
    engines.append(engine)

    let content = try XCTUnwrap(window.contentView)
    let session = try engine.makeSession(
      launch: launch, clipboardPolicy: .interactive, area: TerminalArea(filling: content))
    sessions.append(session)
    session.view.frame = content.bounds
    content.addSubview(session.view)
    session.setFocused(true)

    return session
  }

  private func screen(_ session: any TerminalSession) -> String {
    session.view.accessibilityValue() as? String ?? ""
  }

  private func waitUntil(
    _ description: String, timeout: Duration = .seconds(20), _ condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout

    while !condition() {
      if ContinuousClock.now > deadline {
        let session = sessions.last
        XCTFail(
          "timed out waiting for \(description). Commands:\n"
            + "\(String(describing: session?.commands()))\nScreen:\n\(session.map(screen) ?? "")")
        throw CancellationError()
      }

      try await Task.sleep(for: .milliseconds(20))
    }
  }

  /// Returns once `value` has stood still for a while, so a later change has a cause of its own.
  private func settle(_ value: () -> Int) async throws {
    var last = value()
    var still = 0

    while still < 15 {
      try await Task.sleep(for: .milliseconds(20))
      still = value() == last ? still + 1 : 0
      last = value()
    }
  }

  /// Waits for an idle prompt at the end of the view, and returns its number.
  private func prompt(of session: any TerminalSession) async throws -> TerminalCommandNumber {
    try await waitUntil("a prompt") {
      session.commands()?.visible.last?.state == .prompt && !session.isRunningSomething
    }

    return try XCTUnwrap(session.commands()?.visible.last).number
  }

  /// `send(text:)` pastes, and a shell does not run a pasted newline. Return is a real key event.
  private func enter(_ command: String, in session: any TerminalSession) throws {
    session.send(text: command)
    try press(session, keyCode: 0x24, characters: "\r")
  }

  /// Runs one command at an idle prompt, and returns its result once the next prompt is up.
  private func run(
    _ command: String, in session: any TerminalSession, timeout: Duration = .seconds(20)
  ) async throws -> TerminalCommandResult {
    let before = session.commands()?.lastFinished?.number
    try enter(command, in: session)

    try await waitUntil("the end of \(command)", timeout: timeout) {
      guard let commands = session.commands(), let last = commands.lastFinished else {
        return false
      }

      return last.number != before && commands.visible.last?.state == .prompt
    }

    return try XCTUnwrap(session.commands()?.lastFinished)
  }

  /// All of a command's line or output, read in pieces.
  private func text(
    _ part: TerminalCommandPart, of number: TerminalCommandNumber, in session: any TerminalSession
  ) throws -> String {
    var text = ""
    var position: TerminalCommandReadPosition?

    repeat {
      let piece = try session.readCommand(number, part: part, from: position, maxRows: 5000)
      text += piece.text
      position = piece.next
    } while position != nil

    return text
  }

  private func press(_ session: any TerminalSession, keyCode: UInt16, characters: String) throws {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))

      if type == .keyDown {
        session.view.keyDown(with: event)
      } else {
        session.view.keyUp(with: event)
      }
    }
  }
}

/// Reads through a session's own gate, and stops after its first piece until the test lets it go on,
/// so a change can be made in the middle of a copy.
private final class PausingReader: TerminalCommandReader {
  private let reader: GhosttyCommandReader
  private let pauses: Bool
  private let reached = DispatchSemaphore(value: 0)
  private let gate = DispatchSemaphore(value: 0)

  @MainActor
  init(of session: any TerminalSession, pauses: Bool = true) throws {
    let view = try XCTUnwrap(session.view as? GhosttySurfaceView)
    reader = GhosttyCommandReader(gate: try XCTUnwrap(view.gate))
    self.pauses = pauses
  }

  var isClosed: Bool { reader.isClosed }

  func paused() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async { [reached] in
        reached.wait()
        continuation.resume()
      }
    }
  }

  func resume() { gate.signal() }

  func read(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) -> Result<TerminalCommandText, TerminalCommandReadError> {
    let piece = reader.read(number, part: part, from: position, maxRows: maxRows)

    if pauses && position == nil {
      reached.signal()
      gate.wait()
    }

    return piece
  }
}
