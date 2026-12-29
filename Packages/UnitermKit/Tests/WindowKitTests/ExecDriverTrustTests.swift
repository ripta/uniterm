import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ControllerTestSupport
import ControllerTrust
import DirectoryTestSupport
import ExecDriver
import ExecTestSupport
import GeoData
import PaneModel
import ScriptTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet
@testable import ScriptHost
@testable import WindowKit

/// Remembered approvals of a verified driver package, against the real verifier, the real policy
/// file, a real script host, and the perl test driver. They prove what the launch prompt offers,
/// that a remembered power needs no row, that the launch itself still asks, and that a revoke ends
/// the use at once. The UI tests show the prompt on screen.
@MainActor
final class ExecDriverTrustTests: XCTestCase {
  private var runs: URL!
  private var folder: URL!
  private var host: ScriptHost!
  private var fixture: ExecPaneFixture!
  private let clipboard = MemoryClipboard()

  override func setUp() async throws {
    folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(
        "uniterm-drivertrust-\(UUID().uuidString.prefix(8))", isDirectory: true)
    runs = folder.appendingPathComponent("runs", isDirectory: true)

    let sockets = folder.appendingPathComponent("s", isDirectory: true)

    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: sockets),
      issueProducer: { _ in .noWindow },
      controllers: ControllerSettings(
        runsRoot: folder.appendingPathComponent("script-runs"),
        helper: BundleHelperIdentity(helperURL: folder.appendingPathComponent("none")),
        trustDirectory: folder.appendingPathComponent("trust")))

    fixture = try ExecPaneFixture()
    fixture.windows.driverRunsRoot = runs
    fixture.windows.wireControllers(to: host)
    fixture.windows.clipboard = clipboard
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    host.stop()
    try? FileManager.default.removeItem(at: folder)

    host = nil
    fixture = nil
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
    detail: @autoclosure () -> [String] = [], _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what) \(detail())", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func start(
    _ package: URL, mode: String = "script",
    _ rest: [String] = [#"{"type":"clipboard-write","text":"synthetic"}"#],
    type: String = SlidesFixture.typeID
  ) async throws -> (MainWindowController, NodeID) {
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let declaration = try ExecDeclaration(
      package: package.path, arguments: ExecTestDriver.arguments(mode, type: type, rest),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    return (controller, pane)
  }

  private func nextRequest() async throws -> ExecLaunchAuthority.Request {
    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    return try XCTUnwrap(authority.requests.first)
  }

  private var stored: [ControllerPolicy] {
    host.controllerSettings?.trust?.read().policies ?? []
  }

  /// Catches a remembered approval that is never saved, one that still asks per use, and a launch
  /// that is remembered with it. Trust This Version saves the declared powers, the next run of the
  /// same package writes the clipboard with no row, and its launch asks again. A changed package
  /// asks for its powers again, and an unsigned one is offered the version only.
  func testTrustThisVersionSavesThePowersAndTheNextRunUsesThemWithoutARow() async throws {
    let package = try fixture.makePackage(permissions: [#"{"kind": "clipboard-write"}"#])
    let permissions = fixture.windows.permissionRequests
    let authority = fixture.windows.launchAuthority

    _ = try await start(package)

    var request = try await nextRequest()

    XCTAssertEqual(request.review?.offers, [.version], "an unsigned driver offers its version only")
    XCTAssertEqual(request.review?.held, [])

    authority.decide(request.id, .trustVersion)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    XCTAssertTrue(permissions.rows.isEmpty, "a remembered power asked again")
    XCTAssertEqual(stored.map(\.selector.artifact), [.driver])
    XCTAssertEqual(stored.map(\.selector.kindName), ["version"])
    XCTAssertEqual(stored.first?.scopes, [.clipboardWrite])

    clipboard.text = nil

    _ = try await start(package)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.held.count, 1, "the prompt names what is already remembered")
    XCTAssertEqual(request.review?.offers, [], "nothing is left to approve")

    authority.decide(request.id, .trustVersion)

    XCTAssertEqual(authority.requests.count, 1, "a trust choice answered a launch with nothing new")

    authority.decide(request.id, .allowOnce)

    await waitUntil("the second run writes with no row") { clipboard.text == "synthetic" }

    XCTAssertTrue(permissions.rows.isEmpty)
    XCTAssertEqual(stored.count, 1)

    clipboard.text = nil

    let changed = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#], files: ["data": Data("more".utf8)])

    _ = try await start(changed)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.held, [], "a changed package asks again")
    XCTAssertEqual(request.review?.offers, [.version])

    authority.decide(request.id, .deny)
  }

  /// Catches a remembered identity that follows another key or another package, and one offered
  /// to a driver with no key. Trust This Identity covers a changed package signed by the same key.
  /// Another key asks again.
  func testTrustThisIdentityCoversTheSameKeyAndNotAnother() async throws {
    let key = try ControllerFixtures.signingKey()
    let permissions = [#"{"kind": "clipboard-write"}"#]
    let signed = try fixture.makePackage(permissions: permissions, signedWith: key)
    let authority = fixture.windows.launchAuthority

    _ = try await start(signed)

    var request = try await nextRequest()

    XCTAssertEqual(request.review?.offers, [.version, .identity])

    authority.decide(request.id, .trustIdentity)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    XCTAssertEqual(stored.map(\.selector.artifact), [.driver])
    XCTAssertEqual(stored.map(\.selector.kindName), ["identity"])

    clipboard.text = nil

    let newer = try fixture.makePackage(
      permissions: permissions, files: ["data": Data("v2".utf8)], signedWith: key)

    _ = try await start(newer)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.held.count, 1, "a newer version under the same key is held")
    XCTAssertEqual(request.review?.offers, [])

    authority.decide(request.id, .allowOnce)

    await waitUntil("the newer version writes with no row") { clipboard.text == "synthetic" }

    XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty)

    let other = try fixture.makePackage(permissions: permissions)

    _ = try await start(other)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.held, [], "an unsigned package holds nothing of the key")

    authority.decide(request.id, .deny)
  }

  /// Catches a newer signed version that declares more being approved whole. It asks for the
  /// difference only: what the key already holds is named as remembered.
  func testANewerVersionThatDeclaresMoreAsksForTheDifferenceOnly() async throws {
    let key = try ControllerFixtures.signingKey()
    let first = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#], signedWith: key)
    let authority = fixture.windows.launchAuthority

    _ = try await start(first)

    var request = try await nextRequest()

    authority.decide(request.id, .trustIdentity)

    await waitUntil("the first run writes") { clipboard.text == "synthetic" }

    let broader = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#, #"{"kind": "clipboard-read"}"#],
      signedWith: key)

    _ = try await start(broader)

    request = try await nextRequest()

    let text = LaunchApprovalText.request(
      request.launch, pane: "Pane", review: try XCTUnwrap(request.review))

    XCTAssertEqual(request.review?.held.count, 1)
    XCTAssertEqual(request.review?.offers, [.version, .identity])
    XCTAssertTrue(text.contains("Remembered:"), text)

    authority.decide(request.id, .deny)
  }

  /// Catches a revoke that leaves a live run using the power, and a stale or earlier run that is
  /// still held by an approval. Forgetting the entry ends the run's use at once, a run number that
  /// is not the current one holds nothing, and the removal leaves a controller entry of the same
  /// ID and key.
  func testARevokeEndsALiveRunsUseAndAStaleRunHoldsNothing() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#], signedWith: key)
    let authority = fixture.windows.launchAuthority
    let (controller, pane) = try await start(package)
    let request = try await nextRequest()

    authority.decide(request.id, .trustIdentity)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    XCTAssertEqual(
      controller.rememberedPowers(of: attachment, run: attachment.run), [.clipboardWrite])
    XCTAssertEqual(
      controller.rememberedPowers(of: attachment, run: attachment.run &+ 1), [],
      "another run's number holds nothing")

    let siblingKey = try XCTUnwrap(stored.first?.selector.value)
    let controllerEntry = ControllerPolicy(
      selector: .identity(controllerID: "dev.uniterm.fixture.hello", keyFingerprint: siblingKey),
      name: "Sibling", scopes: [.paneControl], approved: "2026-12-05T10:00:00Z")

    try host.controllerSettings?.trust?.update { $0 + [controllerEntry] }

    let failure = await host.forgetPolicy(
      try XCTUnwrap(stored.first { $0.selector.artifact == .driver }).selector)

    XCTAssertNil(failure)
    XCTAssertEqual(controller.rememberedPowers(of: attachment, run: attachment.run), [])
    XCTAssertEqual(stored, [controllerEntry], "the controller entry stays")
  }

  /// Catches a remembered starting folder that covers a folder it does not hold. A later run inside
  /// a held folder is covered, a run in a new folder is asked once and approving it adds the
  /// folder, and a scope holding the home folder does not cover a protected folder under it.
  func testARememberedStartFolderCoversItsOwnFoldersAndGrowsByApproval() async throws {
    let trust = host.driverTrust
    let home = NSHomeDirectory()
    let identity = DriverTrust.identity(
      id: "dev.uniterm.fixture.folders", version: String(repeating: "ab", count: 32),
      keyFingerprint: nil)

    func reads(_ folders: [String]) throws -> ControllerPermission {
      .pathRead(try ReadScope(approved: folders))
    }

    let failure = await trust.remember(
      .version, identity: identity, name: "Folders", powers: [try reads([home + "/work/a"])])

    XCTAssertNil(failure)
    XCTAssertEqual(
      trust.held(among: [try reads([home + "/work/a/sub"])], for: identity).count, 1)
    XCTAssertEqual(trust.held(among: [try reads([home + "/work/b"])], for: identity), [])

    let grown = await trust.remember(
      .version, identity: identity, name: "Folders", powers: [try reads([home + "/work/b"])])

    XCTAssertNil(grown)
    XCTAssertEqual(trust.held(among: [try reads([home + "/work/b"])], for: identity).count, 1)
    XCTAssertEqual(
      trust.held(among: [try reads([home + "/work/a", home + "/work/b"])], for: identity).count, 1,
      "approving a new folder added it and kept the first")

    let wide = DriverTrust.identity(
      id: "dev.uniterm.fixture.wide", version: String(repeating: "cd", count: 32),
      keyFingerprint: nil)

    _ = await trust.remember(.version, identity: wide, name: "Wide", powers: [try reads([home])])

    XCTAssertEqual(trust.held(among: [try reads([home + "/work"])], for: wide).count, 1)
    XCTAssertEqual(trust.held(among: [try reads([home + "/Documents"])], for: wide), [])
  }

  // MARK: Remembered powers at each effect

  private var rows: [PermissionRequests.Row] { fixture.windows.permissionRequests.rows }

  private func history(_ controller: MainWindowController) -> [String] {
    controller.statusCenter.history.map(\.text)
  }

  /// Runs a package once to the prompt and trusts its identity, so a later run holds what the
  /// package declares. The run that trusted it ends.
  private func trustIdentity(of package: URL) async throws {
    let (controller, pane) = try await start(package, mode: "exit", ["0"])
    let request = try await nextRequest()

    fixture.windows.launchAuthority.decide(request.id, .trustIdentity)

    await waitUntil("the trust is saved") { !stored.isEmpty }

    controller.execAttachments[pane]?.channel?.close()
  }

  private var rememberedSelector: ControllerSelector {
    get throws {
      try XCTUnwrap(stored.first { $0.selector.artifact == .driver }).selector
    }
  }

  private func allowOnce() async throws {
    let request = try await nextRequest()

    fixture.windows.launchAuthority.decide(request.id, .allowOnce)
  }

  /// Catches a remembered command declaration that asks again, or one a revoke leaves live. The
  /// declaration is granted with no row, and forgetting the approval ends the grant.
  func testARememberedCommandDeclarationNeedsNoRowAndARevokeEndsIt() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "driver-commands"}"#], signedWith: key)

    try await trustIdentity(of: package)

    let commands = #"{"commands":[{"name":"step","title":"Step"}]}"#
    let (controller, pane) = try await start(package, mode: "declare", [commands])

    try await allowOnce()

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    await waitUntil("the declaration is granted") { attachment.grantedCommands != nil }

    XCTAssertTrue(rows.isEmpty, "a remembered declaration asked")
    XCTAssertTrue(attachment.commandsRemembered)

    let failure = await host.forgetPolicy(try rememberedSelector)

    XCTAssertNil(failure)
    XCTAssertNil(attachment.grantedCommands, "the revoke left the declared commands live")
    XCTAssertFalse(attachment.commandsRemembered)
  }

  /// Catches a remembered read scope that asks inside its folders, one that covers a folder the
  /// approval does not hold, and a revoke that leaves the grant. A newer version declares a second
  /// folder, the user allows the launch once, and only the folder the approval holds is read with
  /// no row. The other asks.
  func testARememberedReadScopeCoversItsFolderAndARevokeEndsTheGrant() async throws {
    let key = try ControllerFixtures.signingKey()
    let first = fixture.scratch.appendingPathComponent("first").path
    let second = fixture.scratch.appendingPathComponent("second").path

    for folder in [first, second] {
      try FileManager.default.createDirectory(
        atPath: folder, withIntermediateDirectories: true)
    }

    let read = { (folders: [String]) in
      #"{"kind": "path-read", "directories": [\#(folders.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    }
    let older = try fixture.makePackage(permissions: [read([first])], signedWith: key)

    try await trustIdentity(of: older)

    let newer = try fixture.makePackage(
      permissions: [read([first, second])], files: ["data": Data("v2".utf8)], signedWith: key)
    let ask = { (folder: String) in
      #"request:{"type":"request-read","directories":["\#(folder)"]}"#
    }

    fixture.nextApplet = { PathsFixture() }

    let (controller, pane) = try await start(
      newer, mode: "declare", [ask(first)], type: PathsFixture.typeID)

    try await allowOnce()

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    await waitUntil("the read is granted") { attachment.readGrant != nil }

    XCTAssertTrue(rows.isEmpty, "a remembered folder asked")
    XCTAssertTrue(attachment.readRemembered)

    let failure = await host.forgetPolicy(try rememberedSelector)

    XCTAssertNil(failure)
    XCTAssertNil(attachment.readGrant, "the revoke left the read grant live")

    fixture.nextApplet = { PathsFixture() }

    let (_, otherPane) = try await start(
      newer, mode: "declare", [ask(second)], type: PathsFixture.typeID)

    try await allowOnce()

    await waitUntil("the folder the approval never held asks") { !rows.isEmpty }

    XCTAssertNotNil(otherPane)

    fixture.windows.permissionRequests.decide(try XCTUnwrap(rows.first?.id), .deny)
  }

  private func readPermission(_ folders: [String]) -> String {
    let list = folders.map { "\"\($0)\"" }.joined(separator: ",")

    return #"{"kind": "path-read", "directories": [\#(list)]}"#
  }

  private func readRequest(_ folder: String) -> String {
    #"request:{"type":"request-read","directories":["\#(folder)"]}"#
  }

  /// Catches a remembered read through a link that asks again once the link moves, at the launch
  /// prompt or at the read.
  func testARememberedReadThroughALinkFollowsItWhereItMoves() async throws {
    let key = try ControllerFixtures.signingKey()
    let one = fixture.scratch.appendingPathComponent("one").path
    let two = fixture.scratch.appendingPathComponent("two").path
    let shown = fixture.scratch.appendingPathComponent("shown").path

    for folder in [one, two] {
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    try FileManager.default.createSymbolicLink(atPath: shown, withDestinationPath: one)

    let package = try fixture.makePackage(permissions: [readPermission([shown])], signedWith: key)

    try await trustIdentity(of: package)
    try FileManager.default.removeItem(atPath: shown)
    try FileManager.default.createSymbolicLink(atPath: shown, withDestinationPath: two)

    fixture.nextApplet = { PathsFixture() }

    let (controller, pane) = try await start(
      package, mode: "declare", [readRequest(shown)], type: PathsFixture.typeID)
    let prompt = try await nextRequest()

    XCTAssertEqual(prompt.review?.offers, [], "a moved link was asked about at the launch")
    try await allowOnce()

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    await waitUntil("the read is granted or asked") { attachment.readGrant != nil || !rows.isEmpty }

    XCTAssertTrue(rows.isEmpty, "a moved link was asked about at the read")
    XCTAssertNotNil(attachment.readGrant)
  }

  /// Catches an approval saved before links were recorded that is trusted as before.
  func testAReadApprovalThatRecordedNoLinksAsksOnce() async throws {
    let key = try ControllerFixtures.signingKey()
    let pics = fixture.scratch.appendingPathComponent("pics").path

    try FileManager.default.createDirectory(atPath: pics, withIntermediateDirectories: true)

    let real = try XCTUnwrap(RealPath.of(pics).value)
    let package = try fixture.makePackage(permissions: [readPermission([real])], signedWith: key)

    try await trustIdentity(of: package)

    let store = try XCTUnwrap(host.controllerSettings?.trust)

    try store.update { policies in
      policies.map { policy in
        let scopes = Set(
          policy.scopes.map { permission -> ControllerPermission in
            guard case .pathRead(let scope) = permission.kind,
              let unrecorded = try? ReadScope(approved: scope.directories)
            else { return permission }

            return .pathRead(unrecorded)
          })

        return ControllerPolicy(
          selector: policy.selector, name: policy.name, scopes: scopes, approved: policy.approved,
          versionOf: policy.versionOf)
      }
    }

    _ = try await start(package)

    let old = try await nextRequest()

    XCTAssertEqual(old.review?.held, [], "an approval that recorded no links covered the powers")
    XCTAssertEqual(old.review?.offers, [.version, .identity])
    fixture.windows.launchAuthority.decide(old.id, .trustIdentity)

    await waitUntil("the answer is saved") {
      stored.flatMap(\.scopes).contains { permission in
        guard case .pathRead(let scope) = permission.kind else { return false }

        return scope.approvedLinks[real] != nil
      }
    }

    _ = try await start(package)

    let after = try await nextRequest()

    XCTAssertEqual(after.review?.offers, [], "it asked again after it was answered")
    fixture.windows.launchAuthority.decide(after.id, .deny)
  }

  /// Catches a prompt whose buttons work while the reason it asks again, or what trusting means
  /// for a link, lies below what the sheet shows first.
  func testThePromptSaysWhyItAsksAboveWhoThePackageIs() async throws {
    let key = try ControllerFixtures.signingKey()
    let one = fixture.scratch.appendingPathComponent("one").path
    let shown = fixture.scratch.appendingPathComponent("shown").path

    try FileManager.default.createDirectory(atPath: one, withIntermediateDirectories: true)

    let package = try fixture.makePackage(
      permissions: [readPermission([shown])], signedWith: key)

    try FileManager.default.createDirectory(atPath: shown, withIntermediateDirectories: true)
    try await trustIdentity(of: package)
    try FileManager.default.removeItem(atPath: shown)
    try FileManager.default.createSymbolicLink(atPath: shown, withDestinationPath: one)

    _ = try await start(package)

    let request = try await nextRequest()
    let text = LaunchApprovalText.request(
      request.launch, pane: "Pane", review: try XCTUnwrap(request.review))
    let lines = text.components(separatedBy: "\n")
    let reason = try XCTUnwrap(lines.firstIndex { $0.contains("so uniterm asks again") }, text)
    let trust = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("If you trust this") }, text)
    let version = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Version: ") }, text)

    XCTAssertEqual([reason, trust], [1, 2], text)
    XCTAssertEqual(version, 3, text)

    fixture.windows.launchAuthority.decide(request.id, .deny)
  }

  /// Catches a revoke of a remembered read grant that leaves the driver's pin listing, and the
  /// snapshot of the map's document it holds, in the pane for the rest of the run. This path ends
  /// the grant without a new control generation. The driver lists its map with the grant, the
  /// listing answers, and after the approval is forgotten the same handle is not found.
  func testRevokingARememberedReadGrantFreesTheDriversListing() async throws {
    let key = try ControllerFixtures.signingKey()
    let first = fixture.scratch.appendingPathComponent("first").path

    try FileManager.default.createDirectory(atPath: first, withIntermediateDirectories: true)

    let package = try fixture.makePackage(
      permissions: [#"{"kind": "path-read", "directories": ["\#(first)"]}"#], signedWith: key)

    try await trustIdentity(of: package)

    fixture.nextApplet = {
      MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    }

    let (controller, pane) = try await start(
      package, mode: "declare",
      [
        #"request:{"type":"request-read","directories":["\#(first)"]}"#,
        #"command:{"name":"pins","arguments":{}}"#,
      ], type: MapViewerDescription.typeID)

    try await allowOnce()

    let attachment = try XCTUnwrap(controller.execAttachments[pane])
    let map = try XCTUnwrap(controller.paneArea.applet(for: pane) as? MapViewerApplet)

    await waitUntil("the read is granted") { attachment.readGrant != nil }

    XCTAssertTrue(attachment.readRemembered)

    let grant = try XCTUnwrap(attachment.ownGrant)

    func read() async -> Result<JSONValue, AppletCommandError>? {
      final class Box { var result: Result<JSONValue, AppletCommandError>? }

      let box = Box()

      controller.dispatcher.submit(
        AppletCommandSubmission(
          appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
          name: "read-pins", arguments: .object(["handle": .string("p1")])),
        to: map, authority: { nil }, reads: CommandReads(access: { .none }),
        caller: { CommandCaller(identity: grant, kind: .driver) },
        tab: map.publishedTabs.selected, reply: { box.result = $0 })

      let deadline = Date().addingTimeInterval(5)

      while box.result == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }

      return box.result
    }

    var before: Result<JSONValue, AppletCommandError>?

    for _ in 0..<500 {
      before = await read()

      if case .success? = before { break }

      try await Task.sleep(for: .milliseconds(10))
    }

    guard case .success? = before else {
      return XCTFail("the driver's listing never answered: \(String(describing: before))")
    }

    let failure = await host.forgetPolicy(try rememberedSelector)

    XCTAssertNil(failure)
    XCTAssertNil(attachment.readGrant)

    guard case .failure(let error)? = await read() else {
      return XCTFail("the listing outlived the read grant")
    }

    XCTAssertEqual(error.code, .notFound)
  }

  /// Catches a remembered capture that asks, and a revoke that leaves a pending capture running.
  /// The capture starts with no row, and forgetting the approval ends it with the reason `ended`.
  func testARememberedCaptureNeedsNoRowAndARevokeStopsAPendingOne() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "pane-capture"}"#], signedWith: key)

    try await trustIdentity(of: package)

    let applet = CaptureFixture()

    applet.mode = .held
    fixture.nextApplet = { applet }

    let capture = #"request:{"type":"capture","pane":"@own","of":"pane"}"#
    let (controller, pane) = try await start(
      package, mode: "declare", [capture], type: CaptureFixture.typeID)

    try await allowOnce()
    await waitUntil("the capture is pending") { applet.heldCount == 1 }

    XCTAssertTrue(rows.isEmpty, "a remembered capture asked")
    XCTAssertTrue(try XCTUnwrap(controller.execAttachments[pane]).captureRemembered)

    let failure = await host.forgetPolicy(try rememberedSelector)

    XCTAssertNil(failure)

    await waitUntil("the driver hears the capture end", detail: history(controller)) {
      history(controller).contains("error reason: ended")
    }
  }

  /// Catches a capture the user allowed once that a change elsewhere in the policy ends. An
  /// unrelated entry's removal leaves it alone. Only a run that captured on a remembered approval
  /// loses its capture work when that approval goes.
  func testAnUnrelatedPolicyChangeLeavesAnAllowOnceCaptureAlone() async throws {
    let package = try fixture.makePackage(permissions: [#"{"kind": "pane-capture"}"#])
    let applet = CaptureFixture()

    applet.mode = .held
    fixture.nextApplet = { applet }

    let capture = #"request:{"type":"capture","pane":"@own","of":"pane"}"#
    let (controller, pane) = try await start(
      package, mode: "declare", [capture], type: CaptureFixture.typeID)

    try await allowOnce()
    await waitUntil("the capture asks") { !rows.isEmpty }

    fixture.windows.permissionRequests.decide(try XCTUnwrap(rows.first?.id), .allowOnce)

    await waitUntil("the capture is pending") { applet.heldCount == 1 }

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    XCTAssertFalse(attachment.captureRemembered)
    XCTAssertFalse(controller.endsRememberedCapture(of: attachment, held: []))

    let other = DriverTrust.identity(
      id: "dev.uniterm.fixture.other", version: String(repeating: "ee", count: 32),
      keyFingerprint: nil)

    _ = await host.driverTrust.remember(
      .version, identity: other, name: "Other", powers: [.clipboardRead])

    let failure = await host.forgetPolicy(
      .driverVersion(driverID: other.controllerID, version: other.version))

    XCTAssertNil(failure)

    applet.finish()

    await waitUntil("the capture lands", detail: history(controller)) {
      history(controller).contains { $0.hasPrefix("capture result:") }
    }

    XCTAssertFalse(history(controller).contains("error reason: ended"), "\(history(controller))")

    attachment.captureRemembered = true

    XCTAssertTrue(controller.endsRememberedCapture(of: attachment, held: []))
    XCTAssertFalse(
      controller.endsRememberedCapture(of: attachment, held: [ControllerPermission.paneCapture]))
  }

  /// Catches a remembered browser power that asks. A layout that seeds a browser page is
  /// published with no row.
  func testARememberedBrowserPowerNeedsNoRow() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "browser-navigation"}"#], signedWith: key)

    try await trustIdentity(of: package)

    let seeded =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled","url":"https://example.com/"}]}"#
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(
      try ExecDeclaration(
        package: package.path,
        arguments: ExecTestDriver.arguments("layout", type: SlidesFixture.typeID, [seeded]),
        directory: nil, environmentKeys: []), for: pane)
    await controller.runSettled(pane)

    try await allowOnce()
    await waitUntil("the layout is published", detail: history(controller)) {
      controller.paneIDs.count == 2
    }

    XCTAssertTrue(rows.isEmpty, "a remembered browser power asked")
  }

  /// Catches a use after a revoke that is still answered from the approval. The first clipboard
  /// write lands with no row. After the approval is forgotten, the next write asks and does not
  /// land.
  func testAWriteAfterTheRevokeAsksAtTheEffect() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#], signedWith: key)

    try await trustIdentity(of: package)

    let gate = fixture.scratch.appendingPathComponent("gate").path
    let write = { (text: String) in #"request:{"type":"clipboard-write","text":"\#(text)"}"# }

    _ = try await start(
      package, mode: "declare", [write("first"), "wait:" + gate, write("second")])

    try await allowOnce()
    await waitUntil("the first write lands") { clipboard.text == "first" }

    XCTAssertTrue(rows.isEmpty)
    let failure = await host.forgetPolicy(try rememberedSelector)

    XCTAssertNil(failure)

    FileManager.default.createFile(atPath: gate, contents: Data())

    await waitUntil("the second write asks") { !rows.isEmpty }

    XCTAssertEqual(clipboard.text, "first", "a revoked power wrote")

    fixture.windows.permissionRequests.decide(try XCTUnwrap(rows.first?.id), .deny)
  }

  /// Catches a remembered power that outlives its run. An ended channel holds nothing. A run
  /// whose snapshot was released holds nothing either, though its channel still runs.
  func testAnEndedChannelAndAReleasedSnapshotHoldNothing() async throws {
    let key = try ControllerFixtures.signingKey()
    let package = try fixture.makePackage(
      permissions: [#"{"kind": "clipboard-write"}"#], signedWith: key)

    try await trustIdentity(of: package)

    let (controller, pane) = try await start(package, mode: "declare", [])

    try await allowOnce()

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    await waitUntil("the run is live") { attachment.channel != nil && attachment.packageRun != nil }

    let run = attachment.run

    XCTAssertEqual(controller.rememberedPowers(of: attachment, run: run), [.clipboardWrite])

    let snapshot = try XCTUnwrap(attachment.packageRun)

    snapshot.release()

    XCTAssertEqual(
      controller.rememberedPowers(of: attachment, run: run), [],
      "a removed snapshot still held the approval")

    let (second, secondPane) = try await start(package, mode: "declare", [])

    try await allowOnce()

    let live = try XCTUnwrap(second.execAttachments[secondPane])

    await waitUntil("the second run is live") { live.channel != nil }

    XCTAssertEqual(second.rememberedPowers(of: live, run: live.run), [.clipboardWrite])

    live.channel?.close()

    await waitUntil("the channel ended") {
      live.channel == nil || !(live.channel?.isConnected ?? false)
    }

    XCTAssertEqual(
      second.rememberedPowers(of: live, run: live.run), [], "an ended channel held the approval")
  }

  /// Catches a package whose copy outlives a launch that ended while the trust lookup ran. The
  /// pane stops waiting before the prompt shows, and the verified copy is removed.
  func testALaunchThatEndsDuringTheLookupLeavesNoCopy() async throws {
    let package = try fixture.makePackage()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let declaration = try ExecDeclaration(
      package: package.path,
      arguments: ExecTestDriver.arguments("exit", type: SlidesFixture.typeID, ["0"]),
      directory: nil,
      environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    controller.runExecDriver(pane)

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    while attachment.pendingPackage == nil { await Task.yield() }

    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty, "the lookup finished first")

    let run = try XCTUnwrap(attachment.pendingPackage)

    attachment.state = .idle("Stopped.")

    await waitUntil("the lookup ends and the copy goes") { run.isReleased }

    XCTAssertNil(attachment.pendingPackage)
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
  }

  /// Catches trust offered for a package whose listed folder could not be checked, which would
  /// remember a scope without it, and a prompt that does not say which folder that was.
  func testAListedFolderThatCannotBeCheckedOffersNoTrustAndIsNamed() async throws {
    let listed = folder.appendingPathComponent("listed", isDirectory: true).path
    let folders = SwitchedFolders()

    try FileManager.default.createDirectory(
      atPath: listed, withIntermediateDirectories: true)

    let package = try fixture.makePackage(
      permissions: [
        #"{"kind": "clipboard-write"}"#,
        #"{"kind": "path-read", "directories": ["\#(listed)"]}"#,
      ])

    fixture.windows.folderResolver = folders.resolving
    fixture.windows.linkResolver = fixture.windows.folderResolver
    folders.lose(listed)

    _ = try await start(package)

    let request = try await nextRequest()

    XCTAssertEqual(request.review?.offers, [])

    let notice = try XCTUnwrap(request.review?.trustNotice)

    XCTAssertTrue(notice.contains(listed), notice)
    XCTAssertTrue(notice.contains("could not be checked"), notice)

    fixture.windows.launchAuthority.decide(request.id, .deny)
  }
}
