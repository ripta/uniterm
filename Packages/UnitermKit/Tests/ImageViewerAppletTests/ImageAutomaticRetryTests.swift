import AppletKit
import DirectoryTestSupport
import ImageTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

/// What the image viewer asks on its own, for a file that could not be looked at again.
@MainActor
final class ImageAutomaticRetryTests: XCTestCase {
  private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []

    var all: [Bool] { lock.withLock { flags } }

    func add(_ flag: Bool) { lock.withLock { flags.append(flag) } }
  }

  /// Catches a tab that ends a drive's restart wait when it only comes back on screen, which is
  /// for a user who asks.
  func testATabThatReturnsToTheScreenKeepsToTheRestartWait() async throws {
    let file = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-retry-\(UUID().uuidString).png")
    try ImageFixtures.png(width: 8, height: 8).write(to: file)
    addTeardownBlock { try? FileManager.default.removeItem(at: file) }

    let asked = Asked()
    let source = SourceFile(file) { again in
      asked.add(again)

      throw SourceUncheckedError(file: file, reason: "The drive did not answer.")
    }
    let applet = try ImageViewerApplet.opening(
      source, startDirectory: file.deletingLastPathComponent().path,
      directories: DirectoryResolver.testing(), sources: .testing())
    addTeardownBlock { @MainActor in applet.close() }
    let tab = applet.selected

    await tab.loading?.value
    XCTAssertEqual(asked.all, [false])

    tab.backdropReclaimed = true
    tab.returnToScreen()
    await tab.loading?.value

    XCTAssertEqual(asked.all, [false, false])

    tab.retry(atUsersWord: true)
    await tab.loading?.value

    XCTAssertEqual(asked.all, [false, false, true])
  }
}
