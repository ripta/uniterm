import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// How a tab's markers and the pane's own reach the Pane Inspector: what the snapshot holds, what
/// the panel lists, and that the panel lists raw state and draws no indicator.
@MainActor
final class PaneMarkerInspectionTests: XCTestCase {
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

  private func snapshot(_ rig: Rig) throws -> PaneSnapshot {
    try XCTUnwrap(rig.controller.snapshot(of: rig.pane, reading: .all))
  }

  private func inspection(_ rig: Rig) throws -> PaneInspection {
    PaneInspection.build(from: try snapshot(rig))
  }

  private let runEnded = AppletMarker(kind: .runEnded, actions: [.rebuildTab])
  private let chip = AppletMarker(kind: .chip, controllers: ["zed", "alpha"])

  // MARK: The snapshot

  /// Catches a snapshot that drops a tab's markers, their order, or their actions, or hands a
  /// marker to the wrong tab.
  func testTheSnapshotCarriesEachTabsMarkers() throws {
    let rig = try makeRig(tabs: 2)
    let authority = AppletMarker(kind: .authority, owners: [AppletCaller(grant: "connection 3")])

    rig.applet.tabMarkers[rig.applet.tabID(1)] = [runEnded, chip, authority]

    let tabs = try snapshot(rig).tabs.all

    XCTAssertTrue(tabs[0].markers.isEmpty)
    XCTAssertEqual(tabs[1].markers.ordered, [authority, chip, runEnded])
    XCTAssertEqual(tabs[1].markers[.runEnded]?.actions, [.rebuildTab])
  }

  /// Catches pane-level markers that differ from the ones the window draws, and a bar that still
  /// shows its one tab's markers at the pane.
  func testThePaneLevelMarkersAreTheOnesTheWindowDraws() throws {
    let rig = try makeRig()

    rig.applet.extraMarkers = [runEnded]

    let drawn = try XCTUnwrap(rig.controller.paneArea.paneView(for: rig.pane)?.paneMarkers)

    XCTAssertEqual(drawn, [runEnded])
    XCTAssertEqual(try snapshot(rig).paneMarkers, drawn)

    rig.applet.tabCount = 2

    XCTAssertEqual(try snapshot(rig).paneMarkers, [], "a pane with a bar listed its tab's markers")
  }

  // MARK: The sections

  /// Catches marker fields that land outside their tab, out of order, or with a changed value. The
  /// kind and the actions are raw words. The grants are sorted. A chip's names keep their order.
  func testAMarkerListsItsRawStateInsideItsTab() throws {
    let rig = try makeRig(tabs: 2)
    let tab = rig.applet.tabID(1)
    let key = PaneInspection.tabSectionID(tab)
    let authority = AppletMarker(
      kind: .authority, owners: [AppletCaller(grant: "connection 9"), AppletCaller(grant: "a")])

    rig.applet.selectedTabIndex = 1
    rig.applet.tabMarkers[tab] = [runEnded, chip, authority]

    let result = try inspection(rig)
    let section = try XCTUnwrap(result.sections.first { $0.id == key })
    let fields = section.fields

    XCTAssertEqual(
      fields.map(\.id),
      [
        "\(key)-id", "\(key)-title", "\(key)-details", "\(key)-selected",
        "\(key)-marker-authority", "\(key)-marker-authority-grants",
        "\(key)-marker-authority-grant-0-standing", "\(key)-marker-authority-grant-1-standing",
        "\(key)-marker-chip", "\(key)-marker-chip-names",
        "\(key)-marker-runEnded", "\(key)-marker-runEnded-actions",
      ])

    func value(_ id: String) -> InspectorField.Value? {
      fields.first { $0.id == "\(key)-\(id)" }?.value
    }

    XCTAssertEqual(value("marker-authority"), .text("authority"))
    XCTAssertEqual(value("marker-chip"), .text("chip"))
    XCTAssertEqual(value("marker-runEnded"), .text("runEnded"))
    XCTAssertEqual(
      value("marker-authority-grants"), .json(.array([.string("a"), .string("connection 9")])))
    XCTAssertEqual(
      value("marker-chip-names"), .json(.array([.string("zed"), .string("alpha")])))
    XCTAssertEqual(value("marker-runEnded-actions"), .json(.array([.string("rebuildTab")])))
  }

  /// Catches a tab with no markers that says nothing.
  func testATabWithoutMarkersSaysNone() throws {
    let rig = try makeRig(tabs: 2)
    let key = PaneInspection.tabSectionID(rig.applet.tabID(0))
    let result = try inspection(rig)
    let field = try XCTUnwrap(
      result.sections.first { $0.id == key }?.fields.first { $0.id == "\(key)-markers" })

    XCTAssertEqual(field.value, .note("none"))
  }

