import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import PaneModel
import XCTest

@testable import BrowserApplet
@testable import WindowKit

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

/// The window's save of a real browser pane. The window decides from the pane's saved-state
/// revision, and a change that does not reach its report is a save that never happens. This runs the
/// window's own check and its own snapshot against the real applet.
@MainActor
final class BrowserSavedLayoutTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-browser-saved-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private var services: BrowserServices {
    BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: [.userGestureScript]))
  }

  private func savedPayload(_ controller: MainWindowController) throws -> BrowserDescription {
    let window = try XCTUnwrap(controller.savedWindow())

    guard case .pane(_, let description, _) = window.tree else {
      throw XCTSkip("the saved tree is not a single pane")
    }

    return try description.payload.decoded(as: BrowserDescription.self)
  }

  /// Catches a tab change the window never saves. The window replaced a fake pane with a real
  /// browser, saved, and then each operation changes the tab list or the selection. After each one
  /// the window's change check must call for a save, and the next snapshot must hold the change.
  /// Reselecting the selected tab changes nothing, and calls for none.
  func testEachTabChangeCallsForASaveAndReachesTheNextSnapshot() async throws {
    let fixture = LaunchFixture(directory: directory)
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    _ = try await fixture.launched()

    let controller = fixture.first
    let placeholder = try XCTUnwrap(controller.paneArea.applets.first)
    let pane = try XCTUnwrap(controller.paneArea.paneID(for: placeholder))

    let browser = BrowserApplet(dataStore: .nonPersistent(), services: services)

    XCTAssertNotNil(controller.paneArea.replace(pane, with: browser))

    var changes = 0
    fixture.windows.onLayoutChange = { changes += 1 }

    func settle(_ label: String, tabs: Int, selected: Int, quiet: Bool = false) throws {
      if quiet {
        XCTAssertEqual(changes, 0, "\(label): called for a save with nothing changed")
      } else {
        XCTAssertGreaterThan(changes, 0, "\(label): the window never calls for a save")
      }

      let saved = try savedPayload(controller)

      XCTAssertEqual(saved.tabs.count, tabs, label)
      XCTAssertEqual(saved.selected, selected, label)

      changes = 0
    }

    _ = try savedPayload(controller)

    browser.openTab()
    try settle("open a tab", tabs: 2, selected: 1)

    browser.selectTab(at: 0)
    try settle("select the first tab", tabs: 2, selected: 0)

    browser.selectTab(at: 0)
    try settle("reselect it", tabs: 2, selected: 0, quiet: true)

    browser.openTab()
    try settle("open another", tabs: 3, selected: 1)

    let closed = await browser.closeTab(at: 2)

    XCTAssertEqual(closed, .closed)
    try settle("close a tab on the right", tabs: 2, selected: 1)

    let stamp = try XCTUnwrap(browser.closedTabStamps.first)

    XCTAssertNotEqual(browser.reopenTab(stamp: stamp, startingIn: .none, select: false), .missing)
    try settle("reopen it", tabs: 3, selected: 1)

    browser.close()
  }
}
