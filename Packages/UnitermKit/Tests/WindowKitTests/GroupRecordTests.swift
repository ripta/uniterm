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

/// The record a saved group keeps of its controller, from the moment the group is made to the
/// moment it is saved. The fake authority stands in for the verified run, so these prove the
/// window's rules and not the host's verification.
@MainActor
final class GroupRecordTests: XCTestCase {
  private func facts(
    _ artifact: ControllerArtifact = .file, key: String? = nil
  ) -> ControllerAdoptionFacts {
    ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: "presenter", version: AdoptGroupTests.digest, keyFingerprint: key,
        artifact: artifact),
      name: "presenter")
  }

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

  private func firstLayout(_ rig: Rig) async throws {
    let source = rig.caller.pane!
    let target = rig.fixture.target(
      ScriptPaneReference(window: rig.caller.window!, pane: source.rawValue))

    _ = try await rig.fixture.scripting.requestLayout(
      anchor: target,
      layout: #"{"split":"row","children":[\#(rig.fixture.leaf(source)),{"open":"terminal"}]}"#,
      caller: rig.caller, budget: .testing, stillAllowed: {})
  }

  private func savedRecord(_ rig: Rig) throws -> SavedGroupRecord? {
    var found: SavedGroupRecord?

    func walk(_ node: SavedNode) {
      switch node {
      case .group(_, _, _, let record, let inner):
        found = record
        walk(inner)

      case .split(_, _, let children):
        for child in children { walk(child.node) }

      case .pane:
        break
      }
    }

    walk(try XCTUnwrap(rig.controller.savedWindow()).tree)

    return found
  }

  /// Catches a record taken at save time, which a run that ended first would leave empty. The record
  /// is written when the group is made, and survives the run ending before the layout is saved.
  func testTheRecordIsTakenAtCreationAndSurvivesTheRunEnding() async throws {
    let rig = try makeRig()

    rig.authority.facts[5] = facts()

    try await firstLayout(rig)

    rig.authority.facts[5] = nil
    rig.controller.controllerEnded(5)

    XCTAssertNil(rig.controller.paneArea.tree.groups.first?.owner)

    XCTAssertEqual(
      try savedRecord(rig),
      SavedGroupRecord(
        artifact: "file", kind: "version", id: nil, value: AdoptGroupTests.digest))
  }

  /// Catches a signed run recorded by its version, which would stop matching when the file changes.
  func testASignedRunIsRecordedByItsIdentity() async throws {
    let rig = try makeRig()

    rig.authority.facts[5] = facts(key: AdoptGroupTests.key)

    try await firstLayout(rig)

    XCTAssertEqual(
      try savedRecord(rig),
      SavedGroupRecord(
        artifact: "file", kind: "identity", id: "presenter", value: AdoptGroupTests.key))
  }

  /// Catches a record for a run nothing verified. An undeclared connection, a direct client, and a
  /// driver have no verified selector, so the group records none.
  func testAnUnverifiedOwnerRecordsNothing() async throws {
    let rig = try makeRig()

    try await firstLayout(rig)

    XCTAssertNil(try savedRecord(rig))
  }

  /// Catches a driver's group that records a controller, and a driver identity that converts to a
  /// selector. A group an exec driver made records nothing.
  func testADriversGroupRecordsNothing() throws {
    let rig = try makeRig()
    let pane = rig.caller.pane!

    XCTAssertNil(rig.controller.recordSelector(for: GroupOwner(driver: 1), source: pane))
    XCTAssertNil(
      ControllerSelector.groupSelector(
        for: ControllerIdentity(
          controllerID: "d", version: AdoptGroupTests.digest, keyFingerprint: nil,
          artifact: .driver)))
  }

  /// Catches Give Group that leaves the old record, or writes one the call could never offer. Give
  /// Group to a verified run on the source pane writes its selector. Give Group to an undeclared
  /// connection, or to one on another pane, clears the record.
  func testGiveGroupWritesOrClearsTheRecord() async throws {
    let rig = try makeRig()

    rig.authority.facts[5] = facts()

    try await firstLayout(rig)
    rig.controller.controllerEnded(5)

    rig.authority.acting[rig.caller.window!] = [5, 6, 7]
    rig.authority.facts[6] = facts(key: AdoptGroupTests.key)
    rig.authority.actingFromPane[rig.caller.pane!] = [6]
    rig.controller.enableRemoteControl(rig.caller.pane!)

    let member = try XCTUnwrap(rig.controller.paneArea.tree.groups.first?.members.first)

    rig.controller.adoptGroup(of: member, by: GroupOwner(connection: 6))

    XCTAssertEqual(try savedRecord(rig)?.kind, "identity")

    rig.controller.ownerEnded(GroupOwner(connection: 6))
    rig.controller.adoptGroup(of: member, by: GroupOwner(connection: 7))

    XCTAssertEqual(rig.controller.paneArea.tree.groups.first?.owner, GroupOwner(connection: 7))
    XCTAssertNil(try savedRecord(rig))
  }
}
