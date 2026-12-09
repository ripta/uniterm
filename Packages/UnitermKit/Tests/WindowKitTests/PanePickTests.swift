import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// What a click at a point in a window picks. The pane resolves first, from the whole pane frame.
/// The tab comes from a walk inside that pane's applet view, so a tab bar in one pane can never
/// name a tab for another.
@MainActor
final class PanePickTests: XCTestCase {
  private struct Rig {
    let fixture: ScriptingFixture
    let controller: MainWindowController
    let first: NodeID
    let second: NodeID
    let firstApplet: FakeApplet
    let secondApplet: FakeApplet
    let bar: AppletTabBar
  }

  private func makeRig() async throws -> Rig {
    let fixture = ScriptingFixture()

    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let (controller, binding) = try fixture.openWindow()
    let first = NodeID(rawValue: binding.pane)

    _ = try await fixture.openPane(kind: "terminal", beside: binding, axis: nil, directory: nil)

    let second = try XCTUnwrap(controller.paneArea.tree.paneIDs.last { $0 != first })
    let firstApplet = try XCTUnwrap(fixture.made.first)
    let secondApplet = try XCTUnwrap(fixture.made.last)

    secondApplet.tabCount = 3

    let bar = AppletTabBar(frame: .zero)

    secondApplet.view.addSubview(bar)
    controller.window?.contentView?.layoutSubtreeIfNeeded()

    bar.frame = NSRect(
      x: 0, y: 0, width: min(400, secondApplet.view.bounds.width), height: AppletTabBar.height)
    bar.update(list: secondApplet.publishedTabs, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    return Rig(
      fixture: fixture, controller: controller, first: first, second: second,
      firstApplet: firstApplet, secondApplet: secondApplet, bar: bar)
  }

  private func windowPoint(inBar bar: AppletTabBar, tab index: Int) -> NSPoint {
    let frame = bar.frame(ofTab: index)

    return bar.convert(NSPoint(x: frame.minX + 12, y: frame.midY), to: nil)
  }

  /// Catches a pick that names the wrong pane or tab. A click on the second tab of the second
  /// pane's bar picks that pane and that tab. A click in the first pane picks the pane with no tab.
  func testAClickOnATabPicksItsPaneAndTheTab() async throws {
    let rig = try await makeRig()
    let window = rig.controller.scriptWindowID

    XCTAssertGreaterThan(rig.secondApplet.view.bounds.width, 100, "the pane was never laid out")

    let tab = rig.secondApplet.tabID(1)
    let onTab = rig.controller.pick(atWindowPoint: windowPoint(inBar: rig.bar, tab: 1))

    XCTAssertEqual(onTab, PanePick(window: window, pane: rig.second, tab: tab))

    let center = rig.firstApplet.view.convert(
      NSPoint(x: rig.firstApplet.view.bounds.midX, y: rig.firstApplet.view.bounds.midY), to: nil)

    XCTAssertEqual(
      rig.controller.pick(atWindowPoint: center),
      PanePick(window: window, pane: rig.first, tab: nil))

    let inSecond = rig.secondApplet.view.convert(
      NSPoint(x: rig.secondApplet.view.bounds.midX, y: rig.secondApplet.view.bounds.maxY - 4),
      to: nil)

    XCTAssertEqual(
      rig.controller.pick(atWindowPoint: inSecond)?.tab, nil,
      "a click outside the bar named a tab")
  }

  /// Catches a pick that finds nothing when the click lands on the pane's own chrome. A view that
  /// sits in the pane frame and outside the applet, as the badge and the marker cluster do, picks
  /// the pane and no tab.
  func testAClickOnThePanesOwnChromePicksThePaneAndNoTab() async throws {
    let rig = try await makeRig()
    let frame = try XCTUnwrap(rig.controller.paneArea.paneView(for: rig.first))
    let chrome = NSView(frame: NSRect(x: 0, y: 0, width: 30, height: 30))

    frame.addSubview(chrome)
    XCTAssertFalse(chrome.isDescendant(of: rig.firstApplet.view))

    let point = chrome.convert(NSPoint(x: 15, y: 15), to: nil)

    XCTAssertEqual(
      rig.controller.pick(atWindowPoint: point),
      PanePick(window: rig.controller.scriptWindowID, pane: rig.first, tab: nil))
  }

  /// Catches a pick that names a pane for a click that is in none. A divider, the status bar, and
  /// the title bar belong to no pane.
  func testAClickOnADividerTheStatusBarOrTheTitleBarPicksNothing() async throws {
    let rig = try await makeRig()
    let divider = try XCTUnwrap(rig.controller.paneArea.dividers.first)
    let dividerPoint = divider.convert(
      NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)

    XCTAssertNil(rig.controller.pick(atWindowPoint: dividerPoint), "a divider picked a pane")

    let bar = rig.controller.contentController.statusBar
    let barPoint = bar.convert(NSPoint(x: bar.bounds.midX, y: bar.bounds.midY), to: nil)

    XCTAssertNil(rig.controller.pick(atWindowPoint: barPoint), "the status bar picked a pane")

    let window = try XCTUnwrap(rig.controller.window)
    let content = try XCTUnwrap(window.contentView)
    let title = NSPoint(x: content.frame.midX, y: content.frame.maxY + 4)

    XCTAssertNil(rig.controller.pick(atWindowPoint: title), "the title bar picked a pane")
  }

  /// Catches a tab that is named when its applet no longer publishes it. An item whose ID the applet
  /// does not list picks the pane and no tab, so the panel never shows a tab that is not there.
  func testATabTheAppletDoesNotPublishPicksThePaneOnly() async throws {
    let rig = try await makeRig()
    var tabs = rig.secondApplet.publishedTabs.all

    tabs[1] = AppletTab(id: .make(), title: "Stale")
    rig.bar.update(
      list: AppletTabList(first: tabs[0], rest: Array(tabs.dropFirst()), selected: tabs[0].id),
      canOpenTab: true)
    rig.bar.layoutSubtreeIfNeeded()

    XCTAssertEqual(
      rig.controller.pick(atWindowPoint: windowPoint(inBar: rig.bar, tab: 1)),
      PanePick(window: rig.controller.scriptWindowID, pane: rig.second, tab: nil))
  }

  /// Catches a pick that reaches a pane hidden behind a zoomed one. The zoomed pane hides the
  /// others, so a point over where the hidden pane was picks the zoomed pane or nothing, never the
  /// hidden one.
  func testAHiddenPaneIsNeverPicked() async throws {
    let rig = try await makeRig()
    let point = rig.firstApplet.view.convert(
      NSPoint(x: rig.firstApplet.view.bounds.midX, y: rig.firstApplet.view.bounds.midY), to: nil)

    rig.controller.paneArea.beginZoom(rig.second)

    let picked = rig.controller.pick(atWindowPoint: point)

    XCTAssertNotEqual(picked?.pane, rig.first)
  }
}
