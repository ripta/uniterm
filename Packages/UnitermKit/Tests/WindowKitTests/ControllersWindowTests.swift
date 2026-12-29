import AppKit
import ControllerPackage
import ControllerTrust
import ScriptTestSupport
import SourceAccess
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// The startup review's text and choices, and the Controllers & Permissions window, against a real
/// script host and a real policy file. The UI tests show both on screen.
@MainActor
final class ControllersWindowTests: XCTestCase {
  private var folder: URL!
  private var host: ScriptHost!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      "controllers-\(UUID().uuidString.prefix(8))", isDirectory: true)

    let sockets = folder.appendingPathComponent("s", isDirectory: true)

    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: sockets),
      issueProducer: { _ in .noWindow },
      controllers: ControllerSettings(
        runsRoot: folder.appendingPathComponent("runs"),
        helper: BundleHelperIdentity(helperURL: folder.appendingPathComponent("none")),
        trustDirectory: folder.appendingPathComponent("trust")))
  }

  override func tearDown() async throws {
    host.stop()
    try? FileManager.default.removeItem(at: folder)
  }

  private static let identity = ControllerIdentity(
    controllerID: "dev.uniterm.fixture.window", version: String(repeating: "1", count: 64),
    keyFingerprint: String(repeating: "2", count: 64))

  private func review(signed: Bool, canRemember: Bool) throws -> ControllerReview {
    ControllerReview(
      id: 1, name: "Synthetic\u{202E}Name",
      identity: ControllerIdentity(
        controllerID: Self.identity.controllerID, version: Self.identity.version,
        keyFingerprint: signed ? Self.identity.keyFingerprint : nil),
      requested: [
        .paneControl, .clipboardRead,
        .hostLaunch(
          try HostLaunchScope(
            executable: "/usr/bin/true", directory: "/tmp", environmentKeys: ["TOKEN"])),
      ],
      added: [.clipboardRead],
      revises: .version(
        controllerID: "dev.uniterm.fixture.window", version: String(repeating: "0", count: 64)),
      canRemember: canRemember, notice: nil, waiting: [(1, 100), (2, 101)])
  }

  /// Catches Trust This Identity offered for an unsigned controller, or either trust choice
  /// offered when the policy file cannot take one, and help text that describes a button the
  /// panel does not show.
  func testTheReviewOffersTrustOnlyWhereItCanHold() throws {
    let choices = { (review: ControllerReview) in ControllerReviewText.offered(for: review) }

    XCTAssertEqual(
      choices(try review(signed: true, canRemember: true)),
      [.allowOnce, .allowForSession, .trustVersion, .trustIdentity, .deny])
    XCTAssertEqual(
      choices(try review(signed: false, canRemember: true)),
      [.allowOnce, .allowForSession, .trustVersion, .deny])
    XCTAssertEqual(
      choices(try review(signed: true, canRemember: false)), [.allowOnce, .allowForSession, .deny])

    let help = { (review: ControllerReview) in ControllerReviewText.choices(for: review) }
    let signed = help(try review(signed: true, canRemember: true))
    let unsigned = help(try review(signed: false, canRemember: true))
    let unwritable = help(try review(signed: true, canRemember: false))

    XCTAssertTrue(signed.contains("Trust This Identity"), signed)
    XCTAssertTrue(unsigned.contains("Trust This Version"), unsigned)
    XCTAssertFalse(unsigned.contains("Trust This Identity"), unsigned)
    XCTAssertFalse(unwritable.contains("Trust This"), unwritable)
    XCTAssertTrue(unwritable.contains("Allow for This Run"), unwritable)
  }

  /// Catches a review that asks to read paths without saying what Allow Once does for it, and one
  /// that leaves out a protected place a scope lies in, names, or leaves out. A link into a
  /// protected place is named through the resolved directories.
  func testAPathReadingReviewSaysAllowOnceReadsNothingAndNamesProtectedPlaces() throws {
    let home = NSHomeDirectory()
    let scope = try ReadScope(directories: [home, home + "/notes"])
    var reading = ControllerReview(
      id: 3, name: "Reader",
      identity: ControllerIdentity(
        controllerID: "dev.uniterm.fixture.reader", version: String(repeating: "2", count: 64),
        keyFingerprint: nil),
      requested: [.pathRead(scope)], added: [.pathRead(scope)], revises: nil, canRemember: true,
      notice: nil, waiting: [(1, 100)])

    var text = ControllerReviewText.summary(reading)

    XCTAssertTrue(text.contains(ControllerReviewText.readsNeedStanding), text)
    XCTAssertTrue(text.contains("Allow for This Run"), text)
    XCTAssertTrue(text.contains("Leaves out: "), text)
    XCTAssertTrue(text.contains("Documents"), text)
    XCTAssertTrue(text.contains("Downloads"), text)
    XCTAssertFalse(text.contains("Lies in or names: Documents"), text)

    reading.resolvedReadDirectories = [home + "/notes": home + "/Documents/notes"]
    text = ControllerReviewText.summary(reading)

    XCTAssertTrue(text.contains("Lies in or names: Documents"), text)

    let plain = ControllerReviewText.summary(try review(signed: true, canRemember: true))

    XCTAssertFalse(plain.contains(ControllerReviewText.readsNeedStanding), plain)
  }

  /// Catches a review that asks for browser navigation without saying it is network access signed in
  /// as the user, one that asks for browser read without saying addresses may carry tokens, and a
  /// review that says either when the controller did not ask for that power.
  func testABrowserReviewSaysNavigationIsNetworkAccessAndReadReturnsAddresses() throws {
    func summary(_ requested: Set<ControllerPermission>) -> String {
      ControllerReviewText.summary(
        ControllerReview(
          id: 4, name: "Reviewed",
          identity: ControllerIdentity(
            controllerID: "dev.uniterm.fixture.reviewed",
            version: String(repeating: "3", count: 64), keyFingerprint: nil),
          requested: requested.sorted(), added: [], revises: nil, canRemember: true, notice: nil,
          waiting: [(1, 100)]))
    }

    let navigation = summary([.paneControl, .browserNavigation])
    let reading = summary([.paneControl, .browserRead])
    let neither = summary([.paneControl])

    XCTAssertTrue(navigation.contains(ControllerReviewText.navigationIsNetworkAccess), navigation)
    XCTAssertTrue(navigation.contains("network access signed in as you"), navigation)
    XCTAssertFalse(navigation.contains(ControllerReviewText.browserReadShowsAddresses), navigation)
    XCTAssertTrue(reading.contains(ControllerReviewText.browserReadShowsAddresses), reading)
    XCTAssertTrue(reading.contains("may carry a token"), reading)
    XCTAssertFalse(reading.contains(ControllerReviewText.navigationIsNetworkAccess), reading)
    XCTAssertFalse(neither.contains("browser"), neither)
    XCTAssertFalse(neither.contains("Browser"), neither)
  }

  /// Catches a window row that leaves out a remembered browser power, or names it as another.
  func testTheWindowNamesEachBrowserPower() {
    XCTAssertTrue(
      ControllerPermission.browserNavigation.displayText.contains("network access signed in"))
    XCTAssertTrue(ControllerPermission.browserRead.displayText.contains("addresses and titles"))

    let lines = ControllerReviewText.permissionLines(
      for: .browserNavigation, prefix: "  ", suffix: ", asks each time")

    XCTAssertEqual(lines.count, 1)
    XCTAssertTrue(lines[0].hasSuffix(", asks each time"), lines[0])
  }

  /// Catches a review that hides what is new, leaves out a power, or lets a name reorder the text
  /// the user reads.
  func testTheReviewShowsWhatIsNewAndEveryPowerEscaped() throws {
    let text = ControllerReviewText.summary(try review(signed: true, canRemember: true))

    XCTAssertTrue(text.contains("New since you trusted it:\n  + Read the clipboard"), text)
    XCTAssertTrue(text.contains("Control panes it may address"), text)
    XCTAssertTrue(text.contains("Start /usr/bin/true as a driver, with any arguments"), text)
    XCTAssertTrue(
      text.contains("2 runs wait. Allow Once and Allow for This Run start the oldest alone."),
      text)
    XCTAssertTrue(text.contains("Synthetic\\u{202E}Name"), text)
    XCTAssertFalse(text.contains("\u{202E}"), text)
  }

  /// Catches a window that hides a remembered approval's selector, fingerprint, or scopes, or a
  /// Revoke that leaves the approval in the file.
  func testTheWindowListsApprovalsAndRevokeRemovesThem() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let policy = ControllerPolicy(
      selector: .identity(
        controllerID: Self.identity.controllerID,
        keyFingerprint: try XCTUnwrap(Self.identity.keyFingerprint)),
      name: "Synthetic", scopes: [.paneControl, .clipboardWrite],
      approved: "2026-11-11T10:00:00Z")

    try store.update { _ in [policy] }

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(window.rows, [.policy(policy)])

    let detail = ControllersWindowController.describe(.policy(policy))

    XCTAssertTrue(detail.contains("Key fingerprint: \(Self.identity.keyFingerprint!)"), detail)
    XCTAssertTrue(detail.contains("Replace the clipboard"), detail)

    try await bounded("the revoke is done") { await window.revoke(.policy(policy)) }

    XCTAssertEqual(window.rows, [])
    XCTAssertEqual(store.read().policies, [])
  }

  /// Catches an approval that covers runs started outside a tab and does not say so, which would
  /// hide the widest thing it admits. The detail names the scopes that cover such runs, and an
  /// approval made for tab runs says nothing of them.
  func testTheDetailShowsWhichApprovalsCoverRunsStartedOutsideATab() {
    let selector = ControllerSelector.version(
      controllerID: "dev.example.cover", version: String(repeating: "5", count: 64))
    let covering = ControllerPolicy(
      selector: selector, name: "Synthetic", scopes: [.paneControl, .clipboardRead],
      approved: "2026-11-11T10:00:00Z", externalScopes: [.paneControl])
    let tabOnly = ControllerPolicy(
      selector: selector, name: "Synthetic", scopes: [.paneControl],
      approved: "2026-11-11T10:00:00Z")

    XCTAssertTrue(
      ControllersWindowController.describe(.policy(covering)).contains(
        "Also covers runs started outside a tab: pane-control"))
    XCTAssertFalse(
      ControllersWindowController.describe(.policy(tabOnly)).contains("outside a tab"))
  }

  /// Catches a window that hides a live run or how it was approved, or a run's Revoke that
  /// forgets a remembered approval. Revoke on a run ends that run alone.
  func testTheWindowListsLiveRunsAndRevokeEndsTheRunAlone() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let selector = ControllerSelector.version(
      controllerID: Self.identity.controllerID, version: Self.identity.version)
    let policy = ControllerPolicy(
      selector: selector, name: "Synthetic", scopes: [.paneControl],
      approved: "2026-11-11T10:00:00Z")

    try store.update { _ in [policy] }

    let run = ControllerRun(
      identity: Self.identity, name: "Synthetic", entryKind: .janet, entryPath: "main.janet",
      scopes: [.paneControl, .clipboardRead], approval: .remembered(selector),
      standing: [.paneControl], pid: 4242, generation: 1, connection: 9, sourceRoot: nil,
      window: nil, pane: nil, snapshot: folder.appendingPathComponent("snapshot"))

    host.controllerRuns[9] = run

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(window.rows, [.policy(policy), .run(run)])

    let detail = ControllersWindowController.describe(.run(run))

    XCTAssertTrue(detail.contains("process 4242"), detail)
    XCTAssertTrue(detail.contains("Trusted version"), detail)
    XCTAssertTrue(detail.contains("Read the clipboard, asks each time"), detail)

    try await bounded("the revoke is done") { await window.revoke(.run(run)) }

    XCTAssertTrue(host.isRevoked(9))
    XCTAssertEqual(window.rows, [.policy(policy)])
    XCTAssertEqual(store.read().policies, [policy])
  }

  /// Catches a script file's approval that is missing from the window, listed as a controller's, or
  /// left in its file by Revoke. Revoke also ends the live run that approval admitted, and leaves
  /// the controller approvals as they were.
  func testTheWindowListsFileApprovalsAsTheirOwnRowsAndRevokeRemovesThem() async throws {
    let trust = folder.appendingPathComponent("trust")
    let packages = ControllerTrustStore(directory: trust)
    let files = packages
    let packagePolicy = ControllerPolicy(
      selector: .version(
        controllerID: Self.identity.controllerID, version: Self.identity.version),
      name: "Package", scopes: [.paneControl], approved: "2026-11-11T10:00:00Z")
    let selector = ControllerSelector.fileVersion(version: String(repeating: "7", count: 64))
    let filePolicy = ControllerPolicy(
      selector: selector, name: "Tidy", scopes: [.paneControl, .clipboardRead],
      approved: "2026-11-11T10:00:00Z")

    try packages.update { _ in [packagePolicy, filePolicy] }

    host.controllerRuns[9] = ControllerRun(
      identity: ControllerIdentity(
        controllerID: "tidy.janet", version: String(repeating: "7", count: 64),
        keyFingerprint: nil, artifact: .file),
      name: "Tidy", entryKind: .janet, entryPath: "tidy.janet",
      scopes: [.paneControl, .clipboardRead], approval: .remembered(selector),
      standing: [.paneControl, .clipboardRead], pid: 4242, generation: 1, connection: 9,
      sourceRoot: nil, window: nil, pane: nil, snapshot: folder.appendingPathComponent("snap"))

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(window.rows.count, 3)
    XCTAssertTrue(window.rows.contains(.policy(packagePolicy)))
    XCTAssertTrue(window.rows.contains(.policy(filePolicy)))

    let detail = ControllersWindowController.describe(.policy(filePolicy))

    XCTAssertTrue(detail.contains("Trusted version of a script file"), detail)
    XCTAssertTrue(detail.contains("Version: \(String(repeating: "7", count: 64))"), detail)
    XCTAssertEqual(ControllersWindowController.subjectText(filePolicy), "Tidy (script file)")
    XCTAssertEqual(
      ControllersWindowController.selectorText(selector), "File version 7777777777777777\u{2026}")

    try await bounded("the revoke is done") { await window.revoke(.policy(filePolicy)) }

    XCTAssertEqual(files.read().policies, [packagePolicy])
    XCTAssertTrue(host.isRevoked(9), "Revoke left the run the approval admitted")
    XCTAssertEqual(window.rows.filter { if case .policy = $0 { true } else { false } }.count, 1)
  }

  /// Catches a file's review that is titled as a controller's.
  func testAFilesReviewIsTitledAsAScriptFile() {
    let review = ControllerReview(
      id: 2, name: "Tidy",
      identity: ControllerIdentity(
        controllerID: "tidy.janet", version: String(repeating: "1", count: 64), keyFingerprint: nil,
        artifact: .file),
      requested: [.paneControl], added: [.paneControl], revises: nil, canRemember: true,
      notice: nil, waiting: [(1, 100)])
    let text = ControllerReviewText.summary(review)

    XCTAssertTrue(text.hasPrefix("Script file: Tidy (tidy.janet)"), text)
    XCTAssertTrue(text.contains("Unsigned: only this exact version can be trusted."), text)
    XCTAssertEqual(
      ControllerReviewText.offered(for: review),
      [.allowOnce, .allowForSession, .trustVersion, .deny])
  }

  /// Catches an undeclared file's review that leaves out an `--allow` capability or the way to make
  /// the script trustable, lets a name reorder the text the user reads, or describes a run as
  /// broader than its choice.
  func testTheUndeclaredReviewListsTheAllowedCapabilitiesAndTheWayToTrust() {
    let review = UndeclaredReview(
      id: 1, name: "tidy\u{202E}.janet", capabilities: ["fs-read", "net-connect"], connection: 4,
      pid: 100)
    let text = ControllerReviewText.summary(review)

    XCTAssertTrue(text.hasPrefix("Undeclared script file: tidy\\u{202E}.janet"), text)
    XCTAssertFalse(text.contains("\u{202E}"), text)
    XCTAssertTrue(text.contains("--allow fs-read\n  --allow net-connect"), text)
    XCTAssertTrue(text.contains("(declare-permissions ...)"), text)
    XCTAssertTrue(text.contains("this run only"), text)

    let bare = ControllerReviewText.summary(
      UndeclaredReview(id: 2, name: "a.janet", capabilities: [], connection: 5, pid: 101))

    XCTAssertTrue(bare.contains("no --allow capabilities"), bare)
    XCTAssertFalse(ControllerReviewText.undeclaredChoices.contains("Trust"))

    let everything = ControllerReviewText.summary(
      UndeclaredRun(
        connection: 4, name: "tidy.janet", pid: 100, capabilities: [], choice: .allowEverything))
    let asking = ControllerReviewText.summary(
      UndeclaredRun(
        connection: 4, name: "tidy.janet", pid: 100, capabilities: [], choice: .askEachUse))

    XCTAssertTrue(everything.contains("without asking"), everything)
    XCTAssertTrue(everything.contains("host launch"), everything)
    XCTAssertTrue(asking.contains("clipboard calls ask"), asking)
    XCTAssertFalse(asking.contains("without asking"), asking)
  }

  /// Catches a window that keeps its selection by index when the chosen row goes. The next row
  /// then takes its place, and Revoke ends a run the user did not choose. The selection goes
  /// with its row.
  func testRevokeNeverActsOnARowTheUserDidNotChoose() async throws {
    for connection in [9, 10] as [UInt64] {
      host.controllerRuns[connection] = ControllerRun(
        identity: Self.identity, name: "Synthetic \(connection)", entryKind: .janet,
        entryPath: "main.janet", scopes: [.paneControl], approval: .session,
        standing: [.paneControl], pid: pid_t(4200 + connection), generation: 1,
        connection: connection, sourceRoot: nil, window: nil, pane: nil,
        snapshot: folder.appendingPathComponent("snapshot-\(connection)"))
    }

    let window = ControllersWindowController(scriptHost: host)

    addTeardownBlock { @MainActor in window.close() }

    try await bounded("the window reads the policies") { await window.settle() }

    let content = try XCTUnwrap(window.window?.contentView)

    guard let table = content.firstDescendant(identifier: "controllers-table") as? NSTableView,
      let revoke = content.firstDescendant(identifier: "controllers-revoke") as? NSButton
    else { return XCTFail("the window has no table or no Revoke button") }

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    host.controllerRuns[9] = nil
    window.refresh()
    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(table.selectedRow, -1, "the selection moved to a row the user did not choose")

    revoke.performClick(nil)

    // Revoke starts a task on the main actor, which runs at the next turn.
    for _ in 0..<5 { await Task.yield() }

    try await bounded("the window settles") { await window.settle() }

    XCTAssertFalse(host.isRevoked(10), "Revoke ended a run the user did not choose")
  }

  /// Catches a window that hides entries this build cannot read, or says who wrote them. A line
  /// under the list gives the count, says this build cannot read them and they do not apply, and
  /// says a newer uniterm may read them. A damaged entry reads the same as a newer one, so the line
  /// never claims a newer version wrote them.
  func testTheWindowCountsKeptEntriesWithoutSayingWhoWroteThem() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let kept = ControllerKeptEntry(
      bytes: Array(
        #"{"approved": "2026-11-11T10:00:00Z", "artifact": "driver", "name": "Later", "scopes": [], "selector": {"kind": "version", "version": "x"}}"#
          .utf8))
    let readable = ControllerPolicy(
      selector: .version(controllerID: Self.identity.controllerID, version: Self.identity.version),
      name: "Synthetic", scopes: [.paneControl], approved: "2026-11-11T10:00:00Z")

    try FileManager.default.createDirectory(
      at: store.directory, withIntermediateDirectories: true)
    try ControllerPolicyFile.encode([readable], kept: [kept, kept]).write(to: store.fileURL)

    let window = ControllersWindowController(scriptHost: host)

    addTeardownBlock { @MainActor in window.close() }

    try await bounded("the window reads the policies") { await window.settle() }

    let content = try XCTUnwrap(window.window?.contentView)
    let line = try XCTUnwrap(
      content.firstDescendant(identifier: "controllers-unreadable") as? NSTextField)

    XCTAssertFalse(line.isHidden)
    XCTAssertTrue(line.stringValue.contains("2 approvals"), line.stringValue)
    XCTAssertTrue(line.stringValue.contains("cannot read"), line.stringValue)
    XCTAssertTrue(line.stringValue.contains("do not apply here"), line.stringValue)
    XCTAssertTrue(line.stringValue.contains("A newer uniterm may read them"), line.stringValue)
    XCTAssertFalse(line.stringValue.lowercased().contains("wrote"), line.stringValue)
    XCTAssertEqual(window.rows, [.policy(readable)], "a kept entry got a row")
    XCTAssertEqual(ControllersWindowController.unreadableText(0), "")
    XCTAssertTrue(ControllersWindowController.unreadableText(1).contains("1 approval"))
    XCTAssertTrue(ControllersWindowController.unreadableText(1).contains("may read it"))
  }

  /// Catches the reapproval notice lost when a refresh overtakes the read that carried it. The
  /// store shows that notice once, so the read that replaces the cancelled one finds none. It
  /// cannot prove the order of the two reads, so it holds only where the first read wins the lock.
  func testARefreshThatOvertakesTheReadWithTheReapprovalNoticeStillShowsIt() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))

    try FileManager.default.createDirectory(
      at: store.directory, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: store.directory.appendingPathComponent("files.json"))

    let window = ControllersWindowController(scriptHost: host)

    addTeardownBlock { @MainActor in window.close() }

    await Task.yield()

    window.refresh()

    try await bounded("the window reads the policies") { await window.settle() }

    let content = try XCTUnwrap(window.window?.contentView)
    let line = try XCTUnwrap(
      content.firstDescendant(identifier: "controllers-notice") as? NSTextField)

    XCTAssertTrue(line.stringValue.contains("approved again once"), line.stringValue)
  }

  /// Catches two entries for one selector that fold into one row, or a selection that jumps from
  /// one to the other. Both show, each keeps the selection when the list refreshes, the detail says
  /// Revoke removes both, and Revoke does.
  func testTwoEntriesForOneSelectorBothShowAndSelectionKeepsItsRow() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let selector = ControllerSelector.version(
      controllerID: Self.identity.controllerID, version: Self.identity.version)
    let first = ControllerPolicy(
      selector: selector, name: "Synthetic", scopes: [.paneControl],
      approved: "2026-11-11T10:00:00Z")
    let second = ControllerPolicy(
      selector: selector, name: "Synthetic", scopes: [.clipboardRead],
      approved: "2026-11-12T10:00:00Z")

    try store.update { _ in [first, second] }

    let window = ControllersWindowController(scriptHost: host)

    addTeardownBlock { @MainActor in window.close() }

    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(window.rows, [.policy(first), .policy(second)])

    let content = try XCTUnwrap(window.window?.contentView)
    let table = try XCTUnwrap(
      content.firstDescendant(identifier: "controllers-table") as? NSTableView)

    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    window.refresh()
    try await bounded("the window reads the policies") { await window.settle() }

    XCTAssertEqual(table.selectedRow, 1, "the selection moved off the row the user chose")

    let detail = ControllersWindowController.describe(.policy(second), sharing: 2)

    XCTAssertTrue(detail.contains("2 approvals in the list name this selector"), detail)
    XCTAssertTrue(detail.contains("Revoke removes all 2"), detail)

    try await bounded("the revoke is done") { await window.revoke(.policy(second)) }

    XCTAssertEqual(window.rows, [])
    XCTAssertEqual(store.read().policies, [])
  }

  /// Catches a prompt that offers no replacement, or one that hides what it replaces. It names each
  /// older approval, says a live run of a replaced version ends, and offers to keep both.
  func testTheReviewNamesWhatTrustingAVersionReplaces() throws {
    let older = (1...2).map { index in
      ControllerPolicy(
        selector: .version(
          controllerID: Self.identity.controllerID,
          version: String(repeating: String(index), count: 64)),
        name: "Older\(index)", scopes: [.paneControl], approved: "2026-11-0\(index)T10:00:00Z",
        versionOf: Self.identity.controllerID)
    }
    let review = ControllerReview(
      id: 5, name: "Synthetic", identity: Self.identity, requested: [.paneControl],
      added: [.paneControl], revises: nil, canRemember: true, notice: nil, waiting: [(1, 100)],
      versionOf: Self.identity.controllerID, older: older)
    let text = ControllerReviewText.summary(review)

    XCTAssertTrue(text.contains("replaces 2 older approvals of dev.uniterm.fixture.window"), text)
    XCTAssertTrue(text.contains("Older1, version 111111111111, approved 2026-11-01"), text)
    XCTAssertTrue(text.contains("Older2, version 222222222222, approved 2026-11-02"), text)
    XCTAssertTrue(text.contains("A live run of a replaced version ends"), text)
    XCTAssertTrue(text.contains("keep them"), text)
    XCTAssertEqual(
      ControllerReviewText.offered(for: review),
      [
        .allowOnce, .allowForSession, .trustVersion, .trustVersionKeepingOlder, .trustIdentity,
        .deny,
      ])
    XCTAssertTrue(ControllerReviewText.choices(for: review).contains("a live run of one ends"))

    let alone = ControllerReview(
      id: 6, name: "Synthetic", identity: Self.identity, requested: [.paneControl],
      added: [.paneControl], revises: nil, canRemember: true, notice: nil, waiting: [(1, 100)])

    XCTAssertFalse(ControllerReviewText.summary(alone).contains("replaces"))
    XCTAssertFalse(ControllerReviewText.offered(for: alone).contains(.trustVersionKeepingOlder))

    let locked = ControllerReview(
      id: 7, name: "Synthetic", identity: Self.identity, requested: [.paneControl],
      added: [.paneControl], revises: nil, canRemember: false, notice: nil, waiting: [(1, 100)],
      versionOf: Self.identity.controllerID, older: older)

    XCTAssertFalse(ControllerReviewText.summary(locked).contains("replaces"))
  }

  /// Catches a window that lists a remembered folder without what the user needs to judge it. Each
  /// folder is listed under its policy with the protected places it lies in or names, and a record
  /// this build does not know is called out, since that folder asks again.
  func testAPolicyListsEachRememberedFolderWithItsProtectedPlaces() {
    let policy = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "cd", count: 32)), name: "Presenter",
      scopes: [
        .paneControl, .inputFolder(NSHomeDirectory() + "/Documents/talks"),
        .inputFolder("/Users/synthetic/slides", recorded: ["documents", "future-thing"]),
      ], approved: "2026-12-01T10:00:00Z")
    let detail = ControllersWindowController.describe(.policy(policy))

    XCTAssertTrue(
      detail.contains("from \(NSHomeDirectory())/Documents/talks or a folder inside it"), detail)
    XCTAssertTrue(detail.contains("Lies in or names: Documents"), detail)
    XCTAssertTrue(detail.contains("from /Users/synthetic/slides or a folder inside it"), detail)
    XCTAssertTrue(
      detail.contains("does not know: future-thing. It asks again for this folder."), detail)
  }

  /// Catches a window that names fewer protected places than the grant subtracts when the home
  /// folder is reached through a link. The window passes the resolved list into the detail.
  func testTheWindowNamesPlacesUnderAResolvedHome() {
    let policy = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "cd", count: 32)), name: "Presenter",
      scopes: [.inputFolder("/Volumes/Data/me/Documents/talks", recorded: [])],
      approved: "2026-12-01T10:00:00Z")
    let plain = ControllersWindowController.describe(.policy(policy))
    let resolved = ControllersWindowController.describe(
      .policy(policy), protected: ProtectedLocations(home: "/Volumes/Data/me"))

    XCTAssertFalse(plain.contains("Lies in or names: Documents"), plain)
    XCTAssertTrue(resolved.contains("Lies in or names: Documents"), resolved)
  }

  /// Catches an entry with many remembered folders growing the window past the screen, which put
  /// Revoke where no pointer reached it. With the window ordered in and a 60 folder row selected,
  /// the frame stays inside the visible frame, Revoke sits inside the content, the list keeps
  /// its height, and the detail scrolls. It cannot prove the placement on a screen of another size.
  func testALongDetailScrollsAndKeepsRevokeInsideTheWindow() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let policy = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "5", count: 64)), name: "Presenter",
      scopes: Set((0..<60).map { .inputFolder("/Users/synthetic/folder-\($0)") }),
      approved: "2026-12-01T10:00:00Z")

    try store.update { _ in [policy] }

    let controller = ControllersWindowController(scriptHost: host)
    let window = try XCTUnwrap(controller.window)

    addTeardownBlock { @MainActor in controller.close() }

    try await bounded("the window reads the policies") { await controller.settle() }

    let content = try XCTUnwrap(window.contentView)

    guard let table = content.firstDescendant(identifier: "controllers-table") as? NSTableView,
      let revoke = content.firstDescendant(identifier: "controllers-revoke") as? NSButton,
      let detail = content.firstDescendant(identifier: "controllers-detail") as? NSTextField
    else { return XCTFail("the window lacks its table, detail, or Revoke button") }

    window.alphaValue = 0
    window.orderFront(nil)

    defer { window.orderOut(nil) }

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    content.layoutSubtreeIfNeeded()

    let visible = try XCTUnwrap((window.screen ?? NSScreen.main)?.visibleFrame)

    XCTAssertGreaterThan(detail.stringValue.split(separator: "\n").count, 60)
    XCTAssertTrue(
      visible.contains(window.frame), "the window \(window.frame) leaves the screen \(visible)")

    let frame = revoke.convert(revoke.bounds, to: content)

    XCTAssertTrue(content.bounds.contains(frame), "Revoke sits outside the window: \(frame)")
    XCTAssertNotNil(detail.enclosingScrollView, "the detail does not scroll")

    let list = try XCTUnwrap(table.enclosingScrollView).frame.height

    XCTAssertGreaterThanOrEqual(list, 100, "the list was squeezed to \(list) points")
  }

  /// Catches a driver entry and a controller entry of one program shown as one, or a revoke that
  /// removes both. The two are grouped by ID and key, the detail names the other role and says
  /// Revoke removes this one only, and a version entry groups with nothing.
  func testADriverAndAControllerEntryOfOneProgramAreGroupedAndRevokedApart() async throws {
    let store = try XCTUnwrap(host.controllerSettings?.trust)
    let key = try XCTUnwrap(Self.identity.keyFingerprint)
    let controller = ControllerPolicy(
      selector: .identity(controllerID: Self.identity.controllerID, keyFingerprint: key),
      name: "Synthetic", scopes: [.paneControl], approved: "2026-12-05T10:00:00Z")
    let driver = ControllerPolicy(
      selector: .driverIdentity(driverID: Self.identity.controllerID, keyFingerprint: key),
      name: "Synthetic", scopes: [.clipboardWrite], approved: "2026-12-05T10:00:00Z")
    let version = ControllerPolicy(
      selector: .driverVersion(driverID: Self.identity.controllerID, version: "ab"),
      name: "Synthetic", scopes: [.clipboardWrite], approved: "2026-12-05T10:00:00Z")

    try store.update { _ in [controller, driver, version] }

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads the policies") { await window.settle() }

    let rows = window.rows
    let order = rows.compactMap { row -> ControllerSelector? in
      if case .policy(let policy) = row { return policy.selector }

      return nil
    }
    let driverAt = try XCTUnwrap(order.firstIndex(of: driver.selector))
    let controllerAt = try XCTUnwrap(order.firstIndex(of: controller.selector))

    XCTAssertEqual(abs(driverAt - controllerAt), 1, "the two roles of one program sit together")
    XCTAssertEqual(
      ControllersWindowController.subjectText(controller, sibling: true),
      "Synthetic (dev.uniterm.fixture.window, controller)")
    XCTAssertEqual(
      ControllersWindowController.subjectText(driver),
      "Synthetic (dev.uniterm.fixture.window, driver)")
    XCTAssertEqual(
      ControllersWindowController.subjectText(controller),
      "Synthetic (dev.uniterm.fixture.window)", "an entry with no sibling names no role")
    XCTAssertEqual(
      ControllersWindowController.siblings(of: driver, in: rows), [controller])
    XCTAssertEqual(
      ControllersWindowController.siblings(of: controller, in: rows), [driver])
    XCTAssertEqual(ControllersWindowController.siblings(of: version, in: rows), [])

    let detail = ControllersWindowController.describe(.policy(driver), siblings: [controller])

    XCTAssertTrue(detail.contains("Revoke removes this one only"), detail)
    XCTAssertTrue(detail.contains("controller approval"), detail)

    try await bounded("the revoke is done") { await window.revoke(.policy(driver)) }

    XCTAssertTrue(window.rows.contains(.policy(controller)), "the controller entry stays")
    XCTAssertFalse(window.rows.contains(.policy(driver)))
  }

  /// Catches a binding row that hides its command or signing key, a change that touches another
  /// binding of the same ID, a removal that takes a neighbor, and a bad path that is saved. Each
  /// binding is listed with its own command and key. Changing or removing one leaves the others
  /// with the same ID as they were.
  func testEachInterpreterBindingShowsItsKeyAndChangesAlone() async throws {
    let store = try XCTUnwrap(host.controllerSettings?.interpreterBindings)
    let id = "dev.example.script"
    let fingerprint = String(repeating: "ab", count: 32)
    let unsigned = InterpreterBinding(
      key: InterpreterBindingKey(packageID: id, command: "python3", keyFingerprint: nil),
      path: "/usr/bin/python3")
    let signed = InterpreterBinding(
      key: InterpreterBindingKey(packageID: id, command: "python3", keyFingerprint: fingerprint),
      path: "/opt/homebrew/bin/python3")
    let node = InterpreterBinding(
      key: InterpreterBindingKey(packageID: id, command: "node", keyFingerprint: nil),
      path: "/usr/local/bin/node")

    for binding in [unsigned, signed, node] { try store.bind(binding) }

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads the bindings") { await window.settle() }

    let listed = window.rows.compactMap { row -> InterpreterBinding? in
      if case .binding(let binding) = row { return binding }

      return nil
    }

    XCTAssertEqual(Set(listed), [unsigned, signed, node])
    XCTAssertEqual(
      ControllersWindowController.bindingKeyText(signed.key),
      "Command python3, key \(fingerprint.prefix(16))\u{2026}")
    XCTAssertEqual(
      ControllersWindowController.bindingKeyText(unsigned.key), "Command python3, unsigned")

    let detail = ControllersWindowController.describe(.binding(signed))

    XCTAssertTrue(detail.contains("Signing key: \(fingerprint)"), detail)
    XCTAssertTrue(detail.contains("/opt/homebrew/bin/python3"), detail)

    let refused = await window.changeBinding(signed, to: "python3")

    XCTAssertNotNil(refused, "a relative path was saved")

    let failure = await window.changeBinding(signed, to: "/new/python3")

    XCTAssertNil(failure)
    XCTAssertEqual(
      Set(
        store.read().bindings.map { "\($0.key.command)|\($0.key.keyFingerprint ?? "-")|\($0.path)" }
      ),
      [
        "python3|-|/usr/bin/python3", "python3|\(fingerprint)|/new/python3",
        "node|-|/usr/local/bin/node",
      ])

    try await bounded("the removal is done") { await window.revoke(.binding(unsigned)) }

    XCTAssertEqual(Set(store.read().bindings.map(\.path)), ["/new/python3", "/usr/local/bin/node"])
  }

  /// Catches a table that drops one kind of row when it shows both, a revoke of a driver approval
  /// that takes the interpreter binding with it, and a heading that leaves driver approvals out.
  /// The approval and the binding of one package list together, revoking the approval leaves the
  /// binding, and the heading names the driver approvals.
  func testADriverApprovalAndItsInterpreterBindingListTogetherAndRevokeApart() async throws {
    let trust = try XCTUnwrap(host.controllerSettings?.trust)
    let bindings = try XCTUnwrap(host.controllerSettings?.interpreterBindings)
    let id = "dev.example.script"
    let driver = ControllerPolicy(
      selector: .driverVersion(driverID: id, version: String(repeating: "ab", count: 32)),
      name: "Script driver", scopes: [.clipboardWrite], approved: "2026-12-05T10:00:00Z",
      versionOf: id)
    let binding = InterpreterBinding(
      key: InterpreterBindingKey(packageID: id, command: "python3", keyFingerprint: nil),
      path: "/usr/bin/python3")

    try trust.update { _ in [driver] }
    try bindings.bind(binding)

    let window = ControllersWindowController(scriptHost: host)

    try await bounded("the window reads both") { await window.settle() }

    XCTAssertTrue(window.rows.contains(.policy(driver)), "the approval is listed")
    XCTAssertTrue(window.rows.contains(.binding(binding)), "the binding is listed")

    func labels(in view: NSView) -> [String] {
      view.subviews.flatMap { subview -> [String] in
        let own = (subview as? NSTextField)?.stringValue
        return (own.map { [$0] } ?? []) + labels(in: subview)
      }
    }

    let heading = labels(in: try XCTUnwrap(window.window?.contentView))
      .first { $0.hasPrefix("Remembered") }

    XCTAssertTrue(try XCTUnwrap(heading).contains("driver approvals"), heading ?? "")

    try await bounded("the revoke is done") { await window.revoke(.policy(driver)) }

    XCTAssertFalse(window.rows.contains(.policy(driver)))
    XCTAssertTrue(window.rows.contains(.binding(binding)), "the binding stays")
    XCTAssertEqual(bindings.read().bindings, [binding])
    XCTAssertEqual(trust.read().policies, [])
  }

  /// Catches a detail that names a written path as though it were checked, and a folder that is
  /// never looked up again once it could not be.
  func testAFolderThatCannotBeCheckedIsSaidSoAndLookedUpAgain() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let target = folder.appendingPathComponent("target", isDirectory: true)
    let link = folder.appendingPathComponent("link")

    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    let policy = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "5", count: 64)), name: "Presenter",
      scopes: [.pathRead(try ReadScope(approved: [link.path]))],
      approved: "2026-12-01T10:00:00Z")
    let folders = SwitchedFolders()

    try store.update { _ in [policy] }
    host.folderResolver = folders.resolving
    host.linkResolver = host.folderResolver
    folders.lose(link.path)

    let controller = ControllersWindowController(scriptHost: host)
    let content = try XCTUnwrap(controller.window?.contentView)

    addTeardownBlock { @MainActor in controller.close() }

    try await bounded("the window reads the policies") { await controller.settle() }

    guard let table = content.firstDescendant(identifier: "controllers-table") as? NSTableView,
      let detail = content.firstDescendant(identifier: "controllers-detail") as? NSTextField
    else { return XCTFail("the window lacks its table or detail") }

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    try await waitOrFail("the detail says the folder was not checked") {
      detail.stringValue.contains("could not be checked")
    }

    folders.find(link.path)
    controller.refresh()

    try await waitOrFail("the folder was looked up again") {
      !detail.stringValue.contains("could not be checked")
    }

    XCTAssertTrue(detail.stringValue.contains(link.path), detail.stringValue)
  }

  /// Catches a row that does not say where a folder that is a link leads, one that says so of a
  /// real folder, and one that keeps showing where the link led before it moved.
  func testAFolderThatIsALinkShowsWhereItLeadsNow() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let pointer = try XCTUnwrap(realpath(folder.path, nil))
    let base = String(cString: pointer)

    free(pointer)

    let link = base + "/shown"
    let plain = base + "/plain"

    for name in ["one", "two", "plain"] {
      try FileManager.default.createDirectory(
        atPath: base + "/" + name, withIntermediateDirectories: true)
    }

    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: base + "/one")
    try store.update { _ in
      [
        ControllerPolicy(
          selector: .fileVersion(version: String(repeating: "6", count: 64)), name: "Reader",
          scopes: [.pathRead(try! ReadScope(approved: [link, plain]))],
          approved: "2026-12-01T10:00:00Z")
      ]
    }
    host.folderResolver = diskFolders
    host.linkResolver = host.folderResolver

    let controller = ControllersWindowController(scriptHost: host)
    let content = try XCTUnwrap(controller.window?.contentView)

    addTeardownBlock { @MainActor in controller.close() }

    try await bounded("the window reads the policies") { await controller.settle() }

    guard let table = content.firstDescendant(identifier: "controllers-table") as? NSTableView,
      let detail = content.firstDescendant(identifier: "controllers-detail") as? NSTextField
    else { return XCTFail("the window lacks its table or detail") }

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    try await waitOrFail("the row says where the link leads") {
      detail.stringValue.contains("\(link) is a link to \(base)/one")
    }

    XCTAssertFalse(detail.stringValue.contains("\(plain) leads"), detail.stringValue)

    try FileManager.default.removeItem(atPath: link)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: base + "/two")
    controller.refresh()

    try await waitOrFail("the row follows the moved link") {
      detail.stringValue.contains("\(link) is a link to \(base)/two")
    }
  }

  /// Catches an input folder's row that does not say the folder was approved through a link.
  func testAnInputFolderThatIsALinkShowsWhereItLeadsNow() async throws {
    let store = ControllerTrustStore(directory: folder.appendingPathComponent("trust"))
    let pointer = try XCTUnwrap(realpath(folder.path, nil))
    let base = String(cString: pointer)

    free(pointer)

    let link = base + "/shown"

    try FileManager.default.createDirectory(
      atPath: base + "/one", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: base + "/one")
    try store.update { _ in
      [
        ControllerPolicy(
          selector: .fileVersion(version: String(repeating: "7", count: 64)), name: "Presenter",
          scopes: [.inputFolder(link, recorded: [])], approved: "2026-12-01T10:00:00Z")
      ]
    }
    host.folderResolver = diskFolders
    host.linkResolver = host.folderResolver

    let controller = ControllersWindowController(scriptHost: host)
    let content = try XCTUnwrap(controller.window?.contentView)

    addTeardownBlock { @MainActor in controller.close() }

    try await bounded("the window reads the policies") { await controller.settle() }

    guard let table = content.firstDescendant(identifier: "controllers-table") as? NSTableView,
      let detail = content.firstDescendant(identifier: "controllers-detail") as? NSTextField
    else { return XCTFail("the window lacks its table or detail") }

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    try await waitOrFail("the row says where the link leads") {
      detail.stringValue.contains("\(link) is a link to \(base)/one")
    }
  }

  /// Catches a row that names a protected place which only another row's folder leads into. The
  /// window looks every row's folders up into one table.
  func testAScopeNamesOnlyThePlacesItsOwnFoldersLeadInto() throws {
    let home = NSHomeDirectory()
    let scope = try ReadScope(directories: [home + "/notes"])

    let lines = ControllerReviewText.protectedLines(
      of: scope, resolved: [home + "/other": home + "/Documents/other"], indent: "")

    XCTAssertEqual(lines, [])
  }

  /// Catches a first review that does not say a folder is a link, so the user approves following
  /// it without knowing, and one that promises to follow it when nothing is saved.
  func testAFirstReviewSaysWhereALinkLeadsAndThatTrustKeepsFollowingIt() throws {
    let scope = try ReadScope(approved: ["/w/shown", "/w/plain", "/tmp/uniterm-pictures"])
    var reading = ControllerReview(
      id: 9, name: "Reader",
      identity: ControllerIdentity(
        controllerID: "dev.uniterm.fixture.reader", version: String(repeating: "2", count: 64),
        keyFingerprint: nil),
      requested: [.pathRead(scope)], added: [.pathRead(scope)], revises: nil, canRemember: true,
      notice: nil, waiting: [(1, 100)])

    reading.folders = [
      "/w/shown": .real(
        path: "/w/target", comparison: .exact, isFolder: true,
        links: [LinkPart(path: "/w/shown", target: "/w/target")]),
      "/w/plain": .real(path: "/w/plain", comparison: .exact, isFolder: true),
      "/tmp/uniterm-pictures": .real(
        path: "/private/tmp/uniterm-pictures", comparison: .exact, isFolder: true,
        links: [LinkPart(path: "/tmp", target: "/private/tmp")]),
    ]

    var text = ControllerReviewText.summary(reading)

    XCTAssertTrue(text.contains("/w/shown is a link to /w/target."), text)
    XCTAssertTrue(
      text.contains("The folder /tmp/uniterm-pictures leads through the system's /tmp link."), text)
    XCTAssertTrue(text.contains("If you trust this"), text)
    XCTAssertFalse(text.contains("/w/plain is"), text)
    XCTAssertFalse(text.contains("/private/tmp"), text)

    var once = ControllerReview(
      id: 10, name: "Reader", identity: reading.identity, requested: [.pathRead(scope)],
      added: [.pathRead(scope)], revises: nil, canRemember: false, notice: nil,
      waiting: [(1, 100)])

    once.folders = reading.folders
    text = ControllerReviewText.summary(once)

    XCTAssertTrue(text.contains("/w/target"), text)
    XCTAssertFalse(text.contains("If you trust this"), text)
  }

  /// Catches a reason that does not name a link standing in for the sentence that does, so trust
  /// records a link the user was never told of.
  func testAReasonThatNamesNoLinkLeavesTheSentenceThatDoes() throws {
    let scope = try ReadScope(approved: ["/w/shown/notes"])

    for reason in [
      FolderAskedAgain.unseen(path: "/w/shown", folder: "/w/shown/notes"),
      .homeUnchecked(folder: "/w/shown/notes", approved: "/w/shown"),
    ] {
      var review = ControllerReview(
        id: 11, name: "Reader",
        identity: ControllerIdentity(
          controllerID: "dev.uniterm.fixture.reader", version: String(repeating: "2", count: 64),
          keyFingerprint: nil),
        requested: [.pathRead(scope)], added: [.pathRead(scope)], revises: nil, canRemember: true,
        notice: nil, waiting: [(1, 100)])

      review.folders = [
        "/w/shown/notes": .real(
          path: "/w/target/notes", comparison: .exact, isFolder: true,
          links: [LinkPart(path: "/w/shown", target: "/w/target")])
      ]
      review.askedAgain = [reason]

      let text = ControllerReviewText.summary(review)

      XCTAssertTrue(
        text.contains("/w/shown, on the path of /w/shown/notes, is a link to /w/target."), text)
    }
  }

  /// Catches link lines, or many reasons, that push what trust means and what is asked for out of
  /// the sheet's view, since its buttons work without scrolling.
  func testLongNamesCannotPushWhatTrustMeansOutOfView() throws {
    let folders = (0..<8).map { "/w/" + String(repeating: "n", count: 200) + "-\($0)" }
    let scope = try ReadScope(approved: folders)
    var review = ControllerReview(
      id: 12, name: "Reader",
      identity: ControllerIdentity(
        controllerID: "dev.uniterm.fixture.reader", version: String(repeating: "2", count: 64),
        keyFingerprint: nil),
      requested: [.pathRead(scope)], added: [.pathRead(scope)], revises: nil, canRemember: true,
      notice: nil, waiting: [(1, 100)])

    for folder in folders {
      review.folders[folder] = .real(
        path: "/t", comparison: .exact, isFolder: true,
        links: [LinkPart(path: folder, target: "/t")])
    }

    review.askedAgain = folders.map {
      .linked(folder: $0, link: LinkPart(path: $0, target: "/t"), before: .real)
    }

    let lines = ControllerReviewText.summary(review).components(separatedBy: "\n")
    let keeps = try XCTUnwrap(lines.firstIndex { $0.contains("keeps following") })
    let asks = try XCTUnwrap(lines.firstIndex(of: "Asks for:"))

    XCTAssertLessThan(keeps, asks)
    XCTAssertLessThan(lines[..<keeps].joined().count, 600, lines[..<keeps].joined(separator: "\n"))

    // Every link is still said in full.
    for folder in folders {
      XCTAssertTrue(
        lines.contains("\(folder) is now a link to /t, so uniterm asks again."), folder)
    }
  }

  /// Catches the sentence about trust pointing at "that link" before any link is named.
  func testWhatTrustMeansPointsAtWhereTheLinksAreNamed() throws {
    func keeps(_ folders: [String], named: [String]) throws -> String? {
      var review = ControllerReview(
        id: 13, name: "Reader",
        identity: ControllerIdentity(
          controllerID: "dev.uniterm.fixture.reader", version: String(repeating: "2", count: 64),
          keyFingerprint: nil),
        requested: [.pathRead(try ReadScope(approved: folders))], added: [], revises: nil,
        canRemember: true, notice: nil, waiting: [(1, 100)])

      for folder in folders {
        review.folders[folder] = .real(
          path: "/t", comparison: .exact, isFolder: true,
          links: [LinkPart(path: folder, target: "/t")])
      }

      review.askedAgain = named.map {
        .linked(folder: $0, link: LinkPart(path: $0, target: "/t"), before: .real)
      }

      return ControllerReviewText.summary(review).components(separatedBy: "\n")
        .first { $0.hasPrefix("If you trust this") }
    }

    let start = "If you trust this, uniterm keeps following "

    XCTAssertEqual(
      try keeps(["/a"], named: []), start + "the link named below, wherever it leads later.")
    XCTAssertEqual(
      try keeps(["/a", "/b"], named: []),
      start + "the links named below, wherever they lead later.")
    XCTAssertEqual(try keeps(["/a"], named: ["/a"]), start + "that link wherever it leads later.")
    XCTAssertEqual(
      try keeps(["/a", "/b"], named: ["/a", "/b"]),
      start + "those links wherever they lead later.")
    XCTAssertEqual(
      try keeps(["/a", "/b"], named: ["/a"]),
      start + "the links this sheet names, wherever they lead later.")
  }

  /// Catches a review that asks again without saying why, one that calls a link new when the
  /// approval recorded nothing, and a path that fakes a line of the sheet.
  func testAReviewThatAsksAgainSaysWhy() {
    func linked(_ folder: String, _ path: String, _ target: String?) -> FolderAskedAgain {
      .linked(folder: folder, link: LinkPart(path: path, target: target), before: .real)
    }

    XCTAssertEqual(
      ControllerReviewText.askedAgainLines([
        .linked(
          folder: "/a/pics", link: LinkPart(path: "/a/pics", target: "/b"), before: .unrecorded)
      ]),
      ["/a/pics is a link to /b, so uniterm asks again."])

    XCTAssertEqual(
      ControllerReviewText.askedAgainLines([
        linked("/a/pics", "/a/pics", "/b"), linked("/a/pics", "/a", nil),
      ]),
      [
        "/a/pics is now a link to /b, so uniterm asks again.",
        "/a, on the path of /a/pics, is now a link to a folder that cannot be opened, so uniterm "
          + "asks again.",
      ])
    XCTAssertEqual(
      ControllerReviewText.askedAgainLines([.unrecorded]),
      [
        "uniterm asks again because your approval was saved before it recorded which folders "
          + "are links."
      ])

    let forged = ControllerReviewText.askedAgainLines([linked("/a", "/a", "/b\nAsks for:")])

    XCTAssertFalse(forged.joined().contains("\n"), forged.joined())
  }
}
