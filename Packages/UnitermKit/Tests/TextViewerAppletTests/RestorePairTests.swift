import AppKit
import AppletKit
import DirectoryTestSupport
import SourceTestSupport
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
        directories: DirectoryResolver.testing(), sources: .testing(), picker: { _, _ in [] })
    ])

    let prepared = await Task.detached { restorers.prepare(description) }.value

    MainThreadDecodeProbe.reset()

    let applet = try XCTUnwrap(try prepared.build() as? TextViewerApplet)
    defer { applet.close() }

    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "the build decoded on the main thread")
  }

  /// Catches an undo state that fails to decode and takes the restore with it. A description whose
  /// inline content cannot be read still prepares and builds, as an empty pane, since only the
  /// payload is fatal. The step runs off the main thread.
  func testAnInlineUndoStateThatDoesNotDecodeStillRestoresThePane() async throws {
    let base = try TextViewerDescription(inlineContent: true).appletDescription()

    let description = AppletDescription(
      type: base.type, version: base.version, payload: base.payload,
      undoState: AppletUndoState(JSONValue.object(["text": .number(1)])))

    let restorers = AppletRestorers([
      TextViewerApplet.restoration(
        directories: DirectoryResolver.testing(), sources: .testing(), picker: { _, _ in [] })
    ])

    let prepared = await Task.detached { restorers.prepare(description) }.value
    let applet = try XCTUnwrap(try prepared.build() as? TextViewerApplet)

    applet.close()
  }

  /// Catches a payload that cannot be read being forgiven because the undo state is forgiven. A
  /// payload that fails still throws from the build, for the host's placeholder.
  func testAPayloadThatDoesNotDecodeStillFailsThePreparedBuild() async throws {
    let description = AppletDescription(
      type: TextViewerDescription.typeID, version: TextViewerDescription.currentVersion,
      payload: .string("not an object"))

    let restorers = AppletRestorers([
      TextViewerApplet.restoration(
        directories: DirectoryResolver.testing(), sources: .testing(), picker: { _, _ in [] })
    ])

    let prepared = await Task.detached { restorers.prepare(description) }.value

    XCTAssertThrowsError(try prepared.build())
  }
}
