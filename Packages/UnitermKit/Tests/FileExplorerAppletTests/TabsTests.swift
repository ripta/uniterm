import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The tabs of a pane: what a new, selected, closed, reopened, and restored tab holds, and what a
/// program's tab is. The folders are fakes. These cannot show how the tab bar looks, or that the
/// menu runs a command. `FileExplorerUITests` does.
@MainActor
final class TabsTests: XCTestCase {
  private var panes: [ExplorerPane] = []

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(
    _ folder: String = "/s", folders: FakeFolders, info: FakeInfo? = nil
  ) async -> ExplorerPane {
    let pane = ExplorerPane(
      folder, lister: folders.lister(settingApplies: false, info: info))
    panes.append(pane)
    await pane.open()

    return pane
  }

  private func tree() -> FakeFolders {
    FakeFolders([
      "/s": [.folder("alpha"), .folder("beta")] + (1...40).map { .file("file\($0)") },
      "/s/alpha": [.file("one")],
      "/s/beta": [],
      "/t/s": [.file("other")],
      "/synthetic/home": [.file("in-home")],
    ])
  }

  /// Opens a tab in the folder the selected tab shows, as New Tab does, and waits for it.
  @discardableResult
  private func newTab(_ pane: ExplorerPane) async throws -> AppletTabID {
    let id = try XCTUnwrap(pane.applet.openTab(startingIn: nil))
    await pane.applet.settle()

    return id
  }

  private func savedFolders(_ pane: ExplorerPane) throws -> [String] {
    try FileExplorerDescription.restore(pane.applet.describe()).folders
  }

  /// Catches a New Tab that lands anywhere but after the selected tab, starts elsewhere than its
  /// folder, takes its history, leaves the keyboard behind, or never reaches the saved layout.
  func testANewTabOpensAfterTheSelectedOneInItsFolder() async throws {
    let pane = await pane(folders: tree())
    let first = pane.tab.id
    pane.tab.enter(.folder("alpha"))
    await pane.applet.settle()
    let saved = pane.applet.savedStateRevision

    let second = try await newTab(pane)

    XCTAssertEqual(pane.applet.publishedTabs.all.map(\.id), [first, second])
    XCTAssertEqual(pane.applet.publishedTabs.selected, second)
    XCTAssertEqual(pane.applet.currentDirectory, "/s/alpha")
    XCTAssertEqual(pane.names, ["one"])
    XCTAssertFalse(pane.tab.canGoBack)
    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertEqual(try savedFolders(pane), ["/s/alpha", "/s/alpha"])
    XCTAssertNotEqual(pane.applet.savedStateRevision, saved)

    XCTAssertTrue(pane.applet.selectTab(id: first))
    let third = try await newTab(pane)
    XCTAssertEqual(pane.applet.publishedTabs.all.map(\.id), [first, third, second])
  }

  /// Catches a new tab whose folder is gone that stays there, as only a restored tab does.
  func testANewTabWhoseFolderIsGoneStartsInHome() async throws {
    let pane = await pane(folders: tree(), info: fakeInfo(exists: { $0 != "/s" }))

    try await newTab(pane)

    XCTAssertEqual(pane.applet.currentDirectory, "/synthetic/home")
    XCTAssertEqual(pane.names, ["in-home"])
  }

  /// Catches a tab that shows another's folder, pick, history, or scroll position after a switch,
  /// and a hidden tab that draws over the selected one.
  func testEachTabKeepsItsFolderPickHistoryAndPlace() async throws {
    let folders = tree()
    let pane = await pane(folders: folders)
    let first = pane.tab
    pane.pick("file7")
    pane.table.scrollRowToVisible(pane.view.listing.entries.count - 1)
    let place = pane.view.listing.scrollView.contentView.bounds.origin
    XCTAssertGreaterThan(place.y, 0)

    try await newTab(pane)
    pane.pick("alpha")
    pane.tab.enter(.folder("alpha"))
    await pane.applet.settle()

    XCTAssertTrue(pane.applet.selectTab(id: first.id))

    XCTAssertEqual(pane.applet.currentDirectory, "/s")
    XCTAssertEqual(pane.picked, ["file7"])
    XCTAssertFalse(pane.tab.canGoBack)
    XCTAssertEqual(pane.view.listing.scrollView.contentView.bounds.origin, place)
    XCTAssertTrue(pane.window.firstResponder === pane.table)

    // The hidden tab moves, and only its model changes.
    let second = pane.applet.tabs[1]
    second.goBack()
    await pane.applet.settle()

    XCTAssertEqual(pane.picked, ["file7"])
    XCTAssertTrue(pane.applet.selectTab(id: second.id))
    XCTAssertEqual(pane.picked, ["alpha"])
  }

