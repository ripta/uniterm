import Foundation
import LookupTestSupport
import LookupWire
import XCTest

@testable import LookupPool

/// Which helper a bookmark is asked of, and what never reaches one.
final class LookupPoolBookmarkTests: XCTestCase {
  /// Catches saved data of no size, or past the bound, sent to a helper, which would end it.
  func testAnUnusableBookmarkReachesNoHelper() {
    let rig = Rig()

    for bookmark in [Data(), Data(count: LookupProtocol.maxBookmarkBytes + 1)] {
      let found = rig.ask(.resolveBookmark(bookmark, hint: LookupPath("/a")))

      XCTAssertEqual(found.all.count, 1, "\(bookmark.count)")
      XCTAssertEqual(found.all.first?.hasPrefix("unchecked"), true, "\(found.all)")
    }

    XCTAssertEqual(rig.helpers.count, 0)
  }

  /// Catches a bookmark of a file on a share asked of the startup disk's helper, which a share that
  /// stopped answering would then hold.
  func testABookmarkGoesToTheDriveOfItsVolumeWhileThatIsMounted() {
    let rig = Rig(bookmarkVolume: { _ in LookupPath("/Volumes/share") })

    _ = rig.ask(.resolveBookmark(Data([1]), hint: LookupPath("/a/b")))

    XCTAssertEqual(rig.sent(rig.greeted(0)).map(\.summary), ["resolveBookmark"])

    let unmounted = Rig(bookmarkVolume: { _ in LookupPath("/Volumes/gone") })

    _ = unmounted.ask(.resolveBookmark(Data([1]), hint: LookupPath("/a/b")))

    XCTAssertEqual(unmounted.sent(unmounted.greeted(0)).map(\.summary), ["info /a"])
  }

  /// Catches a link followed for a bookmark of it, so the bookmark would name what it leads to.
  func testABookmarkOfALinkIsAskedForTheLink() throws {
    let rig = Rig()

    _ = rig.ask(.makeBookmark(try XCTUnwrap(LookupPath("/a/link"))))

    let local = rig.greeted(0)
    var summaries: [String] = []

    for info in [LookupInfo.fake(), .fake(.link, target: "/elsewhere")] {
      guard let asked = rig.sent(local).first else { break }

      summaries.append(asked.summary)

      guard case .info = asked else { break }

      local.reply(.info(request: asked.request, info: info))
    }

    summaries += rig.sent(local).map(\.summary)

    XCTAssertEqual(summaries.last, "makeBookmark /a/link", "\(summaries)")
  }
}
