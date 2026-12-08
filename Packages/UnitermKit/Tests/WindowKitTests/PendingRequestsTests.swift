import AppKit
import AppletKit
import ControllerPackage
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import PaneModel
import Preferences
import ScriptHost
import ScriptWire
import SourceAccess
import StatusKit
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// A clock a test moves by hand.
@MainActor
final class LineClockBox {
  var now: TimeInterval

  init(_ now: TimeInterval) { self.now = now }
}

@MainActor
final class PendingRequestsTests: XCTestCase {
  fileprivate let testDefaults = TestDefaults(prefix: "uniterm-pending-requests-test")
  fileprivate var windows: WindowSet!
  private var indicator: PendingRequestsIndicator!

  override func setUp() async throws {
    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRestoredController: { identifier, restored in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, restoring: restored,
          restorers: .testing { _ in FakeApplet() }, directories: .testing(),
          makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      })

    _ = try windows.open()
    indicator = PendingRequestsIndicator(windows: windows, scriptHost: { nil })
  }

  override func tearDown() async throws {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    windows = nil
    indicator = nil
  }

  private var postedTexts: [String] {
    windows.activeController?.statusCenter.history.map(\.text) ?? []
  }

  fileprivate func ask(
    _ power: String, subject: String = "build.janet, PID 42", detail: String = ""
  ) {
    _ = windows.permissionRequests.ask(
      .init(requester: .terminal(window: 1, pane: 1), power: power), subject: subject,
      title: "Read the clipboard", detail: detail, sessionTitle: "Allow for This Run",
      answer: { _ in })
  }

  /// Catches a slot without a count, a count that includes a row's repeated operations, an arrival
  /// that posts nothing, and a refresh that posts the same row again. Each new row posts once.
  /// Asking again under the same row, or refreshing with nothing new, posts nothing.
  func testEachNewRowPostsOnceAndTheSlotCountsRows() throws {
    let clock = LineClockBox(100)
    windows.lineClock = { clock.now }

    ask("clipboard-read")
    indicator.refresh()

    XCTAssertEqual(windows.windowStates.label(of: .pendingPermissions), "1 request")
    XCTAssertEqual(
      postedTexts, ["Pending request: build.janet, PID 42 asks: Read the clipboard."])

    ask("clipboard-read")
    indicator.refresh()
    indicator.refresh()

    XCTAssertEqual(windows.windowStates.label(of: .pendingPermissions), "1 request")
    XCTAssertEqual(postedTexts.count, 1, "a repeated question posted again")

    clock.now += 31
    ask("clipboard-write")
    indicator.refresh()

    XCTAssertEqual(windows.windowStates.label(of: .pendingPermissions), "2 requests")
    XCTAssertEqual(postedTexts.count, 2)
  }

  /// Catches a program that asks in a loop and fills the bar with "Pending request" lines. Twelve
  /// distinct rows arrive within a few seconds. One line posts, the panel and the slot still count
  /// every row, and the next line, 30 seconds later, counts the ones it folded.
  func testALoopOfRequestsPostsOneLinePerIntervalAndTheSlotCountsEveryRow() throws {
    let clock = LineClockBox(100)
    windows.lineClock = { clock.now }

    for index in 0..<12 {
      ask("power-\(index)", subject: "loop.janet, PID 7")
      indicator.refresh()
      clock.now += 0.1
    }

    XCTAssertEqual(postedTexts.count, 1)
    XCTAssertEqual(windows.windowStates.label(of: .pendingPermissions), "12 requests")
    XCTAssertEqual(windows.permissionRequests.rows.count, 12)

    clock.now = 131
    ask("power-last", subject: "loop.janet, PID 7")
    indicator.refresh()

    XCTAssertEqual(postedTexts.count, 2)
    XCTAssertTrue(
      postedTexts[1].hasSuffix("11 earlier requests were folded into this."), postedTexts[1])
  }

  /// Catches a slot that stays once nothing waits, or that counts a denial. A denial is listed in
  /// the panel but asks nothing.
  func testTheSlotClearsWhenTheLastRowIsAnsweredAndADenialIsNotCounted() throws {
    ask("clipboard-read")
    indicator.refresh()

    let row = try XCTUnwrap(windows.permissionRequests.rows.first)
    windows.permissionRequests.decide(row.id, .deny)
    indicator.refresh()

    XCTAssertFalse(windows.permissionRequests.denials.isEmpty)
    XCTAssertNil(windows.windowStates.text(of: .pendingPermissions))
  }

  // MARK: Panel buttons

  private func makePanel() throws -> (panel: PendingRequestsWindowController, table: NSTableView) {
    let panel = PendingRequestsWindowController(scriptHost: nil, windows: windows)
    let content = try XCTUnwrap(panel.window?.contentView)

    content.layoutSubtreeIfNeeded()

    return (panel, try XCTUnwrap(content.firstDescendant(of: NSTableView.self)))
  }

  /// The titles of the panel's buttons that show, in the order they sit.
  fileprivate func shownButtons(_ panel: PendingRequestsWindowController) throws -> [String] {
    let content = try XCTUnwrap(panel.window?.contentView)

    return content.descendants(of: NSButton.self)
      .filter { !$0.isHiddenOrHasHiddenAncestor && $0.bezelStyle != .helpButton }
      .map(\.title)
  }

  private func detailText(_ panel: PendingRequestsWindowController) throws -> String {
    let content = try XCTUnwrap(panel.window?.contentView)
    let detail = content.descendants(of: NSTextField.self)
      .first { $0.accessibilityIdentifier() == "pending-requests-detail" }

    return try XCTUnwrap(detail).stringValue
  }

  /// Catches buttons that show for a row kind they cannot answer, or that show disabled with
  /// nothing selected. An empty panel and an unselected row show no button, and the detail says
  /// what to do. A question shows its own answers, and nothing else, every one of them live.
  func testThePanelShowsOnlyTheSelectedRowsButtons() throws {
    let (panel, table) = try makePanel()

    XCTAssertEqual(try shownButtons(panel), [])
    XCTAssertEqual(try detailText(panel), "Nothing waits for your answer.")

    ask("clipboard-read")

    XCTAssertEqual(try shownButtons(panel), [])
    XCTAssertEqual(try detailText(panel), "Select a request to answer it.")

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow Once", "Allow for This Run", "Deny"])

    let content = try XCTUnwrap(panel.window?.contentView)
    let shown = content.descendants(of: NSButton.self).filter { !$0.isHiddenOrHasHiddenAncestor }
    XCTAssertTrue(shown.allSatisfy(\.isEnabled), "a shown button is disabled")

    let row = try XCTUnwrap(windows.permissionRequests.rows.first)
    windows.permissionRequests.decide(row.id, .deny)
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Ask Again"])
  }

  /// Catches an adoption row that offers a choice that lasts for the run or the session, or one that
  /// cannot answer. The row offers Allow and Deny only, each answers the request, and the slot counts
  /// the row.
  func testAnAdoptionRowOffersAllowAndDenyOnly() throws {
    let (panel, table) = try makePanel()
    var decisions: [AdoptionRequests.Decision] = []
    let facts = ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: "p", version: String(repeating: "a", count: 64), keyFingerprint: nil,
        artifact: .file),
      name: "present")

    func file(_ connection: UInt64) {
      _ = windows.adoptionRequests.file(
        window: 1, group: NodeID(rawValue: 9), source: NodeID(rawValue: 1), connection: connection,
        selector: .fileVersion(version: String(repeating: "a", count: 64)), facts: facts
      ) { decisions.append($0) }
    }

    file(5)
    indicator.refresh()
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow", "Deny"])
    XCTAssertEqual(windows.windowStates.text(of: .pendingPermissions)?.hasPrefix("1 request"), true)

    let content = try XCTUnwrap(panel.window?.contentView)

    for title in ["Allow", "Deny"] {
      if title == "Deny" {
        file(6)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      }

      let button = try XCTUnwrap(
        content.descendants(of: NSButton.self).first {
          $0.title == title && !$0.isHiddenOrHasHiddenAncestor
        })

      button.performClick(nil)
    }

    XCTAssertEqual(decisions, [.allow, .deny])
    XCTAssertTrue(windows.adoptionRequests.requests.isEmpty)
  }

  /// Catches a request that waits past its window. A closed window withdraws every request filed
  /// against it, and the run is answered.
  func testAClosedWindowWithdrawsItsAdoptionRequests() throws {
    var decisions: [AdoptionRequests.Decision] = []
    let controller = try XCTUnwrap(windows.controllers.first)
    let facts = ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: "p", version: String(repeating: "a", count: 64), keyFingerprint: nil,
        artifact: .file),
      name: "present")

    _ = windows.adoptionRequests.file(
      window: controller.scriptWindowID, group: NodeID(rawValue: 9), source: NodeID(rawValue: 1),
      connection: 5, selector: .fileVersion(version: String(repeating: "a", count: 64)),
      facts: facts
    ) { decisions.append($0) }

    controller.window?.close()

    XCTAssertEqual(decisions, [.withdrawn])
  }

  /// Catches a package launch row that offers a trust choice the review does not hold, and one
  /// that hides a choice it does. Allow Once and Deny always show. Trust This Version and Trust
  /// This Identity show as the review offers them, and each answers the launch with its choice.
  func testAPackageLaunchRowShowsOnlyTheTrustChoicesItsReviewOffers() throws {
    let launch = try ExecLaunch(
      declaration: try ExecDeclaration(
        package: "/synthetic/driver", arguments: [], directory: nil, environmentKeys: []),
      environment: [:], home: "/h")
    let target = ExecLaunchAuthority.Target(window: 1, pane: NodeID(rawValue: 1))
    var answers: [ExecLaunchAuthority.Decision] = []

    func review(_ offers: [DriverTrustChoice]) -> DriverPackageReview {
      DriverPackageReview(
        name: "Synthetic", id: "dev.example.driver", version: "ab12", keyFingerprint: "cd34",
        source: "/synthetic/driver", entry: "bin/entry", powers: [], startFolder: nil,
        offers: offers)
    }

    let (panel, table) = try makePanel()

    windows.launchAuthority.request(
      launch, in: target, paneTitle: "Pane", review: review([.version, .identity])
    ) { decision, _ in answers.append(decision) }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(
      try shownButtons(panel), ["Allow Once", "Trust This Version", "Trust This Identity", "Deny"])

    let content = try XCTUnwrap(panel.window?.contentView)
    let identity = try XCTUnwrap(
      content.descendants(of: NSButton.self).first { $0.title == "Trust This Identity" })

    identity.performClick(nil)

    XCTAssertEqual(answers, [.trustIdentity])

    windows.launchAuthority.request(
      launch, in: target, paneTitle: "Pane", review: review([.version])
    ) { decision, _ in answers.append(decision) }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow Once", "Trust This Version", "Deny"])

    windows.launchAuthority.request(
      launch, in: target, paneTitle: "Pane", review: review([])
    ) { decision, _ in answers.append(decision) }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow Once", "Deny"])
  }

  /// Catches an interpreter field that shows on a launch with a bound interpreter, or hides on one
  /// with none, a field that does not hold the suggestion, and a button that answers with a path
  /// that is not usable. The field is pre-filled, Allow Once and the trust choices stay off until
  /// the text is a plain absolute path, the typed path travels with the answer, and a refresh that
  /// rebuilds the rows keeps what the user typed.
  func testAScriptDriverLaunchRowAsksForTheInterpreterAndKeepsWhatWasTyped() throws {
    let launch = try ExecLaunch(
      declaration: try ExecDeclaration(
        package: "/synthetic/driver", arguments: [], directory: nil, environmentKeys: []),
      environment: [:], home: "/h")
    let target = ExecLaunchAuthority.Target(window: 1, pane: NodeID(rawValue: 1))
    var answers: [(ExecLaunchAuthority.Decision, String?)] = []

    func review(bound: String?) -> DriverPackageReview {
      DriverPackageReview(
        name: "Synthetic", id: "dev.example.driver", version: "ab12", keyFingerprint: nil,
        source: "/synthetic/driver", entry: "main.py", powers: [], startFolder: nil,
        offers: [.version],
        interpreter: InterpreterReview(
          command: "python3", flags: ["-B"], bound: bound, suggested: "/usr/bin/python3",
          keeps: true, notice: nil))
    }

    let (panel, table) = try makePanel()
    let content = try XCTUnwrap(panel.window?.contentView)

    func field() throws -> NSTextField {
      try XCTUnwrap(
        content.descendants(of: NSTextField.self).first {
          $0.accessibilityIdentifier() == "pending-requests-interpreter-path"
        })
    }

    func button(_ title: String) throws -> NSButton {
      try XCTUnwrap(content.descendants(of: NSButton.self).first { $0.title == title })
    }

    windows.launchAuthority.request(
      launch, in: target, paneTitle: "Pane", review: review(bound: nil)
    ) { decision, picked in answers.append((decision, picked)) }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertFalse(try field().isHidden)
    XCTAssertEqual(try field().stringValue, "/usr/bin/python3")
    XCTAssertTrue(try button("Allow Once").isEnabled)

    try field().stringValue = "python3"
    panel.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: try field()))

    XCTAssertFalse(try button("Allow Once").isEnabled, "a relative path was offered")
    XCTAssertFalse(try button("Trust This Version").isEnabled)

    try field().stringValue = "/opt/homebrew/bin/python3"
    panel.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: try field()))

    windows.launchAuthority.onChange?()
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try field().stringValue, "/opt/homebrew/bin/python3", "a refresh lost the text")

    try button("Trust This Version").performClick(nil)

    XCTAssertEqual(answers.map(\.0), [.trustVersion])
    XCTAssertEqual(answers.map(\.1), ["/opt/homebrew/bin/python3"])

    windows.launchAuthority.request(
      launch, in: target, paneTitle: "Pane", review: review(bound: "/usr/bin/python3")
    ) { decision, picked in answers.append((decision, picked)) }
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertTrue(try field().isHidden, "a bound interpreter asked for a path")

    try button("Allow Once").performClick(nil)

    XCTAssertEqual(answers.last?.1, nil, "a bound path was swapped through the row")
  }

  /// Catches a declaration's row that offers Allow Once, which one declaration is not, or a denial
  /// of it that offers Ask Again, which would let a run ask twice. The row shows the run answer and
  /// Deny. Its denial shows no button, and the detail says it holds until the run ends.
  func testADeclarationRowOffersTheRunAnswerAndDenyAndItsDenialOffersNoAskAgain() throws {
    let (panel, table) = try makePanel()
    let key = PermissionRequests.Key(
      requester: .driver(window: 1, pane: 1, run: 1), power: "controller-commands")

    _ = windows.permissionRequests.ask(
      key, subject: "perl (driver 1, PID 42)", pid: 42, title: "Declare commands and keys",
      detail: "Rerun", sessionTitle: "Allow for This Run", offering: .runOnly, answer: { _ in })

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow for This Run", "Deny"])

    let row = try XCTUnwrap(windows.permissionRequests.rows.first)
    windows.permissionRequests.decide(row.id, .deny)
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    let detail = try detailText(panel)

    XCTAssertEqual(try shownButtons(panel), [])
    XCTAssertTrue(detail.contains("until this run ends"), detail)
  }

  /// Catches a read request's row that offers Allow Once, or that shows the driver's own words with
  /// no note that the grant leaves the driver's own reading alone. The row shows the run answer and
  /// Deny, and its detail carries the directory and the note.
  func testAReadRequestRowOffersTheRunAnswerAndDenyAndSaysWhatTheGrantGoverns() throws {
    let (panel, table) = try makePanel()
    let key = PermissionRequests.Key(
      requester: .driver(window: 1, pane: 1, run: 1), power: DriverReadText.power)
    let scope = try ReadScope(directories: ["/Volumes/photos"])

    _ = windows.permissionRequests.ask(
      key, subject: "perl (driver 1, PID 42)", pid: 42, title: DriverReadText.title,
      detail: DriverReadText.detail(driver: "perl (driver 1, PID 42)", scope: scope, resolved: [:]),
      sessionTitle: "Allow for This Run", offering: .runOnly, answer: { _ in })

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow for This Run", "Deny"])

    let detail = try detailText(panel)

    XCTAssertTrue(detail.contains("/Volumes/photos"), detail)
    XCTAssertTrue(detail.contains("does not limit what the driver itself can read"), detail)

    let row = try XCTUnwrap(windows.permissionRequests.rows.first)

    windows.permissionRequests.decide(row.id, .deny)
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), [])
  }
}

