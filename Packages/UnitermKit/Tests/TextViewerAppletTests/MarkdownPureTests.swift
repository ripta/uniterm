import CryptoKit
import DocumentWire
import XCTest

@testable import TextViewerApplet

final class MarkdownPureTests: XCTestCase {
  // MARK: Messages

  /// Catches a page message that the host would accept with a wrong shape. A bad kind, a missing
  /// field, a fraction outside 0 through 1, a boolean standing in for a number, and too many headings
  /// are dropped or clamped.
  func testMessagesAreCheckedFieldByField() {
    XCTAssertEqual(MarkdownMessage(body: ["kind": "ready"]), .ready)
    XCTAssertNil(MarkdownMessage(body: ["kind": "other"]))
    XCTAssertNil(MarkdownMessage(body: "ready"))
    XCTAssertNil(MarkdownMessage(body: ["kind": "anchor", "line": 3]))
    XCTAssertNil(MarkdownMessage(body: ["kind": "anchor", "line": true, "fraction": 0.5]))
    XCTAssertNil(MarkdownMessage(body: ["kind": "anchor", "line": -1, "fraction": 0.5]))
    XCTAssertNil(MarkdownMessage(body: ["kind": "anchor", "line": 1.5, "fraction": 0.5]))

    XCTAssertEqual(
      MarkdownMessage(body: ["kind": "anchor", "line": 7, "fraction": 4.0]),
      .anchor(MarkdownAnchor(line: 7, fraction: 1)))

    let heading: [String: Any] = ["level": 2, "text": "Install", "id": "install", "line": 4]

    XCTAssertNil(
      MarkdownMessage(
        body: [
          "kind": "rendered", "lines": 10, "headings": [heading],
          "anchor": ["line": -2, "fraction": 0],
        ] as [String: Any]))

    XCTAssertEqual(
      MarkdownMessage(
        body: ["kind": "rendered", "lines": 10, "headings": [heading]] as [String: Any]),
      .rendered(
        lines: 10, headings: [MarkdownHeading(level: 2, text: "Install", id: "install", line: 4)],
        headingsCut: false, anchor: nil))

    XCTAssertEqual(
      MarkdownMessage(
        body: ["kind": "rendered", "lines": 10, "headings": [], "headingsCut": true]
          as [String: Any]),
      .rendered(lines: 10, headings: [], headingsCut: true, anchor: nil))

    var wrong = heading
    wrong["level"] = 9

    XCTAssertNil(
      MarkdownMessage(body: ["kind": "rendered", "lines": 1, "headings": [wrong]] as [String: Any]))

    let many = Array(repeating: heading, count: MarkdownMessage.maxHeadings + 1)

    XCTAssertNil(
      MarkdownMessage(body: ["kind": "rendered", "lines": 1, "headings": many] as [String: Any]))
  }

  // MARK: Policy

  /// Catches a policy that loosens: the page may load images, styles, and its own document from its
  /// scheme only, and no script, frame, form, object, or media.
  func testThePolicyAllowsOnlyTheSchemeAndNoScriptFramesFormsObjectsOrMedia() {
    let policy = MarkdownScheme.contentSecurityPolicy
    let directives = Dictionary(
      uniqueKeysWithValues: policy.components(separatedBy: "; ").map { entry -> (String, String) in
        let parts = entry.split(separator: " ", maxSplits: 1).map(String.init)

        return (parts[0], parts.count > 1 ? parts[1] : "")
      })

    XCTAssertEqual(directives["default-src"], "'none'")
    XCTAssertEqual(directives["img-src"], "uniterm-markdown:")
    XCTAssertEqual(directives["script-src"], "'none'")

    for name in ["frame-src", "object-src", "media-src", "form-action", "base-uri"] {
      XCTAssertEqual(directives[name], "'none'", name)
    }
  }

  func testOnlyThePageItselfIsANavigationTheViewerAllows() {
    XCTAssertTrue(MarkdownScheme.isPage(URL(string: "uniterm-markdown://app/index.html")!))
    XCTAssertTrue(MarkdownScheme.isPage(URL(string: "uniterm-markdown://app/index.html#install")!))
    XCTAssertFalse(MarkdownScheme.isPage(URL(string: "uniterm-markdown://app/other.md")!))
    XCTAssertFalse(MarkdownScheme.isPage(URL(string: "uniterm-markdown://evil/index.html")!))
    XCTAssertFalse(MarkdownScheme.isPage(URL(string: "https://app/index.html")!))
  }

  /// Catches a non-image served as an image: only an extension that is an image type has a MIME
  /// type, so a link to a text file or a script loads nothing.
  func testOnlyImageExtensionsAreServed() {
    XCTAssertEqual(MarkdownSchemeHandler.imageKind(forName: "a.png"), .raster(mime: "image/png"))
    XCTAssertEqual(
      MarkdownSchemeHandler.imageKind(forName: "dir/B.JPG"), .raster(mime: "image/jpeg"))
    XCTAssertEqual(
      MarkdownSchemeHandler.imageKind(forName: "x.svg"), .raster(mime: "image/svg+xml"))

    for name in ["notes.txt", "run.js", "page.html", "noext", "a.png.txt", "a.pdf.txt", "pdf"] {
      XCTAssertNil(MarkdownSchemeHandler.imageKind(forName: name), name)
    }
  }

  /// Catches a PDF name that the viewer takes for another file type, or one that only a lowercase
  /// extension reaches. The command treats `.PDF` as a PDF, so the viewer must too.
  func testAPDFNameInAnyLetterCaseIsAPageNotARaster() {
    for name in ["talk.pdf", "talk.PDF", "dir/Talk.Pdf", "a b (1) #%.pDf"] {
      XCTAssertEqual(MarkdownSchemeHandler.imageKind(forName: name), .pdfPage, name)
    }
  }