  /// Catches a bar shown for one tab or hidden for two, and a host badge left over the bar that is
  /// the pane's top row.
  func testTheTabBarShowsFromTheSecondTabAndTakesTheBadge() async throws {
    let pane = await pane(folders: tree())
    let bar = pane.applet.container.tabBar
    pane.applet.hostBadgeReachDidChange(40)

    XCTAssertTrue(bar.isHidden)
    XCTAssertEqual(pane.view.pathBar.trailingReserve, 40)

    let second = try await newTab(pane)

    XCTAssertFalse(bar.isHidden)
    XCTAssertEqual(bar.trailingReserve, 40)
    XCTAssertEqual(pane.view.pathBar.trailingReserve, 0)

    let closed = await pane.applet.closeTabs(ids: [second])
    XCTAssertEqual(closed, .closed)

    XCTAssertTrue(bar.isHidden)
    XCTAssertEqual(pane.view.pathBar.trailingReserve, 40)
  }

  /// Catches titles that are not worked out again as a tab moves or closes, and a pane title that
  /// takes the longer form.
  func testTitlesShowMoreOfThePathWhileTwoFoldersShareAName() async throws {
    let pane = await pane(folders: tree())
    let second = try await newTab(pane)
    pane.tab.go(to: "/t/s")
    await pane.applet.settle()

    XCTAssertEqual(pane.titles, ["/s", "t/s"])
    XCTAssertEqual(pane.applet.title, "s")
    XCTAssertEqual(pane.applet.programTitle(of: second), "s")

    _ = await pane.applet.closeTabs(ids: [second])

    XCTAssertEqual(pane.titles, ["s"])
  }

  /// Catches a selection left on a closed tab or moved the wrong way, a close of every tab that
  /// the pane does itself, and a selection by number or step that goes astray.
  func testClosingAndSelectingTabs() async throws {
    let pane = await pane(folders: tree())
    var ids = [pane.tab.id]
    for _ in 1...3 { ids.append(try await newTab(pane)) }
    var selected: AppletTabID { pane.applet.publishedTabs.selected }

    pane.applet.selectTab(number: 2)
    XCTAssertEqual(selected, ids[1])
    pane.applet.step(by: -1)
    XCTAssertEqual(selected, ids[0])
    pane.applet.step(by: -1)
    XCTAssertEqual(selected, ids[3])
    pane.applet.selectTab(number: 9)
    XCTAssertEqual(selected, ids[3])
    XCTAssertEqual(pane.applet.tabCount, 4)

    pane.applet.selectTab(number: 2)
    let result = await pane.applet.closeCurrentTab()
    XCTAssertEqual(result, .closed)
    XCTAssertEqual(selected, ids[2])
    XCTAssertTrue(pane.window.firstResponder === pane.table)

    let all = await pane.applet.closeTabs(ids: ids)
    XCTAssertEqual(all, .nothingToClose)

    _ = await pane.applet.closeTabs(ids: [ids[3]])
    XCTAssertEqual(selected, ids[2])

    _ = await pane.applet.closeTabs(ids: [ids[2]])
    XCTAssertEqual(selected, ids[0])

    let last = await pane.applet.closeCurrentTab()
    XCTAssertEqual(last, .nothingToClose)
    XCTAssertFalse(pane.applet.selectTab(id: ids[1]))
  }