  /// Catches a collapsed tab whose markers go missing from the inspection, which would make a
  /// change in them invisible to the poll. Markers are host fields, so they build for a collapsed
  /// tab and draw only when it opens.
  func testACollapsedTabStillBuildsItsMarkers() throws {
    let rig = try makeRig(tabs: 2)
    let tab = rig.applet.tabID(1)
    let key = PaneInspection.tabSectionID(tab)

    rig.applet.tabMarkers[tab] = [runEnded]

    let section = try XCTUnwrap(try inspection(rig).sections.first { $0.id == key })

    XCTAssertFalse(section.isExpanded)
    XCTAssertTrue(section.fields.contains { $0.id == "\(key)-marker-runEnded" })
  }

  /// Catches the pane's marker section in the wrong place or with the wrong content. It follows the
  /// controllers and comes before the description, and every ID in the inspection stays unique when
  /// two tabs carry the same kinds.
  func testThePaneMarkerSectionSitsAfterTheControllers() throws {
    let rig = try makeRig(tabs: 2)

    for index in 0..<2 { rig.applet.tabMarkers[rig.applet.tabID(index)] = [runEnded] }

    let result = try inspection(rig)
    let ids = result.sections.map(\.id)
    let markers = try XCTUnwrap(ids.firstIndex(of: "pane-markers"))

    XCTAssertEqual(ids[markers - 1], "controllers")
    XCTAssertEqual(ids[markers + 1], "description")

    let fields = result.sections.flatMap(\.fields).map(\.id)

    XCTAssertEqual(Set(fields).count, fields.count)

    let one = try makeRig()

    one.applet.extraMarkers = [runEnded]

    let section = try XCTUnwrap(try inspection(one).sections.first { $0.id == "pane-markers" })

    XCTAssertEqual(
      section.fields.map(\.id),
      ["pane-level-marker-runEnded", "pane-level-marker-runEnded-actions"])
  }

  // MARK: Claims and verified identities

  private func row(_ connection: UInt64, _ kind: ControllerRow.Kind, name: String? = nil)
    -> ControllerRow
  {
    ControllerRow(owner: GroupOwner(connection: connection), kind: kind, claimedName: name)
  }

  /// Catches a marker that lends a claim the look of a verified identity. A chip's name is a claim
  /// even when it equals a verified controller's name. A grant shows the standing of the controller
  /// row it names, joined by the grant and never by a name, and a grant no row holds says it is not
  /// a controller now.
  func testMarkersNeverLendAClaimTheLookOfAVerifiedIdentity() {
    let identity = ControllerRow.Identity(
      id: "synthetic.package", version: "ab", keyFingerprint: "k")
    let rows = [
      row(1, .package(identity), name: "shared-name"),
      row(2, .directClient(identity), name: "other"),
    ]
    let markers = AppletMarkerSet([
      AppletMarker(
        kind: .authority,
        owners: [
          AppletCaller(grant: "connection 1"), AppletCaller(grant: "connection 2"),
          AppletCaller(grant: "connection 99"),
        ]),
      AppletMarker(kind: .chip, controllers: ["shared-name"]),
    ])

    let fields = PaneInspection.markerFields(markers, key: "k", rows: rows)

    func note(_ index: Int) -> InspectorField.Value? {
      fields.first { $0.id == "k-marker-authority-grant-\(index)-standing" }?.value
    }

    XCTAssertEqual(note(0), .note("Verified controller package"))
    XCTAssertEqual(
      note(1), .note("Direct client: not verified, its identity is a claim"))
    XCTAssertEqual(note(2), .note("Not a controller of this pane now"))

    let names = fields.first { $0.id == "k-marker-chip-names" }

    XCTAssertEqual(names?.label, "Chip: controller names (claims, as the badge shows them)")
    XCTAssertEqual(names?.value, .json(.array([.string("shared-name")])))

    for field in fields where field.id.hasPrefix("k-marker-chip") {
      XCTAssertFalse(field.label.contains("Verified"))
    }
  }

  // MARK: The panel

  private func panel(_ rig: Rig) throws -> PaneInspectorController {
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    let controller = PaneInspectorController(
      windows: rig.fixture.windows, pasteboard: board, appIsActive: true)

    addTeardownBlock { @MainActor in
      controller.close()
      board.releaseGlobally()
    }

    return controller
  }

  private func find<View: NSView>(
    _ id: String, _ type: View.Type, in controller: PaneInspectorController
  )
    -> View?
  {
    var found: View?

    func walk(_ view: NSView) {
      if let match = view as? View, match.accessibilityIdentifier() == id { found = match }

      for child in view.subviews { walk(child) }
    }

    if let content = controller.shownPanel?.contentView { walk(content) }

    return found
  }

