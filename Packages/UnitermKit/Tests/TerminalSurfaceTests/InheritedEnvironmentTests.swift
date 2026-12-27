import XCTest

@testable import TerminalSurface

final class InheritedEnvironmentTests: XCTestCase {
  /// Catches a scrub list that misses noise a shell would inherit, and one that removes what the
  /// user's session needs. Every listed name and prefix goes. `PATH`, `SSH_AUTH_SOCK`, `LANG`, and
  /// the names libghostty overwrites anyway stay.
  func testListedVariablesAreRemovedAndOthersStay() {
    let noise = [
      "MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKE_TERMOUT", "MAKE_TERMERR", "TERM_SESSION_ID",
      "ITERM_SESSION_ID", "ITERM_PROFILE", "TMUX", "TMUX_PANE", "KITTY_WINDOW_ID", "WEZTERM_PANE",
      "ALACRITTY_WINDOW_ID", "GHOSTTY_RESOURCES_DIR", "GHOSTTY_BIN_DIR", "UNITERM_LAYOUT_DIR",
      "OS_ACTIVITY_DT_MODE",
    ]
    let kept = ["PATH", "SSH_AUTH_SOCK", "LANG", "HOME", "TERM", "TERM_PROGRAM", "COLORTERM"]

    let base = BaseEnvironment(
      Dictionary(uniqueKeysWithValues: (noise + kept).map { ($0, "x") }))

    XCTAssertEqual(Set(InheritedEnvironment.filter(base).strings.keys), Set(kept))
  }

  /// Catches a nested launch whose `PATH` keeps the parent's pane command folder, which would put
  /// the parent's `uniterm` ahead of its own. Every entry equal to the inherited
  /// `GHOSTTY_BIN_DIR` goes, wherever it sits. Another folder that merely resembles it stays.
  func testThePathLosesEveryEntryEqualToTheInheritedPaneCommandFolder() {
    let parent = "/Applications/uniterm.app/Contents/Resources/ghostty-bin"

    let base = BaseEnvironment([
      "PATH": "\(parent):/usr/bin:\(parent):/bin:\(parent)/x:/opt/\(parent)",
      "GHOSTTY_BIN_DIR": parent,
    ])

    XCTAssertEqual(
      InheritedEnvironment.path(of: base), "/usr/bin:/bin:\(parent)/x:/opt/\(parent)")
  }

  /// Catches a `PATH` that changes when there is nothing to drop: no `GHOSTTY_BIN_DIR`, an empty
  /// one, or no `PATH`. A `PATH` with nothing left reads as none, so the engine's default applies.
  func testThePathStaysWhenThereIsNoInheritedPaneCommandFolderToDrop() {
    XCTAssertEqual(InheritedEnvironment.path(of: BaseEnvironment(["PATH": "/a::/b"])), "/a::/b")
    XCTAssertEqual(
      InheritedEnvironment.path(of: BaseEnvironment(["PATH": "/a::/b", "GHOSTTY_BIN_DIR": ""])),
      "/a::/b")
    XCTAssertNil(InheritedEnvironment.path(of: BaseEnvironment(["GHOSTTY_BIN_DIR": "/x"])))
    XCTAssertNil(
      InheritedEnvironment.path(of: BaseEnvironment(["PATH": "/x", "GHOSTTY_BIN_DIR": "/x"])))
  }

  /// Catches a prefix match that is looser than the listed prefixes. A name that only contains
  /// the prefix, or differs by case, stays.
  func testPrefixesMatchOnlyAtTheStart() {
    let names = ["MY_GHOSTTY_X", "ghostty_x", "UNITERMS", "MAKEFLAGS2"]
    let base = BaseEnvironment(Dictionary(uniqueKeysWithValues: names.map { ($0, "1") }))

    XCTAssertEqual(InheritedEnvironment.filter(base), base)
  }

  /// Catches a filter that changes a kept value's bytes, or keeps a scrubbed name whose own bytes
  /// are not valid UTF-8. Foundation would turn the bad bytes into U+FFFD.
  func testTheFilterKeepsExactBytes() throws {
    let base = BaseEnvironment.decoding(entries: [
      Array("KEPT=".utf8) + [0xFF, 0x41],
      Array("GHOSTTY_".utf8) + [0xFE] + Array("=gone".utf8),
    ])

    let filtered = InheritedEnvironment.filter(base)

    XCTAssertEqual(filtered.variables, [Array("KEPT".utf8): [0xFF, 0x41]])
  }

  /// Catches a debug reader that drops a `UNITERM_` value or returns another variable.
  func testDebugVariablesAreTheUnitermOnes() {
    let base = BaseEnvironment(["UNITERM_DEFAULTS_PATH": "/tmp/d.plist", "PATH": "/usr/bin"])

    XCTAssertEqual(
      InheritedEnvironment.debugVariables(in: base), ["UNITERM_DEFAULTS_PATH": "/tmp/d.plist"])
  }

  /// Catches a snapshot that misreads `environ`: an entry with no `=`, an empty name, or a name
  /// that appears twice, where the first entry wins as `getenv` reads it.
  func testEntriesReadAsGetenvReadsThem() {
    let base = BaseEnvironment.decoding(entries: [
      Array("A=1".utf8), Array("NOEQUALS".utf8), Array("=empty-name".utf8), Array("A=2".utf8),
      Array("B=x=y".utf8), Array("C=".utf8),
    ])

    XCTAssertEqual(base.strings, ["A": "1", "B": "x=y", "C": ""])
  }

  /// Catches a snapshot of this process that disagrees with Foundation's on a value Foundation can
  /// hold. Only the names go in the message, since the values can hold the developer's secrets.
  func testThisProcessMatchesFoundationsView() {
    let snapshot = BaseEnvironment.ofThisProcess().strings
    let foundation = ProcessInfo.processInfo.environment

    let differing = Set(snapshot.keys).union(foundation.keys).filter {
      snapshot[$0] != foundation[$0]
    }
    XCTAssertEqual(
      differing.sorted(), [], "the snapshot and Foundation disagree on these variables")
  }
}

extension InheritedEnvironmentTests {
  private func base(_ entries: [[UInt8]]) -> BaseEnvironment {
    BaseEnvironment.decoding(entries: entries)
  }

  /// Catches a `PATH` folder whose bytes are not valid UTF-8 that reaches every shell under a
  /// repaired name, where another folder of that name would be searched.
  func testAPathEntryThatIsNotUTF8IsDropped() {
    let bad = Array("PATH=/a".utf8) + [0xFF] + Array(":/b".utf8)

    XCTAssertEqual(InheritedEnvironment.path(of: base([bad])), "/b")
    XCTAssertNil(InheritedEnvironment.path(of: base([Array("PATH=/a".utf8) + [0xFF]])))
  }

  /// Catches a debug variable naming a folder that the app then reads by its repaired path.
  func testADebugVariableThatIsNotUTF8IsDropped() {
    let entries = [Array("UNITERM_A=/a".utf8) + [0xFF], Array("UNITERM_B=/b".utf8)]

    XCTAssertEqual(InheritedEnvironment.debugVariables(in: base(entries)), ["UNITERM_B": "/b"])
  }

  /// Catches a `SHELL` that is run by its repaired path.
  func testAShellThatIsNotUTF8IsNotRun() {
    let entries = [
      Array("TERM_PROGRAM=x".utf8), Array("SHELL=/synthetic/sh".utf8) + [0xFF],
    ]

    XCTAssertFalse(
      ShellPick.forThisProcess(environment: base(entries)).hasPrefix("/synthetic/"))
  }
}
