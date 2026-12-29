import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import BrowserTestSupport
import ControllerPackage
import ControllerTrust
import LayoutKit
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import BrowserApplet
@testable import WindowKit

/// A member that shows a user's file, so a read scope can hide its title.
@MainActor
private final class SourcedApplet: FakeApplet, UserFileSourcing {
  var userFileSource: String?

  func userFileSource(of tab: AppletTabID) -> String? { userFileSource }
}

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

/// A member whose tabs have owners, as a viewer's do. It records each hand-over the window makes.
@MainActor
private final class OwningMember: FakeApplet, ViewerTabOwning {
  private(set) var handedTo: [AppletCaller] = []

  func adoptFirstTab(for caller: AppletCaller) {}

  func handOverTabs(to caller: AppletCaller) { handedTo.append(caller) }

  func tabOwner(of tab: AppletTabID) -> AppletCaller? { nil }
}

/// A relaunched controller asks to take back the group its earlier run left. Real windows restore a
/// saved layout, a fake authority says which run acts where, and the calls go through the window
/// side of the host API. The fake authority stands in for the verified run, so these tests prove the
/// window's rules and not the host's verification. `DeclaredFileRunTests` proves the host's side.
@MainActor
final class AdoptGroupTests: XCTestCase {
  static let digest = String(repeating: "a", count: 64)
  static let otherDigest = String(repeating: "b", count: 64)
  static let key = String(repeating: "c", count: 64)

  static let fileRecord =
    #","controller":{"artifact":"file","kind":"version","value":"\#(digest)"}"#

