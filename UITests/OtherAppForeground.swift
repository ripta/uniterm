import AppKit
import XCTest

private struct OtherAppMissing: Error {}

extension UnitermUITestCase {
  /// The test-owned app a test brings forward to make uniterm inactive. Its source is in
  /// `UITestFixtures/`.
  static let otherAppName = "UITestOtherApp.app"

  /// The test-owned app in this build's products folder, beside the test runner, or nil when the
  /// build did not make it.
  var otherAppURL: URL? {
    var folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()

    for _ in 0..<8 {
      let app = folder.appendingPathComponent(Self.otherAppName)

      if FileManager.default.fileExists(atPath: app.path) {
        return app.standardizedFileURL.resolvingSymlinksInPath()
      }

      folder.deleteLastPathComponent()
    }

    return nil
  }

  /// Whether the frontmost app is this build's test-owned app. It compares bundle paths, so a copy
  /// from another checkout's build does not count.
  var otherAppIsFrontmost: Bool {
    guard let url = otherAppURL else { return false }

    return NSWorkspace.shared.frontmostApplication?.bundleURL?.standardizedFileURL
      .resolvingSymlinksInPath() == url
  }

  /// The frontmost app's name, for a failure message.
  var frontmostAppName: String {
    NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
  }

  /// Launches the test-owned app fresh, waits until it is the frontmost app, and quits it in
  /// teardown. A missing app fails the test, since a skip would count the test as run.
  ///
  /// XCUITest opens an automation session into each app a test drives. An app that holds a session
  /// from an earlier testmanagerd crashes as the run ends. A test that drove the user's own
  /// Calculator or Finder put that app at risk. This app is launched by URL from this build's
  /// products, never by bundle ID, so no test reaches an app the user has open.
  @MainActor
  @discardableResult
  func bringOtherAppForward() throws -> XCUIApplication {
    guard let url = otherAppURL else {
      XCTFail("\(Self.otherAppName) was not found beside the test runner")
      throw OtherAppMissing()
    }

    let other = XCUIApplication(url: url)

    other.launch()

    addTeardownBlock {
      if other.state != .notRunning {
        other.terminate()
      }
    }

    XCTAssertTrue(
      pollUntil(timeout: 10) { otherAppIsFrontmost },
      "the test-owned app never came forward. In front: \(frontmostAppName)")

    return other
  }
}
