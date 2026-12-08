import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// How the sections an applet publishes reach the Pane Inspector: which tabs are read, where the
/// values draw, and that a poll shows a change and nothing else.
@MainActor
final class PaneInspectorSectionsTests: XCTestCase {
  private struct Rig {
    let fixture: ScriptingFixture
    let controller: MainWindowController
    let pane: NodeID
    let applet: FakeApplet
  }

  private func makeRig(tabs: Int = 1) throws -> Rig {
    let fixture = ScriptingFixture()

    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let (controller, binding) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    applet.tabCount = tabs

    return Rig(
      fixture: fixture, controller: controller, pane: NodeID(rawValue: binding.pane),
      applet: applet)
  }

  private func published(
    _ fields: [AppletInspectionField], heading: StaticString = "Fake"
  ) -> AppletInspectionSection {
    AppletInspectionSection(id: "fake", heading: heading, fields: fields)
  }

  private func inspection(_ rig: Rig, picked: AppletTabID? = nil, overrides: [String: Bool] = [:])
    throws -> PaneInspection
  {
    let snapshot = try XCTUnwrap(
      rig.controller.snapshot(
        of: rig.pane, reading: .all,
        expanding: TabExpansion(overrides: overrides, picked: picked)))

    return PaneInspection.build(from: snapshot, pickedTab: picked, overrides: overrides)
  }

  // MARK: Which tabs the snapshot asks

  /// Catches a poll that asks every tab, and one that skips a tab it draws open. Only the selected
  /// tab is read by default. A picked tab and a tab opened by hand are read too, and a selected tab
  /// closed by hand is not. The pane's own sections are read once.
  func testTheSnapshotReadsExactlyTheTabsThatDrawOpen() throws {
    let rig = try makeRig(tabs: 3)
    let applet = rig.applet

    applet.selectedTabIndex = 1

    for index in 0..<3 {
      applet.tabSections[applet.tabID(index)] = [
        published([.text("n", "Index", String(index))])
      ]
    }

    applet.paneSections = [published([.text("p", "Pane", "x")])]

    let plain = try XCTUnwrap(rig.controller.snapshot(of: rig.pane, reading: .all))

    XCTAssertEqual(Set(plain.tabSections.keys), [applet.tabID(1)])
    XCTAssertEqual(applet.tabSectionCalls, [applet.tabID(1)])
    XCTAssertEqual(applet.paneSectionCalls, 1)
    XCTAssertEqual(applet.unpublishedAsks, 0)

    applet.tabSectionCalls = []

    let widened = try XCTUnwrap(
      rig.controller.snapshot(
        of: rig.pane, reading: .all,
        expanding: TabExpansion(
          overrides: [PaneInspection.tabSectionID(applet.tabID(2)): true],
          picked: applet.tabID(0))))

    XCTAssertEqual(
      Set(widened.tabSections.keys), [applet.tabID(0), applet.tabID(1), applet.tabID(2)])

    applet.tabSectionCalls = []

    let narrowed = try XCTUnwrap(
      rig.controller.snapshot(
        of: rig.pane, reading: .all,
        expanding: TabExpansion(
          overrides: [PaneInspection.tabSectionID(applet.tabID(1)): false], picked: nil)))

    XCTAssertTrue(narrowed.tabSections.isEmpty)
    XCTAssertEqual(applet.tabSectionCalls, [])

    applet.paneSectionCalls = 0

    _ = rig.controller.snapshot(of: rig.pane, reading: [.title, .tabs])

    XCTAssertEqual(applet.paneSectionCalls, 0)
    XCTAssertEqual(applet.tabSectionCalls, [])
  }

  /// Catches a snapshot that reads sections by changing something. Reading them sends no event and
  /// selects nothing.
  func testReadingSectionsChangesNothing() throws {
    let rig = try makeRig(tabs: 2)
    let applet = rig.applet
    let before = (applet.selectedTabIndex, applet.focusCount, applet.started, applet.controls.count)

    _ = try inspection(rig, picked: applet.tabID(1))

    XCTAssertEqual(applet.selectedTabIndex, before.0)
    XCTAssertEqual(applet.focusCount, before.1)
    XCTAssertEqual(applet.started, before.2)
    XCTAssertEqual(applet.controls.count, before.3)
  }

  // MARK: Where the values draw

