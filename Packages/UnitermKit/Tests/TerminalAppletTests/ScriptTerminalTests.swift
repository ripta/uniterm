import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import PaneModel
import Preferences
import ScriptHost
import ScriptWire
import StatusKit
import XCTest

@testable import TerminalApplet
@testable import WindowKit

/// A script's calls against real terminal applets on a fake engine, behind a real window set. These
/// prove what the window layer's own fakes cannot: that a terminal in shell mode takes a tab in the
/// named directory, that a terminal running one program refuses, and that a terminal owns its
/// input, so a script cannot send to it. They cannot prove a real shell starts.
///
/// The script acts for the window's first pane, which the user has made remote-controlled.
@MainActor
final class ScriptTerminalTests: XCTestCase {
  private let testDefaults = TestDefaults(prefix: "uniterm-script-terminal")
  private var windows: WindowSet?

  private static let budget = ProgramBudgetSource(
    key: "terminal-test", name: "test program", window: nil, pane: nil)

  override func tearDown() async throws {
    for controller in windows?.controllers ?? [] {
      controller.window?.close()
    }

    testDefaults.discard()
  }

  /// The target that names a pane of the set, by the identity the set gives it.
  private func target(_ pane: ScriptPaneReference) -> ScriptTarget {
    .place(
      windows!.placeIdentities.pane(NodeID(rawValue: pane.pane), in: pane.window))
  }

  private var caller = ScriptCaller(connection: 1, window: 0, pane: NodeID(rawValue: 0))

  /// Every directory exists here, and home is a fixed folder.
  private let directories = DirectoryResolver.testing(home: "/synthetic/home")

  /// The terminals the window asked for, oldest first.
  private var made: [TerminalApplet] = []

  private func scripting(engine: FakeEngine) throws
    -> (WindowScripting, ScriptPaneReference, TerminalApplet)
  {
    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)
    var first: TerminalApplet?

    let makeApplet: AppletFactory = { choice, directory in
      let applet: TerminalApplet

      switch choice {
      case .terminalShell:
        applet = TerminalApplet(engine: engine, start: directory, directories: self.directories)

      case .terminalProgram(let command):
        applet = try TerminalApplet(
          engine: engine, program: command, start: directory, directories: self.directories)

      default:
        throw AppletRestoreError.unsupported("this fixture builds terminals only")
      }

      self.made.append(applet)

      if first == nil { first = applet }

      return applet
    }

