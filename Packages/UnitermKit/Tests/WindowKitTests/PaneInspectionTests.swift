import AppKit
import AppletKit
import ControllerPackage
import ControllerTrust
import LayoutKit
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// What the Pane Inspector builds from a snapshot: the per-pane state UTERM-033 added, how each
/// controller is labeled, and that none of it reaches `list-panes`.
@MainActor
final class PaneInspectionTests: XCTestCase {
  private static let digest = String(repeating: "a", count: 64)
  private static let key = String(repeating: "b", count: 64)

  private func identity(
    _ artifact: ControllerArtifact, id: String = "synthetic", key: String? = nil
  ) -> ControllerIdentity {
    ControllerIdentity(
      controllerID: id, version: Self.digest, keyFingerprint: key, artifact: artifact)
  }

  private func fields(_ rows: [ControllerRow]) -> [String: InspectorField.Value] {
    var found: [String: InspectorField.Value] = [:]

    for section in PaneInspection.controllerSections(rows) {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  private func texts(_ rows: [ControllerRow]) -> String {
    fields(rows).values.map {
      switch $0 {
      case .text(let text), .note(let text): return text
      default: return ""
      }
    }.joined(separator: "\n")
  }

  // MARK: Controller labels

  /// Catches a claim labeled as verified. A plain script with no run, a direct client, an unsigned
  /// script file, and a driver from a bare executable are never verified, and each says so.
  func testAClaimIsNeverLabeledVerified() {
    let owner = GroupOwner(connection: 4)

    let rows = [
      ControllerRow.connection(owner, report: nil),
      ControllerRow.connection(
        owner,
        report: ControllerRunReport(
          identity: identity(.package, id: "spoof"), name: "Trusted Presenter", isDirectClient: true
        )),
      ControllerRow.connection(
        owner,
        report: ControllerRunReport(
          identity: identity(.file), name: "Script", isDirectClient: false)),
      ControllerRow.driver(GroupOwner(driver: 1), program: "/bin/cat", identity: nil),
    ]

    XCTAssertEqual(rows.map(\.isVerified), [false, false, false, false])

    for row in rows {
      let text = texts([row])

      XCTAssertTrue(text.contains("not verified") || text.contains("claim"), text)
      XCTAssertFalse(text.contains("Verified"), text)
    }

    XCTAssertEqual(
      ControllerRow.connection(owner, report: nil).kind, .plainScript,
      "a connection with no run is a plain script")
  }

  /// Catches a verified run shown without its identity. A controller package run shows its ID, its
  /// version digest, and its signing key, and a descriptor's display name shows as its own claim.
  /// A signed script file is verified. A driver from a package is labeled so, with the package's
  /// identity.
  func testAVerifiedRunShowsItsIdentityAndItsNameAsAClaim() {
    let owner = GroupOwner(connection: 4)

    let package = ControllerRow.connection(
      owner,
      report: ControllerRunReport(
        identity: identity(.package, id: "dev.example.presenter", key: Self.key),
        name: "Presenter", isDirectClient: false))
    let shown = fields([package])

    XCTAssertTrue(package.isVerified)
    XCTAssertEqual(shown["controller-connection 4-standing"], .note("Verified controller package"))
    XCTAssertEqual(shown["controller-connection 4-id"], .text("dev.example.presenter"))
    XCTAssertEqual(shown["controller-connection 4-version"], .text(Self.digest))
    XCTAssertEqual(shown["controller-connection 4-key"], .text(Self.key))
    XCTAssertEqual(shown["controller-connection 4-name"], .text("Presenter"))

    let labels = PaneInspection.controllerSections([package]).flatMap(\.fields).map(\.label)

    XCTAssertTrue(labels.contains("Name (the controller's own claim)"))

    let signed = ControllerRow.connection(
      owner,
      report: ControllerRunReport(
        identity: identity(.file, key: Self.key), name: "Script", isDirectClient: false))

    XCTAssertTrue(signed.isVerified)

    let driver = ControllerRow.driver(
      GroupOwner(driver: 2), program: "/bin/cat",
      identity: DriverIdentity(
        id: "dev.example.driver", name: "A Driver", version: Self.digest, keyFingerprint: nil))
    let driverFields = fields([driver])

    XCTAssertTrue(driver.isVerified)
    XCTAssertEqual(
      driverFields["controller-driver 2-standing"], .note("Driver from a verified package"))
    XCTAssertEqual(driverFields["controller-driver 2-key"], .text("none (unsigned)"))
    XCTAssertEqual(driverFields["controller-driver 2-name"], .text("A Driver"))
  }

  // MARK: Per-pane state

  private struct Rig {
    let fixture: ScriptingFixture
    let controller: MainWindowController
    let authority: FakeControllerAuthority
    let caller: ScriptCaller
  }

  private func makeRig() throws -> Rig {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let (controller, reference) = try fixture.openWindow()
    let authority = FakeControllerAuthority()

    fixture.windows.controllerAuthority = authority

    let caller = ScriptCaller(
      connection: 5, window: reference.window, pane: NodeID(rawValue: reference.pane))

    fixture.caller = caller
    authority.actingFromPane[NodeID(rawValue: reference.pane)] = [5]
    authority.acting[reference.window] = [5]

    return Rig(fixture: fixture, controller: controller, authority: authority, caller: caller)
  }

  /// Catches a snapshot that leaves out what UTERM-033 keeps beside the applet. A group's saved
  /// controller record, the request waiting to adopt it, and the control a pane had when saved are
  /// read when named, and a controller row says which run holds the group.
  func testTheSnapshotCarriesTheGroupRecordTheAdoptionRequestAndTheControlIntent() async throws {
    let rig = try makeRig()
    let pane = try XCTUnwrap(rig.caller.pane)
    let source = rig.fixture.target(
      ScriptPaneReference(window: rig.caller.window!, pane: pane.rawValue))

    rig.authority.facts[5] = ControllerAdoptionFacts(
      identity: identity(.file), name: "presenter")
    rig.authority.reports[5] = ControllerRunReport(
      identity: identity(.file), name: "presenter", isDirectClient: false)

    _ = try await rig.fixture.scripting.requestLayout(
      anchor: source,
      layout: #"{"split":"row","children":[\#(rig.fixture.leaf(pane)),{"open":"terminal"}]}"#,
      caller: rig.caller, budget: .testing, stillAllowed: {})

    let group = try XCTUnwrap(rig.controller.paneArea.tree.groups.first)
    let member = try XCTUnwrap(group.members.first)

    _ = rig.fixture.windows.adoptionRequests.file(
      window: rig.controller.scriptWindowID, group: group.id, source: pane, connection: 9,
      selector: .fileVersion(version: Self.digest),
      facts: ControllerAdoptionFacts(identity: identity(.file), name: "waiting")
    ) { _ in }

    rig.controller.paneControls.remember(
      SavedPaneControl(access: .remoteControlled, driver: .none), for: member)

    let snapshot = try XCTUnwrap(rig.controller.snapshot(of: member, reading: .all))

    XCTAssertEqual(
      snapshot.groupRecord,
      SavedGroupRecord(artifact: "file", kind: "version", id: nil, value: Self.digest))
    XCTAssertEqual(snapshot.pendingAdoption?.connection, 9)
    XCTAssertEqual(snapshot.controlIntent?.access, .remoteControlled)
    XCTAssertEqual(snapshot.controllerRows.map(\.owner), [GroupOwner(connection: 5)])
    XCTAssertEqual(snapshot.controllerRows.first?.claimedName, "presenter")

    let inspection = PaneInspection.build(from: snapshot)
    let pane0 = try XCTUnwrap(inspection.sections.first)
    let ids = pane0.fields.map(\.id)

    XCTAssertTrue(ids.contains("group-record"))
    XCTAssertTrue(ids.contains("adoption"))
    XCTAssertTrue(ids.contains("intent"))

    let bare = try XCTUnwrap(
      rig.controller.snapshot(of: member, reading: [.focus, .title]))

    XCTAssertEqual(bare.read, [.focus, .title], "an unnamed field was read")
  }

  /// Catches a panel-only field that reaches a script. `list-panes` names its own fields, and none
  /// of them is one the panel added. `ListPanesSnapshotTests` pins the records themselves.
  func testListPanesNamesNoPanelOnlyField() {
    let panelOnly: PaneSnapshot.Fields = [
      .controllerRows, .groupRecord, .adoption, .controlIntent, .description, .controllers,
      .paneSections, .tabSections, .paneMarkers,
    ]

    for shown in [true, false] {
      XCTAssertTrue(ListPanesProjection.fields(shown: shown).isDisjoint(with: panelOnly))
      XCTAssertTrue(ListPanesProjection.memberFields(shown: shown).isDisjoint(with: panelOnly))
    }
  }
}
