import XCTest

@testable import AppletKit
@testable import WindowKit

/// The default file name, the default folder, and the PNG's density. Each expected value is
/// written out by hand, not computed by the code under test.
final class ScreenshotNamingTests: XCTestCase {
  private let date = Date(timeIntervalSince1970: 1_800_000_000)
  private let utc = TimeZone(identifier: "UTC")!
  private let stamp = " 2027-01-15 at 08.00.00.png"

  private func name(_ title: String, fallback: String = "Terminal") -> String {
    ScreenshotNaming.fileName(title: title, fallback: fallback, date: date, timeZone: utc)
  }

  /// Catches a title that makes a path or a path separator in the name. `/` and `:` become `-`.
  func testSlashAndColonBecomeDashes() {
    XCTAssertEqual(name("user@host - ~/src"), "user@host - ~-src" + stamp)
    XCTAssertEqual(name("a:b/c"), "a-b-c" + stamp)
  }

  /// Catches control characters that reach the name, such as a newline or an escape from a title a
  /// program set.
  func testControlCharactersAreStripped() {
    XCTAssertEqual(name("one\ntwo\u{1B}[0m\u{7}three"), "onetwo[0mthree" + stamp)
  }

  /// Catches a title that spoofs the extension. A right-to-left override reverses what follows it in
  /// Finder, and line and paragraph separators break the name's line. All of them are stripped.
  func testBidirectionalOverridesAndSeparatorsAreStripped() {
    XCTAssertEqual(name("report\u{202E}gnp.exe"), "reportgnp.exe" + stamp)
    XCTAssertEqual(name("a\u{2066}b\u{2069}c\u{200F}d"), "abcd" + stamp)
    XCTAssertEqual(name("one\u{2028}two\u{2029}three"), "onetwothree" + stamp)
    XCTAssertEqual(name("\u{202E}"), "Terminal" + stamp, "a title of only format scalars is empty")
  }

  /// Catches a hidden file. Leading dots are dropped.
  func testLeadingDotsAreDropped() {
    XCTAssertEqual(name("..hidden"), "hidden" + stamp)
    XCTAssertEqual(name(". . x"), "x" + stamp)
  }

  /// Catches a name past the file system's limit. A title of 400 ASCII bytes and one of 2-byte
  /// characters both give names of at most 255 bytes, and the timestamp and extension stay whole.
  func testALongTitleIsCutSoTheWholeNameFitsInBytes() {
    for title in [String(repeating: "a", count: 400), String(repeating: "\u{00E9}", count: 400)] {
      let result = name(title)

      XCTAssertLessThanOrEqual(result.utf8.count, 255)
      XCTAssertGreaterThan(result.utf8.count, 240, "the title was cut too short")
      XCTAssertTrue(result.hasSuffix(stamp))
      XCTAssertNotNil(String(data: Data(result.utf8), encoding: .utf8))
    }
  }

  /// Catches a cut that splits a character. A title of emoji with four-byte scalars stays whole
  /// characters.
  func testACutKeepsWholeCharacters() {
    let result = name(String(repeating: "\u{1F600}", count: 100))
    let title = result.dropLast(stamp.count)

    XCTAssertTrue(title.allSatisfy { $0 == "\u{1F600}" })
    XCTAssertLessThanOrEqual(result.utf8.count, 255)
  }

  /// Catches an empty title giving a name that starts with a space or a dot. It falls back to the
  /// applet's name, and to a fixed word when that is empty too.
  func testAnEmptyTitleFallsBackToTheAppletName() {
    XCTAssertEqual(name(""), "Terminal" + stamp)
    XCTAssertEqual(name("\n\u{7}.."), "Terminal" + stamp)
    XCTAssertEqual(name("", fallback: ""), "Screenshot" + stamp)
  }

  // MARK: Folder

  private let desktop = URL(fileURLWithPath: "/Users/someone/Desktop", isDirectory: true)

  /// Catches a folder that follows the wrong key or breaks on a bad one. An unset value, a `~` path
  /// that is not a folder, and a folder that is gone all give Desktop. A real folder is used
  /// as written.
  func testTheScreenshotFolderFallsBackToDesktop() {
    let folder = FileManager.default.temporaryDirectory.path
    let real: (String) -> Bool = { $0 == folder || $0 == NSHomeDirectory() }

    func resolve(_ value: String?) -> URL {
      ScreenshotNaming.folder(location: value, desktop: desktop, isFolder: real)
    }

    XCTAssertEqual(resolve(nil), desktop)
    XCTAssertEqual(resolve(""), desktop)
    XCTAssertEqual(resolve("~/no-such-folder-\(UUID().uuidString)"), desktop)
    XCTAssertEqual(resolve("/no/such/folder"), desktop)
    XCTAssertEqual(resolve("relative/path"), desktop)
    XCTAssertEqual(resolve(folder).path, folder)
    XCTAssertEqual(resolve("~").path, NSHomeDirectory(), "a ~ path that expands to a folder works")
  }

  // MARK: PNG density

  /// Catches a 2x image that records 72 dpi, which pastes at twice its on-screen size. The pHYs
  /// chunk of a 2x capture holds 5669 pixels per meter, which is 144 dpi, and a 1x capture holds
  /// 2835.
  func testThePNGRecordsItsDensity() throws {
    let context = CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let image = context.makeImage()!

    let retina = try XCTUnwrap(PNGEncoding.encode(CapturedImage(image: image, scale: 2)))
    let plain = try XCTUnwrap(PNGEncoding.encode(CapturedImage(image: image, scale: 1)))

    XCTAssertEqual(PNGInfo(retina)?.pixelsPerMeter, 5669)
    XCTAssertEqual(PNGInfo(plain)?.pixelsPerMeter, 2835)
    XCTAssertEqual(PNGInfo(retina)?.width, 8)
  }

  // MARK: Reason names

  /// Catches a renamed or dropped reason. Programs switch on these names, so the list is append
  /// only. A new reason is a new line here, and an existing line never changes.
  func testEveryPublishedReasonNameIsPinned() {
    let pinned = [
      "unselected-tab", "pane-hidden", "window-minimized", "no-content", "too-large",
      "render-failed", "unsupported-content", "timed-out", "cancelled", "page-blocked",
      "tiles-unavailable", "outside-tab-scope", "unknown-tab", "outside-read-scope",
    ]

    XCTAssertEqual(CaptureReason.allCases.map(\.rawValue), pinned)
  }

  /// Catches a tab that does not exist refused as unselected, or a tab that exists but is not
  /// selected refused as unknown. Each applet family reads the two cases the same way: the shared
  /// refusal here, the terminal and the REPL in their own tests.
  @MainActor
  func testANamedTabIsUnknownWhenTheAppletLacksItAndUnselectedWhenItIsNotShowing() {
    let first = AppletTab(id: .make(), title: "one")
    let second = AppletTab(id: .make(), title: "two")
    let tabs = AppletTabList(first: first, rest: [second], selected: first.id)

    func reason(_ tab: AppletTabID?) -> CaptureReason? {
      CaptureRequest(target: .tab, tab: tab).refusal(tabs: tabs)?.reason
    }

    XCTAssertNil(reason(nil))
    XCTAssertNil(reason(first.id))
    XCTAssertEqual(reason(second.id), .unselectedTab)
    XCTAssertEqual(reason(.make()), .unknownTab)
  }

  /// Catches a full page refusal that tells the user the pane will support it later. The name is
  /// published, so only the message is free to change.
  func testTheUnsupportedContentMessageDoesNotPromiseSupport() {
    XCTAssertFalse(CaptureFailure(.unsupportedContent).message.contains("yet"))
  }
}