    let set = WindowSet(
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: [TerminalApplet.typeDeclaration], directories: self.directories,
          makeApplet: makeApplet)
      })

    windows = set

    let controller = try set.open()
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    let pane = ScriptPaneReference(
      window: controller.scriptWindowID, pane: controller.focusedPane.rawValue)

    controller.enableRemoteControl(controller.focusedPane)
    caller = ScriptCaller(
      connection: 1, window: controller.scriptWindowID, pane: controller.focusedPane)

    return (
      WindowScripting(windows: set, directories: directories), pane, try XCTUnwrap(first)
    )
  }

  /// Catches a tab that starts in the neighbour's directory when the call names another, and a tab
  /// reference that does not name the tab the terminal opened.
  func testAShellTerminalOpensATabInTheNamedDirectory() async throws {
    let engine = FakeEngine()
    let (scripting, pane, applet) = try scripting(engine: engine)

    let reply = try await scripting.openTab(
      pane: target(pane), directory: "/synthetic/tab", caller: caller, budget: Self.budget)

    XCTAssertEqual(
      engine.sessions.map { $0.launch.workingDirectory.path },
      ["/synthetic/home", "/synthetic/tab"])
    XCTAssertEqual(applet.tabCount, 2)

    guard case .record(let fields) = reply, case .string(let identity)? = fields["tab-id"],
      case .tab(_, _, let tab)? = windows?.placeIdentities.place(of: identity)
    else { return XCTFail("the reply does not name a tab: \(reply)") }

    XCTAssertEqual(tab, applet.publishedTabs.selected)
  }

  /// Catches a tab that starts in the working directory of whatever runs the script. With no
  /// directory named, the tab starts where the terminal's selected tab reports, through the applet
  /// contract.
  func testATabWithNoDirectoryStartsWhereTheTerminalReports() async throws {
    let engine = FakeEngine()
    let (scripting, pane, applet) = try scripting(engine: engine)

    engine.sessions[0].onEvent?(.workingDirectoryChanged("/synthetic/reported"))

    XCTAssertEqual(applet.currentDirectory, "/synthetic/reported")

    _ = try await scripting.openTab(
      pane: target(pane), directory: nil, caller: caller, budget: Self.budget)

    XCTAssertEqual(engine.sessions.last?.launch.workingDirectory.path, "/synthetic/reported")
    XCTAssertNotEqual(
      engine.sessions.last?.launch.workingDirectory.path,
      FileManager.default.currentDirectoryPath)
  }

  /// Catches an open-tab that takes the selection and the keyboard with no turn. One tab spends one
  /// Opening turn, which five more spends and a refusal prove. With none left the call is refused
  /// as `rate-limited` and the terminal keeps its tabs and its selected tab.
  func testATabOpenSpendsOneOpeningTurnAndIsRefusedWithNoneLeft() async throws {
    let engine = FakeEngine()
    let (scripting, pane, applet) = try scripting(engine: engine)
    let budgets = try XCTUnwrap(windows).programBudgets

    _ = try await scripting.openTab(
      pane: target(pane), directory: nil, caller: caller, budget: Self.budget)

    XCTAssertEqual(applet.tabCount, 2)

    for _ in 0..<5 { budgets.spend(.opening, for: Self.budget.key) }

    XCTAssertFalse(budgets.canSpend(.opening, for: Self.budget.key))
    XCTAssertTrue(budgets.canSpend(.keyboard, for: Self.budget.key))

    let selected = applet.publishedTabs.selected

    do {
      _ = try await scripting.openTab(
        pane: target(pane), directory: nil, caller: caller, budget: Self.budget)
      XCTFail("a tab opened with no turn")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .rateLimited)
    }

    XCTAssertEqual(applet.tabCount, 2)
    XCTAssertEqual(applet.publishedTabs.selected, selected)
  }

  /// Catches a terminal that runs one program being given a second shell. Program mode never opens
  /// another tab, and the refusal starts nothing. The program pane is one the script owns.
  func testAProgramTerminalRefusesATab() async throws {
    let engine = FakeEngine()
    let (scripting, pane, applet) = try scripting(engine: engine)
    let controller = try XCTUnwrap(windows?.controllers.first)

    let program = try XCTUnwrap(
      controller.openPane(
        .terminalProgram(command: "tail -f log"), typeID: "terminal", axis: .row,
        from: controller.focusedPane, directory: nil,
        owner: GroupOwner(connection: caller.connection), access: .remoteControlled))
    let programPane = ScriptPaneReference(window: pane.window, pane: program.rawValue)
    let sessions = engine.sessions.count

    XCTAssertEqual(applet.tabCount, 1)

    do {
      _ = try await scripting.openTab(
        pane: target(programPane), directory: nil, caller: caller, budget: Self.budget)
      XCTFail("a program terminal opened a tab")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
      XCTAssertTrue(error.text.contains("cannot open another tab"), error.text)
    }

    XCTAssertEqual(engine.sessions.count, sessions)
  }

  /// Catches a terminal that a script can type into. A terminal owns its input, so a send is
  /// refused before any content is written.
  func testATerminalRefusesSentContent() async throws {
    let engine = FakeEngine()
    let (scripting, pane, applet) = try scripting(engine: engine)

    let owner: any Applet = applet

    XCTAssertTrue(owner is any InputOwning)

    do {
      _ = try scripting.prepareSend(to: target(pane), caller: caller)
      XCTFail("a send to a terminal was prepared")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
      XCTAssertTrue(error.text.contains("owns this pane's input"), error.text)
    }
  }

  /// Catches a script that opens a terminal beside a terminal and gets the neighbour's directory
  /// through anything but the applet contract. The new terminal starts in the directory the first
  /// one reports.
  func testANewTerminalStartsWhereItsNeighbourReports() async throws {
    let engine = FakeEngine()
    let (scripting, pane, _) = try scripting(engine: engine)

    engine.sessions[0].onEvent?(.workingDirectoryChanged("/synthetic/reported"))

    _ = try await scripting.openPane(
      kind: "terminal", beside: target(pane), axis: nil, directory: nil, access: .disconnected,
      caller: caller, budget: Self.budget)
    await made.last?.settleStarts()

    XCTAssertEqual(engine.sessions.last?.launch.workingDirectory.path, "/synthetic/reported")
  }
}
