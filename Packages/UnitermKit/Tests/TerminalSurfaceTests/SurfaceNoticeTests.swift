import XCTest

@testable import TerminalSurface

/// The paths libghostty hands over as bytes. Each one that is not valid UTF-8 reaches the app as
/// none, never as repaired text.
final class SurfaceNoticeTests: XCTestCase {
  private let invalid: [CChar] = [0x2F, 0x61, -1, 0]

  /// Catches a reported folder that the tab keeps, restores, and opens under a repaired name.
  func testAReportedFolderThatIsNotUTF8IsNoFolder() {
    let notice = invalid.withUnsafeBufferPointer {
      SurfaceNotice.reportedDirectory($0.baseAddress!)
    }

    guard case .workingDirectory(nil) = notice else { return XCTFail("\(notice)") }
  }

  /// Catches a link that a click opens under a repaired name.
  func testALinkThatIsNotUTF8IsNoLink() {
    let notice = invalid.withUnsafeBufferPointer {
      SurfaceNotice.openLink($0.baseAddress!, count: 3)
    }

    guard case .linkOpenRequested(nil) = notice else { return XCTFail("\(notice)") }
  }
}
