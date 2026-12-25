import AppKit
import AppletKit
import Foundation
import PaneModel
import QuestionForm
import ScriptHost
import ScriptWire
import StatusKit
import XCTest

@testable import WindowKit

/// Every wire call a program can make, swept from the call table with the program's budgets all
/// spent. A call the table says takes something from the user must be refused as `rate-limited`
/// and leave the panes, the tabs, the selection, the zoom, the window frames, and the first
/// responder as they were. A call the table says takes nothing is named here with the reason it
/// needs no gate. The `switch` over the call kinds is exhaustive, so a call added later fails to
/// compile here until it is placed.
///
/// `send-command` takes what the applet's own schema says, so the applet sweeps prove it. These
/// tests run against fake applets, so they cannot prove a real applet's keyboard.
@MainActor
final class ProgramCallSweepTests: XCTestCase {
  private let program = ProgramBudgetSource(
    key: "session:9:9:9", name: "Terminal session in Pane 1", window: nil, pane: nil)

  private static let form = try! FormSpecReader.decode(
    Data(#"{"items": [{"id": "ok", "text": "Sure?", "type": "boolean"}]}"#.utf8))

  private struct Snapshot: Equatable {
    var trees: [String]
    var frames: [NSRect]
    var responders: [ObjectIdentifier?]
    var windows: Int
    var applets: Int
    var tabs: Int
    var zoomed: Bool
  }

  private final class Run {
    let fixture: ScriptingFixture
    let controller: MainWindowController
    let source: ScriptPaneReference
    let owned: NodeID
    let tabbed: FakeApplet

    init(
      fixture: ScriptingFixture, controller: MainWindowController, source: ScriptPaneReference,
      owned: NodeID, tabbed: FakeApplet
    ) {
      self.fixture = fixture
      self.controller = controller
      self.source = source
      self.owned = owned
      self.tabbed = tabbed
    }
  }

  private func makeRun() async throws -> Run {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let (controller, source) = try fixture.openWindow()
    let tabbed = FakeApplet()

    tabbed.canOpenTab = true
    tabbed.tabsStartInDirectory = false
    fixture.make = { tabbed }

    let owned = try await fixture.openOwned(beside: source)

    fixture.make = { FakeApplet() }

    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary.offsetBy(dx: 1200, dy: 0), primary], mirrored: false,
        separateSpaces: false)
    }

