import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import Preferences
import StatusKit
import XCTest

@testable import TerminalApplet
@testable import WindowKit

/// An applet that is not a terminal and reports a directory, as an editor or a file browser would.
@MainActor
private final class DirectoryApplet: Applet {
  let typeID = "directory"
  let view = NSView()
  let title = "Directory"
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Directory"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?
  let currentDirectory: String?

  init(directory: String?) { currentDirectory = directory }

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}

  func describe() -> AppletDescription {
    AppletDescription(type: typeID, version: 1, payload: .null)
  }
}

/// A split in a real window with the terminal applet behind the factory, the way the app wires it.
@MainActor
final class SplitDirectoryTests: XCTestCase {
  private let testDefaults = TestDefaults(prefix: "uniterm-split-directory")

  override func tearDown() async throws {
    testDefaults.discard()
  }

  /// Builds a window whose first pane is a `DirectoryApplet`. Later panes are terminals on `engine`.
  private let directories = DirectoryResolver.testing(home: "/synthetic/home")

  /// The terminals the window made, oldest first.
  private var terminals: [TerminalApplet] = []

  private func settled() async {
    for terminal in terminals { await terminal.settleStarts() }
  }

  private func window(
    reporting reported: String?, engine: FakeEngine
  ) throws -> MainWindowController {
    let store = SettingsStore(defaults: testDefaults.defaults)
    var first = true

    let controller = try MainWindowController(
      appearance: AppearanceController(store: store), settings: store, directories: .testing()
    ) { choice, requested in
      if first {
        first = false
        return DirectoryApplet(directory: reported)
      }

      switch choice {
      case .terminalShell:
        let applet = TerminalApplet(engine: engine, start: requested, directories: self.directories)
        self.terminals.append(applet)
        return applet

      case .terminalProgram(let command):
        let applet = try TerminalApplet(
          engine: engine, program: command, start: requested, directories: self.directories)
        self.terminals.append(applet)
        return applet

      case .dataViewer, .mapViewer, .browser, .browserPage, .imageViewer, .textViewer, .repl,
        .canvas, .fileExplorer, .hosted:
        throw AppletRestoreError.unsupported("this fixture builds terminals only")
      }
    }

    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.window?.orderFrontRegardless()

    return controller
  }

  private func chooseTerminal(in controller: MainWindowController) throws {
    let pane = try XCTUnwrap(controller.openLauncher(axis: .row, from: controller.focusedPane))
    let launcher = try XCTUnwrap(controller.paneArea.applet(for: pane) as? LauncherApplet)
    launcher.launcher.open()
  }

  /// Catches a split that depends on libghostty's own record of the last terminal. The focused
  /// pane is not a terminal and reports /tmp, so only the applet contract can carry the directory
  /// to the engine.
  func testASplitFromAnyAppletStartsTheTerminalInItsDirectory() async throws {
    let engine = FakeEngine()
    let controller = try window(reporting: "/tmp", engine: engine)
    defer { controller.window?.close() }

    try chooseTerminal(in: controller)

    await settled()

    XCTAssertEqual(engine.sessions.map { $0.launch.workingDirectory.path }, ["/tmp"])
  }

  /// Catches a split from a pane with no directory that starts wherever the app was launched.
  func testASplitFromAPaneWithNoDirectoryStartsInHome() async throws {
    let engine = FakeEngine()
    let controller = try window(reporting: nil, engine: engine)
    defer { controller.window?.close() }

    try chooseTerminal(in: controller)

    await settled()

    XCTAssertEqual(engine.sessions.map { $0.launch.workingDirectory.path }, ["/synthetic/home"])
  }

  /// Catches program mode that skips the directory the shell gets.
  func testProgramModeStartsInTheDirectoryToo() async throws {
    let engine = FakeEngine()
    let controller = try window(reporting: "/tmp", engine: engine)
    defer { controller.window?.close() }

    let pane = try XCTUnwrap(controller.openLauncher(axis: .row, from: controller.focusedPane))
    let launcher = try XCTUnwrap(controller.paneArea.applet(for: pane) as? LauncherApplet)
    launcher.launcher.choose(.program)
    launcher.launcher.setCommand("htop")
    launcher.launcher.open()

    await settled()

    XCTAssertEqual(engine.sessions.map { $0.launch.workingDirectory.path }, ["/tmp"])
    XCTAssertEqual(engine.sessions.first?.launch.program, ["htop"])
  }
}
