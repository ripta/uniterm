import AppletKit
import XCTest

final class AppletDirectoryTests: XCTestCase {
  func testAnAbsolutePathIsKeptAndAnyOtherIsNot() {
    // The combining mark makes one character with the slash before it.
    for path in ["/", "/srv", "/\u{301}x"] {
      XCTAssertEqual(AppletDirectory.absolute(path), path)
    }

    for path in ["", "srv", "me@host:/srv", nil] {
      XCTAssertNil(AppletDirectory.absolute(path))
    }
  }
}