  /// Catches pane sections that land away from the pane's data, tab values outside their tab, and
  /// two fields that share an ID when the selected and the picked tab publish the same keys. A flag
  /// and a missing value draw as the panel's own notes.
  func testSectionsPlaceUnderThePaneAndInsideTheirTab() throws {
    let rig = try makeRig(tabs: 2)
    let applet = rig.applet

    applet.paneSections = [
      published([
        .text("name", "Name", "pane value"), .flag("on", "On", true), .text("gone", "Gone", nil),
        .list("list", "List", ["a", "b"]),
      ])
    ]

    for index in 0..<2 {
      applet.tabSections[applet.tabID(index)] = [
        published([.text("name", "Name", "tab \(index)")], heading: "Tab heading")
      ]
    }

    let result = try inspection(rig, picked: applet.tabID(1))
    let ids = result.sections.map(\.id)

    XCTAssertEqual(ids.first, "pane")
    XCTAssertEqual(ids[1], "applet-fake")

    let pane = try XCTUnwrap(result.sections.first { $0.id == "applet-fake" })

    XCTAssertEqual(pane.heading, "Fake")
    XCTAssertFalse(pane.isCollapsible)
    XCTAssertEqual(
      pane.fields.map(\.id),
      ["applet-fake-name", "applet-fake-on", "applet-fake-gone", "applet-fake-list"])
    XCTAssertEqual(pane.fields[0].value, .text("pane value"))
    XCTAssertEqual(pane.fields[1].value, .note("yes"))
    XCTAssertEqual(pane.fields[2].value, .note("none"))
    XCTAssertEqual(pane.fields[3].value, .json(.array([.string("a"), .string("b")])))

    for index in 0..<2 {
      let key = PaneInspection.tabSectionID(applet.tabID(index))
      let tab = try XCTUnwrap(result.sections.first { $0.id == key })
      let field = try XCTUnwrap(tab.fields.first { $0.id == "\(key)-applet-fake-name" })

      XCTAssertEqual(field.label, "Tab heading: Name")
      XCTAssertEqual(field.value, .text("tab \(index)"))
      XCTAssertTrue(tab.isExpanded)
    }

    let all = result.sections.flatMap(\.fields).map(\.id)

    XCTAssertEqual(Set(all).count, all.count, "two fields share an ID")
  }

  /// Catches a collapsed tab that carries values it was never asked for. A tab that stays collapsed
  /// holds no applet fields, and its section is not expanded.
  func testACollapsedTabHoldsNoAppletFields() throws {
    let rig = try makeRig(tabs: 2)
    let applet = rig.applet

    applet.tabSections[applet.tabID(1)] = [published([.text("name", "Name", "hidden")])]

    let result = try inspection(rig)
    let key = PaneInspection.tabSectionID(applet.tabID(1))
    let tab = try XCTUnwrap(result.sections.first { $0.id == key })

    XCTAssertFalse(tab.isExpanded)
    XCTAssertFalse(tab.fields.contains { $0.id.contains("applet-") })
  }

  // MARK: The model

  /// Catches a picked tab that closed and is still asked for. The panel never asks the applet for a
  /// tab it no longer publishes, and the gone note shows.
  func testAGonePickedTabIsNeverAsked() throws {
    let rig = try makeRig(tabs: 3)
    let applet = rig.applet
    let windows = rig.fixture.windows
    let model = PaneInspectorModel(
      windows: windows, schedule: { _ in }, startTimer: { _, _ in {} })
    let tab = applet.tabID(1)

    model.pick(window: rig.controller.scriptWindowID, pane: rig.pane, tab: tab)
    model.setActive(true)

    XCTAssertTrue(applet.tabSectionCalls.contains(tab))

    applet.removeTab(at: 1)
    applet.tabSectionCalls = []
    model.read()

    XCTAssertFalse(applet.tabSectionCalls.contains(tab))
    XCTAssertEqual(applet.unpublishedAsks, 0)
    XCTAssertNotNil(model.inspection.sections.first { $0.id == "picked-tab-gone" })
  }

  /// Catches a section change the poll misses, and a poll that reports a change that did not
  /// happen. A value that changes with no announcement shows on the next read. An equal read tells
  /// nobody.
  func testAChangedSectionShowsOnTheNextReadAndAnEqualOneDoesNot() throws {
    let rig = try makeRig()
    let model = PaneInspectorModel(
      windows: rig.fixture.windows, schedule: { _ in }, startTimer: { _, _ in {} })

    rig.applet.paneSections = [published([.text("n", "N", "one")])]
    model.setActive(true)

    let changes = model.changeCount

    model.read()
    model.read()

    XCTAssertEqual(model.changeCount, changes, "an equal read reported a change")

    rig.applet.paneSections = [published([.text("n", "N", "two")])]
    model.read()

    XCTAssertEqual(model.changeCount, changes + 1)
    XCTAssertEqual(
      model.inspection.sections.flatMap(\.fields).first { $0.id == "applet-fake-n" }?.value,
      .text("two"))
  }