  static func fileFacts(version: String = digest, key: String? = nil) -> ControllerAdoptionFacts {
    ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: "presenter.janet", version: version, keyFingerprint: key, artifact: .file),
      name: "presenter")
  }

  @MainActor
  final class Rig {
    let fixture: ScriptingFixture
    let restored: MainWindowController
    let authority = FakeControllerAuthority()
    let source = NodeID(rawValue: 1)

    var caller: ScriptCaller {
      ScriptCaller(connection: 5, window: restored.scriptWindowID, pane: source)
    }

    init(fixture: ScriptingFixture, restored: MainWindowController) {
      self.fixture = fixture
      self.restored = restored
    }

    var requests: AdoptionRequests { fixture.windows.adoptionRequests }

    var group: PaneModel.Group? { restored.paneArea.tree.groups.first }
  }

  private func control(_ access: String) -> String {
    #","control":{"access":"\#(access)","driver":"none"}"#
  }

  /// A window with the user's pane 1, a group with source 1 around it and the listed members, and
  /// whatever extra the test adds inside the group's content. Pane IDs are 1 and the members.
  private func makeRig(
    members: [UInt64] = [2, 3], record: String? = fileRecord,
    memberAccess: String = "remote-controlled",
    extra: String = "", memberControl: String? = nil, enableSource: Bool = true,
    owningMembers: Bool = false, browserTypes: Bool = false
  ) throws -> Rig {
    let fixture =
      browserTypes
      ? ScriptingFixture(
        declarations: ScriptingFixture.declarations + [BrowserApplet.typeDeclaration])
      : ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    if owningMembers { fixture.restoredBox.make = { OwningMember() } }

    func pane(_ id: UInt64, _ control: String = "") -> String {
      #"{"weight":1,"node":{"kind":"pane","id":\#(id)\#(control),"#
        + #""applet":{"type":"fake","version":1,"payload":"p\#(id)"}}}"#
    }

    let children =
      [pane(1)] + members.map { pane($0, memberControl ?? self.control(memberAccess)) }
      + (extra.isEmpty ? [] : [extra])

    let text = """
      {"version":5,"windows":[{"frame":{"x":0,"y":0,"width":960,"height":640},"highWaterMark":30,
       "tree":{"kind":"group","id":10,"source":1,"members":\(members)\(record ?? ""),
        "node":{"kind":"split","id":11,"axis":"row","children":[\(children.joined(separator: ","))]}}}]}
      """

    let layout = try LayoutCodec.decode(Data(text.utf8))
    let restored = fixture.windows.open(restoring: RestoredWindow(saved: layout.windows[0]))
    let rig = Rig(fixture: fixture, restored: restored)

    restored.window?.contentView?.layoutSubtreeIfNeeded()
    fixture.windows.controllerAuthority = rig.authority
    rig.authority.actingFromPane[rig.source] = [5]
    rig.authority.acting[restored.scriptWindowID] = [5]
    rig.authority.facts[5] = Self.fileFacts()

    if enableSource { restored.enableRemoteControl(rig.source) }

    return rig
  }

  private func expectEqual(
    _ actual: @autoclosure () async throws -> String, _ expected: String,
    file: StaticString = #filePath, line: UInt = #line
  ) async rethrows {
    let value = try await actual()

    XCTAssertEqual(value, expected, file: file, line: line)
  }

  private func ask(
    _ rig: Rig, as who: ScriptCaller? = nil,
    stillAllowed: @escaping @MainActor () throws -> Void = {},
    beforeReply: @escaping @MainActor () -> Void = {}
  ) -> Task<ScriptValue, any Error> {
    let caller = who ?? rig.caller

    return Task { @MainActor in
      try await rig.fixture.scripting.adoptGroup(
        caller: caller,
        access: {
          beforeReply()
          return .none
        },
        stillAllowed: stillAllowed)
    }
  }

  private func waitForRequest(_ rig: Rig) async throws -> AdoptionRequests.Request {
    for _ in 0..<500 {
      if let request = rig.requests.requests.first { return request }

      await Task.yield()
    }

    throw XCTSkip("no request was filed")
  }

  private func outcome(_ value: ScriptValue) throws -> String {
    guard case .record(let fields) = value, case .string(let text)? = fields["outcome"] else {
      throw XCTSkip("no outcome in \(value)")
    }

    return text
  }

  /// The outcome of a call that answers with no wait.
  private func answered(_ rig: Rig, as who: ScriptCaller? = nil) async throws -> String {
    try outcome(try await ask(rig, as: who).value)
  }

  private func decide(_ rig: Rig, _ decision: AdoptionRequests.Decision) async throws -> String {
    let task = ask(rig)
    let request = try await waitForRequest(rig)

    rig.requests.decide(request.id, decision)

    return try outcome(try await task.value)
  }

  private func layOut(_ rig: Rig, _ children: [String]) async throws {
    let window = rig.restored.scriptWindowID
    let target = rig.fixture.target(ScriptPaneReference(window: window, pane: 1))

    _ = try await rig.fixture.scripting.requestLayout(
      anchor: target,
      layout: #"{"split":"row","children":[\#(children.joined(separator: ","))]}"#,
      caller: rig.caller, budget: .testing, stillAllowed: {})
  }

  private func leaf(_ rig: Rig, _ id: UInt64) -> String {
    rig.fixture.leaf(NodeID(rawValue: id), in: rig.restored.scriptWindowID)
  }

  private func expectRefused(
    _ rig: Rig, as who: ScriptCaller? = nil, containing text: String,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      _ = try await ask(rig, as: who).value
      XCTFail("the call was not refused", file: file, line: line)
    } catch let error as ScriptCallError {
      XCTAssertTrue(error.text.contains(text), error.text, file: file, line: line)
    } catch {
      XCTFail("\(error)", file: file, line: line)
    }
  }

  // MARK: Allow and Deny

  /// Catches an adoption that opens a new pane, leaves a member disconnected so the later layout is
  /// refused, or hands over a pane the group does not hold. After Allow the layout that names every
  /// member succeeds, and no pane is added.
  func testAllowThenLaterLayoutPlacesEveryMember() async throws {
    let rig = try makeRig()

    XCTAssertEqual(rig.restored.paneIDs.count, 3)

    let reply = try await decide(rig, .allow)

    XCTAssertEqual(reply, "allowed")
    XCTAssertEqual(rig.group?.owner, GroupOwner(connection: 5))

    for member in [2, 3] as [UInt64] {
      XCTAssertEqual(rig.restored.control(of: NodeID(rawValue: member)).access, .remoteControlled)
    }

    try await layOut(rig, [leaf(rig, 1), leaf(rig, 2), leaf(rig, 3)])

    XCTAssertEqual(rig.restored.paneIDs.count, 3, "the layout opened a pane")
  }

  /// Catches an allowed reply that omits the members, or names them wrongly. It holds each pane's
  /// identity, applet, title, and mode.
  func testTheAllowedReplyListsEachMember() async throws {
    let rig = try makeRig()
    let task = ask(rig)
    let request = try await waitForRequest(rig)

    rig.requests.decide(request.id, .allow)

    guard case .record(let fields) = try await task.value,
      case .array(let members)? = fields["members"]
    else { return XCTFail("no members") }

    XCTAssertEqual(members.count, 2)

    guard case .record(let first) = members[0] else { return XCTFail("not a record") }

    XCTAssertEqual(first["applet"], .string("fake"))
    XCTAssertEqual(first["mode"], .string("remote-controlled"))
    XCTAssertEqual(first["title"], .string("Fake"))
    XCTAssertEqual(Set(first.keys), ["window-id", "pane-id", "applet", "title", "mode"])
    XCTAssertNotNil(rig.fixture.pane(of: first["pane-id"]))
  }

  /// Catches an allowed reply that reads the title of a member the caller may not be shown. The
  /// member is still listed, with an empty title. The counts are taken at the moment the reply
  /// starts, after the window's own chrome has finished reading titles for the adoption. Across
  /// building the member records the hidden member gains no read and the shown one gains one.
  func testAMemberOutsideTheReadScopeIsListedWithoutReadingItsTitle() async throws {
    let rig = try makeRig()
    let hidden = SourcedApplet()
    let hiddenPane = NodeID(rawValue: 2)

    hidden.userFileSource = "/synthetic/outside/file.txt"

    XCTAssertNotNil(rig.restored.paneArea.replace(hiddenPane, with: hidden))

    let shownApplet = try XCTUnwrap(
      rig.restored.paneArea.applet(for: NodeID(rawValue: 3)) as? FakeApplet)
    var hiddenBefore: Int?
    var shownBefore: Int?
    let task = ask(
      rig,
      beforeReply: {
        hiddenBefore = hidden.titleReads
        shownBefore = shownApplet.titleReads
      })
    let request = try await waitForRequest(rig)

    rig.requests.decide(request.id, .allow)

    guard case .record(let fields) = try await task.value,
      case .array(let members)? = fields["members"]
    else { return XCTFail("no members") }

    XCTAssertEqual(members.count, 2)
    XCTAssertEqual(hidden.titleReads - (hiddenBefore ?? -1), 0, "a hidden title was read")
    XCTAssertEqual(shownApplet.titleReads - (shownBefore ?? -1), 1, "the shown title is read once")

    for case .record(let member) in members {
      let isHidden = rig.fixture.pane(of: member["pane-id"]) == hiddenPane

      XCTAssertEqual(member["title"], .string(isHidden ? "" : "Fake"))
    }
  }

  /// Catches a deny that adopts anyway, or that blocks the run's later fresh layout. After Deny the
  /// group has no owner and a first layout wraps new panes. The next ask says it was denied earlier,
  /// and Ask Again lets the run ask again.
  func testDenyLeavesTheGroupOwnerlessAndAFirstLayoutWrapsNewPanes() async throws {
    let rig = try makeRig(members: [2])

    let first = try await decide(rig, .deny)

    XCTAssertEqual(first, "denied")
    XCTAssertNil(rig.group?.owner)

    let denial = try XCTUnwrap(rig.fixture.windows.permissionRequests.denials.first)

    try await expectEqual(try await answered(rig), "denied-earlier")

    try await layOut(rig, [leaf(rig, 1), #"{"open":"terminal"}"#])

    XCTAssertEqual(rig.restored.paneIDs.count, 3)

    rig.fixture.windows.permissionRequests.askAgain(denial.id)
  }

  /// Catches a denial that blocks another group, or that outlives Ask Again. A denial is keyed by the
  /// group and the selector, so a second group on the same pane is asked for on its own.
  func testADenialBlocksOnlyThatGroupAndAskAgainAsksAgain() async throws {
    let rig = try makeRig()

    _ = try await decide(rig, .deny)

    let denial = try XCTUnwrap(rig.fixture.windows.permissionRequests.denials.first)

    try await expectEqual(try await answered(rig), "denied-earlier")

    rig.fixture.windows.permissionRequests.askAgain(denial.id)

    let again = ask(rig)
    let request = try await waitForRequest(rig)

    rig.requests.decide(request.id, .allow)

    try await expectEqual(try outcome(try await again.value), "allowed")
  }

  // MARK: Who is offered

  /// Catches an offer to a run on another pane. Only the group's source pane may ask.
  func testARunFromAnotherPaneGetsNoneWaiting() async throws {
    let rig = try makeRig(
      extra:
        #"{"weight":1,"node":{"kind":"pane","id":4,"applet":{"type":"fake","version":1,"payload":"u"}}}"#
    )
    let elsewhere = ScriptCaller(
      connection: 5, window: rig.restored.scriptWindowID, pane: NodeID(rawValue: 2))

    rig.authority.actingFromPane[NodeID(rawValue: 2)] = [5]
    rig.restored.enableRemoteControl(NodeID(rawValue: 2))

    try await expectEqual(try await answered(rig, as: elsewhere), "none-waiting")
    XCTAssertTrue(rig.requests.requests.isEmpty)
  }

  /// Catches a match on the wrong thing. An identity record matches a signed run of another version.
  /// A version record matches only the same bytes. A run that does not match is offered nothing.
  func testIdentityAcrossVersionsMatchesAndVersionOnlySameBytes() async throws {
    let identityRecord =
      #","controller":{"artifact":"file","kind":"identity","id":"presenter.janet","value":"\#(Self.key)"}"#
    let signed = try makeRig(record: identityRecord)

    signed.authority.facts[5] = Self.fileFacts(version: Self.otherDigest, key: Self.key)

    try await expectEqual(try await decide(signed, .allow), "allowed")

    let edited = try makeRig()

    edited.authority.facts[5] = Self.fileFacts(version: Self.otherDigest)

    try await expectEqual(try await answered(edited), "none-waiting")

    let none = try makeRig(record: nil)

    try await expectEqual(try await answered(none), "none-waiting")
    XCTAssertTrue(none.requests.requests.isEmpty)
  }

  /// Catches a group the call offers because it was released in this launch. A run that ended gives
  /// its group no owner, and a later run is not offered it.
  func testAGroupReleasedThisLaunchIsNotOffered() async throws {
    let rig = try makeRig()

    try await expectEqual(try await decide(rig, .allow), "allowed")

    rig.restored.controllerEnded(5)
    rig.authority.facts[6] = Self.fileFacts()
    rig.authority.actingFromPane[rig.source] = [6]

    let later = ScriptCaller(connection: 6, window: rig.restored.scriptWindowID, pane: rig.source)

    XCTAssertNil(rig.group?.owner)
    try await expectEqual(try await answered(rig, as: later), "none-waiting")
  }

  // MARK: Refusals

  /// Catches an undeclared caller that learns whether a group exists. The refusal reads the same with
  /// a group on its pane and with none, and names the way to declare and the badge's Give Group.
  func testUndeclaredAndDirectClientRefusalReadsTheSame() async throws {
    let withGroup = try makeRig()
    let withoutGroup = try makeRig(record: nil)

    withGroup.authority.facts[5] = nil
    withoutGroup.authority.facts[5] = nil

    var texts: [String] = []

    for rig in [withGroup, withoutGroup] {
      do {
        _ = try await ask(rig).value
        XCTFail("the call was not refused")
      } catch let error as ScriptCallError {
        texts.append(error.text)
      }
    }

    XCTAssertEqual(texts.count, 2)
    XCTAssertEqual(texts[0], texts[1])
    XCTAssertTrue(texts[0].contains("(declare-permissions ...)"))
    XCTAssertTrue(texts[0].contains("Give Group"))
  }

  /// Catches an external caller that is offered a lookup. It has no pane of its own, so it is refused
  /// before any lookup, in the words every call of its kind uses.
  func testAnExternalCallerIsRefusedBeforeAnyLookup() async throws {
    let rig = try makeRig()
    let external = ScriptCaller(
      connection: 5, source: .external(window: rig.restored.scriptWindowID))

    await expectRefused(rig, as: external, containing: "no pane open")
  }

  /// Catches a run that owns a group at its source and asks anyway. It is refused and changes
  /// nothing.
  func testOwningAGroupAtTheSourceIsRefused() async throws {
    let rig = try makeRig(members: [2], record: nil)

    try await layOut(rig, [leaf(rig, 1), #"{"open":"terminal"}"#])

    let before = rig.restored.paneArea.tree.groups.map(\.id)

    await expectRefused(rig, containing: "already owns a group")

    XCTAssertEqual(rig.restored.paneArea.tree.groups.map(\.id), before)
  }

  /// Catches a lookup before the disconnected-source refusal, and an Allow that enables the source.
  /// The refusal is the existing one. When the user disconnects the source while a request waits,
  /// the request is withdrawn, and nothing is enabled.
  func testADisconnectedSourceIsRefusedFirstAndNeverEnabled() async throws {
    let rig = try makeRig(enableSource: false)

    await expectRefused(rig, containing: "pane is disconnected")

    rig.restored.enableRemoteControl(rig.source)

    let task = ask(rig)
    _ = try await waitForRequest(rig)

    rig.restored.disconnect(rig.source)

    try await expectEqual(try outcome(try await task.value), "withdrawn")
    XCTAssertEqual(rig.restored.control(of: rig.source).access, .disconnected)
    XCTAssertNil(rig.group?.owner)
  }

  /// Catches a layout from a run whose adoption request waits. It is refused as busy, and so is a
  /// second adopt call from the run.
  func testALayoutWhileAdoptionWaitsIsBusy() async throws {
    let rig = try makeRig()
    let task = ask(rig)
    let request = try await waitForRequest(rig)

    do {
      try await layOut(rig, [leaf(rig, 1), #"{"open":"terminal"}"#])
      XCTFail("the layout was not refused")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .busy)
    }

    do {
      _ = try await ask(rig).value
      XCTFail("the second ask was not refused")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .busy)
    }

    rig.requests.decide(request.id, .deny)
    _ = try await task.value
  }

  // MARK: Groups that cannot be adopted

  /// Catches a group with a pane the user split off, a nested group, or a member whose applet cannot
  /// take remote control. Each gets the coarse reply, nothing is adopted, and the reason reads from
  /// the live tree on the badge.
  func testSplitNestedAndPlaceholderGroupsCannotBeAdopted() async throws {
    let stranger =
      #"{"weight":1,"node":{"kind":"pane","id":4,"applet":{"type":"fake","version":1,"payload":"u"}}}"#
    let split = try makeRig(extra: stranger)

    try await expectEqual(try await answered(split), "cannot-adopt")
    XCTAssertNil(split.group?.owner)
    XCTAssertTrue(
      try XCTUnwrap(split.restored.paneArea.paneView(for: split.source)?.currentControlMark?())
        .adoptionLines.contains { $0.kind == .blocked })

    let nested = try makeRig(
      extra:
        #"{"weight":1,"node":{"kind":"group","id":20,"members":[21],"node":"#
        + #"{"kind":"pane","id":21,"applet":{"type":"fake","version":1,"payload":"n"}}}}"#
    )

    try await expectEqual(try await answered(nested), "cannot-adopt")

    let placeholder = try makeRig()

    (placeholder.restored.paneArea.applet(for: NodeID(rawValue: 2)) as? FakeApplet)?.typeID =
      "data-viewer"

    try await expectEqual(try await answered(placeholder), "cannot-adopt")

    for rig in [split, nested, placeholder] {
      XCTAssertNil(rig.group?.owner)
      XCTAssertTrue(rig.requests.requests.isEmpty)
    }
  }

  /// Catches an Allow that adopts a group whose member the user disconnected before saving. Its
  /// restored intent was not remote-controlled, so the group is never offered.
  func testAMemberSavedDisconnectedMakesTheGroupUnadoptable() async throws {
    let rig = try makeRig(memberAccess: "disconnected")

    try await expectEqual(try await answered(rig), "cannot-adopt")
  }

  // MARK: Waiting requests

  /// Catches an Allow after the run ended that adopts anyway. The host sends no end notice here, so
  /// this reaches the recheck at Allow, and nothing is adopted or enabled.
  func testAllowAfterRunEndsAdoptsNothing() async throws {
    let rig = try makeRig()
    let task = ask(rig)
    let request = try await waitForRequest(rig)

    rig.authority.facts[5] = nil
    rig.requests.decide(request.id, .allow)

    try await expectEqual(try outcome(try await task.value), "withdrawn")
    XCTAssertNil(rig.group?.owner)
    XCTAssertEqual(rig.restored.control(of: NodeID(rawValue: 2)).access, .disconnected)
  }

  /// Catches a run that ends while its request waits and leaves the row. The end withdraws it.
  func testARunEndingWithdrawsItsRequest() async throws {
    let rig = try makeRig()
    let task = ask(rig)

    _ = try await waitForRequest(rig)
    rig.restored.controllerEnded(5)

    try await expectEqual(try outcome(try await task.value), "withdrawn")
    XCTAssertTrue(rig.requests.requests.isEmpty)
  }

  /// Catches a request that outlives its group. When every member closes the group dissolves, and the
  /// request is withdrawn.
  func testADissolvedGroupWithdraws() async throws {
    let rig = try makeRig(members: [2])
    let task = ask(rig)

    _ = try await waitForRequest(rig)
    rig.restored.closePane(NodeID(rawValue: 2), appletEnded: false)

    try await expectEqual(try outcome(try await task.value), "withdrawn")
    XCTAssertTrue(rig.requests.requests.isEmpty)
  }

  /// Catches a request that waits on after a member stops qualifying. The user disconnecting a member
  /// withdraws it at that moment, and the badge says why.
  func testDisconnectingAMemberWithdrawsAtOnce() async throws {
    let rig = try makeRig()
    let task = ask(rig)

    _ = try await waitForRequest(rig)
    rig.restored.disconnect(NodeID(rawValue: 3))

    try await expectEqual(try outcome(try await task.value), "withdrawn")

    let view = try XCTUnwrap(rig.restored.paneArea.paneView(for: rig.source))
    let stored = try XCTUnwrap(view.controlMark)

    XCTAssertFalse(stored.adoptionLines.contains { $0.kind == .waiting }, "a stale waiting line")
    XCTAssertTrue(
      stored.adoptionLines.contains { $0.kind == .blocked && $0.text.contains("disconnected") })
    XCTAssertFalse((view.controlBadge.toolTip ?? "").contains("asks to adopt"))
  }

  /// Catches a controller name that fakes a line. A claimed name with a newline is escaped in the
  /// badge's lines, so the tooltip, which joins lines with a newline, shows no line the host did not
  /// write.
  func testAControllerNameCannotStartALineOfItsOwn() async throws {
    let rig = try makeRig()

    rig.authority.names[5] = "evil\nRemote-controlled"

    let task = ask(rig)
    let request = try await waitForRequest(rig)
    let view = try XCTUnwrap(rig.restored.paneArea.paneView(for: NodeID(rawValue: 2)))
    let stored = try XCTUnwrap(view.controlMark)

    for line in stored.summary { XCTAssertFalse(line.hasPrefix("Remote-controlled\n")) }

    let waiting = try XCTUnwrap(stored.adoptionLines.first { $0.kind == .waiting })

    XCTAssertFalse(waiting.text.contains("\n"), waiting.text)
    XCTAssertTrue(waiting.text.contains("evil\\nRemote-controlled"), waiting.text)

    rig.requests.decide(request.id, .deny)
    _ = try await task.value
  }

  /// Catches Give Group that hides only one of two waiting runs. Both runs wait on the group, so
  /// neither is offered, and a third connection still is.
  func testGiveGroupIsHiddenForEveryRunThatWaits() async throws {
    let rig = try makeRig()

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6, 7]
    rig.authority.actingFromPane[rig.source] = [5, 6]
    rig.authority.facts[6] = Self.fileFacts()

    let other = ScriptCaller(connection: 6, window: rig.restored.scriptWindowID, pane: rig.source)
    let first = ask(rig)
    let second = ask(rig, as: other)

    for _ in 0..<500 where rig.requests.requests.count < 2 { await Task.yield() }

    XCTAssertEqual(rig.requests.requests.count, 2)
    XCTAssertEqual(try mark(rig, 2).adoptions.map(\.owner), [GroupOwner(connection: 7)])

    for request in rig.requests.requests { rig.requests.decide(request.id, .deny) }

    _ = try await first.value
    _ = try await second.value
  }

  /// Catches a closed member that stays in the row, or that makes Allow fail. The row lists the
  /// members that remain, and Allow adopts those.
  func testAClosedMemberLeavesTheRowAndAllowAdoptsTheRest() async throws {
    let rig = try makeRig()
    let task = ask(rig)
    let request = try await waitForRequest(rig)

    rig.restored.closePane(NodeID(rawValue: 3), appletEnded: false)

    let text = try XCTUnwrap(rig.restored.adoptionText(for: request))

    XCTAssertEqual(text.components(separatedBy: "Becomes").count - 1, 1, text)

    rig.requests.decide(request.id, .allow)

    try await expectEqual(try outcome(try await task.value), "allowed")
    XCTAssertEqual(rig.group?.members, [NodeID(rawValue: 2)])
  }

  /// Catches an Allow that adopts the group and hands no member's tabs to the connection. Each member
  /// gets the connection's grant once. The source, which the user owns, is left alone, and enabling
  /// a pane afterwards hands nothing over.
  func testAllowHandsEveryMemberTheControllersTabs() async throws {
    let rig = try makeRig(owningMembers: true)

    try await expectEqual(try await decide(rig, .allow), "allowed")

    let grant = AppletCaller(grant: GroupOwner(connection: 5).description)

    for id: UInt64 in [2, 3] {
      let member = try XCTUnwrap(
        rig.restored.paneArea.applet(for: NodeID(rawValue: id)) as? OwningMember)

      XCTAssertEqual(member.handedTo, [grant], "pane \(id)")
    }

    let source = try XCTUnwrap(rig.restored.paneArea.applet(for: rig.source) as? OwningMember)

    XCTAssertEqual(source.handedTo, [], "the source pane's tabs were handed over")

    rig.restored.enableRemoteControl(NodeID(rawValue: 2))

    let member = try XCTUnwrap(
      rig.restored.paneArea.applet(for: NodeID(rawValue: 2)) as? OwningMember)

    XCTAssertEqual(member.handedTo, [grant], "Enable handed tabs over again")
  }

  /// Catches an Allow that hands a real browser member no tab, since the browser clears its owners
  /// at each change of control and takes no viewer hand-over. The marked tab becomes the
  /// controller's and the user's tab stays nobody's. This proves the window's wiring against the
  /// browser's own owner table, which a stand-in cannot.
  func testAllowGivesARealBrowserMemberItsMarkedTabAndNotTheUsers() async throws {
    let rig = try makeRig(members: [2], browserTypes: true)
    let member = try restoreBrowserMember(rig, pane: 2)

    member.markFirstTabOpenedByGroupOwner()
    member.openTab()

    let marked = member.tabs[0].id
    let unmarked = member.tabs[1].id

    XCTAssertEqual(member.tabs.map(\.record.openedByGroupOwner), [true, false])

    try await expectEqual(try await decide(rig, .allow), "allowed")

    let grant = AppletCaller(grant: GroupOwner(connection: 5).description)

    XCTAssertEqual(member.tabOwner(of: marked), grant)
    XCTAssertNil(member.tabOwner(of: unmarked))
  }

  /// A real browser member with one marked tab and one tab the user opened, and the ID of each.
  private func markedAndUserTabs(_ rig: Rig, pane: UInt64 = 2) throws -> (
    BrowserApplet, marked: AppletTabID, user: AppletTabID
  ) {
    let member = try restoreBrowserMember(rig, pane: pane)

    member.markFirstTabOpenedByGroupOwner()
    member.openTab()

    return (member, member.tabs[0].id, member.tabs[1].id)
  }

  private func grant(_ connection: UInt64) -> AppletCaller {
    AppletCaller(grant: GroupOwner(connection: connection).description)
  }

  /// Catches a Give Group that hands a disconnected browser member's marked tab over before the
  /// member is enabled, or never afterwards. Across Give Group, Enable, Disconnect, Enable, and a
  /// driver's attach and detach, the marked tab is the controller's after each Enable and while the
  /// driver is attached. It has no owner while the pane is disconnected. The user's tab never has
  /// one. The browser's own clearing at every change of control is real here.
  func testMarkedTabsFollowTheOwnerAcrossEnableDisconnectAndADriver() async throws {
    let rig = try makeRig(members: [2], memberAccess: "disconnected", browserTypes: true)
    let (member, marked, user) = try markedAndUserTabs(rig)
    let pane = NodeID(rawValue: 2)

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]
    rig.restored.adoptGroup(of: pane, by: GroupOwner(connection: 6))

    XCTAssertNil(member.tabOwner(of: marked), "a disconnected pane's tab has an owner")

    rig.restored.enableRemoteControl(pane)

    XCTAssertEqual(member.tabOwner(of: marked), grant(6))
    XCTAssertNil(member.tabOwner(of: user))

    rig.restored.disconnect(pane)

    XCTAssertNil(member.tabOwner(of: marked), "the paused pane's tab has an owner")
    XCTAssertNil(member.tabOwner(of: user))

    rig.restored.enableRemoteControl(pane)

    XCTAssertEqual(member.tabOwner(of: marked), grant(6))

    let attached = rig.restored.paneControls.set(driver: .exec, for: pane)

    rig.restored.pushControl(attached, to: pane)

    XCTAssertEqual(member.tabOwner(of: marked), grant(6), "a driver's attach cost the tab")
    XCTAssertNil(member.tabOwner(of: user))

    rig.restored.pushControl(rig.restored.paneControls.set(driver: .none, for: pane), to: pane)

    XCTAssertEqual(member.tabOwner(of: marked), grant(6), "a driver's detach cost the tab")
    XCTAssertNil(member.tabOwner(of: user))
  }

  /// Catches a group released in this launch whose next owner gets no marked tab. The first run
  /// ends, the group has no owner and so no tab does, and Give Group to a second run gives the
  /// marked tab of a member that is still remote-controlled, with nothing enabled again.
  func testAGroupReleasedThisLaunchHandsItsMarkedTabsToTheNextOwner() async throws {
    let rig = try makeRig(members: [2], browserTypes: true)
    let (member, marked, user) = try markedAndUserTabs(rig)

    try await expectEqual(try await decide(rig, .allow), "allowed")

    XCTAssertEqual(member.tabOwner(of: marked), grant(5))

    rig.restored.controllerEnded(5)

    XCTAssertNil(rig.group?.owner)
    XCTAssertNil(member.tabOwner(of: marked), "a ended run still owns the tab")

    rig.authority.acting[rig.restored.scriptWindowID] = [6]
    rig.restored.adoptGroup(of: NodeID(rawValue: 2), by: GroupOwner(connection: 6))

    XCTAssertEqual(member.tabOwner(of: marked), grant(6))
    XCTAssertNil(member.tabOwner(of: user))
  }

  /// Catches a Revoke that leaves a marked tab with its owner, or one that gives it back by hand.
  /// Revoke releases the group first, so the change it makes hands the tab to nobody.
  func testRevokeLeavesMarkedTabsWithNoOwner() async throws {
    let rig = try makeRig(members: [2], browserTypes: true)
    let (member, marked, _) = try markedAndUserTabs(rig)

    try await expectEqual(try await decide(rig, .allow), "allowed")

    XCTAssertEqual(member.tabOwner(of: marked), grant(5))

    rig.restored.revokeController(NodeID(rawValue: 2))

    XCTAssertNil(member.tabOwner(of: marked))
  }

  /// Catches a hand-back that reaches a pane that is not remote-controlled. A viewer-style member
  /// that was only adopted, not enabled, keeps no owner until the user enables it, and the fake
  /// shows the host asked it for nothing before then.
  func testTheHostHandsBackOnlyOnceAMemberIsRemoteControlled() async throws {
    let rig = try makeRig(members: [2], memberAccess: "disconnected")
    let member = MarkedTabsApplet()

    XCTAssertNotNil(rig.restored.paneArea.replace(NodeID(rawValue: 2), with: member))
    member.markFirstTabOpenedByGroupOwner()

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]
    rig.restored.adoptGroup(of: NodeID(rawValue: 2), by: GroupOwner(connection: 6))

    XCTAssertEqual(member.handBacks, [])

    rig.restored.enableRemoteControl(NodeID(rawValue: 2))

    XCTAssertEqual(member.handBacks, [grant(6)])
    XCTAssertEqual(member.tabOwner(of: member.tabID(0)), grant(6))
  }

  /// Replaces the pane's applet with a real browser that has the layout's own pane ID.
  private func restoreBrowserMember(_ rig: Rig, pane: UInt64) throws -> BrowserApplet {
    let made = BrowserApplet(
      dataStore: .nonPersistent(),
      services: BrowserServices(
        searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
        reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
        privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]),
        savePanel: { _, _, _ in nil }))

    XCTAssertNotNil(rig.restored.paneArea.replace(NodeID(rawValue: pane), with: made))

    return made
  }

  /// Catches a request row and a Give Group item that name different tabs, or none. A member with a
  /// marked tab names it, and one with none says the controller can open its own, with the command
  /// of its applet. The row and the item's subtitle come from the same phrases.
  func testTheRequestRowAndTheGiveGroupSubtitleNameTheTabsTheActGives() async throws {
    let rig = try makeRig()
    let marked = MarkedTabsApplet()
    let bare = MarkedTabsApplet()

    marked.markedTitle = "build"
    marked.markFirstTabOpenedByGroupOwner()
    bare.tabOpenCommand = "open"

    XCTAssertNotNil(rig.restored.paneArea.replace(NodeID(rawValue: 2), with: marked))
    XCTAssertNotNil(rig.restored.paneArea.replace(NodeID(rawValue: 3), with: bare))

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    let item = try giveGroupItem(rig, pane: 2, owner: 6)

    XCTAssertEqual(
      item.subtitle,
      "Fake: Gives tab \u{201C}build\u{201D}. Fake: Gives no tab. It can open its own with open.")

    let task = ask(rig)
    let request = try await waitForRequest(rig)
    let text = try XCTUnwrap(rig.restored.adoptionText(for: request))

    XCTAssertTrue(text.contains("    Gives tab \u{201C}build\u{201D}."), text)
    XCTAssertTrue(text.contains("    Gives no tab. It can open its own with open."), text)

    rig.requests.decide(request.id, .deny)
    _ = try await task.value
  }

  /// Catches a viewer member whose tabs the request row leaves out, since a viewer gives every tab.
  func testTheRequestRowNamesEveryTabOfAViewerMember() async throws {
    let rig = try makeRig(members: [2], owningMembers: true)
    let viewer = try XCTUnwrap(
      rig.restored.paneArea.applet(for: NodeID(rawValue: 2)) as? OwningMember)

    viewer.tabCount = 2

    let task = ask(rig)
    let request = try await waitForRequest(rig)
    let text = try XCTUnwrap(rig.restored.adoptionText(for: request))

    XCTAssertTrue(text.contains("    Gives tabs "), text)
    XCTAssertEqual(text.components(separatedBy: "\u{201C}").count - 1, 2, text)

    rig.requests.decide(request.id, .deny)
    _ = try await task.value
  }

  /// Catches a Give Group item that names so many tabs that its menu outgrows the screen, where one
  /// click gives tabs the user never scrolled to. A viewer member with 50 tabs gets a subtitle
  /// that counts them.
  func testGiveGroupCountsTheTabsOfALongList() async throws {
    let rig = try makeRig(members: [2], owningMembers: true)
    let viewer = try XCTUnwrap(
      rig.restored.paneArea.applet(for: NodeID(rawValue: 2)) as? OwningMember)

    viewer.tabCount = 50
    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    let item = try giveGroupItem(rig, pane: 2, owner: 6)

    XCTAssertEqual(item.subtitle, "Gives 50 tabs in 1 pane. Asks first, and names each tab.")
  }

  /// A viewer member of the rig's group with `tabs` tabs, and a second controller to give it to.
  private func makeGiveGroupRig(tabs: Int) throws -> (Rig, OwningMember) {
    let rig = try makeRig(members: [2], owningMembers: true)
    let viewer = try XCTUnwrap(
      rig.restored.paneArea.applet(for: NodeID(rawValue: 2)) as? OwningMember)

    viewer.tabCount = tabs
    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    return (rig, viewer)
  }

  /// Catches a Give Group on a long list that gives before the user answers, gives after Cancel, or
  /// asks with a list that leaves a tab out. The act gives once the user agrees to the list.
  func testGiveGroupOnALongListGivesOnlyOnceTheUserAgreesToEveryTab() async throws {
    let (rig, viewer) = try makeGiveGroupRig(tabs: 50)
    let owner = GroupOwner(connection: 6)
    let pane = NodeID(rawValue: 2)
    var questions: [GiveGroupQuestion] = []
    var answer = false

    rig.restored.giveGroupConfirmer = { question, _ in
      questions.append(question)
      return answer
    }

    rig.restored.runControlAction(.adopt(owner), on: pane)

    XCTAssertNil(rig.group?.owner, "the act gave the group before any answer")

    await rig.restored.askThenGiveGroup(of: pane, to: owner)

    XCTAssertNil(rig.group?.owner, "Cancel gave the group")
    XCTAssertEqual(viewer.handedTo, [])

    let asked = try XCTUnwrap(questions.last)

    XCTAssertEqual(asked.offer.count, "Gives 50 tabs in 1 pane.")
    XCTAssertEqual(asked.offer.listing.components(separatedBy: "\n").count, 51)
    XCTAssertTrue(asked.offer.listing.hasSuffix("    \u{201C}Fake 50\u{201D}"), asked.offer.listing)

    answer = true
    await rig.restored.askThenGiveGroup(of: pane, to: owner)

    XCTAssertEqual(rig.group?.owner, owner)
    XCTAssertEqual(viewer.handedTo, [AppletCaller(grant: owner.description)])
  }

  /// Catches a sheet that grows with its list, which would push its buttons off the screen, and a
  /// Return that gives the group. The list scrolls in a fixed height, and Return is Cancel's.
  func testTheGiveGroupSheetScrollsItsListAndReturnCancels() throws {
    let members = [
      AdoptionRequestText.Member(
        kind: "Fake", title: "deck", mode: "Remote-controlled", passesKeys: false,
        tabs: (1...500).map { "tab \($0)" })
    ]
    let question = GiveGroupQuestion(
      controller: "presenter", offer: AdoptionRequestText.tabOffer(members))
    let alert = GiveGroupSheet.alert(for: question)
    let scroll = try XCTUnwrap(alert.accessoryView as? NSScrollView)
    let text = try XCTUnwrap(scroll.documentView as? NSTextView)

    alert.layout()

    XCTAssertEqual(scroll.frame.height, 200)
    XCTAssertLessThan(alert.window.frame.height, 500)
    XCTAssertTrue(text.string.hasSuffix("    \u{201C}tab 500\u{201D}"))
    XCTAssertEqual(alert.messageText, "Give the group to presenter?")
    XCTAssertEqual(alert.informativeText, "Gives 500 tabs in 1 pane. Each is named below.")
    XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Give Group"])
    XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["\r", ""])
  }

  /// Catches a Give Group that gives a tab opened while its sheet was up, which the sheet never
  /// named. The act asks again with the new list.
  func testGiveGroupAsksAgainWhenTheTabsChangeUnderItsSheet() async throws {
    let (rig, viewer) = try makeGiveGroupRig(tabs: 50)
    let owner = GroupOwner(connection: 6)
    var listings: [String] = []

    rig.restored.giveGroupConfirmer = { question, _ in
      listings.append(question.offer.listing)

      if listings.count == 1 { viewer.tabCount = 51 }

      XCTAssertNil(rig.group?.owner, "the act gave the group while it still asked")

      return true
    }

    await rig.restored.askThenGiveGroup(of: NodeID(rawValue: 2), to: owner)

    XCTAssertEqual(listings.count, 2)
    XCTAssertTrue(listings.last?.hasSuffix("    \u{201C}Fake 51\u{201D}") ?? false)
    XCTAssertEqual(rig.group?.owner, owner)
  }

  /// Catches a Give Group that asks about a list its item already named in full. Ten tabs give at
  /// once.
  func testGiveGroupOnAShortListGivesAtOnce() async throws {
    let (rig, _) = try makeGiveGroupRig(tabs: 10)
    let owner = GroupOwner(connection: 6)

    rig.restored.giveGroupConfirmer = { _, _ in
      XCTFail("a list the item names in full asked first")
      return false
    }

    let subtitle = try giveGroupItem(rig, pane: 2, owner: 6).subtitle ?? ""

    XCTAssertTrue(subtitle.hasPrefix("Fake: Gives tabs "), subtitle)

    rig.restored.runControlAction(.adopt(owner), on: NodeID(rawValue: 2))

    XCTAssertEqual(rig.group?.owner, owner)
  }

  private func giveGroupItem(_ rig: Rig, pane: UInt64, owner: UInt64) throws -> NSMenuItem {
    let view = try XCTUnwrap(rig.restored.paneArea.paneView(for: NodeID(rawValue: pane)))

    view.controlMark = try mark(rig, pane)

    let identifiers = view.controlMenu().items
    let wanted = try XCTUnwrap(
      try mark(rig, pane).adoptions.firstIndex { $0.owner == GroupOwner(connection: owner) })

    return try XCTUnwrap(
      identifiers.first { $0.accessibilityIdentifier() == "pane-control-adopt-\(wanted)" })
  }

  /// Catches a Give Group that adopts the group for a controller and leaves its members' tabs
  /// with no owner, so the controller cannot reach them.
  func testGiveGroupHandsEveryMemberTheNewOwnersTabs() async throws {
    let rig = try makeRig(owningMembers: true)

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    let task = ask(rig)

    _ = try await waitForRequest(rig)
    rig.restored.adoptGroup(of: NodeID(rawValue: 2), by: GroupOwner(connection: 6))
    _ = try await task.value

    let grant = AppletCaller(grant: GroupOwner(connection: 6).description)

    for id: UInt64 in [2, 3] {
      let member = try XCTUnwrap(
        rig.restored.paneArea.applet(for: NodeID(rawValue: id)) as? OwningMember)

      XCTAssertEqual(member.handedTo, [grant], "pane \(id)")
    }
  }

  /// Catches Give Group to another connection that leaves the request waiting. It withdraws it.
  func testGiveGroupToAnotherWithdraws() async throws {
    let rig = try makeRig()

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    let task = ask(rig)

    _ = try await waitForRequest(rig)
    rig.restored.adoptGroup(of: NodeID(rawValue: 2), by: GroupOwner(connection: 6))

    try await expectEqual(try outcome(try await task.value), "withdrawn")
    XCTAssertEqual(rig.group?.owner, GroupOwner(connection: 6))
    XCTAssertTrue(rig.requests.requests.isEmpty)
  }

  /// Catches Allow starting a saved exec driver. Allow sets the access mode only, so the restored
  /// declaration stays inert with no channel until the user chooses Run.
  func testAllowEnablesAnExecMemberButStartsNoDriver() async throws {
    let rig = try makeRig(members: [2])
    let member = NodeID(rawValue: 2)

    rig.restored.execAttachments[member] = ExecAttachment(
      declaration: try ExecDeclaration(
        arguments: ["/bin/echo", "hi"], directory: nil, environmentKeys: []),
      note: "Restored. Nothing runs until you choose Run.", pane: member)

    try await expectEqual(try await decide(rig, .allow), "allowed")

    XCTAssertEqual(rig.restored.control(of: member).access, .remoteControlled)
    XCTAssertNotNil(rig.restored.execAttachments[member])
    XCTAssertNil(rig.restored.execAttachments[member]?.channel)
  }

  // MARK: Outcomes

  /// Catches two outcomes that share a reply, or one that rides in an error. Every outcome has its
  /// own word, and the refusals before a lookup are errors.
  func testEachOutcomeRepliesDistinctly() async throws {
    var seen: [String] = []

    seen.append(try await answered(try makeRig(record: nil)))

    let blocked = try makeRig(memberAccess: "disconnected")

    seen.append(try await answered(blocked))

    let allowed = try makeRig()

    seen.append(try await decide(allowed, .allow))

    let denied = try makeRig()

    seen.append(try await decide(denied, .deny))
    seen.append(try await answered(denied))

    let withdrawn = try makeRig()
    let task = ask(withdrawn)

    _ = try await waitForRequest(withdrawn)
    withdrawn.restored.controllerEnded(5)

    seen.append(try outcome(try await task.value))

    XCTAssertEqual(
      seen,
      ["none-waiting", "cannot-adopt", "allowed", "denied", "denied-earlier", "withdrawn"])
    XCTAssertEqual(Set(seen).count, seen.count)
  }

  // MARK: Badges

  private func mark(_ rig: Rig, _ pane: UInt64) throws -> PaneControlMark {
    let view = try XCTUnwrap(rig.restored.paneArea.paneView(for: NodeID(rawValue: pane)))

    return try XCTUnwrap(view.currentControlMark?())
  }

  /// Catches a waiting request the badges do not show, one that shows on the wrong panes, and a Give
  /// Group that still offers the waiting run. The members and the source name the run that asks, the
  /// menu holds the line as an item, and Give Group to any other connection stays.
  func testAdoptionLinesAndHiddenGiveGroup() async throws {
    let rig = try makeRig()

    rig.authority.acting[rig.restored.scriptWindowID] = [5, 6]

    XCTAssertEqual(
      try mark(rig, 2).adoptions.map(\.owner),
      [GroupOwner(connection: 5), GroupOwner(connection: 6)])

    let task = ask(rig)
    let request = try await waitForRequest(rig)

    for pane in [1, 2, 3] as [UInt64] {
      let lines = try mark(rig, pane).adoptionLines

      XCTAssertEqual(lines.map(\.kind), [.waiting], "pane \(pane)")
      XCTAssertTrue(lines[0].text.contains("fake controller 5"))
    }

    XCTAssertEqual(try mark(rig, 2).adoptions.map(\.owner), [GroupOwner(connection: 6)])

    let view = try XCTUnwrap(rig.restored.paneArea.paneView(for: NodeID(rawValue: 2)))

    view.controlMark = try mark(rig, 2)

    let identifiers = view.controlMenu().items.map { $0.accessibilityIdentifier() }

    XCTAssertTrue(identifiers.contains("pane-control-adoption-waiting"))
    XCTAssertFalse(identifiers.contains("pane-control-adopt-1"))

    rig.requests.decide(request.id, .deny)
    _ = try await task.value

    XCTAssertTrue(try mark(rig, 2).adoptionLines.isEmpty)
  }

  /// Catches a mismatch the badge never shows, or one that stays after the run ends. The run's reply
  /// stays none-waiting, the line points to Give Group, and it clears when the run ends.
  func testMismatchLineClearsWhenTheRunEnds() async throws {
    let rig = try makeRig()

    rig.authority.facts[5] = Self.fileFacts(version: Self.otherDigest)

    try await expectEqual(try await answered(rig), "none-waiting")

    let line = try XCTUnwrap(try mark(rig, 1).adoptionLines.first { $0.kind == .mismatch })

    XCTAssertTrue(line.text.contains("Give Group"), line.text)
    XCTAssertTrue(line.text.contains("script file, version"), line.text)
    XCTAssertFalse(try mark(rig, 2).adoptionLines.isEmpty)

    rig.restored.controllerEnded(5)

    XCTAssertTrue(try mark(rig, 1).adoptionLines.isEmpty)
    XCTAssertTrue(try mark(rig, 2).adoptionLines.isEmpty)
  }

  /// Catches a group with no record that says nothing. The line says the group records no
  /// controller.
  func testAGroupWithNoRecordSaysSo() async throws {
    let rig = try makeRig(record: nil)

    try await expectEqual(try await answered(rig), "none-waiting")

    let line = try XCTUnwrap(try mark(rig, 1).adoptionLines.first { $0.kind == .mismatch })

    XCTAssertTrue(line.text.contains("records no controller"), line.text)
  }
}