/// A helper that takes every peer for the bundle's command, so a raw peer can play it.
private struct AcceptingHelper: ControllerHelperIdentity {
  func refusal(forPeer token: AuditToken) -> String? { nil }
}

extension PendingRequestsTests {
  /// Catches a review that arrives above the chosen row moving the user's selection. Reviews list
  /// first, so one that arrives while the user has a question selected lands above it. The
  /// selection must stay on the question, with its own buttons, so no key answers a row the user
  /// did not choose.
  func testAReviewArrivingAboveTheSelectionLeavesTheSelectionOnItsRow() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let store = SettingsStore(defaults: testDefaults.defaults)

    store.set(.unsafe, for: .scriptFileMode)

    let center = StatusCenter()
    let host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) },
      controllers: ControllerSettings(
        runsRoot: directory.appendingPathComponent("runs"), helper: AcceptingHelper()),
      permissionRequests: windows.permissionRequests, settings: store)

    host.start()

    defer {
      host.stop()
      try? FileManager.default.removeItem(at: directory)
    }

    let panel = PendingRequestsWindowController(scriptHost: host, windows: windows)
    let content = try XCTUnwrap(panel.window?.contentView)

    content.layoutSubtreeIfNeeded()

    let table = try XCTUnwrap(content.firstDescendant(of: NSTableView.self))

    ask("clipboard-read")
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    XCTAssertEqual(try shownButtons(panel), ["Allow Once", "Allow for This Run", "Deny"])

    let socket = try UnixSocket.connect(path: host.instanceAddress)

    defer { socket.shutdownAndClose() }

    try socket.send(ScriptHelperMessage.hello(version: ScriptProtocol.version).frame())
    try socket.send(
      ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "arrives.janet")).frame())

    var waited = 0

    while host.undeclaredReviews.isEmpty, waited < 300 {
      try await Task.sleep(for: .milliseconds(50))
      waited += 1
    }

    XCTAssertEqual(host.undeclaredReviews.count, 1, "the review never arrived")

    // The window's slot counts what the panel lists, so a review it left out would never show.
    let counted = PendingRequestsIndicator(windows: windows, scriptHost: { host })

    XCTAssertTrue(
      counted.waitingItems().contains { $0.sentence.contains("arrives.janet") },
      "the pending slot does not count an undeclared review")
    XCTAssertEqual(table.numberOfRows, 2)
    XCTAssertEqual(table.selectedRow, 1, "the selection moved off the question")
    XCTAssertEqual(try shownButtons(panel), ["Allow Once", "Allow for This Run", "Deny"])
  }
}

