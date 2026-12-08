import AppKit
import XCTest

@testable import AppletKit

/// What the bar costs as the tab count grows. The tests count the work, so they hold on any
/// machine. They cannot say how long a pass takes, since the timing rows own that.
@MainActor
final class AppletTabBarWindowingTests: XCTestCase {
  private func store(_ count: Int) -> AppletTabStore {
    AppletTabStore(
      entries: (0..<count).map { AppletTabEntry(id: .make(), title: "Tab \($0)") }, selected: nil)
  }

  private func makeBar(_ store: AppletTabStore, width: CGFloat = 600) -> AppletTabBar {
    let bar = AppletTabBar(frame: NSRect(x: 0, y: 0, width: width, height: AppletTabBar.height))

    bar.update(list: AppletTabList(following: store), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    return bar
  }

  /// Catches a bar whose first update, or whose later layout, builds a view for every tab. The
  /// item count follows the visible range and never the tab count.
  func testTheItemsBuiltFollowTheVisibleRangeNotTheTabCount() {
    let smallStore = store(50)
    let largeStore = store(10_000)
    let small = makeBar(smallStore)
    let large = makeBar(largeStore)

    defer { withExtendedLifetime((smallStore, largeStore)) {} }

    XCTAssertEqual(large.counts.itemsCreated, small.counts.itemsCreated)
    XCTAssertLessThan(large.counts.itemsCreated, 40)
    XCTAssertEqual(
      large.boundPositions, Array(large.boundPositions.first!...large.boundPositions.last!))
  }

  /// Catches a scroll that builds an item for each step. The items bound for a new range come from
  /// the pool, so the count settles and further scrolling creates none.
  func testScrollingReusesTheItemsAlreadyBuilt() {
    let backing = store(10_000)
    let bar = makeBar(backing)
    let created = bar.counts.itemsCreated

    defer { withExtendedLifetime(backing) {} }

    for step in 1...50 { bar.scroll(by: CGFloat(step) * 40) }

    let settled = bar.counts.itemsCreated

    for step in 51...150 { bar.scroll(by: CGFloat(step) * 40) }

    XCTAssertEqual(bar.counts.itemsCreated, settled, "more scrolling built more items")
    XCTAssertLessThanOrEqual(settled, created + 8)

    let positions = bar.boundPositions

    XCTAssertEqual(positions, Array((positions.first ?? 0)...(positions.last ?? 0)), "a gap")

    let step = bar.frame(ofTab: 1).minX - bar.frame(ofTab: 0).minX
    let firstInView = Int(bar.scrollOffset / step)

    XCTAssertLessThanOrEqual(positions.first ?? 0, firstInView)
    XCTAssertGreaterThanOrEqual(positions.last ?? 0, firstInView)
    XCTAssertGreaterThan(bar.scrollOffset, 0)
    XCTAssertLessThan(bar.boundPositions.count, 40)
  }

  /// Catches an update whose work grows with the tab count. A repeat update binds the items in
  /// view and no others, so it costs the same for 50 tabs and for 5,000.
  func testARepeatUpdateBindsOnlyTheItemsInView() {
    var costs: [Int] = []

    for count in [50, 10_000] {
      let backing = store(count)
      let bar = makeBar(backing)
      let before = bar.counts

      bar.update(list: AppletTabList(following: backing), canOpenTab: true)
      bar.layoutSubtreeIfNeeded()

      XCTAssertEqual(bar.counts.itemsCreated, before.itemsCreated)

      costs.append(bar.counts.itemsBound - before.itemsBound)
      withExtendedLifetime(backing) {}
    }

    XCTAssertEqual(costs[0], costs[1])
  }

  /// Catches a theme change that restyles every tab. Only the items in view take the palette.
  func testAThemeChangeRestylesOnlyTheItemsInView() {
    let backing = store(10_000)
    let bar = makeBar(backing)
    let before = bar.counts.paletteApplies

    defer { withExtendedLifetime(backing) {} }

    bar.apply(.mocha)

    XCTAssertLessThanOrEqual(bar.counts.paletteApplies - before, bar.boundPositions.count + 4)
  }

  /// Catches a store insert that renumbers the tabs before it. Positions are written from the
  /// change point on, and an insert at the end writes none.
  func testAnInsertWritesPositionsFromTheChangePointOnly() {
    let backing = store(1_000)
    let before = backing.positionWrites

    backing.insert([AppletTabEntry(id: .make(), title: "end")], at: 1_000)

    XCTAssertEqual(backing.positionWrites - before, 1)

    backing.insert([AppletTabEntry(id: .make(), title: "near the end")], at: 990)

    XCTAssertLessThanOrEqual(backing.positionWrites - before, 1 + 12)
  }

  /// Catches a tab action that follows the position it was drawn at. An item reports the tab ID
  /// now in its place after a tab ahead of it closes.
  func testAnActionNamesTheTabNowInTheItemsPlace() throws {
    let backing = store(8)
    let bar = makeBar(backing)
    let survivor = backing.entries[3].id

    backing.remove(at: [1])
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    let item = try XCTUnwrap(bar.tabItem(at: 2))

    XCTAssertEqual(item.tabID, survivor)
  }

  /// Catches a close control that names the tab its item showed when it was built or last bound.
  /// An item reused after a tab was inserted before it closes the tab now in its place, by ID.
  func testAReusedItemsCloseNamesTheTabNowInItsPlaceAfterAnInsert() throws {
    let backing = store(4)
    let bar = makeBar(backing)
    let window = NSWindow(
      contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(bar)

    defer { withExtendedLifetime(backing) {} }

    let item = try XCTUnwrap(bar.tabItem(at: 2))
    let inserted = AppletTabEntry(id: .make(), title: "inserted")
    var closed: [AppletTabID] = []

    bar.onClose = { closed.append($0) }
    backing.insert([inserted], at: 2)
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    XCTAssertTrue(bar.tabItem(at: 2) === item, "the item did not stay in its place")

    let button = try XCTUnwrap(item.subviews.compactMap { $0 as? NSButton }.first)

    button.performClick(nil)

    XCTAssertEqual(closed, [inserted.id])
  }

  /// Catches a layout or scroll pass, after tabs closed and before the next update, that binds a
  /// position past the live count. The bar reads the live count at each pass.
  func testALayoutAfterARemovalBindsNoPositionPastTheCount() {
    let backing = store(200)
    let bar = makeBar(backing, width: 400)

    defer { withExtendedLifetime(backing) {} }

    bar.scroll(by: 10_000)
    backing.remove(at: Array(10..<190))
    bar.needsLayout = true
    bar.layoutSubtreeIfNeeded()
    bar.scroll(by: 500)

    XCTAssertTrue(bar.boundPositions.allSatisfy { $0 < backing.entries.count })
  }

  /// Catches a bar that keeps its applet alive. The bar's list follows the store weakly, so a
  /// released store leaves the bar with no tabs.
  func testTheBarsListDoesNotKeepItsStoreAlive() {
    var backing: AppletTabStore? = store(5)
    weak let watched = backing
    let list = AppletTabList(following: backing!)

    XCTAssertEqual(list.count, 5)

    backing = nil

    XCTAssertNil(watched)
    XCTAssertEqual(list.count, 0)
    XCTAssertNil(list.entry(at: 0))
  }

  /// Catches a scroll that recycles the item the user is focused in. The close button of tab 0 holds
  /// the keyboard, so the item stays bound at its place while it is out of range.
  func testScrollingNeverRecyclesTheItemThatHoldsFocus() throws {
    let backing = store(500)
    let bar = makeBar(backing)
    let window = NSWindow(
      contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(bar)

    defer { withExtendedLifetime(backing) {} }

    let item = try XCTUnwrap(bar.tabItem(at: 0))
    let button = try XCTUnwrap(item.subviews.compactMap { $0 as? NSButton }.first)

    XCTAssertTrue(window.makeFirstResponder(button))

    bar.scroll(by: 20_000)

    XCTAssertTrue(bar.tabItem(at: 0) === item, "the focused item was recycled")
    XCTAssertTrue(window.firstResponder === button)
  }

  /// Catches a focused item left on screen at a stale frame. The item that holds the keyboard stays
  /// bound while it scrolls out of range, but a tab that closed leaves it no tab to show. The item
  /// is released, and the keyboard goes to the window.
  func testAFocusedItemWhoseTabClosedIsReleased() throws {
    let backing = store(500)
    let bar = makeBar(backing)
    let window = NSWindow(
      contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(bar)

    defer { withExtendedLifetime(backing) {} }

    bar.scroll(by: 20_000)

    let last = try XCTUnwrap(bar.boundPositions.last)
    let item = try XCTUnwrap(bar.tabItem(at: last))
    let button = try XCTUnwrap(item.subviews.compactMap { $0 as? NSButton }.first)

    XCTAssertTrue(window.makeFirstResponder(button))

    backing.remove(at: Array(100..<500))
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    XCTAssertNil(bar.tabItem(at: last), "the focused item stayed bound past the live count")
    XCTAssertTrue(window.firstResponder !== button, "the keyboard stayed in a released item")
    XCTAssertTrue(
      bar.boundPositions.allSatisfy { bar.tabItem(at: $0)?.tabID == backing.entries[$0].id },
      "an item shows a tab other than the one at its place")
  }

  /// Catches a focused item that keeps showing a tab that closed while the tab ahead of it did not.
  /// The item's place now holds another tab, so the item is released from it.
  func testAFocusedItemOutOfRangeShowingAClosedTabIsReleased() throws {
    let backing = store(500)
    let bar = makeBar(backing)
    let window = NSWindow(
      contentRect: bar.frame, styleMask: [.titled], backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(bar)

    defer { withExtendedLifetime(backing) {} }

    let item = try XCTUnwrap(bar.tabItem(at: 0))
    let button = try XCTUnwrap(item.subviews.compactMap { $0 as? NSButton }.first)

    XCTAssertTrue(window.makeFirstResponder(button))

    bar.scroll(by: 20_000)
    XCTAssertTrue(bar.tabItem(at: 0) === item, "the focused tab's item left its place")

    backing.remove(at: [0])
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    XCTAssertTrue(bar.tabItem(at: 0) !== item, "the item kept a place that holds another tab")
    XCTAssertTrue(window.firstResponder !== button)
  }

  /// Catches a pooled item that comes back in the palette it left in. A theme change restyles the
  /// bound items only, so an item that waited in the pool through the change takes the current
  /// palette when it is bound again.
  func testAPooledItemTakesTheCurrentPaletteWhenItIsRebound() {
    let backing = store(300)
    let bar = makeBar(backing)

    defer { withExtendedLifetime(backing) {} }

    backing.remove(at: Array(2..<300))
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    XCTAssertEqual(bar.boundPositions.count, 2)

    bar.apply(.mocha)

    backing.insert((0..<200).map { AppletTabEntry(id: .make(), title: "New \($0)") }, at: 2)
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    XCTAssertGreaterThan(bar.boundPositions.count, 2)

    for position in bar.boundPositions {
      XCTAssertEqual(bar.tabItem(at: position)?.palette, .mocha, "position \(position)")
    }
  }

  /// Catches a show-menu that opens a menu for the wrong tab. The menu for a tab ID is asked of the
  /// applet whether or not the tab has an item, and a menu from an item names the tab the item shows
  /// now.
  func testAMenuNamesTheTabItWasAskedForAndTheItemsTabAfterARebind() throws {
    let backing = store(500)
    let bar = makeBar(backing)
    var asked: [AppletTabID] = []

    defer { withExtendedLifetime(backing) {} }

    bar.onMenu = { id in
      asked.append(id)

      return NSMenu()
    }
    bar.presenter = { _, _, _ in }

    let offscreen = backing.entries[400].id

    XCTAssertNil(bar.tabItem(at: 400))
    XCTAssertTrue(bar.showMenu(forTab: offscreen))
    XCTAssertEqual(asked, [offscreen])

    asked = []

    let element = try XCTUnwrap(bar.element(at: 400))

    XCTAssertTrue(element.accessibilityPerformShowMenu())
    XCTAssertEqual(asked, [offscreen], "the off-screen tab's element named another tab")

    let item = try XCTUnwrap(bar.tabItem(at: 0))

    bar.scroll(by: 20_000)
    bar.scroll(by: 0)
    backing.remove(at: [0])
    bar.update(list: AppletTabList(following: backing), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    let bound = try XCTUnwrap(bar.boundPositions.first)
    let rebound = try XCTUnwrap(bar.tabItem(at: bound))

    asked = []
    XCTAssertTrue(rebound.showMenu(nil))
    XCTAssertEqual(asked, [backing.entries[bound].id])
    withExtendedLifetime(item) {}
  }
}
