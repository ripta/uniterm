import AppKit
import AppletKit
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import WindowKit

/// A fake applet that shows a user's file, so a test can put it outside a read scope.
@MainActor
private final class FileApplet: FakeApplet, UserFileSourcing {
  var userFileSource: String?
}

/// The snapshot a pane inspector and `list-panes` both build from. These tests prove what a
/// snapshot holds and that building one is a read. `ListPanesSnapshotTests` proves what a script
/// sees.
@MainActor
final class PaneSnapshotTests: XCTestCase {
  private func makeFixture() -> ScriptingFixture {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  /// Catches a snapshot that leaves out window state, a contract field, the description, or a tab.
  /// The description keeps the parts its Codable form drops.
  func testAFullSnapshotHoldsEveryFieldTheContractAndTheWindowHave() async throws {
    let fixture = makeFixture()
    let verbatim = Data("raw bytes".utf8)

    fixture.make = {
      let applet = FakeApplet()
      applet.title = "Synthetic"
      applet.currentDirectory = "/synthetic/here"
      applet.isRunningSomething = true
      applet.labels = ["one", "two"]
      applet.tabCount = 3
      applet.selectedTabIndex = 1
      applet.closedTabs = [FakeApplet.ClosedTab(stamp: 7, title: "gone")]
      applet.fixedDescription = AppletDescription(
        type: "fake", version: 4, payload: .string("payload"), verbatim: verbatim,
        undoState: AppletUndoState(JSONValue.string("undo")))

      return applet
    }

    let (controller, binding) = try fixture.openWindow()
    let pane = NodeID(rawValue: binding.pane)
    let applet = try XCTUnwrap(fixture.made.first)

    let snapshot = try XCTUnwrap(controller.snapshot(of: pane, reading: .all))

    XCTAssertEqual(snapshot.window, controller.scriptWindowID)
    XCTAssertEqual(snapshot.pane, pane)
    XCTAssertEqual(snapshot.typeID, "fake")
    XCTAssertTrue(snapshot.isFocused)
    XCTAssertEqual(snapshot.control, controller.control(of: pane))
    XCTAssertEqual(snapshot.control.access, .remoteControlled)
    XCTAssertNil(snapshot.groupOwner)
    XCTAssertEqual(snapshot.controllers, [])
    XCTAssertEqual(snapshot.title, "Synthetic")
    XCTAssertEqual(snapshot.segments, [])
    XCTAssertTrue(snapshot.isRunningSomething)
    XCTAssertEqual(snapshot.runningLabels, ["one", "two"])
    XCTAssertNil(snapshot.unsavedWork)
    XCTAssertEqual(snapshot.currentDirectory, "/synthetic/here")
    XCTAssertEqual(snapshot.closedTabStamps, [7])

    let description = try XCTUnwrap(snapshot.description)

    XCTAssertEqual(description.version, 4)
    XCTAssertEqual(description.payload, .string("payload"))
    XCTAssertEqual(description.verbatim, verbatim)
    XCTAssertNotNil(description.undoState)

    XCTAssertEqual(snapshot.tabs.all.map(\.id), (0..<3).map { applet.tabID($0) })
    XCTAssertEqual(snapshot.tabs.selected, applet.tabID(1))
    XCTAssertEqual(snapshot.tabOwners, [:])

    XCTAssertNil(controller.snapshot(of: NodeID(rawValue: 9999), reading: .all))
  }

  /// Catches a snapshot that reads the world by changing it. Building one sends the applet no
  /// lifecycle event and moves no focus, selection, or control. Only its description is read, once.
  func testBuildingASnapshotSendsNoEventAndChangesNothing() async throws {
    let fixture = makeFixture()

    fixture.make = {
      let applet = FakeApplet()
      applet.tabCount = 2
      return applet
    }

    let (controller, binding) = try fixture.openWindow()
    let pane = NodeID(rawValue: binding.pane)
    let applet = try XCTUnwrap(fixture.made.first)

    let before = Observed(controller, pane, applet)
    applet.describeCalls = 0

    _ = controller.snapshot(of: pane, reading: .all)

    XCTAssertEqual(Observed(controller, pane, applet), before)
    XCTAssertEqual(applet.describeCalls, 1)
  }

  /// Catches a snapshot that mints a script identity. A panel read of a pane the program never
  /// listed must leave the identity table as it was, for the window, the pane, and each tab.
  func testBuildingASnapshotMintsNoIdentity() async throws {
    let fixture = makeFixture()

    fixture.make = {
      let applet = FakeApplet()
      applet.tabCount = 3
      return applet
    }

    let (controller, _) = try fixture.openWindow()
    let pane = try XCTUnwrap(controller.openPane(.dataViewer, axis: .row))
    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? FakeApplet)
    let identities = fixture.windows.placeIdentities
    let window = controller.scriptWindowID

    var places: [Place] = [.pane(window: window, pane: pane)]
    for index in 0..<3 { places.append(.tab(window: window, pane: pane, tab: applet.tabID(index))) }

    let before = identities.issuedCount

    XCTAssertEqual(places.filter(identities.isIssued).count, 0)

    let snapshot = try XCTUnwrap(controller.snapshot(of: pane, reading: .all))

    XCTAssertEqual(snapshot.tabs.all.count, 3)
    XCTAssertEqual(identities.issuedCount, before)
    XCTAssertEqual(places.filter(identities.isIssued).count, 0)
  }

