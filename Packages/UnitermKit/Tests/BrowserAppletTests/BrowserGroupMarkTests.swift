import AppletKit
import BrowserModel
import BrowserTestSupport
import StatusKit
import XCTest

@testable import BrowserApplet

/// The mark on a browser tab the owner of the pane's group opened. The mark records who opened the
/// tab and grants nothing. These prove which tabs carry it, that it outlives every change of
/// control, and how it is saved. They cannot prove that the host finds the group owner, which the
/// window's tests prove.
@MainActor
final class BrowserGroupMarkTests: XCTestCase {
  private let grant = AppletCaller(grant: "connection 1")
  private var turns: [@MainActor () -> Void] = []

  private lazy var dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }

  private func make() async throws -> BrowserHarness {
    try await BrowserHarness.make(hosting: .window)
  }

  private func open(_ harness: BrowserHarness, ownsGroup: Bool) throws -> BrowserTab {
    var result: Result<JSONValue, AppletCommandError>?

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: BrowserApplet.descriptionTypeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "open", arguments: .object(["url": .string("about:blank")])),
      to: harness.applet, authority: { nil },
      caller: {
        CommandCaller(
          identity: self.grant, permissions: [.browserNavigation, .browserRead],
          budget: ProgramBudgetSource(
            key: "test-\(self.grant.grant)", name: "test controller", window: nil, pane: nil),
          ownsPaneGroup: ownsGroup)
      },
      tab: nil, reply: { result = $0 })

    let bodies = turns
    turns = []
    for body in bodies { body() }

    guard case .object(let fields)? = try? result?.get(),
      case .string(let reference)? = fields["tab"],
      let id = AppletTabID(reply: reference),
      let tab = harness.applet.tabs.first(where: { $0.id == id })
    else {
      XCTFail("open answered \(String(describing: result))")
      throw AppletCommandError(.failed, "open answered no tab")
    }

    return tab
  }

  private func marks(_ applet: BrowserApplet) -> [Bool] {
    applet.tabs.map(\.record.openedByGroupOwner)
  }

  private func payloadKeys(_ description: AppletDescription) throws -> [[String]] {
    guard case .object(let fields) = description.payload, case .array(let tabs)? = fields["tabs"]
    else {
      XCTFail("the payload has no tab list")
      return []
    }

    return tabs.map {
      guard case .object(let tab) = $0 else { return [] }

      return tab.keys.sorted()
    }
  }

  /// Catches an open that marks a tab for a caller the host did not say owns the pane's group, and
  /// one by the group's owner that is left unmarked. A tab the user opens never takes the mark.
  func testOnlyAnOpenByTheGroupOwnerIsMarked() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let byOwner = try open(harness, ownsGroup: true)
    let byOther = try open(harness, ownsGroup: false)

    harness.applet.openTab()

    XCTAssertTrue(byOwner.record.openedByGroupOwner)
    XCTAssertFalse(byOther.record.openedByGroupOwner)
    XCTAssertEqual(marks(harness.applet), [false, true, false, false])
  }

  /// Catches a first tab that is not marked, including the one of a pane that starts disconnected,
  /// where the host never adopts the tab.
  func testTheFirstTabOfAPaneTheOwnerOpenedIsMarkedWithOrWithoutAdoption() async throws {
    let adopted = try await make()
    defer { adopted.stop() }

    adopted.applet.adoptFirstTab(for: grant)

    XCTAssertEqual(marks(adopted.applet), [true])

    let disconnected = try await make()
    defer { disconnected.stop() }

    disconnected.applet.markFirstTabOpenedByGroupOwner()

    XCTAssertEqual(marks(disconnected.applet), [true])
    XCTAssertNil(disconnected.applet.tabOwner(of: disconnected.tab.id))
  }

  /// Catches a pop-up a page's script opens that inherits its opener's mark.
  func testAPopUpAMarkedTabOpensIsNotMarked() async throws {
    let harness = try await BrowserHarness.make(
      hosting: .window,
      handler: { request in
        request.path == "/opener"
          ? .page(titled: "Opener") : .page(titled: "Popup")
      })
    defer { harness.stop() }

    harness.applet.markFirstTabOpenedByGroupOwner()

    let (opener, popup) = await openPopUp(in: harness)

    XCTAssertTrue(opener.record.openedByGroupOwner)
    XCTAssertFalse(popup.record.openedByGroupOwner)
  }

  /// Catches a mark that a change of control, a grant's end, or a navigation clears. Each ends the
  /// run's state or moves the page, and none changes who opened the tab.
  func testTheMarkSurvivesControlChangesTheGrantEndingAndNavigation() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.authorityDidChange(PaneAuthority(owners: [grant]))
    harness.applet.adoptFirstTab(for: grant)
    let opened = try open(harness, ownsGroup: true)

    for generation: UInt64 in 3...6 {
      harness.applet.controlDidChange(
        PaneControl(
          access: generation.isMultiple(of: 2) ? .disconnected : .remoteControlled,
          driver: .none, generation: generation))

      XCTAssertEqual(marks(harness.applet), [true, true], "generation \(generation)")
    }

    harness.applet.grantDidEnd(grant)

    XCTAssertEqual(marks(harness.applet), [true, true])
    XCTAssertNil(harness.applet.tabOwner(of: opened.id))

    await harness.load("/a", expecting: "ok")

    XCTAssertEqual(marks(harness.applet), [true, true], "a committed page rewrote the record")
  }

  /// Catches a closed-tab entry that keeps the mark, and a reopened tab that takes it back.
  func testAClosedAndReopenedTabIsNotMarked() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.markFirstTabOpenedByGroupOwner()
    let second = try open(harness, ownsGroup: true)
    let index = try XCTUnwrap(harness.applet.tabs.firstIndex { $0 === second })

    _ = await harness.applet.closeTab(at: index)

    let closed = try XCTUnwrap(
      harness.applet.describe().undoState?.value(as: BrowserDescription.UndoState.self)?
        .closedTabs.first)

    XCTAssertFalse(closed.tab.openedByGroupOwner)

    let stamp = try XCTUnwrap(harness.applet.closedTabStamps.first)
    _ = harness.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)

    XCTAssertEqual(marks(harness.applet), [true, false])
  }

  // MARK: Saved state

  /// Catches a pane with no marked tab that writes anything but today's version and bytes, and one
  /// with a marked tab that writes the base version, which an older build would read and drop.
  func testOnlyAPaneWithAMarkedTabWritesVersionTwoAndTheField() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let plain = harness.applet.savedDescription()

    XCTAssertEqual(plain.version, 1)
    XCTAssertEqual(try payloadKeys(plain), [[]])

    harness.applet.markFirstTabOpenedByGroupOwner()
    _ = try open(harness, ownsGroup: false)

    let marked = harness.applet.savedDescription()

    XCTAssertEqual(marked.version, 2)
    XCTAssertEqual(try payloadKeys(marked), [["openedByGroupOwner"], []])
    XCTAssertEqual(
      marked.payload,
      try JSONValue(
        encoding: BrowserDescription(
          tabs: [.init(openedByGroupOwner: true), .init()], selected: 1)))
  }

  /// Catches a mark that a save and a restore lose, and a pane saved before the mark that does not
  /// restore.
  func testTheMarkRestoresAndAFileSavedBeforeItRestoresWithNone() async throws {
    let source = try await make()
    defer { source.stop() }

    source.applet.markFirstTabOpenedByGroupOwner()
    _ = try open(source, ownsGroup: false)

    let restored = try BrowserApplet(
      restoring: source.applet.savedDescription(), dataStore: .nonPersistent(),
      services: .testing())

    XCTAssertEqual(marks(restored), [true, false])
    XCTAssertEqual(restored.savedDescription(), source.applet.savedDescription())
    restored.close()

    let older = AppletDescription(
      type: "browser", version: 1,
      payload: .object([
        "tabs": .array([.object(["url": .string("https://example.test/")]), .object([:])]),
        "selected": .number(0),
      ]))

    let early = try BrowserApplet(
      restoring: older, dataStore: .nonPersistent(), services: .testing())

    XCTAssertEqual(marks(early), [false, false])
    XCTAssertEqual(early.savedDescription().version, 1)
    early.close()
  }

  // MARK: Hand-back

  /// Catches a hand-back that gives an unmarked tab to the group's owner, or one that a change of
  /// control undoes for good. A marked tab is the owner's after the call, the user's tab is nobody's,
  /// and a new generation of control clears the owner until the host hands the tab back again.
  func testHandMarkedTabsGivesOnlyMarkedTabsAndAChangeClearsThemUntilGivenAgain() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let marked = try open(harness, ownsGroup: true)
    let other = try open(harness, ownsGroup: false)

    XCTAssertEqual(marks(harness.applet), [false, true, false])

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 7))

    XCTAssertNil(harness.applet.tabOwner(of: marked.id))
    XCTAssertNil(harness.applet.tabOwner(of: other.id))

    harness.applet.handMarkedTabs(to: grant)

    XCTAssertEqual(harness.applet.tabOwner(of: marked.id), grant)
    XCTAssertNil(harness.applet.tabOwner(of: other.id))
    XCTAssertNil(harness.applet.tabOwner(of: harness.applet.tabs[0].id))
  }

  /// Catches consent text that names the wrong tabs or the wrong command. A browser opens its own
  /// tabs with open, and names its marked tabs in tab order.
  func testAMarkedBrowserNamesItsMarkedTabsAndItsOpenCommand() async throws {
    let harness = try await make()
    defer { harness.stop() }

    XCTAssertEqual(harness.applet.markedTabTitles, [])
    XCTAssertEqual(harness.applet.tabOpenCommand, "open")

    let marked = try open(harness, ownsGroup: true)

    _ = try open(harness, ownsGroup: false)

    XCTAssertEqual(harness.applet.markedTabTitles, [BrowserApplet.title(of: marked)])
  }
}