  /// Catches a reopened tab that comes back elsewhere, under its old identity, with a changed
  /// folder, or not at all after the pane itself closes and reopens.
  func testAClosedTabReopensInItsFolderAndPlaceWithANewIdentity() async throws {
    let pane = await pane(folders: tree())
    let first = pane.tab.id
    pane.tab.enter(.folder("alpha"))
    await pane.applet.settle()
    let second = try await newTab(pane)
    pane.tab.go(to: "/s/beta")
    await pane.applet.settle()

    _ = await pane.applet.closeTabs(ids: [first])
    let stamp = try XCTUnwrap(pane.applet.closedTabStamps.first)

    XCTAssertEqual(try savedFolders(pane), ["/s/beta"])
    XCTAssertNil(pane.applet.savedDescription().undoState)

    let restored = try FileExplorerDescription.restore(pane.applet.describe())
    XCTAssertEqual(restored.closed.map(\.stamp), [stamp])

    guard case .noDirectory = pane.applet.beginReopen(stamp: stamp) else {
      return XCTFail("a reopen asked the window for a directory")
    }

    _ = pane.applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
    await pane.applet.settle()

    let reopened = pane.applet.publishedTabs.all.map(\.id)
    XCTAssertEqual(reopened.count, 2)
    XCTAssertNotEqual(reopened[0], first)
    XCTAssertEqual(reopened[1], second)
    XCTAssertEqual(pane.applet.publishedTabs.selected, reopened[0])
    XCTAssertEqual(pane.applet.currentDirectory, "/s/alpha")
    XCTAssertEqual(pane.names, ["one"])
    XCTAssertEqual(pane.applet.closedTabStamps, [])
    XCTAssertFalse(pane.applet.selectTab(id: first))
  }