extension NSView {
  fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
    subviews.flatMap { ($0 as? T).map { [$0] } ?? [] }
      + subviews.flatMap { $0.descendants(of: type) }
  }

  fileprivate func firstDescendant<T: NSView>(of type: T.Type) -> T? {
    descendants(of: type).first
  }
}

extension PendingRequestsTests {
  /// Catches a request that names many powers growing the panel past the screen, which put the
  /// Allow buttons where no pointer reached them. The detail is 60 lines. With the panel ordered in,
  /// it keeps its height, its Allow Once button sits inside its content, and the detail scrolls.
  func testALongRequestScrollsItsDetailAndKeepsTheButtonsInsideThePanel() throws {
    let detail = (0..<60).map { "power \($0): read and change what a page shows" }
      .joined(separator: "\n")

    ask("clipboard-read", detail: detail)

    let (panel, table) = try makePanel()
    let window = try XCTUnwrap(panel.window)

    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    window.alphaValue = 0
    window.orderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()

    defer { window.orderOut(nil) }

    XCTAssertLessThanOrEqual(window.frame.height, 420, "the panel grew to fit the detail")

    let content = try XCTUnwrap(window.contentView)
    let allow = try XCTUnwrap(
      content.descendants(of: NSButton.self).first { $0.title == "Allow Once" })
    let frame = allow.convert(allow.bounds, to: content)

    XCTAssertTrue(content.bounds.contains(frame), "Allow Once sits outside the panel: \(frame)")

    let label = try XCTUnwrap(
      content.descendants(of: NSTextField.self)
        .first { $0.accessibilityIdentifier() == "pending-requests-detail" })

    XCTAssertTrue(label.enclosingScrollView != nil, "the detail does not scroll")
  }

  /// The frame a panel may take on a screen: never taller than the visible area, and never
  /// outside it.
  func testAFrameIsFittedInsideTheVisibleFrame() {
    let visible = NSRect(x: 0, y: 56, width: 1000, height: 600)

    XCTAssertEqual(
      VisibleFrameFit.fitted(
        NSRect(x: 0, y: -568, width: 720, height: 1016), in: visible),
      NSRect(x: 0, y: 56, width: 720, height: 600))
    XCTAssertEqual(
      VisibleFrameFit.fitted(
        NSRect(x: 900, y: 400, width: 720, height: 360), in: visible),
      NSRect(x: 280, y: 296, width: 720, height: 360))
    XCTAssertEqual(
      VisibleFrameFit.fitted(
        NSRect(x: 100, y: 100, width: 720, height: 360), in: visible),
      NSRect(x: 100, y: 100, width: 720, height: 360))
  }
}