  /// Catches a chip name that draws raw or uncapped, and a marker field without Copy. A name with a
  /// bidi override and a newline draws escaped in its own cell. A name over the cap draws capped
  /// and says what was cut. Copy has the raw name. No marker draws as an indicator.
  func testMarkerValuesDrawEscapedCappedAndCopyableAndNoIndicatorDraws() throws {
    let rig = try makeRig(tabs: 2)
    let controller = try panel(rig)
    let tab = rig.applet.tabID(1)
    let key = PaneInspection.tabSectionID(tab)
    let raw = "a\u{202E}b\nc"
    let big = String(repeating: "x", count: InspectorText.cap + 500)

    rig.applet.selectedTabIndex = 1
    rig.applet.tabMarkers[tab] = [runEnded, AppletMarker(kind: .chip, controllers: [raw, big])]
    controller.open()

    let names = try XCTUnwrap(
      find("inspector-value-\(key)-marker-chip-names", NSTextField.self, in: controller))

    XCTAssertFalse(names.stringValue.contains("\u{202E}"))
    XCTAssertTrue(names.stringValue.contains("\\u{202E}"), names.stringValue)
    XCTAssertNotNil(
      find("inspector-cut-\(key)-marker-chip-names", NSTextField.self, in: controller))

    for suffix in ["", "-actions"] {
      XCTAssertNotNil(
        find(
          "inspector-copy-\(key)-marker-runEnded\(suffix)", NSButton.self, in: controller))
    }

    XCTAssertNotNil(
      find("inspector-copy-\(key)-marker-chip-names", NSButton.self, in: controller))
    XCTAssertTrue(
      InspectorCopier.text(of: .json(.array([.string(raw)])))?.contains("\u{202E}") == true)

    var indicators = 0

    func walk(_ view: NSView) {
      if view is AppletMarkerView { indicators += 1 }

      for child in view.subviews { walk(child) }
    }

    if let content = controller.shownPanel?.contentView { walk(content) }

    XCTAssertEqual(indicators, 0, "the panel drew a marker as an indicator")
  }

  // MARK: Refreshing

  @MainActor
  private final class Pending {
    var actions: [@MainActor () -> Void] = []

    func end() {
      let run = actions

      actions = []

      for action in run { action() }
    }
  }

  private func markers(_ model: PaneInspectorModel, tab: AppletTabID) -> [String] {
    let key = PaneInspection.tabSectionID(tab)

    return model.inspection.sections.first { $0.id == key }?.fields.map(\.id)
      .filter { $0.contains("-marker-") } ?? []
  }

  /// Catches a marker change the panel misses. An announced change shows when the turn ends. A
  /// change nothing announced shows on the next poll. An equal read changes nothing. A change on a
  /// collapsed tab is a change of the inspection once.
  func testAMarkerChangeShowsAnnouncedOrOnThePollAndAnEqualReadChangesNothing() throws {
    let rig = try makeRig(tabs: 2)
    let pending = Pending()
    let model = PaneInspectorModel(
      windows: rig.fixture.windows, schedule: { pending.actions.append($0) },
      startTimer: { _, _ in {} })
    let first = rig.applet.tabID(0)
    let second = rig.applet.tabID(1)

    model.setActive(true)

    let base = model.changeCount

    model.read()

    XCTAssertEqual(model.changeCount, base, "an equal read reported a change")
    XCTAssertEqual(markers(model, tab: first), [])

    rig.applet.tabMarkers[first] = [runEnded]
    model.read()

    XCTAssertEqual(model.changeCount, base + 1)
    XCTAssertEqual(
      markers(model, tab: first),
      [
        "\(PaneInspection.tabSectionID(first))-marker-runEnded",
        "\(PaneInspection.tabSectionID(first))-marker-runEnded-actions",
      ])

    rig.applet.tabMarkers[second] = [runEnded]
    model.read()

    XCTAssertEqual(model.changeCount, base + 2, "a collapsed tab's marker change was missed")

    let one = try makeRig()
    let announced = PaneInspectorModel(
      windows: one.fixture.windows, schedule: { pending.actions.append($0) },
      startTimer: { _, _ in {} })

    announced.setActive(true)
    pending.end()

    let before = announced.changeCount

    one.applet.extraMarkers = [runEnded]

    XCTAssertFalse(pending.actions.isEmpty, "an announced marker change scheduled no read")

    pending.end()

    XCTAssertEqual(announced.changeCount, before + 1)
    XCTAssertTrue(
      announced.inspection.sections.first { $0.id == "pane-markers" }?.fields
        .contains { $0.id == "pane-level-marker-runEnded" } == true)
  }
}
