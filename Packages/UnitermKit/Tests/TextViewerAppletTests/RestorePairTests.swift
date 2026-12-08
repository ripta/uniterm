import AppKit
import AppletKit
import DirectoryTestSupport
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// The text viewer's registered restore pair, run the way a launch runs it.
@MainActor
final class RestorePairTests: XCTestCase {
  /// Catches a build that decodes the description again on the main thread. The step runs off the
  /// main thread, and the build from its value makes no typed decode on the main thread. It cannot
  /// see a decoder the build makes by hand.
  func testTheBuildOfARegisteredPairDecodesNothingOnTheMainThread() async throws {
    let description = try TextViewerDescription(path: "/a.md", sidebarShown: true)
      .appletDescription()

    let restorers = AppletRestorers([
      TextViewerApplet.restoration(
        directories: DirectoryResolver.testing(), picker: { _, _ in [] })
    ])

    let prepared = await Task.detached { restorers.prepare(description) }.value

    MainThreadDecodeProbe.reset()

    let applet = try XCTUnwrap(try prepared.build() as? TextViewerApplet)
    defer { applet.close() }

    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the build decoded on the main thread")
  }
}