  /// Catches a reopened tab that falls back to home, or one not selected that takes the selection.
  func testAReopenedTabKeepsAFolderThatIsGone() async throws {
    let pane = await pane(folders: tree(), info: fakeInfo(exists: { $0 != "/s/alpha" }))
    let first = pane.tab.id
    let second = try await newTab(pane)
    pane.tab.go(to: "/s/alpha")
    await pane.applet.settle()
    _ = await pane.applet.closeTabs(ids: [second])

    _ = pane.applet.reopenTab(
      stamp: try XCTUnwrap(pane.applet.closedTabStamps.first), startingIn: .none, select: false)
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.publishedTabs.selected, first)
    XCTAssertEqual(pane.applet.tabs[1].folder.path, "/s/alpha")
    XCTAssertEqual(pane.applet.tabs[1].listing?.state, .failed(ENOENT))
  }

  /// Catches a closed tab's listing that still waits for a slot and starts after the close.
  func testAClosedTabsWaitingListingNeverStarts() async throws {
    let parked = ParkedRead()
    defer { parked.release() }

    let listed = Mutex<[String]>([])
    let lister = FolderLister(
      read: { path, _, report in
        listed.withLock { $0.append(path) }
        parked.park()
        report(.opened(realPath: path))
        return 0
      }, maximumInFlight: 1)
    let pane = ExplorerPane("/s", lister: lister)
    panes.append(pane)
    pane.applet.start(origin: .user)
    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    let second = try XCTUnwrap(
      pane.applet.openTab(startingIn: .testing("/waiting"), for: nil, byGroupOwner: false))
    _ = await pane.applet.closeTabs(ids: [second])
    parked.release()
    await pane.applet.settle()

    XCTAssertEqual(listed.withLock { $0 }, ["/s"])
  }

  /// Catches a restore that lists only the selected tab, so the others have no real path for a read
  /// scope.
  func testARestoredPaneListsEveryTab() async throws {
    let listed = Mutex<[String]>([])
    let lister = FolderLister(
      read: { path, _, report in
        listed.withLock { $0.append(path) }
        report(.opened(realPath: path))
        return 0
      }, maximumInFlight: 1)
    let applet = FileExplorerApplet(
      restoring: .init(
        trees: ["/a", "/b", "/c"].map { FileExplorerDescription.tree(folder: $0) }, selected: 1,
        folders: ["/a", "/b", "/c"]),
      home: testHome, lister: lister)

    XCTAssertEqual(applet.currentDirectory, "/b")
    XCTAssertEqual(listed.withLock { $0 }, [])

    applet.start(origin: .restore)
    await applet.settle()

    XCTAssertEqual(listed.withLock { Set($0) }, ["/a", "/b", "/c"])
    XCTAssertEqual(
      applet.publishedTabs.all.map { applet.userFileSource(of: $0.id) }, ["/a", "/b", "/c"])
    applet.close()
  }

  /// A restored pane of `/a`, `/b`, and `/c`, with `selected` the tab that shows.
  private func restored(_ lister: FolderLister, selected: Int) -> FileExplorerApplet {
    let paths = ["/a", "/b", "/c"]

    return FileExplorerApplet(
      restoring: .init(
        trees: paths.map { FileExplorerDescription.tree(folder: $0) }, selected: selected,
        folders: paths),
      home: testHome, lister: lister)
  }

  /// Catches a restored pane whose selected tab's check waits behind the hidden ones, and a newly
  /// selected tab whose check keeps its place behind those that wait.
  func testTheSelectedTabsFolderIsCheckedFirst() async {
    for (selected, chosen, first) in [(1, nil, "/b"), (0, 2, "/c")] {
      // A check of the test's own holds the only place until every tab's check waits behind it.
      let parked = DirectoryGate(parking: { $0 == "/blocker" })
      defer { parked.openAll() }

      let checked = Mutex<[String]>([])
      let looking = SplitLooking(
        checks: FakeLookups(
          list: { _, _, _ in 0 },
          info: { path, _ in
            checked.withLock { $0.append(path) }
            _ = parked.check(path)
            return .success(FakeLookups.folder(path))
          }), checkPlaces: 1)
      let lister = FolderLister(looking: looking)
      let blocker = Task { await lister.check("/blocker", place: FolderCheckPlace(first: false)) }
      await looking.asked(checks: 1)

      let applet = restored(lister, selected: selected)
      defer { applet.close() }

      applet.start(origin: .restore)
      await looking.asked(checks: 4)

      if let chosen {
        XCTAssertTrue(applet.selectTab(id: applet.publishedTabs.all[chosen].id))
      }

      parked.openAll()
      await applet.settle()
      _ = await blocker.value

      XCTAssertEqual(checked.withLock { Array($0.prefix(2)) }, ["/blocker", first])
    }
  }

  /// Catches a restored pane whose selected tab's listing waits behind the hidden ones, and a newly
  /// selected tab whose listing keeps its place behind those that wait.
  func testTheSelectedTabsFolderIsListedFirst() async {
    for (selected, chosen, first) in [(1, nil, "/b"), (0, 2, "/c")] {
      let parked = ParkedRead()
      defer { parked.release() }

      // Checks have places of their own, so every one answers while a read holds the only place a
      // listing has.
      let read = parked.read(parking: { $0 == "/blocker" })
      let looking = SplitLooking(
        lists: FakeLookups(list: { path, isCancelled, report in
          read(path, isCancelled) { event in
            if case .opened(let realPath) = event { report(.opened(realPath: realPath)) }
          }
        }), listPlaces: 1)
      let lister = FolderLister(looking: looking)
      let blocker = lister.list("/blocker")
      let isParked = await parked.waitUntilParked()
      XCTAssertTrue(isParked)

      let applet = restored(lister, selected: selected)
      defer { applet.close() }

      applet.start(origin: .restore)
      await looking.asked(lists: 4)

      if let chosen {
        XCTAssertTrue(applet.selectTab(id: applet.publishedTabs.all[chosen].id))
      }

      parked.release()
      await applet.settle()
      for await _ in blocker.snapshots {}

      XCTAssertEqual(Array(parked.calls.prefix(2)), ["/blocker", first])
    }
  }

  /// Catches a program's tab that the program does not own, that keeps its owner past a change of
  /// control or the grant's end, one the user's own New Tab hands to a program, and a mark that
  /// does not bring the tab back to the group's owner.
  func testAProgramsTabIsItsOwnUntilTheControlChanges() async throws {
    let pane = await pane(folders: tree())
    let caller = AppletCaller(grant: "connection 1")
    pane.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 1))
    let users = pane.tab.id

    let opened = try XCTUnwrap(
      pane.applet.openTab(startingIn: nil, for: caller, byGroupOwner: true))
    let own = try await newTab(pane)

    XCTAssertEqual(pane.applet.tabOwner(of: opened), caller)
    XCTAssertNil(pane.applet.tabOwner(of: own))
    XCTAssertNil(pane.applet.tabOwner(of: users))
    XCTAssertEqual(pane.applet.markedTabTitles.count, 1)

    pane.applet.controlDidChange(PaneControl(access: .disconnected, driver: .none, generation: 2))
    XCTAssertNil(pane.applet.tabOwner(of: opened))

    pane.applet.handMarkedTabs(to: caller)
    XCTAssertEqual(pane.applet.tabOwner(of: opened), caller)
    XCTAssertNil(pane.applet.tabOwner(of: own))

    pane.applet.grantDidEnd(caller)
    XCTAssertNil(pane.applet.tabOwner(of: opened))
  }

  /// Catches a program's tab that pulls the keyboard from another pane, and one that drops the
  /// keyboard its own pane held.
  func testAProgramsTabTakesTheKeyboardOnlyWhenThePaneHeldIt() async throws {
    let pane = await pane(folders: tree())
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    let other = NSTextView(frame: NSRect(x: 0, y: 300, width: 500, height: 100))
    let caller = AppletCaller(grant: "connection 1")

    pane.window.contentView = content
    content.addSubview(pane.applet.view)
    content.addSubview(other)
    XCTAssertTrue(pane.window.makeFirstResponder(pane.table))

    _ = pane.applet.openTab(startingIn: nil, for: caller, byGroupOwner: false)
    await pane.applet.settle()

    XCTAssertTrue(pane.window.firstResponder === pane.applet.explorer.listing.tableView)

    XCTAssertTrue(pane.window.makeFirstResponder(other))
    _ = pane.applet.openTab(startingIn: nil, for: caller, byGroupOwner: false)
    await pane.applet.settle()

    XCTAssertTrue(pane.window.firstResponder === other)
  }

  /// Catches many folders opened with no question, a question that opens some before the answer,
  /// and an answer of no that opens anything.
  func testManyFoldersAskFirst() async throws {
    let names = (1...11).map { "d\($0)" }
    let folders = FakeFolders(["/s": names.map { .folder($0) } + [.file("f")]])
    let pane = await pane(folders: folders)

    for answer in [false, true] {
      pane.host.answer = answer
      pane.table.selectAll(nil)
      try await pane.pressReturn()

      XCTAssertEqual(pane.applet.publishedTabs.count, answer ? 12 : 1)
    }

    XCTAssertEqual(pane.host.confirmations.map(\.title), ["Open 12 items?", "Open 12 items?"])
    XCTAssertEqual(
      pane.host.openedFiles, [URL(fileURLWithPath: "/s/f", isDirectory: false)])
    XCTAssertNotNil(pane.host.confirmLifetimes.first ?? nil)
  }

  /// Catches a question that outlives its pane, and a closed pane that opens what was asked about.
  func testClosingThePaneEndsTheFolderQuestion() async throws {
    let names = (1...11).map { "d\($0)" }
    let folders = FakeFolders(["/s": names.map { .folder($0) } + [.file("f")]])
    let pane = await pane(folders: folders)
    pane.host.holdsQuestions = true
    var questions = pane.host.questions.stream.makeAsyncIterator()

    pane.table.selectAll(nil)
    try pane.press("\r", keyCode: 36)
    await questions.next()
    XCTAssertNotNil(pane.host.pendingAnswer)

    pane.applet.close()

    XCTAssertNil(pane.host.pendingAnswer, "the question still shows")
    pane.host.pendingAnswer?.resume(returning: true)
    pane.host.pendingAnswer = nil
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.publishedTabs.count, 1)
    XCTAssertEqual(pane.host.openedFiles, [])
  }

  /// Catches a confirmed pick that is dropped, or opened in the wrong place, because its tab closed
  /// while the question showed. The question is the pane's, so closing a tab does not withdraw it,
  /// and the folders open after the tab selected at the answer.
  func testAFolderQuestionAnsweredAfterItsTabClosedStillOpens() async throws {
    let names = (1...11).map { "d\($0)" }
    let folders = FakeFolders(["/s": names.map { .folder($0) } + [.file("f")]])
    let pane = await pane(folders: folders)
    let first = pane.tab.id
    let source = try await newTab(pane)
    let last = try await newTab(pane)
    XCTAssertTrue(pane.applet.selectTab(id: source))
    await pane.applet.settle()
    pane.host.holdsQuestions = true
    var questions = pane.host.questions.stream.makeAsyncIterator()

    pane.table.selectAll(nil)
    try pane.press("\r", keyCode: 36)
    await questions.next()

    let closed = await pane.applet.closeTabs(ids: [source])
    XCTAssertEqual(closed, .closed)
    XCTAssertTrue(pane.applet.selectTab(id: first))
    let answer = try XCTUnwrap(pane.host.pendingAnswer, "the question was withdrawn")
    pane.host.pendingAnswer = nil
    answer.resume(returning: true)
    await pane.applet.settle()

    let tabs = pane.applet.publishedTabs.all
    XCTAssertEqual(tabs.map(\.title), ["s"] + names + ["s"])
    XCTAssertEqual(tabs.first?.id, first)
    XCTAssertEqual(tabs.last?.id, last)
    XCTAssertEqual(pane.applet.publishedTabs.selected, tabs.dropFirst(names.count).first?.id)
    XCTAssertEqual(pane.host.openedFiles, [URL(fileURLWithPath: "/s/f", isDirectory: false)])
  }

  /// Catches a question that promises less than opens, and one that promises a file or a further
  /// question that may not come.
  func testTheQuestionSaysWhatOpens() {
    let ask = FileExplorerApplet.question
    XCTAssertEqual(ask(11, 0).title, "Open 11 folders?")
    XCTAssertEqual(ask(11, 0).detail, "11 folders open in new tabs.")
    XCTAssertEqual(ask(11, 1).title, "Open 12 items?")
    XCTAssertEqual(
      ask(11, 1).detail,
      "11 folders open in new tabs. uniterm then tries to open the file as usual.")
    XCTAssertEqual(ask(11, 11).title, "Open 11 folders?")
    XCTAssertEqual(
      ask(11, 11).detail,
      "11 folders open in new tabs. uniterm then tries to open the 11 files as usual.")
  }

  /// Catches tabs that are not offered the pane's menu, and a plus button that opens nothing.
  func testTheTabBarsButtonsReachThePane() async throws {
    let pane = await pane(folders: tree())
    try await newTab(pane)

    pane.applet.container.tabBar.onNew?()
    await pane.applet.settle()
    XCTAssertEqual(pane.applet.publishedTabs.count, 3)

    let first = pane.applet.publishedTabs.all[0].id
    pane.applet.container.tabBar.onSelect?(first)
    XCTAssertEqual(pane.applet.publishedTabs.selected, first)

    _ = pane.applet.container.tabBar.onMenu?(first)
    XCTAssertEqual(pane.host.menuRequests, [first])
  }
}