    return Run(
      fixture: fixture, controller: controller, source: source, owned: owned, tabbed: tabbed)
  }

  private func snapshot(_ run: Run) -> Snapshot {
    let controllers = run.fixture.windows.controllers

    return Snapshot(
      trees: controllers.map { "\($0.paneArea.tree)" },
      frames: controllers.compactMap { $0.window?.frame },
      responders: controllers.map { $0.window?.firstResponder.map(ObjectIdentifier.init) },
      windows: controllers.count, applets: run.fixture.made.count, tabs: run.tabbed.tabCount,
      zoomed: controllers.contains { $0.paneArea.zoom != nil })
  }

  /// Makes the call a program would make for `kind`. A call that takes nothing, or whose budget the
  /// applet's schema names, answers nil here.
  private func attempt(_ kind: ScriptCallKind, _ run: Run) async throws -> ScriptValue? {
    let scripting = run.fixture.scripting
    let caller = run.fixture.caller
    let source = run.fixture.target(run.source)
    let own = run.fixture.target(
      ScriptPaneReference(window: run.source.window, pane: run.owned.rawValue))

    switch kind {
    case .openPane:
      return try await scripting.openPane(
        kind: "terminal", beside: source, axis: nil, directory: nil, access: .disconnected,
        caller: caller, budget: program, stillAllowed: {}, windowOpened: { _ in })

    case .openTab:
      return try await scripting.openTab(
        pane: own, directory: nil, caller: caller, budget: program, stillAllowed: {})

    case .openWindow:
      return try await scripting.openWindow(
        layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: caller,
        powers: { [] }, budget: program, stillAllowed: {})

    case .placeWindow:
      return try await scripting.placeWindow(caller: caller, budget: program, stillAllowed: {})

    case .requestLayout:
      return try await scripting.requestLayout(
        anchor: source,
        layout:
          #"{"split":"row","children":[\#(run.fixture.leaf(NodeID(rawValue: run.source.pane))),"#
          + #"\#(run.fixture.leaf(run.owned)),{"open":"terminal"}]}"#,
        caller: caller, powers: { [] }, budget: program, stillAllowed: {})

    case .zoomPane:
      return try scripting.setPaneZoom(true, target: own, caller: caller, budget: program)

    case .unzoomPane:
      return try scripting.setPaneZoom(false, target: own, caller: caller, budget: program)

    case .openForm:
      return try scripting.openForm(
        Self.form, requester: FormRequester(key: "sweep", name: "Sweep"), caller: caller,
        payment: .turn(program), resolved: { _ in })

    case .openFile:
      let rig = try FileOpenRig(on: run.fixture, in: self)
      let folder = try rig.subfolder("project")

      defer { rig.cleanUp() }

      return try await rig.scripting.openFile(
        path: folder.path, pane: nil, caller: caller, access: { rig.access },
        powers: { [.paneControl] }, declared: { [.paneControl] }, budget: program,
        stillAllowed: {})

    case .sendCommand:
      return nil

    case .postStatus, .listWindows, .listPanes, .send, .readClipboard, .writeClipboard,
      .waitForm, .discardForm, .find, .capture, .readCapture, .discardCapture,
      .readCommandEvents, .setMenuBarIcon, .removeMenuBarIcon, .setMenuBarMenu, .adoptGroup:
      return nil
    }
  }

  private func exhaust(_ run: Run) {
    for kind in ProgramBudgetKind.allCases {
      for _ in 0..<kind.size.turns {
        run.fixture.windows.programBudgets.spend(kind, for: program.key)
      }
    }
  }

  /// Catches a program call that takes the screen, the selection, or the user's attention with no
  /// turn left. With every kind spent, each call the table says takes something is refused as
  /// `rate-limited`, and nothing about the windows changes.
  func testEveryCallThatTakesSomethingIsRefusedWhenEveryBudgetIsSpent() async throws {
    var gated: [ScriptCallKind] = []

    for kind in ScriptCallKind.allCases {
      let run = try await makeRun()

      if kind == .unzoomPane {
        _ = try run.fixture.scripting.setPaneZoom(
          true,
          target: run.fixture.target(
            ScriptPaneReference(window: run.source.window, pane: run.owned.rawValue)),
          caller: run.fixture.caller)
      }

      exhaust(run)

      let before = snapshot(run)

      do {
        let answer = try await attempt(kind, run)

        XCTAssertNil(answer, "\(kind) answered with no turn left")
        XCTAssertEqual(kind.takes == .nothing || kind.takes == .byCommand, true, "\(kind)")
      } catch let error as ScriptCallError {
        XCTAssertEqual(error.kind, .rateLimited, "\(kind): \(error.text)")
        XCTAssertNotEqual(kind.takes, .nothing, "\(kind) is refused by a budget it does not name")

        gated.append(kind)
      }

      XCTAssertEqual(snapshot(run), before, "\(kind) changed something with no turn left")
    }

    XCTAssertEqual(
      Set(gated),
      Set(ScriptCallKind.allCases.filter { [.opening, .asking, .selection].contains($0.takes) }),
      "a call that takes something is not gated, or a gated call takes nothing")
  }

  /// Catches a call whose one turn is not of the kind the table says. Each gated call, run on a
  /// fresh budget, spends exactly one turn of its kind, and the other kinds stay whole.
  func testEveryGatedCallSpendsOneTurnOfTheKindTheTableNames() async throws {
    let expected: [ScriptCallTakes: ProgramBudgetKind] = [
      .opening: .opening, .selection: .selection, .asking: .questions,
    ]

    for kind in ScriptCallKind.allCases {
      guard let spends = expected[kind.takes] else { continue }

      let run = try await makeRun()

      if kind == .unzoomPane {
        _ = try run.fixture.scripting.setPaneZoom(
          true,
          target: run.fixture.target(
            ScriptPaneReference(window: run.source.window, pane: run.owned.rawValue)),
          caller: run.fixture.caller)
      }

      do {
        _ = try await attempt(kind, run)
      } catch {
        XCTFail("\(kind) failed with a turn to spend: \(error)")
        continue
      }

      let budgets = run.fixture.windows.programBudgets

      for other in ProgramBudgetKind.allCases where other != spends {
        XCTAssertTrue(budgets.canSpend(other, for: program.key), "\(kind) spent \(other)")
      }

      for _ in 0..<(spends.size.turns - 2) { budgets.spend(spends, for: program.key) }

      XCTAssertTrue(budgets.canSpend(spends, for: program.key), "\(kind) spent two \(spends) turns")

      budgets.spend(spends, for: program.key)

      XCTAssertFalse(budgets.canSpend(spends, for: program.key), "\(kind) spent no \(spends) turn")
    }
  }
}
