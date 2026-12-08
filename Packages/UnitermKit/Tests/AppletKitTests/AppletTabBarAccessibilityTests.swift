import AppKit
import XCTest

@testable import AppletKit

/// What VoiceOver sees of a windowed bar. The bar vends one element for each tab from the tab
/// list, so a tab out of view is still reachable and none shows twice.
@MainActor
final class AppletTabBarAccessibilityTests: XCTestCase {
  private func makeBar(
    _ count: Int, markers: [Int: AppletMarkerSet] = [:], width: CGFloat = 400
  ) -> (AppletTabBar, AppletTabStore) {
    let store = AppletTabStore(
      entries: (0..<count).map {
        AppletTabEntry(id: .make(), title: "Tab \($0)", markers: markers[$0] ?? .init())
      }, selected: nil)
    let bar = AppletTabBar(frame: NSRect(x: 0, y: 0, width: width, height: AppletTabBar.height))

    bar.update(list: AppletTabList(following: store), canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    return (bar, store)
  }

  private func walk(_ element: Any, into found: inout [String]) {
    var children: [Any] = []

    if let view = element as? NSView {
      if !view.accessibilityIdentifier().isEmpty { found.append(view.accessibilityIdentifier()) }

      children = view.accessibilityChildren() ?? []
    } else if let node = element as? NSAccessibilityElement {
      let identifier: String? = node.accessibilityIdentifier()

      if let identifier, !identifier.isEmpty { found.append(identifier) }

      children = node.accessibilityChildren() ?? []
    } else if let cell = element as? NSCell {
      if let identifier = cell.controlView?.accessibilityIdentifier(), !identifier.isEmpty {
        found.append(identifier)
      }
    }

    for child in children { walk(child, into: &found) }
  }

  /// Catches a tab that VoiceOver finds twice, or not at all. The tree under the bar holds one
  /// `tab-0`, one `tab-close-0`, and one `new-tab`, and an item view is no element of its own.
  func testTheTreeHoldsEachTabAndItsCloseButtonOnce() {
    let (bar, store) = makeBar(3)
    defer { withExtendedLifetime(store) {} }
    var found: [String] = []

    walk(bar, into: &found)

    XCTAssertEqual(found.filter { $0 == "tab-0" }.count, 1)
    XCTAssertEqual(found.filter { $0 == "tab-close-0" }.count, 1)
    XCTAssertEqual(found.filter { $0 == "new-tab" }.count, 1)
    XCTAssertEqual(found.filter { $0 == "tab-2" }.count, 1)
  }

  /// Catches a tab scrolled out of view that VoiceOver cannot reach. The bar reports every tab as a
  /// child, and builds the element only for a tab a query reaches.
  func testEveryTabIsAChildAndElementsBuildOnDemand() {
    let (bar, store) = makeBar(5_000)
    defer { withExtendedLifetime(store) {} }

    XCTAssertEqual(bar.accessibilityArrayAttributeCount(.children), 5_001)
    XCTAssertEqual(bar.counts.elementsBuilt, 0)

    let ranged = bar.accessibilityArrayAttributeValues(.children, index: 4_990, maxCount: 5)

    XCTAssertEqual(ranged.count, 5)
    XCTAssertEqual(bar.counts.elementsBuilt, 5)
  }

  /// Catches a hidden bar that still lists its tabs. A bar with no room shows nothing to
  /// VoiceOver.
  func testAHiddenBarVendsNoChildren() {
    let (bar, store) = makeBar(3)
    defer { withExtendedLifetime(store) {} }

    bar.isHidden = true

    XCTAssertEqual(bar.accessibilityArrayAttributeCount(.children), 0)
    XCTAssertEqual(
      bar.accessibilityArrayAttributeValues(.children, index: 0, maxCount: 10).count, 0)
  }

  /// Catches an element that keeps the position it was built at. After a tab ahead of it closes,
  /// the same element reads the new position, so its identifier follows the tab.
  func testAnElementReadsItsPositionLive() throws {
    let (bar, store) = makeBar(4)
    let element = try XCTUnwrap(bar.element(at: 3))

    XCTAssertEqual(element.accessibilityIdentifier(), "tab-3")

    store.remove(at: [0])
    bar.update(list: AppletTabList(following: store), canOpenTab: true)

    XCTAssertEqual(element.accessibilityIdentifier(), "tab-2")
    XCTAssertTrue(bar.element(at: 2) === element)
  }

  /// Catches a press that acts on a position. The close child presses by ID, so a close after the
  /// list shifted still closes the tab the element was built for.
  func testAPressActsOnTheTabByID() throws {
    let (bar, store) = makeBar(4)
    let target = store.entries[2].id
    let element = try XCTUnwrap(bar.element(at: 2))
    let close = try XCTUnwrap(
      (element.accessibilityChildren() as? [NSAccessibilityElement])?
        .first { $0.accessibilityRole() == .button })
    var closed: [AppletTabID] = []
    var selected: [AppletTabID] = []

    bar.onClose = { closed.append($0) }
    bar.onSelect = { selected.append($0) }
    store.remove(at: [0])

    XCTAssertTrue(close.accessibilityPerformPress())
    XCTAssertTrue(element.accessibilityPerformPress())
    XCTAssertEqual(closed, [target])
    XCTAssertEqual(selected, [target])
  }
}