  /// Catches a page request that trusts its URL. The URL comes from a page that renders untrusted
  /// Markdown, so a page that is zero, signed, or not digits refuses the request, and a box past the
  /// bounds shrinks to them with its shape kept.
  func testAPageRequestIsCheckedAndItsBoxClamped() throws {
    let limits = TextViewerLimits.standard

    func request(_ query: String) -> PageRequest? {
      PageRequest(
        url: URL(string: "uniterm-markdown://app/image?p=a.pdf&\(query)")!, limits: limits)
    }

    XCTAssertEqual(request("page=3&w=800&h=600")?.page, 3)
    XCTAssertEqual(request("page=3&w=800&h=600")?.width, 800)
    XCTAssertEqual(request("w=800&h=600")?.page, 1, "a missing page is page 1")

    for bad in [
      "page=0&w=8&h=8", "page=-1&w=8&h=8", "page=abc&w=8&h=8", "page=1.5&w=8&h=8",
      "page=%2B1&w=8&h=8", "page=&w=8&h=8", "page=1&w=0&h=8", "page=1&w=8", "page=1&h=8",
      "page=1&w=x&h=8", "page=9999999999&w=8&h=8", "page=1000001&w=8&h=8",
    ] {
      XCTAssertNil(request(bad), bad)
    }

    let huge = try XCTUnwrap(request("page=1&w=100000&h=100000"))

    XCTAssertLessThanOrEqual(huge.width, limits.maxPageSide)
    XCTAssertLessThanOrEqual(huge.height, limits.maxPageSide)
    XCTAssertLessThanOrEqual(huge.width * huge.height, limits.maxImagePixels)

    let wide = try XCTUnwrap(request("page=1&w=8192&h=4096"))

    XCTAssertEqual(Double(wide.width) / Double(wide.height), 2, accuracy: 0.01)
  }

  // MARK: Pins

  private var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
  }

  private func pin() throws -> [String: String] {
    let text = try String(
      contentsOf: repositoryRoot.appendingPathComponent("web-assets.pin"), encoding: .utf8)
    var values: [String: String] = [:]

    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let parts = line.split(separator: "=", maxSplits: 1).map(String.init)

      if parts.count == 2 { values[parts[0]] = parts[1] }
    }

    return values
  }

  private func hash(of file: String) throws -> String {
    let url = repositoryRoot.appendingPathComponent(
      "Packages/UnitermKit/Sources/TextViewerApplet/Resources/web/\(file)")
    let data = try Data(contentsOf: url)

    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Catches an edit to a bundled parser or sanitizer that the pin file does not know about, and a
  /// pin edit with no new file behind it. A bump is a reviewed change to both.
  func testTheBundledAssetsMatchTheirPins() throws {
    let pins = try pin()

    XCTAssertEqual(try hash(of: "markdown-it.umd.min.js"), pins["MARKDOWN_IT_SHA256"])
    XCTAssertEqual(try hash(of: "purify.min.js"), pins["DOMPURIFY_SHA256"])
    XCTAssertNotNil(pins["MARKDOWN_IT_VERSION"])
    XCTAssertNotNil(pins["DOMPURIFY_VERSION"])
    XCTAssertNotNil(pins["MARKDOWN_IT_TARBALL_SHA256"])
    XCTAssertNotNil(pins["DOMPURIFY_TARBALL_SHA256"])
    XCTAssertNotNil(pins["ALLOWLIST_SOURCE"])
    XCTAssertNotNil(pins["ALLOWLIST_COMMIT"])
  }

  /// Catches resources that build but never reach the bundle the app reads.
  func testTheBuildCopiesEveryAssetIntoTheBundle() {
    switch MarkdownAssets.shared {
    case .failure(let error):
      XCTFail("missing \(error)")

    case .success(let assets):
      XCTAssertTrue(assets.parser.contains("markdownit"))
      XCTAssertTrue(assets.sanitizer.contains("DOMPurify"))
      XCTAssertTrue(assets.viewer.contains("umViewer"))
      XCTAssertTrue(assets.page.contains("um-root"))
    }
  }

  /// Catches a bitmap encode that traps on a size whose byte count overflows, and one that writes
  /// the wrong channel order. A size past Int range is refused, and a 2 by 1 image comes out as a
  /// top-down 32-bit BMP with blue first.
  func testTheBitmapEncodeRefusesAnOverflowingSizeAndSwapsRedAndBlue() throws {
    let huge = RawImage(width: Int(Int32.max), height: Int(Int32.max), pixels: Data())

    XCTAssertNil(BitmapEncoding.encodeBlocking(huge))
    XCTAssertNil(
      BitmapEncoding.encodeBlocking(RawImage(width: 2, height: 1, pixels: Data(count: 7))))

    let pixels = Data([1, 2, 3, 255, 4, 5, 6, 255])
    let bitmap = try XCTUnwrap(
      BitmapEncoding.encodeBlocking(RawImage(width: 2, height: 1, pixels: pixels)))

    XCTAssertEqual(bitmap.count, 54 + 8)
    XCTAssertEqual(Array(bitmap.prefix(2)), [0x42, 0x4D])
    XCTAssertEqual(Array(bitmap[18..<22]), [2, 0, 0, 0])
    XCTAssertEqual(Array(bitmap[22..<26]), [0xFF, 0xFF, 0xFF, 0xFF], "the height is not top-down")
    XCTAssertEqual(Array(bitmap[28..<30]), [32, 0])
    XCTAssertEqual(Array(bitmap[54...]), [3, 2, 1, 255, 6, 5, 4, 255])
  }
}
