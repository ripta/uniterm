import AppKit
import AppletFixtures
import AppletKit
import BrowserApplet
import ControllerPackage
import ExecDriver
import ExecTestSupport
import PaneModel
import ScriptHost
import XCTest

@testable import WindowKit

/// An exec driver's capture, its reads of the image, and its discard, from the window's side. A real
/// driver process sits in a pane that holds a capturing fixture, with the real Pending Requests
/// store, the real capture path, and the real queued writer. The driver's own log shows what
/// reached it.
///
/// These prove who may capture what, what ends a capture, and what each frame and refusal says on
/// the wire. They cannot prove the panel's look or the badge on screen, and the fixture's image is
/// noise, not a real view's pixels. The UI tests drive the panel.
@MainActor
final class ExecDriverCaptureTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()

    addTeardownBlock { @MainActor in fixture.cleanUp() }

    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line,
    detail: @autoclosure () -> String = "", _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what). \(detail())", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  @MainActor
  private struct Anchor {
    let fixture: ExecPaneFixture
    let controller: MainWindowController
    let pane: NodeID
    let applet: CaptureFixture

    var permissions: PermissionRequests { fixture.windows.permissionRequests }

    var attachment: ExecAttachment { controller.execAttachments[pane]! }

    var log: [String] { controller.statusCenter.history.map(\.text) }
  }

  /// A driver in a capturing fixture pane. A small chunk ceiling makes the image take several
  /// chunks that all come back shorter than the live ceiling.
  private func startAnchor(
    _ mode: String, _ rest: [String], chunkBytes: Int? = nil, realBrowser: Bool = false,
    configure: (CaptureFixture) -> Void = { _ in }
  ) async throws -> Anchor {
    let fixture = try makeFixture()
    let applet = CaptureFixture()

    configure(applet)
    fixture.nextApplet = { applet }
    fixture.opensRealBrowser = realBrowser

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    if let chunkBytes {
      var limits = ResultLimits()

      limits.driverChunkBytes = chunkBytes
      controller.programCaptures = ProgramCaptureHandles(
        limits: limits, budget: controller.resultBudget)
    }

    let declaration = try ExecDeclaration(
      arguments: ExecTestDriver.arguments(mode, type: CaptureFixture.typeID, rest),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    return Anchor(fixture: fixture, controller: controller, pane: pane, applet: applet)
  }

  private func answer(_ anchor: Anchor, _ answer: PermissionRequests.Answer) async throws {
    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    anchor.permissions.decide(try XCTUnwrap(anchor.permissions.rows.first?.id), answer)
  }

  private func request(_ of: String, tab: String? = nil, pane: String = "@own") -> String {
    var fields = #""type":"capture","pane":"\#(pane)","of":"\#(of)""#

    if let tab { fields += #","tab":"\#(tab)""# }

    return "request:{\(fields)}"
  }

  private var power: String { ControllerPermission.paneCapture.displayText }

  /// Catches a capture that skips the panel, a row that hides what a capture reads, a chunk that
  /// overruns the ceiling, joined bytes that are not the image, and a freed handle that still
  /// reads. The row names the pane and offers Allow Once and Allow for This Run. After Allow for
  /// This Run the driver reads every chunk by its decoded length. The chunks are shorter than the
  /// live ceiling, they join to a PNG of the reported size, and a read after the discard is
  /// `not-found`.
  func testAllowForThisRunCapturesAPaneAndTheChunksJoinToAPNG() async throws {
    let anchor = try await startAnchor("capture-read", ["pane"], chunkBytes: 64 * 1024)

    await waitUntil("the request reaches the panel") { !anchor.permissions.rows.isEmpty }

    let row = try XCTUnwrap(anchor.permissions.rows.first)

    XCTAssertEqual(row.title, power)
    XCTAssertNotEqual(row.offered, .runOnly)
    XCTAssertEqual(row.sessionTitle, "Allow for This Run")
    XCTAssertEqual(row.pid, anchor.attachment.channel?.pid)
    XCTAssertTrue(row.detail.contains("Capture fixture"), row.detail)
    XCTAssertTrue(row.detail.contains("the whole pane"), row.detail)
    XCTAssertTrue(row.detail.contains("reads whatever the pane shows"), row.detail)
    XCTAssertTrue(anchor.applet.requests.isEmpty, "a capture ran before the answer")

    anchor.permissions.decide(row.id, .allowForSession)

    await waitUntil("the driver finished", detail: "\(anchor.log)") {
      anchor.log.contains("after discard done")
    }

    let joined = try XCTUnwrap(anchor.log.first { $0.hasPrefix("joined ") }, "\(anchor.log)")

    XCTAssertTrue(joined.hasSuffix("png ok"), joined)

    let lengths = try XCTUnwrap(anchor.log.first { $0.hasPrefix("chunk lengths:") })
      .dropFirst("chunk lengths:".count).split(separator: " ").compactMap { Int($0) }

    XCTAssertGreaterThan(lengths.count, 2)
    XCTAssertTrue(lengths.dropLast().allSatisfy { $0 == 64 * 1024 }, "\(lengths)")
    XCTAssertTrue(lengths.allSatisfy { $0 <= 64 * 1024 }, "\(lengths)")
    XCTAssertTrue(
      anchor.log.contains { $0.hasPrefix("got error not-found") }, "a freed handle still read")
    XCTAssertTrue(anchor.attachment.capturePower)
    XCTAssertTrue(anchor.controller.canRevokeController(anchor.pane))
    XCTAssertEqual(anchor.controller.controllers(of: anchor.pane).count, 1)
  }

  /// Catches an Allow Once that stays on as a standing power, and one whose handle stops reading
  /// once the capture finished. Allow Once covers the one capture, whose handle reads to the end.
  func testAllowOnceCoversOneCaptureAndItsHandleStillReads() async throws {
    let anchor = try await startAnchor("capture-read", ["pane"], chunkBytes: 256 * 1024)

    try await answer(anchor, .allowOnce)
    await waitUntil("the driver finished", detail: "\(anchor.log)") {
      anchor.log.contains("after discard done")
    }

    XCTAssertTrue(try XCTUnwrap(anchor.log.first { $0.hasPrefix("joined ") }).hasSuffix("png ok"))
    XCTAssertFalse(anchor.attachment.capturePower)
    XCTAssertFalse(anchor.controller.canRevokeController(anchor.pane))
  }

  /// Catches a reply whose `scale` is not the density the PNG records. The fixture clamps its image,
  /// so the reply says `clamped` and a scale. The driver reads the density from the PNG's own pHYs
  /// chunk, in pixels per meter, so the expected value never comes from the reply under test.
  func testAClampedCapturesScaleEqualsTheDensityThePNGRecords() async throws {
    let anchor = try await startAnchor(
      "capture-read", ["pane"],
      configure: {
        $0.clamped = true
        $0.imageScale = 3
      })

    try await answer(anchor, .allowOnce)
    await waitUntil("the driver finished", detail: "\(anchor.log)") {
      anchor.log.contains("after discard done")
    }

    let result = try XCTUnwrap(anchor.log.first { $0.hasPrefix("capture result: ") })
    let fields = try XCTUnwrap(
      try JSONSerialization.jsonObject(
        with: Data(result.dropFirst("capture result: ".count).utf8)) as? [String: Any])
    let density = try XCTUnwrap(
      anchor.log.first { $0.hasPrefix("png density: ") }.flatMap {
        Double($0.dropFirst("png density: ".count))
      }, "\(anchor.log)")

    XCTAssertEqual(fields["clamped"] as? Bool, true)
    XCTAssertEqual(try XCTUnwrap(fields["scale"] as? Double), density, accuracy: 0.01)
    XCTAssertEqual(density, 3, accuracy: 0.01, "the reply took the window's scale, not the image's")
    XCTAssertGreaterThan(density, 0)
  }

  /// Catches a denied capture that reaches the applet, and a denial the driver cannot tell from
  /// any other refusal. The driver gets `refused` with the reason `denied`.
  func testADeniedCaptureIsRefusedWithTheDeniedReason() async throws {
    let anchor = try await startAnchor("declare", [request("pane")])

    try await answer(anchor, .deny)
    await waitUntil("the driver hears the refusal", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: denied")
    }

    XCTAssertTrue(anchor.log.contains { $0.hasPrefix("got error refused") }, "\(anchor.log)")
    XCTAssertTrue(anchor.applet.requests.isEmpty)
    XCTAssertFalse(anchor.attachment.capturePower)
  }

  /// Catches a page-blocked failure that loses the waiting tab on the driver's wire. The reason stays
  /// page-blocked under the code failed, and the message is the applet's, naming the tab.
  func testAPageBlockedCaptureNamesTheWaitingTabOnTheWire() async throws {
    let anchor = try await startAnchor("declare", [request("pane")]) {
      $0.failure = CaptureFailure(pageBlocked: .tab("Opener"))
    }

    try await answer(anchor, .allowOnce)
    await waitUntil("the driver hears the failure", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: page-blocked")
    }

    XCTAssertTrue(anchor.log.contains { $0.hasPrefix("got error failed") }, "\(anchor.log)")

    let message = try XCTUnwrap(anchor.log.first { $0.hasPrefix("error message:") })

    XCTAssertTrue(message.contains("Opener"), message)
    XCTAssertTrue(message.hasSuffix("Answer it there."), message)
  }

  /// Catches a driver's notice that tells the user only what the driver may hear, or a driver frame
  /// that names a tab the driver may not. The frame says the tab is in another pane, and the user's
  /// notice of the driver's failure names it.
  func testAPageBlockedNoticeNamesTheTabOnlyToTheUser() async throws {
    let anchor = try await startAnchor("declare", [request("pane")]) {
      $0.failure = CaptureFailure(pageBlocked: .otherPane, user: .tab("Opener"))
    }

    try await answer(anchor, .allowOnce)
    await waitUntil("the driver hears the failure", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: page-blocked")
        && anchor.log.contains { $0.hasPrefix("No screenshot of") }
    }

    let message = try XCTUnwrap(anchor.log.first { $0.hasPrefix("error message:") })
    let notice = try XCTUnwrap(anchor.log.first { $0.hasPrefix("No screenshot of") })

    XCTAssertTrue(message.contains("another pane"), message)
    XCTAssertFalse(message.contains("Opener"), message)
    XCTAssertTrue(notice.contains("\u{201C}Opener\u{201D}. Answer it there."), notice)
  }

  /// Catches a malformed capture that reaches the panel or the applet. Each is refused by name,
  /// and none asks. A pane capture that names a tab, a content capture that names none, a
  /// full-page capture of a pane that is no browser, and a tab the pane does not have.
  func testEachMalformedCaptureIsRefusedBeforeAnyPrompt() async throws {
    let anchor = try await startAnchor(
      "declare",
      [
        request("pane", tab: "@first-tab"), request("content"),
        request("full-page", tab: "@first-tab"),
        request("content", tab: "t:nobody"),
      ])

    await waitUntil("the driver heard four answers", detail: "\(anchor.log)") {
      anchor.log.filter { $0.hasPrefix("got error") }.count == 4
    }

    let codes = anchor.log.filter { $0.hasPrefix("got error") }

    XCTAssertEqual(
      codes,
      [
        "got error bad-argument", "got error bad-argument", "got error refused",
        "got error not-found",
      ], "\(anchor.log)")

    let reasons = anchor.log.filter { $0.hasPrefix("error reason:") }

    XCTAssertEqual(
      reasons, ["error reason: unsupported-content", "error reason: unknown-tab"], "\(anchor.log)")
    XCTAssertTrue(anchor.permissions.rows.isEmpty, "a malformed capture reached the panel")
    XCTAssertTrue(anchor.applet.requests.isEmpty, "a malformed capture reached the applet")
  }

  /// Catches a capture frame with no `pane` that is read as one for the driver's own pane. It ends
  /// the driver by name, as a command with no pane does, and asks nothing.
  func testACaptureWithNoPaneEndsTheDriverByName() async throws {
    let anchor = try await startAnchor("script", [#"{"type":"capture","of":"pane"}"#])

    await waitUntil("the driver ends", detail: "\(anchor.log)") {
      if case .ended? = anchor.controller.execAttachments[anchor.pane]?.state { return true }

      return false
    }

    guard case .ended(let text)? = anchor.controller.execAttachments[anchor.pane]?.state else {
      return XCTFail("the driver still runs")
    }

    XCTAssertTrue(text.contains("names no pane"), text)
    XCTAssertTrue(anchor.permissions.rows.isEmpty)
    XCTAssertTrue(anchor.applet.requests.isEmpty)
  }

  /// Catches a tab scope that the driver skips. A tab another grant owns is refused with
  /// `outside-tab-scope`, since the driver's group owner is the caller and owns none of them.
  func testACaptureFollowsTheTabScopeUnderTheDriversOwner() async throws {
    let anchor = try await startAnchor(
      "declare", [request("content", tab: "@first-tab")],
      configure: { applet in
        applet.tabOwners = [applet.publishedTabs.first.id: AppletCaller(grant: "someone else")]
      })

    try await answer(anchor, .allowForSession)
    await waitUntil("the driver hears the refusal", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: outside-tab-scope")
    }

    XCTAssertTrue(anchor.log.contains { $0.hasPrefix("got error refused") }, "\(anchor.log)")
  }

  /// Catches a revoke that leaves a pending capture running, a handle that outlives its owner,
  /// and a capture after the revoke that is not refused while the driver's other work goes on.
  /// A held capture fails with the reason `ended`, a later capture fails the same way, the late
  /// image sends nothing, and the driver keeps its connection.
  func testARevokeFailsAPendingCaptureAndRefusesTheNextOne() async throws {
    let gate = NSTemporaryDirectory() + "capture-gate-\(UUID().uuidString)"
    let after = NSTemporaryDirectory() + "capture-after-\(UUID().uuidString)"
    let anchor = try await startAnchor(
      "declare",
      [request("pane"), "wait:" + gate, request("pane"), "wait:" + after, request("pane")],
      configure: { $0.mode = .held })

    try await answer(anchor, .allowForSession)
    await waitUntil("the capture is pending", detail: "\(anchor.log)") {
      anchor.applet.heldCount == 1
    }

    anchor.controller.revokeController(anchor.pane)

    await waitUntil("the driver hears the capture fail", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: ended")
    }

    XCTAssertFalse(anchor.attachment.capturePower)
    XCTAssertTrue(anchor.attachment.revoked)

    FileManager.default.createFile(atPath: gate, contents: Data())
    addTeardownBlock { try? FileManager.default.removeItem(atPath: gate) }

    await waitUntil("the second capture is refused", detail: "\(anchor.log)") {
      anchor.log.filter { $0 == "error reason: ended" }.count == 2
    }

    // A late image would be written before the third capture's refusal, so the driver hears it first.
    anchor.applet.finish()
    FileManager.default.createFile(atPath: after, contents: Data())
    addTeardownBlock { try? FileManager.default.removeItem(atPath: after) }

    await waitUntil("the third capture is refused", detail: "\(anchor.log)") {
      anchor.log.filter { $0 == "error reason: ended" }.count == 3
    }

    XCTAssertFalse(anchor.log.contains { $0.hasPrefix("capture result:") }, "\(anchor.log)")
    XCTAssertNotNil(anchor.controller.execAttachments[anchor.pane]?.channel)
    XCTAssertEqual(anchor.applet.requests.count, 1, "a capture reached the applet after the revoke")
  }

  /// Catches an anchor capture that a mode change kills. The anchor counts whatever its mode is,
  /// so a change to its control, which issues a new generation, leaves the pending capture alone.
  func testAModeChangeDoesNotEndTheAnchorsPendingCapture() async throws {
    let anchor = try await startAnchor("capture-read", ["pane"], configure: { $0.mode = .held })

    try await answer(anchor, .allowForSession)
    await waitUntil("the capture is pending", detail: "\(anchor.log)") {
      anchor.applet.heldCount == 1
    }

    let before = anchor.controller.control(of: anchor.pane).generation

    anchor.controller.pushControl(
      anchor.controller.paneControls.bump(anchor.pane), to: anchor.pane)

    XCTAssertNotEqual(anchor.controller.control(of: anchor.pane).generation, before)

    anchor.applet.finish()

    await waitUntil("the driver finished", detail: "\(anchor.log)") {
      anchor.log.contains("after discard done")
    }

    XCTAssertTrue(try XCTUnwrap(anchor.log.first { $0.hasPrefix("joined ") }).hasSuffix("png ok"))
  }

  /// Catches a pane close that leaves a pending capture's handle behind, and a late image that
  /// reaches a driver of a pane that is gone. The close frees the capture, and nothing is sent.
  func testAPaneCloseFreesAPendingCapture() async throws {
    let after = NSTemporaryDirectory() + "capture-after-\(UUID().uuidString)"
    let anchor = try await startAnchor(
      "declare",
      [request("pane"), "wait:" + after, #"request:{"type":"find","subject":"tabs"}"#],
      configure: { $0.mode = .held })

    try await answer(anchor, .allowForSession)
    await waitUntil("the capture is pending", detail: "\(anchor.log)") {
      anchor.applet.heldCount == 1
    }

    let controller = anchor.controller

    controller.execPaneClosed(anchor.pane)
    anchor.applet.finish()

    // A late image would be written before the next capture's reply, so the driver hears it first.
    FileManager.default.createFile(atPath: after, contents: Data())
    addTeardownBlock { try? FileManager.default.removeItem(atPath: after) }

    await waitUntil("the driver hears the next request answered", detail: "\(anchor.log)") {
      anchor.log.filter { $0.hasPrefix("got ") }.count >= 2
    }

    XCTAssertFalse(anchor.log.contains { $0.hasPrefix("capture result:") }, "\(anchor.log)")
    XCTAssertEqual(controller.programCaptures.store.count, 0, "a handle outlived its pane")
  }

  /// Catches a capture of a member the driver's layout opened that is refused, and a member capture
  /// that skips the power. A remote-controlled member of the run's group captures after Allow.
  func testARemoteControlledMemberOfTheRunsGroupIsCaptured() async throws {
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-capture","control":"remote-controlled"}]}"#
    let capture = #"{"type":"capture","pane":"leaf1","of":"pane"}"#
    let anchor = try await startAnchor("layout", [layout, capture])

    anchor.controller.enableRemoteControl(anchor.pane)

    try await answer(anchor, .allowForSession)
    await waitUntil("the driver hears the capture", detail: "\(anchor.log)") {
      anchor.log.contains { $0.hasPrefix("capture result:") }
    }

    let member = try XCTUnwrap(anchor.controller.paneIDs.last)

    XCTAssertNotEqual(member, anchor.pane)
    XCTAssertTrue(anchor.applet.requests.isEmpty, "the anchor was captured, not the member")
    XCTAssertEqual(
      (anchor.controller.paneArea.applet(for: member) as? CaptureFixture)?.requests.count, 1)
  }

  /// Catches a verified driver that is asked for a power its package never declared. The capture is
  /// refused with no row and never reaches the applet.
  func testAPackagedDriverThatDidNotDeclareCaptureIsRefusedWithNoPrompt() async throws {
    try await expectUndeclaredCaptureRefusal(#"{"type":"capture","pane":"@own","of":"pane"}"#)
  }

  /// Catches the declaration check running after the pane and tab checks. A driver that did not
  /// declare capture and names a pane that is not one gets the undeclared refusal, as a clipboard
  /// or read request does.
  func testAnUndeclaredCaptureOfABadPaneIsRefusedAsUndeclared() async throws {
    try await expectUndeclaredCaptureRefusal(#"{"type":"capture","pane":"nowhere","of":"pane"}"#)
  }

  private func expectUndeclaredCaptureRefusal(_ frame: String) async throws {
    let fixture = try makeFixture()
    let applet = CaptureFixture()

    fixture.nextApplet = { applet }

    let runs = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-capture-runs-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: runs) }
    fixture.windows.driverRunsRoot = runs

    let package = try fixture.makePackage(permissions: [#"{"kind": "clipboard-write"}"#])
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let declaration = try ExecDeclaration(
      package: package.path,
      arguments: ExecTestDriver.arguments(
        "script", type: CaptureFixture.typeID, [frame]),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the capture is refused") {
      controller.statusCenter.history.contains { $0.text.contains("did not declare") }
    }

    XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty)
    XCTAssertTrue(applet.requests.isEmpty)
  }

  private let memberLayout =
    #"{"split":"row","children":[{"pane-id":"@own"},"#
    + #"{"open":"fixture-capture","control":"remote-controlled"}]}"#

  /// A driver whose capture of a member pane is held in the member's applet. After the first capture
  /// fails and the file `after` exists, the driver captures the member again. That answer reaches the
  /// driver after any late image, so a test hears it before it asserts nothing was sent.
  private func startHeldMemberCapture(after: String) async throws -> (
    Anchor, CaptureFixture, NodeID
  ) {
    let capture = #"request:{"type":"capture","pane":"leaf1","of":"pane"}"#
    let layout = "request:{\"type\":\"layout\",\"layout\":" + memberLayout + "}"
    let anchor = try await startAnchor("declare", [layout, capture, "wait:" + after, capture])

    anchor.controller.enableRemoteControl(anchor.pane)

    await waitUntil("the request reaches the panel") {
      !anchor.permissions.rows.isEmpty
    }

    let member = try XCTUnwrap(anchor.controller.paneIDs.last)
    let applet = try XCTUnwrap(anchor.controller.paneArea.applet(for: member) as? CaptureFixture)

    applet.mode = .held
    try await answer(anchor, .allowForSession)
    await waitUntil("the member's capture is pending", detail: "\(anchor.log)") {
      applet.heldCount == 1
    }

    return (anchor, applet, member)
  }

  /// Catches a held member capture that survives the member losing remote control. The member's
  /// image is never sent, its slot is freed, and the driver hears `ended`.
  func testAHeldMemberCaptureFailsWhenTheMemberLosesRemoteControl() async throws {
    let after = NSTemporaryDirectory() + "member-after-\(UUID().uuidString)"
    let (anchor, member, id) = try await startHeldMemberCapture(after: after)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: after) }

    anchor.controller.disconnect(id)

    await waitUntil("the driver hears the capture end", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: ended")
    }

    member.finish()
    FileManager.default.createFile(atPath: after, contents: Data())

    await waitUntil("the driver hears the next capture answered", detail: "\(anchor.log)") {
      anchor.log.filter { $0.hasPrefix("got error") }.count >= 2
    }

    XCTAssertFalse(anchor.log.contains { $0.hasPrefix("capture result:") }, "\(anchor.log)")
    XCTAssertEqual(anchor.controller.programCaptures.store.count, 0)
  }

  /// Catches a held member capture that survives a new control generation. The member keeps its
  /// remote-controlled mode, so only the generation check, or the window's end of the pane's
  /// captures, can fail it. Unlike the anchor's, a member's capture is not kept.
  func testAHeldMemberCaptureFailsWhenTheMembersControlGenerationChanges() async throws {
    let after = NSTemporaryDirectory() + "member-after-\(UUID().uuidString)"
    let (anchor, member, id) = try await startHeldMemberCapture(after: after)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: after) }

    anchor.controller.pushControl(anchor.controller.paneControls.bump(id), to: id)

    XCTAssertEqual(anchor.controller.control(of: id).access, .remoteControlled)

    await waitUntil("the driver hears the capture end", detail: "\(anchor.log)") {
      anchor.log.contains("error reason: ended")
    }

    member.finish()
    FileManager.default.createFile(atPath: after, contents: Data())

    await waitUntil("the driver hears the next capture answered", detail: "\(anchor.log)") {
      anchor.log.filter { $0.hasPrefix("got error") }.count >= 2
    }

    XCTAssertFalse(anchor.log.contains { $0.hasPrefix("capture result:") }, "\(anchor.log)")
  }

  /// Catches a driver capture that shows a tab the user opened. The pane is a real browser, so its
  /// own tab scope decides. The driver's layout opened the browser's first tab, and the user then
  /// opens a second one. A capture of the pane shows every tab title, so it is refused with
  /// `outside-tab-scope`, and the refusal comes before any page is drawn.
  func testACaptureOfABrowserShowingAUserOpenedTabIsRefused() async throws {
    let layout =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled"}]}"#
    let capture = #"{"type":"capture","pane":"leaf1","of":"pane"}"#
    let anchor = try await startAnchor("layout", [layout, capture], realBrowser: true)

    anchor.controller.enableRemoteControl(anchor.pane)

    await waitUntil("the request reaches the panel", detail: "\(anchor.log)") {
      !anchor.permissions.rows.isEmpty
    }

    let member = try XCTUnwrap(anchor.controller.paneIDs.last)
    let browser = try XCTUnwrap(anchor.controller.paneArea.applet(for: member) as? BrowserApplet)

    XCTAssertNotNil(browser.openTab(startingIn: nil, for: nil))

    try await answer(anchor, .allowForSession)
    await waitUntil("the driver hears the refusal", detail: "\(anchor.log)") {
      anchor.log.contains { $0.hasPrefix("error reason:") }
    }

    XCTAssertTrue(anchor.log.contains("error reason: outside-tab-scope"), "\(anchor.log)")
  }
}
