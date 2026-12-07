import AppKit
import AppletKit
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// The panel as AppKit shows it: its window rules, when it polls, and what its cells draw.
@MainActor
final class PaneInspectorControllerTests: XCTestCase {
  private struct Rig {
    let fixture: ScriptingFixture
    let controller: PaneInspectorController
    let applet: FakeApplet
  }

  private func makeRig(active: Bool = true) throws -> Rig {
    let fixture = ScriptingFixture()
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))

    addTeardownBlock { @MainActor in
      fixture.cleanUp()
      board.releaseGlobally()
    }

    _ = try fixture.openWindow()

    let controller = PaneInspectorController(
      windows: fixture.windows, pasteboard: board, appIsActive: active)

    addTeardownBlock { @MainActor in controller.close() }

    return Rig(fixture: fixture, controller: controller, applet: try XCTUnwrap(fixture.made.first))
  }

  private func cell(_ id: String, in controller: PaneInspectorController) -> NSTextField? {
    var found: NSTextField?

    func walk(_ view: NSView) {
      if let field = view as? NSTextField, field.accessibilityIdentifier() == id { found = field }

      for child in view.subviews { walk(child) }
    }

    if let content = controller.shownPanel?.contentView { walk(content) }

    return found
  }

  /// Catches a panel that can take the keyboard. A window that resigns key tells its terminals
  /// they lost focus, so the panel refuses key and main status, floats, and shows with `orderFront`
  /// only. It also hides when the app is inactive and joins a full-screen window's Space.
  func testThePanelNeverBecomesKeyAndFloatsOverFullScreenWindows() throws {
    let rig = try makeRig()

    rig.controller.open()

    let panel = try XCTUnwrap(rig.controller.shownPanel)

    XCTAssertFalse(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)
    XCTAssertFalse(panel.isKeyWindow)
    XCTAssertTrue(panel.isFloatingPanel)
    XCTAssertTrue(panel.hidesOnDeactivate)
    XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
    XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    XCTAssertTrue(panel.isVisible)
  }

  /// Catches a poll that runs while the panel is hidden, including when the app goes inactive,
  /// which hides it. The model polls only while the panel is open and the app is active.
  func testItPollsOnlyWhileOpenAndTheAppIsActive() throws {
    let rig = try makeRig()
    let controller = rig.controller

    XCTAssertFalse(controller.isPolling)

    controller.open()
    XCTAssertTrue(controller.isPolling)

    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
    XCTAssertFalse(controller.isPolling, "the poll kept running with the panel hidden")

    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    XCTAssertTrue(controller.isPolling)

    controller.toggle()
    XCTAssertFalse(controller.isPolling)

    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    XCTAssertFalse(controller.isPolling, "becoming active woke a closed panel")

    let inactive = try makeRig(active: false)

    inactive.controller.open()
    XCTAssertFalse(inactive.controller.isPolling, "a panel opened while inactive polled")
  }

  /// Catches a value that is not in a cell of its own under a label the panel draws. A title with a
  /// newline, a bidi override, and a zero-width space draws as one cell of escapes, and the label
  /// beside it is the panel's own text.
  func testAProgramSetTitleDrawsInItsOwnCellAsEscapes() throws {
    let rig = try makeRig()

    rig.applet.title = "fake\nTitle: forged\u{202E}\u{200B}"
    rig.controller.open()

    let value = try XCTUnwrap(cell("inspector-value-title", in: rig.controller))
    let label = try XCTUnwrap(cell("inspector-label-title", in: rig.controller))

    XCTAssertEqual(value.stringValue, "fake\\nTitle: forged\\u{202E}\\u{200B}")
    XCTAssertEqual(label.stringValue, "Title")
    XCTAssertFalse(value.stringValue.contains("\n"))
  }

  /// Catches a payload over the cap that draws whole, and one that says nothing of what it cut. The
  /// cell holds at most the cap, and a note beside it says how many bytes were cut.
  func testAFieldOverTheCapDrawsTheCapAndSaysWhatWasCut() throws {
    let rig = try makeRig()
    let size = InspectorText.cap + 1_000

    rig.applet.fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .string(String(repeating: "x", count: size)))
    rig.controller.open()

    let value = try XCTUnwrap(cell("inspector-value-description-payload", in: rig.controller))
    let note = try XCTUnwrap(cell("inspector-cut-description-payload", in: rig.controller))

    XCTAssertLessThanOrEqual(value.stringValue.utf8.count, InspectorText.cap + 2)
    XCTAssertTrue(note.stringValue.hasPrefix("1000 bytes cut"), note.stringValue)
  }

  /// Catches an undo-only part that never shows, or one encoded on the main thread to show it. The
  /// cell says it is encoding, and the encoded part replaces that text when the background task
  /// finishes.
  func testTheUndoPartShowsOnceItsEncodeFinishes() async throws {
    let rig = try makeRig()

    rig.applet.fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .null,
      undoState: AppletUndoState(JSONValue.string("closed tab")))
    rig.controller.open()

    XCTAssertEqual(
      cell("inspector-value-description-undo", in: rig.controller)?.stringValue, "Encoding\u{2026}")

    await rig.controller.settleUndo()

    XCTAssertEqual(
      cell("inspector-value-description-undo", in: rig.controller)?.stringValue, "\"closed tab\"")
  }

  /// Catches a panel encode that grows with the part. A part with ten megabytes of text draws at
  /// most the cap, says how many bytes it cut, and Copy still has the whole value.
  func testALargeUndoPartDrawsUnderTheCapAndCopyKeepsTheWholeValue() async throws {
    let rig = try makeRig()
    let size = 10_000_000
    let state = AppletUndoState(JSONValue.string(String(repeating: "x", count: size)))

    rig.applet.fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .null, undoState: state)
    rig.controller.open()
    await rig.controller.settleUndo()

    let value = try XCTUnwrap(cell("inspector-value-description-undo", in: rig.controller))
    let note = try XCTUnwrap(cell("inspector-cut-description-undo", in: rig.controller))

    XCTAssertLessThanOrEqual(value.stringValue.utf8.count, InspectorText.cap + 2)
    XCTAssertTrue(
      note.stringValue.hasPrefix("\(size - InspectorText.cap) bytes cut"), note.stringValue)

    let copied = try XCTUnwrap(InspectorCopier.text(of: .undo(state)))

    XCTAssertGreaterThan(copied.utf8.count, size)
  }

  /// Catches a hidden panel that keeps what it drew. Closing it removes every cell, and opening it
  /// again draws them afresh.
  func testHidingThePanelReleasesWhatItDrew() async throws {
    let rig = try makeRig()

    rig.applet.fixedDescription = AppletDescription(
      type: "fake", version: 1, payload: .string("kept"),
      undoState: AppletUndoState(JSONValue.string("undo")))
    rig.controller.open()
    await rig.controller.settleUndo()

    XCTAssertNotNil(cell("inspector-value-description-payload", in: rig.controller))

    rig.controller.close()

    XCTAssertNil(cell("inspector-value-description-payload", in: rig.controller))
    XCTAssertNil(cell("inspector-value-description-undo", in: rig.controller))

    rig.controller.open()
    await rig.controller.settleUndo()

    XCTAssertEqual(
      cell("inspector-value-description-undo", in: rig.controller)?.stringValue, "\"undo\"")
  }

  /// Catches a redraw that escapes and lays out every field again. A title change redraws, and the
  /// payload's cell is the very view it was, since its source did not change.
  func testARedrawKeepsTheCellsOfFieldsThatDidNotChange() throws {
    let rig = try makeRig()

    rig.applet.fixedDescription = AppletDescription(type: "fake", version: 1, payload: .string("p"))
    rig.controller.open()

    let payload = try XCTUnwrap(cell("inspector-value-description-payload", in: rig.controller))
    let title = try XCTUnwrap(cell("inspector-value-title", in: rig.controller))
    let draws = rig.controller.drawCount

    rig.applet.title = "A new title"
    rig.controller.refreshNow()

    XCTAssertEqual(rig.controller.drawCount, draws + 1)
    XCTAssertTrue(cell("inspector-value-description-payload", in: rig.controller) === payload)
    XCTAssertFalse(cell("inspector-value-title", in: rig.controller) === title)
    XCTAssertEqual(cell("inspector-value-title", in: rig.controller)?.stringValue, "A new title")
  }

  /// Catches a redraw for a read that found nothing new. With the panel open, a poll-sized number
  /// of reads of an unchanged pane draws nothing more.
  func testAnUnchangedReadDrawsNothing() throws {
    let rig = try makeRig()

    rig.controller.open()

    let draws = rig.controller.drawCount

    for _ in 0..<5 { rig.controller.refreshNow() }

    XCTAssertEqual(rig.controller.drawCount, draws)
  }

  // MARK: Pick mode

  private func makePickRig() throws -> (Rig, PanePicker) {
    let fixture = ScriptingFixture()
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))

    addTeardownBlock { @MainActor in
      fixture.cleanUp()
      board.releaseGlobally()
    }

    _ = try fixture.openWindow()

    let picker = PanePicker(environment: .inert)
    let controller = PaneInspectorController(
      windows: fixture.windows, pasteboard: board, appIsActive: true, picker: picker)

    addTeardownBlock { @MainActor in controller.close() }

    return (
      Rig(fixture: fixture, controller: controller, applet: try XCTUnwrap(fixture.made.first)),
      picker
    )
  }

  private func button(_ id: String, in controller: PaneInspectorController) -> NSButton? {
    var found: NSButton?

    func walk(_ view: NSView) {
      if let button = view as? NSButton, button.accessibilityIdentifier() == id { found = button }

      for child in view.subviews { walk(child) }
    }

    if let content = controller.shownPanel?.contentView { walk(content) }

    return found
  }

  /// Catches a target button that does nothing, or one that cannot cancel. Pressing it enters pick
  /// mode and it reads on. Pressing it again leaves pick mode and it reads off.
  func testThePickButtonStartsAndEndsPickMode() throws {
    let (rig, picker) = try makePickRig()

    rig.controller.open()

    let pick = try XCTUnwrap(button("inspector-pick", in: rig.controller))

    XCTAssertEqual(pick.accessibilityValue() as? String, "off")

    pick.performClick(nil)

    XCTAssertTrue(picker.isArmed)
    XCTAssertEqual(pick.accessibilityValue() as? String, "on")

    pick.performClick(nil)

    XCTAssertFalse(picker.isArmed)
    XCTAssertEqual(pick.accessibilityValue() as? String, "off")
  }

  /// Catches a pick mode that outlives its panel. Closing the panel, and the app going inactive,
  /// each end it.
  func testClosingThePanelOrLeavingTheAppEndsPickMode() throws {
    let (rig, picker) = try makePickRig()

    rig.controller.open()
    picker.start()
    rig.controller.close()

    XCTAssertFalse(picker.isArmed, "closing the panel left pick mode on")

    rig.controller.open()
    picker.start()
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)

    XCTAssertFalse(picker.isArmed, "an inactive app kept pick mode on")
  }

  /// Catches a pick that follows, or a follow toggle that is dead. After a pick the panel shows the
  /// picked pane, the toggle is enabled, and pressing it shows the focused pane in the same turn and
  /// disables the toggle.
  func testPickingTurnsFollowingOffAndTheToggleTurnsItBackOn() async throws {
    let (rig, picker) = try makePickRig()
    let controller = try XCTUnwrap(rig.fixture.windows.controllers.first)
    let first = controller.focusedPane

    _ = try await rig.fixture.openPane(
      kind: "terminal",
      beside: ScriptPaneReference(window: controller.scriptWindowID, pane: first.rawValue),
      axis: nil, directory: nil)

    let second = try XCTUnwrap(controller.paneArea.tree.paneIDs.last { $0 != first })

    controller.paneArea.focus(first, keyboard: false)
    rig.controller.open()

    let follow = try XCTUnwrap(button("inspector-follow", in: rig.controller))

    XCTAssertFalse(follow.isEnabled)
    XCTAssertEqual(follow.accessibilityValue() as? String, "on")

    picker.onPick?(PanePick(window: controller.scriptWindowID, pane: second, tab: nil))

    XCTAssertTrue(follow.isEnabled)
    XCTAssertEqual(follow.accessibilityValue() as? String, "off")
    XCTAssertEqual(
      cell("inspector-value-node", in: rig.controller)?.stringValue, String(second.rawValue))

    controller.paneArea.focus(first, keyboard: false)
    follow.performClick(nil)

    XCTAssertEqual(
      cell("inspector-value-node", in: rig.controller)?.stringValue, String(first.rawValue))
    XCTAssertFalse(follow.isEnabled)
    XCTAssertEqual(
      cell("inspector-target", in: rig.controller)?.stringValue.hasPrefix("Following"), true)
  }

  /// Catches a target line that keeps saying the panel follows after a pick of the pane it already
  /// shows. The inspection of that pane is equal either way, so the read finds nothing changed and
  /// draws nothing. The line must still say what the panel is doing.
  func testPickingThePaneAlreadyShownStillUpdatesTheTargetLine() throws {
    let (rig, picker) = try makePickRig()
    let controller = try XCTUnwrap(rig.fixture.windows.controllers.first)

    rig.controller.open()
    XCTAssertTrue(
      cell("inspector-target", in: rig.controller)?.stringValue.hasPrefix("Following") == true)

    picker.onPick?(
      PanePick(window: controller.scriptWindowID, pane: controller.focusedPane, tab: nil))

    XCTAssertEqual(
      cell("inspector-target", in: rig.controller)?.stringValue, "Showing the picked pane")

    let follow = try XCTUnwrap(button("inspector-follow", in: rig.controller))

    follow.performClick(nil)

    XCTAssertTrue(
      cell("inspector-target", in: rig.controller)?.stringValue.hasPrefix("Following") == true)
  }

  /// Catches a picked tab that stays shut. A tab the user collapsed by hand opens when it is picked,
  /// and the panel says it is showing the picked tab.
  func testAPickedTabOpensEvenWhenTheUserCollapsedIt() throws {
    let (rig, picker) = try makePickRig()
    let controller = try XCTUnwrap(rig.fixture.windows.controllers.first)

    rig.applet.tabCount = 3
    rig.controller.open()

    let tab = rig.applet.tabID(0)
    let section = "inspector-section-\(PaneInspection.tabSectionID(tab))"
    let header = try XCTUnwrap(button(section, in: rig.controller))

    XCTAssertEqual(header.accessibilityValue() as? String, "expanded")

    header.performClick(nil)

    XCTAssertEqual(
      button(section, in: rig.controller)?.accessibilityValue() as? String, "collapsed")

    rig.applet.selectedTabIndex = 1
    picker.onPick?(
      PanePick(window: controller.scriptWindowID, pane: controller.focusedPane, tab: tab))

    XCTAssertEqual(
      button(section, in: rig.controller)?.accessibilityValue() as? String, "expanded")
    XCTAssertEqual(
      cell("inspector-target", in: rig.controller)?.stringValue, "Showing the picked tab")
  }
}