/// Checks and listings asked of pools of their own, so a test holds the places of one kind while
/// the other goes on. It tells when a pool holds what was asked.
private final class SplitLooking: FolderLooking {
  private let checks: LookupPool
  private let lists: LookupPool
  private let counts = Mutex<(checks: Int, lists: Int)>((0, 0))
  private let (changes, changed) = AsyncStream.makeStream(of: Void.self)

  init(
    checks: FakeLookups = FakeLookups(list: { _, _, _ in 0 }), checkPlaces: Int = 8,
    lists: FakeLookups = FakeLookups(list: { _, _, _ in 0 }), listPlaces: Int = 8
  ) {
    self.checks = LookupPool.fake(checks, calls: checkPlaces)
    self.lists = LookupPool.fake(lists, calls: listPlaces)
  }

  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    let isList = if case .list = lookup { true } else { false }
    let ticket = (isList ? lists : checks).look(
      up: lookup, for: asker, priority: priority, deliver: deliver)

    counts.withLock { if isList { $0.lists += 1 } else { $0.checks += 1 } }
    changed.yield()

    return ticket
  }

  func volume(of path: LookupPath) -> MountedVolume? { lists.volume(of: path) }

  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    lists.makeFolderWatch(deliver: deliver)
  }

  func settle() { lists.settle() }

  /// Returns once that many of each kind have been asked, or after ten seconds.
  func asked(checks: Int = 0, lists: Int = 0) async {
    let timeout = Task { [changed] in
      try await Task.sleep(for: .seconds(10))
      changed.finish()
    }
    defer { timeout.cancel() }

    var changes = changes.makeAsyncIterator()

    while counts.withLock({ $0.checks < checks || $0.lists < lists }) {
      guard await changes.next() != nil else { return XCTFail("the lookups were never asked") }
    }
  }
}