  /// Catches an expansion the model does not own. A hand toggle makes the next read ask for the tab,
  /// and a pick clears the toggle of the tab it lands on.
  func testAToggleChangesWhatTheNextReadAsksFor() throws {
    let rig = try makeRig(tabs: 2)
    let applet = rig.applet
    let model = PaneInspectorModel(
      windows: rig.fixture.windows, schedule: { _ in }, startTimer: { _, _ in {} })
    let other = applet.tabID(1)
    let key = PaneInspection.tabSectionID(other)

    model.setActive(true)

    XCTAssertFalse(applet.tabSectionCalls.contains(other))

    model.setExpanded(key, true)
    model.read()

    XCTAssertTrue(applet.tabSectionCalls.contains(other))
    XCTAssertTrue(model.isExpanded(key))

    model.setExpanded(key, false)
    model.pick(window: rig.controller.scriptWindowID, pane: rig.pane, tab: other)

    XCTAssertNil(model.overrides[key])
  }

  // MARK: The panel

  private func panel(_ rig: Rig) throws -> (PaneInspectorController, NSPasteboard) {
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    let controller = PaneInspectorController(
      windows: rig.fixture.windows, pasteboard: board, appIsActive: true)

    addTeardownBlock { @MainActor in
      controller.close()
      board.releaseGlobally()
    }

    return (controller, board)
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

  private func button(_ id: String, in controller: PaneInspectorController) -> NSButton? {
    var found: NSButton?

    func walk(_ view: NSView) {
      if let button = view as? NSButton, button.accessibilityIdentifier() == id { found = button }

      for child in view.subviews { walk(child) }
    }

    if let content = controller.shownPanel?.contentView { walk(content) }

    return found
  }

  /// Catches a collapsed tab whose values wait for the next poll. Expanding it by hand reads and
  /// draws its sections before the action returns, with no run loop turn. The tab was not asked
  /// before, and is asked once now.
  func testExpandingACollapsedTabShowsItsValuesOnTheSameTurn() throws {
    let rig = try makeRig(tabs: 3)
    let applet = rig.applet
    let (controller, _) = try panel(rig)
    let second = applet.tabID(1)
    let key = PaneInspection.tabSectionID(second)

    applet.tabSections[second] = [published([.text("n", "N", "second tab value")])]
    controller.open()

    XCTAssertFalse(applet.tabSectionCalls.contains(second))
    XCTAssertNil(cell("inspector-value-\(key)-applet-fake-n", in: controller))

    let header = try XCTUnwrap(button("inspector-section-\(key)", in: controller))

    applet.tabSectionCalls = []
    header.performClick(nil)

    XCTAssertEqual(applet.tabSectionCalls.filter { $0 == second }.count, 1)
    XCTAssertEqual(
      cell("inspector-value-\(key)-applet-fake-n", in: controller)?.stringValue,
      "second tab value")
  }

  /// Catches an applet value that draws raw, uncapped, or without a Copy control. A bidi override
  /// and a newline draw as escapes in the value's own cell, under the panel's label. A value over
  /// the cap draws the cap and says what was cut. Copy has the raw value.
  func testAppletValuesDrawEscapedCappedAndCopyable() throws {
    let rig = try makeRig()
    let (controller, _) = try panel(rig)
    let raw = "a\u{202E}b\nc"
    let big = String(repeating: "x", count: InspectorText.cap + 500)

    rig.applet.paneSections = [
      published([.text("raw", "Raw", raw), .text("big", "Big", big)])
    ]
    controller.open()

    let value = try XCTUnwrap(cell("inspector-value-applet-fake-raw", in: controller))
    let label = try XCTUnwrap(cell("inspector-label-applet-fake-raw", in: controller))

    XCTAssertEqual(value.stringValue, "a\\u{202E}b\\nc")
    XCTAssertEqual(label.stringValue, "Raw")

    let large = try XCTUnwrap(cell("inspector-value-applet-fake-big", in: controller))
    let note = try XCTUnwrap(cell("inspector-cut-applet-fake-big", in: controller))

    XCTAssertLessThanOrEqual(large.stringValue.utf8.count, InspectorText.cap + 2)
    XCTAssertTrue(note.stringValue.hasPrefix("500 bytes cut"), note.stringValue)

    XCTAssertNotNil(button("inspector-copy-applet-fake-raw", in: controller))
    XCTAssertEqual(InspectorCopier.text(of: .text(raw)), raw)
    XCTAssertEqual(InspectorCopier.text(of: .text(big)), big)
  }

  /// Catches a poll that redraws for a section that did not change, and one that misses a change.
  func testThePollRedrawsASectionOnlyWhenItChanged() throws {
    let rig = try makeRig()
    let (controller, _) = try panel(rig)

    rig.applet.paneSections = [published([.text("n", "N", "one")])]
    controller.open()

    let draws = controller.drawCount

    controller.refreshNow()
    controller.refreshNow()

    XCTAssertEqual(controller.drawCount, draws)

    rig.applet.paneSections = [published([.text("n", "N", "two")])]
    controller.refreshNow()

    XCTAssertEqual(controller.drawCount, draws + 1)
    XCTAssertEqual(
      cell("inspector-value-applet-fake-n", in: controller)?.stringValue, "two")
  }
}
