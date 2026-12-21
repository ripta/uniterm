import XCTest

@testable import TerminalSurface

/// The engine's choice of `GHOSTTY_BIN_DIR`, `PATH`, and `UNITERM_SOCKET` for every shell. The
/// integration tests prove a real shell sees them. These cover the cases they cannot set up: a
/// launch that brings its own value, and a uniterm started with no `PATH` at all.
@MainActor
final class LaunchEnvironmentTests: XCTestCase {
  private let paneCommands = URL(
    fileURLWithPath: "/Applications/uniterm.app/Contents/Resources/ghostty-bin")

  private let address = "/Users/someone/Library/Application Support/uniterm/run/uniterm.sock"

  /// Catches a launch whose own variable is replaced by the engine's choice, `UNITERM_SOCKET`
  /// included.
  func testALaunchsOwnValuesWin() {
    let environment = GhosttyTerminalEngine.launchEnvironment(
      [
        "PATH": "/opt/own/bin", "GHOSTTY_BIN_DIR": "/opt/own", "HOME": "/tmp/home",
        "UNITERM_SOCKET": "/opt/own/uniterm.sock",
      ],
      paneCommandDirectory: paneCommands, inheritedPath: "/usr/bin:/bin", scriptAddress: address)

    XCTAssertEqual(
      environment,
      [
        "PATH": "/opt/own/bin", "GHOSTTY_BIN_DIR": "/opt/own", "HOME": "/tmp/home",
        "UNITERM_SOCKET": "/opt/own/uniterm.sock",
      ])
  }

  /// Catches a missing `PATH` left to libghostty, which would set it to uniterm's executable
  /// directory alone. It also catches a pane command folder that is not appended, which leaves a
  /// shell with no integration, and a program launched directly, without the command. The folder
  /// goes last, so an installed `uniterm` earlier on the base's `PATH` still wins.
  func testThePaneCommandFolderIsAppendedAndAPathIsAlwaysSet() {
    XCTAssertEqual(
      GhosttyTerminalEngine.launchEnvironment(
        [:], paneCommandDirectory: paneCommands, inheritedPath: "/a:/b", scriptAddress: nil),
      ["GHOSTTY_BIN_DIR": paneCommands.path, "PATH": "/a:/b:\(paneCommands.path)"])

    XCTAssertEqual(
      GhosttyTerminalEngine.launchEnvironment(
        [:], paneCommandDirectory: paneCommands, inheritedPath: nil, scriptAddress: nil),
      [
        "GHOSTTY_BIN_DIR": paneCommands.path,
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:\(paneCommands.path)",
      ])
  }

  /// Catches an empty `PATH` that gains a leading empty entry, which a shell reads as the current
  /// directory.
  func testAnEmptyPathGainsNoEmptyEntry() {
    let environment = GhosttyTerminalEngine.launchEnvironment(
      [:], paneCommandDirectory: paneCommands, inheritedPath: "", scriptAddress: nil)

    XCTAssertEqual(environment["PATH"], paneCommands.path)
  }

  /// Catches a pane whose `UNITERM_SOCKET` is missing, or set when the app has no address.
  func testTheScriptAddressIsSetWhenThereIsOne() {
    XCTAssertEqual(
      GhosttyTerminalEngine.launchEnvironment(
        [:], paneCommandDirectory: paneCommands, inheritedPath: "/a", scriptAddress: address
      )["UNITERM_SOCKET"], address)

    XCTAssertNil(
      GhosttyTerminalEngine.launchEnvironment(
        [:], paneCommandDirectory: paneCommands, inheritedPath: "/a", scriptAddress: nil
      )["UNITERM_SOCKET"])
  }
}