  /// Catches a projection that depends on how much the snapshot read. The record built from the
  /// fields the projection names equals the one built from everything, for a pane that is shown and
  /// one that is not.
  func testProjectingTheNamedFieldsEqualsProjectingEverything() async throws {
    let fixture = makeFixture()

    fixture.make = {
      let applet = FileApplet()
      applet.title = "Synthetic"
      applet.currentDirectory = "/synthetic/here"
      applet.tabCount = 2
      return applet
    }

    let (controller, binding) = try fixture.openWindow()
    let pane = NodeID(rawValue: binding.pane)
    let finder = PlaceFinder(
      grant: AppletCaller(grant: "connection 1"), owner: GroupOwner(connection: 1),
      sourcePane: pane, sourceTab: nil, drivesAllTabsOfSourcePane: false, mayAddress: { _ in true })

    for shown in [true, false] {
      func record(_ fields: PaneSnapshot.Fields) throws -> ScriptValue {
        let snapshot = try XCTUnwrap(controller.snapshot(of: pane, reading: fields))

        return ListPanesProjection.record(
          snapshot, shown: shown, controller: controller, finder: finder,
          identities: fixture.windows.placeIdentities)
      }

      let named = try record(ListPanesProjection.fields(shown: shown))

      XCTAssertEqual(named, try record(.all))

      guard case .record(let fields) = named else { return XCTFail("not a record") }

      let expected: Set<String> = [
        "window-id", "pane-id", "applet", "control", "owner", "title", "focused", "tabs",
      ]

      XCTAssertEqual(Set(fields.keys), shown ? expected.union(["directory"]) : expected)
      XCTAssertEqual(fields["title"], .string(shown ? "Synthetic" : ""))
    }

  }

  /// Catches a projection that reads what a script is never told: the description, which can hold
  /// a program's payload, and the controllers, which name other programs.
  func testTheProjectionNeverReadsTheDescriptionOrTheControllers() {
    for shown in [true, false] {
      let fields = ListPanesProjection.fields(shown: shown)

      XCTAssertFalse(fields.contains(.description))
      XCTAssertFalse(fields.contains(.controllers))
      XCTAssertEqual(fields.contains(.title), shown)
      XCTAssertEqual(fields.contains(.directory), shown)

      let member = ListPanesProjection.memberFields(shown: shown)

      XCTAssertFalse(member.contains(.description))
      XCTAssertFalse(member.contains(.directory))
    }
  }
}

/// Everything a read could disturb, for comparing before and after.
@MainActor
private struct Observed: Equatable {
  let control: PaneControl
  let focused: NodeID
  let paneCount: Int
  let started: Bool
  let closed: Bool
  let focusCount: Int
  let willQuitCount: Int
  let controls: [PaneControl]
  let palettes: Int
  let selected: Int
  let tabIDs: [AppletTabID]
  let openedTabs: Int
  let tabsClosed: Int
  let title: String

  init(_ controller: MainWindowController, _ pane: NodeID, _ applet: FakeApplet) {
    control = controller.control(of: pane)
    focused = controller.focusedPane
    paneCount = controller.paneIDs.count
    started = applet.started
    closed = applet.closed
    focusCount = applet.focusCount
    willQuitCount = applet.willQuitCount
    controls = applet.controls
    palettes = applet.palettes.count
    selected = applet.selectedTabIndex
    tabIDs = applet.publishedTabs.all.map(\.id)
    openedTabs = applet.openedTabs
    tabsClosed = applet.tabsClosed
    title = applet.title
  }
}
