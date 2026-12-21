import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface
@testable import WindowKit

/// The mark on a terminal tab the owner of the pane's group opened. The mark records who opened the
/// tab and grants nothing. These prove which tabs carry it, that it outlives every change of
/// control, and how it is saved. They cannot prove that the host finds the group owner, which the
/// window's tests prove.
@MainActor
final class TerminalGroupMarkTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  private let grant = AppletCaller(grant: "connection 1")
  private let directories = DirectoryResolver.testing(home: "/home-x")

  private func makeApplet(engine: FakeEngine = FakeEngine()) -> TerminalApplet {
    let host = RecordingHost()
    host.answer = true
    hosts.append(host)

    let applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")), directories: directories)
    applet.host = host
    applet.start(origin: .user)
    retained.append(applet)

    return applet
  }

  private func marks(_ applet: TerminalApplet) -> [Bool] {
    applet.tabs.map(\.openedByGroupOwner)
  }

  private func tabKeys(_ description: AppletDescription) -> [[String]] {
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

  /// Catches an open that marks a tab for a caller the host did not say owns the pane's group, one
  /// by the group's owner that is left unmarked, and a user's tab that takes the mark.
  func testOnlyAnOpenByTheGroupOwnerIsMarked() {
    let applet = makeApplet()

    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: true)
    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: false)
    applet.openTab(startingIn: .testing("/tmp"), for: nil, byGroupOwner: false)
    applet.openTab(startingIn: nil, for: grant, byGroupOwner: true)
    applet.openTab()

    XCTAssertEqual(marks(applet), [false, true, false, false, true, false])
  }

  /// Catches a first tab that is not marked, including the one of a pane that starts disconnected,
  /// where the host never adopts the tab.
  func testTheFirstTabOfAPaneTheOwnerOpenedIsMarkedWithOrWithoutAdoption() {
    let adopted = makeApplet()

    adopted.adoptFirstTab(for: grant)

    XCTAssertEqual(marks(adopted), [true])
    XCTAssertEqual(adopted.tabOwner(of: adopted.tabs[0].id), grant)

    let disconnected = makeApplet()

    disconnected.markFirstTabOpenedByGroupOwner()

    XCTAssertEqual(marks(disconnected), [true])
    XCTAssertNil(disconnected.tabOwner(of: disconnected.tabs[0].id))
  }

  /// Catches a mark that a change of control, a grant's end, a disconnect, or a driver's attach
  /// clears. Each ends the owners, and none changes who opened the tab.
  func testTheMarkSurvivesEveryChangeOfControlAndTheGrantEnding() {
    let applet = makeApplet()

    applet.adoptFirstTab(for: grant)
    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: true)

    let changes: [PaneControl] = [
      PaneControl(access: .remoteControlled, driver: .none, generation: 3),
      PaneControl(access: .disconnected, driver: .none, generation: 4),
      PaneControl(access: .remoteControlled, driver: .none, generation: 5),
      PaneControl(access: .remoteControlled, driver: .exec, generation: 6),
    ]

    for control in changes {
      applet.controlDidChange(control)

      XCTAssertEqual(marks(applet), [true, true], "generation \(control.generation)")
      XCTAssertNil(applet.tabOwner(of: applet.tabs[0].id))
    }

    applet.adoptFirstTab(for: grant)
    applet.grantDidEnd(grant)

    XCTAssertEqual(marks(applet), [true, true])
    XCTAssertNil(applet.tabOwner(of: applet.tabs[0].id))
  }

  /// Catches a closed-tab entry that keeps the mark, and a reopened tab that takes it back.
  func testAClosedAndReopenedTabIsNotMarked() async throws {
    let applet = makeApplet()

    applet.markFirstTabOpenedByGroupOwner()
    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: true)

    XCTAssertEqual(marks(applet), [true, true])

    let result = await applet.closeCurrentTab()

    XCTAssertEqual(result, .closed)

    let closed = try XCTUnwrap(TerminalDescription.closedTabs(in: applet.describe()).first)

    XCTAssertFalse(closed.tab.openedByGroupOwner)

    let reopened = await applet.reopenTab(stamp: closed.stamp, resolving: directories)

    XCTAssertEqual(reopened, .reopened(title: closed.title))
    XCTAssertEqual(marks(applet), [true, false])
  }

  // MARK: Saved state

  /// Catches a pane with no marked tab that writes anything but today's version and bytes, and one
  /// with a marked tab that writes the base version, which an older build would read and drop.
  func testOnlyAPaneWithAMarkedTabWritesVersionThreeAndTheField() throws {
    let applet = makeApplet()
    applet.openResolvedTab(in: "/tmp")

    let plain = applet.savedDescription()

    XCTAssertEqual(plain.version, 2)
    XCTAssertEqual(
      plain.payload,
      try JSONValue(
        encoding: TerminalDescription(
          mode: .shell,
          tabs: [
            .init(workingDirectory: "/tmp", startDirectory: "/tmp"),
            .init(workingDirectory: "/tmp", startDirectory: "/tmp"),
          ], selectedTab: 1)))

    applet.tabs[0].markOpenedByGroupOwner()

    let marked = applet.savedDescription()

    XCTAssertEqual(marked.version, 3)
    XCTAssertEqual(
      tabKeys(marked),
      [
        ["openedByGroupOwner", "startDirectory", "workingDirectory"],
        ["startDirectory", "workingDirectory"],
      ])
    XCTAssertEqual(applet.describe().version, 3)
    XCTAssertEqual(
      try TerminalDescription(mode: .shell, tabs: [.init(workingDirectory: nil)])
        .appletDescription().version, 2)
    XCTAssertEqual(
      try TerminalDescription(
        mode: .shell, tabs: [.init(workingDirectory: nil, openedByGroupOwner: true)]
      ).appletDescription().version, 3)
  }

  /// Catches a mark that a save and a restore lose, and a pane saved before the mark that does not
  /// restore.
  func testTheMarkRestoresAndAFileSavedBeforeItRestoresWithNone() throws {
    let source = makeApplet()

    source.openResolvedTab(in: "/tmp")
    source.tabs[1].markOpenedByGroupOwner()

    let restored = try TerminalApplet(
      engine: FakeEngine(), restoring: source.savedDescription(), directories: directories)
    retained.append(restored)

    XCTAssertEqual(marks(restored), [false, true])
    XCTAssertEqual(restored.savedDescription(), source.savedDescription())

    for version in [1, 2] {
      let older = AppletDescription(
        type: "terminal", version: version,
        payload: .object([
          "mode": .string("shell"),
          "tabs": .array([.object(["workingDirectory": .string("/tmp")])]),
          "selectedTab": .number(0),
        ]))

      let early = try TerminalApplet(
        engine: FakeEngine(), restoring: older, directories: directories)
      retained.append(early)

      XCTAssertEqual(marks(early), [false])
      XCTAssertEqual(early.savedDescription().version, 2)
    }
  }

  /// Catches a saved tab whose false mark is written as a key, which would change today's bytes.
  func testAFalseMarkIsLeftOutOfTheCodingAndATrueOneRoundTrips() throws {
    let plain = TerminalDescription.Tab(workingDirectory: "/a")
    let marked = TerminalDescription.Tab(workingDirectory: "/a", openedByGroupOwner: true)

    XCTAssertEqual(
      try JSONValue(encoding: plain), .object(["workingDirectory": .string("/a")]))
    XCTAssertEqual(
      try JSONValue(encoding: marked),
      .object(["workingDirectory": .string("/a"), "openedByGroupOwner": .bool(true)]))
    XCTAssertEqual(
      try JSONValue(encoding: marked).decoded(as: TerminalDescription.Tab.self), marked)
  }

  /// Catches a pane one version above the build's own that is restored, and so rewritten without
  /// the fields it does not know, instead of kept byte for byte. The build before the mark knew
  /// version 2 only, so its view of a version 3 pane is this build's view of version 4. This cannot
  /// prove the older build itself.
  func testAPaneOneVersionAboveTheBuildIsKeptByteForByte() {
    let newer = AppletDescription(
      type: TerminalDescription.typeID, version: TerminalDescription.currentVersion + 1,
      payload: .object([
        "mode": .string("shell"),
        "tabs": .array([.object(["openedByGroupOwner": .bool(true), "future": .number(7)])]),
        "selectedTab": .number(0),
      ]))

    let restorers = AppletRestorers([
      TerminalApplet.restoration(
        engine: FakeEngine(), directories: directories, scrollbackStore: nil)
    ])

    let result = PaneRestoration.applet(for: newer, prepared: nil, restorers: restorers)

    XCTAssertTrue(result.isPlaceholder)
    XCTAssertEqual(result.applet.describe(), newer)
  }

  // MARK: Hand-back

  /// Catches a hand-back that gives an unmarked tab to the group's owner, or one that a change of
  /// control undoes for good. A marked tab is the owner's after the call, the user's tab is nobody's,
  /// and a new generation of control clears the owner until the host hands the tab back again.
  func testHandMarkedTabsGivesOnlyMarkedTabsAndAChangeClearsThemUntilGivenAgain() {
    let applet = makeApplet()

    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: true)
    applet.openTab()

    let marked = applet.tabs[1].id
    let user = applet.tabs[2].id
    let first = applet.tabs[0].id

    XCTAssertEqual(marks(applet), [false, true, false])

    applet.handMarkedTabs(to: grant)

    XCTAssertEqual(applet.tabOwner(of: marked), grant)
    XCTAssertNil(applet.tabOwner(of: user))
    XCTAssertNil(applet.tabOwner(of: first))

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 7))

    XCTAssertNil(applet.tabOwner(of: marked))

    applet.handMarkedTabs(to: grant)

    XCTAssertEqual(applet.tabOwner(of: marked), grant)
    XCTAssertNil(applet.tabOwner(of: user))
  }

  /// Catches consent text that names the wrong tabs or the wrong command. A terminal names its
  /// marked tabs in tab order and opens its own with open-tab.
  func testAMarkedTerminalNamesItsMarkedTabsAndItsOpenCommand() {
    let applet = makeApplet()

    XCTAssertEqual(applet.markedTabTitles, [])
    XCTAssertEqual(applet.tabOpenCommand, "open-tab")

    applet.openTab(startingIn: .testing("/tmp"), for: grant, byGroupOwner: true)
    applet.openTab()

    XCTAssertEqual(applet.markedTabTitles, [applet.tabs[1].title])
  }
}
