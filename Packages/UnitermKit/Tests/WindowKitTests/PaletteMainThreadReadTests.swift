import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import PaneModel
import WebKit
import XCTest

@testable import BrowserApplet
@testable import WindowKit

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

/// What the main thread reads of a browser pane's tabs while the palette ranks. Each test counts the
/// entries a path makes anyone read, and asserts a count that does not grow with the tab count. The
/// worker ranks and the main thread sends, so a keystroke reads none.
@MainActor
final class PaletteMainThreadReadTests: XCTestCase {
  private var fixture: WindowFixture!
  private var browser: BrowserApplet!
  private var stepped: SteppedPaletteExecutor!
  private var wake: WakeScheduler!

  private var controller: MainWindowController { fixture.controller }
  private var palette: CommandPaletteView { controller.contentController.commandPalette }

  override func tearDown() async throws {
    fixture?.cleanUp()
    fixture = nil
    browser = nil
    stepped = nil
    wake = nil
  }

  private func makeBrowser(_ count: Int) throws -> BrowserApplet {
    let services = BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]))

    let tabs = (0..<count).map {
      BrowserDescription.Tab(url: "https://example.test/page/\($0)", title: "Tab title \($0)")
    }

    let description = try AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: JSONValue(encoding: BrowserDescription(tabs: tabs, selected: 0)))

    return try BrowserApplet(
      restoring: description, dataStore: WKWebsiteDataStore.nonPersistent(), services: services)
  }

  private func build(_ count: Int) throws {
    browser = try makeBrowser(count)

    let made = browser!

    stepped = SteppedPaletteExecutor()
    fixture = try WindowFixture(
      appletTypes: [BrowserApplet.typeDeclaration], firstApplet: { made },
      paletteExecutor: stepped.executor)
    wake = WakeScheduler()

    let wake = wake!

    controller.paletteWake = { delay, action in _ = wake.schedule(delay, action) }
    controller.palettePendingWake = { _, _ in }
    stepped.drain()
  }

  private func type(_ text: String) {
    palette.field.stringValue = text
    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  }

  private func reads(_ work: () -> Void) -> Int {
    let before = browser.store.entryReads

    work()

    return browser.store.entryReads - before
  }

  /// Catches a window that reads more than the tab a report names. The window's own share of a
  /// retitle is one entry at 10, 100, and 1,000 tabs. The applet's own refresh reads a few more, and
  /// that count steps up from 12 at 10 tabs to 16 at 100 and then stays flat. The step is the
  /// applet's, so it is not a read of the palette's.
  func testAReportCostsTheWindowOneEntryWhateverTheTabCount() throws {
    for count in [10, 100, 1_000] {
      try build(count)
      controller.showCommandPalette()
      stepped.drain()

      let target = browser.tabs[count / 2]

      _ = target.entry.update(title: "moved", markers: AppletMarkerSet())

      XCTAssertEqual(
        reads { controller.appletTabsDidChange(browser, change: .changed(target.id)) }, 1,
        "tabs=\(count)")

      fixture.cleanUp()
      browser.close()
    }
  }

  /// Catches a keystroke, a show, or a wake that walks the pane's tabs on the main thread. The
  /// reads that remain are a few lookups by ID, such as the selected tab a command's availability
  /// asks about. They must be the same at 100 tabs and at 1,000, and a handful at most. A walk would
  /// grow ten times over.
  func testShowingTypingAndTheWakeReadTheSameFewEntriesWhateverTheTabCount() throws {
    var shows: [Int] = []
    var keystrokes: [Int] = []
    var wakes: [Int] = []

    for count in [100, 1_000] {
      try build(count)

      shows.append(reads { controller.showCommandPalette() })
      stepped.drain()
      keystrokes.append(
        reads {
          type("tab")
          stepped.drain()
        })

      let target = browser.tabs[count / 2]

      _ = target.entry.update(title: "moved", markers: AppletMarkerSet())
      controller.appletTabsDidChange(browser, change: .changed(target.id))
      wakes.append(
        reads {
          wake.fire()
          stepped.drain()
        })

      XCTAssertLessThanOrEqual(palette.entries.count, palette.pageSize)
      fixture.cleanUp()
      browser.close()
    }

    XCTAssertEqual(shows[0], shows[1])
    XCTAssertEqual(keystrokes[0], keystrokes[1])
    XCTAssertEqual(wakes[0], wakes[1])
    XCTAssertLessThanOrEqual(shows[1], 16)
    XCTAssertLessThanOrEqual(keystrokes[1], 16)
    XCTAssertLessThanOrEqual(wakes[1], 16)
  }

  /// Catches a go-to build that reads every tab of a pane its controller can act on. A controller
  /// owns three tabs of a browser pane in its group. Finding them reads those three entries at 10
  /// tabs, at 100, and at 1,000, and names them in the order the bar shows them. A walk would read
  /// every tab. This counts the pane's entries only. It cannot prove what a window's menu draws.
  func testFindingAControllersTabsReadsOnlyThoseTabsWhateverTheTabCount() throws {
    let owner = GroupOwner(connection: 7)
    let grant = AppletCaller(grant: owner.description)
    var found: [Int] = []

    for count in [10, 100, 1_000] {
      try build(count)

      let owned = try makeBrowser(count)

      let pane = try controller.paneArea.split(
        controller.focusedPane, .row, adding: owned, forSourceless: owner)

      controller.enableRemoteControl(pane)

      let mine = [owned.tabs[count - 1].id, owned.tabs[2].id, owned.tabs[count / 2].id]

      owned.setOwners(grant, for: mine)
      owned.refresh(.changed(Set(mine)))

      XCTAssertNotNil(owned.tabs[2].entry.markers[.authority], "the fixture marked no tab")

      let before = owned.store.entryReads
      let targets = controller.controlledTargets(of: owner)

      found.append(owned.store.entryReads - before)

      XCTAssertEqual(
        targets.map(\.tab), [owned.tabs[2].id, owned.tabs[count / 2].id, owned.tabs[count - 1].id],
        "tabs=\(count)")
      XCTAssertEqual(Set(targets.map(\.pane)), [pane], "tabs=\(count)")

      fixture.cleanUp()
      browser.close()
      owned.close()
    }

    XCTAssertEqual(found, [3, 3, 3], "the entries read at 10, 100, and 1,000 tabs")
  }

  /// Catches a tab menu that copies every tab to decide whether Close Other Tabs and Close Tabs to
  /// the Right are available. Both read the count and look up the selected tab, so the reads are the
  /// same at 100 tabs and at 1,000.
  func testTheTabMenuAvailabilityChecksCopyNoTabs() throws {
    var counts: [Int] = []

    for count in [100, 1_000] {
      try build(count)

      let pane = controller.focusedPane

      counts.append(
        reads {
          XCTAssertTrue(controller.canCloseOtherTabs(pane))
          XCTAssertTrue(controller.canCloseTabsToTheRight(pane))
        })
      fixture.cleanUp()
      browser.close()
    }

    XCTAssertEqual(counts[0], counts[1])
    XCTAssertLessThanOrEqual(counts[1], 8)
  }

  /// Catches a focus change, a split, or a divider step that walks the pane's tabs. Each reads the
  /// same few entries at 100 tabs and at 1,000, and sends the worker no tab message.
  func testFocusLayoutAndDividerChangesWalkNoTabs() throws {
    var focus: [Int] = []
    var split: [Int] = []
    var divider: [Int] = []

    for count in [100, 1_000] {
      try build(count)
      controller.showCommandPalette()
      stepped.drain()
      type("tab")
      stepped.drain()

      let browserPane = controller.focusedPane
      let before = controller.paletteWorker.probes

      split.append(
        reads {
          _ = controller.openPane(.terminalShell, axis: .row, from: browserPane)
          stepped.drain()
        })

      let other = try XCTUnwrap(controller.paneIDs.first { $0 != browserPane })

      focus.append(
        reads {
          controller.paneArea.focus(other, keyboard: false)
          controller.paneArea.focus(browserPane, keyboard: false)
          stepped.drain()
        })
      divider.append(
        reads {
          _ = try? controller.paneArea.moveDivider(between: browserPane, and: other, by: 20)
          stepped.drain()
        })

      let after = controller.paletteWorker.probes

      XCTAssertEqual(after.ranks, before.ranks, "none of the three ranks")
      XCTAssertEqual(after.neutralizations - before.neutralizations, 1, "only the new pane's tab")
      fixture.cleanUp()
      browser.close()
    }

    XCTAssertEqual(split[0], split[1])
    XCTAssertEqual(focus[0], focus[1])
    XCTAssertEqual(divider[0], divider[1])
    XCTAssertLessThanOrEqual(split[1], 64, "opening a pane starts an applet and binds it")
    XCTAssertLessThanOrEqual(focus[1], 16)
    XCTAssertLessThanOrEqual(divider[1], 16)
  }
}
