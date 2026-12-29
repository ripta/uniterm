import AppKit
import DocumentTestSupport
import DocumentWire
import HelperHost
import LookupWire
import SourceAccess
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

/// Checks the helper against the macOS sandbox. The app cannot prove its own sandbox profile from
/// inside the agent's shell, so `make test-helper-sandbox` runs these against the helper built into
/// the app, named by `UNITERM_DOCUMENT_HELPER`. Without the variable the shipped-helper tests skip,
/// and the harness test runs against the unsandboxed package build.
///
/// The sandbox profile is the App Sandbox alone, with no file, network, or exception entitlement.
/// The readers need whatever system services the sandbox allows by default. If a reader needs a
/// service the profile denies, the decode test names the format that failed.
@MainActor
final class HelperSandboxTests: XCTestCase {
  private var shippedHelper: URL? {
    ProcessInfo.processInfo.environment["UNITERM_DOCUMENT_HELPER"].flatMap {
      $0.isEmpty ? nil : URL(fileURLWithPath: $0)
    }
  }

  private func probe(_ helper: URL, path: String) throws -> (status: Int32, output: String) {
    let process = Process()
    let pipe = Pipe()

    process.executableURL = helper
    process.arguments = ["--probe-sandbox", path]
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()

    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  /// Catches a probe that always says denied. Run unsandboxed, the probe opens a file by path.
  func testTheProbeReportsAFileOpenWhenNothingDeniesIt() throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("probe.txt", Data("x".utf8))
    let result = try probe(DocumentFixtures.packageHelper(), path: file.path)

    XCTAssertTrue(result.output.contains("file: opened"), result.output)
    XCTAssertNotEqual(result.status, 0)
  }

  /// Catches a shipped helper that can open a file by path or make a network connection. Its
  /// entitlements hold the App Sandbox and nothing else.
  func testTheShippedHelperCannotOpenAFileByPathOrConnect() throws {
    guard let helper = shippedHelper else {
      throw XCTSkip(
        "UNITERM_DOCUMENT_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: helper.path), "no helper at \(helper.path)")

    let scratch = try Scratch(self)
    let file = try scratch.write("probe.txt", Data("x".utf8))
    let result = try probe(helper, path: file.path)

    XCTAssertTrue(result.output.contains("file: denied"), result.output)
    XCTAssertTrue(result.output.contains("network: denied"), result.output)
    XCTAssertEqual(result.status, 0)
  }

  /// Catches a reader that cannot run under the helper's sandbox. RTF, Word 97, and Word XML each
  /// decode a sample through the helper, with a heading and a link, and the text comes back.
  func testEveryReaderDecodesUnderTheShippedSandbox() async throws {
    guard let helper = shippedHelper else {
      throw XCTSkip(
        "UNITERM_DOCUMENT_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    let scratch = try Scratch(self)
    let cases: [(String, Data, DocumentKind)] = [
      ("rtf", try DocumentFixtures.rtf(body: "sandbox text", heading: "Title"), .rtf),
      ("doc", try DocumentFixtures.doc(body: "sandbox text", heading: "Title"), .word97),
      ("docx", try DocumentFixtures.docx(body: "sandbox text", heading: "Title"), .wordXML),
      ("rtf with a link", try DocumentFixtures.rtfWithLink("https://example.com"), .rtf),
      ("rtf with a table", DocumentFixtures.rtfWithTable(rows: 2, columns: 2), .rtf),
    ]

    for (name, data, kind) in cases {
      let file = try scratch.write("sample.\(name.replacingOccurrences(of: " ", with: "-"))", data)
      let opened = try OpenedDocumentFile.open(path: file.path).get()
      let job = DocumentHelperJob(
        settings: Harness.settings(location: HelperLocation(url: helper)))

      let result = await job.run(kind: kind, file: opened)

      switch result {
      case .success(let reply):
        let decoded = try await DocumentReplyDecoder.decode(reply, limits: .standard).get()

        XCTAssertGreaterThan(decoded.text.length, 0, name)

      case .failure(let end):
        XCTFail("\(name) did not decode under the sandbox: \(end)")
      }
    }
  }

  /// A local copy of `path`, which has no name, as the decoder is given for a file of another drive.
  private func copied(_ file: URL) throws -> OpenedDocumentFile {
    let descriptor = open(file.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0, "the fixture could not be opened")

    let source = LookupFile(descriptor: descriptor, device: 1)
    let size = try Data(contentsOf: file).count
    let copy = try XCTUnwrap(
      try LocalCopy.make(of: source, path: file.path, size: size, limit: size))
    var found = stat()

    XCTAssertEqual(copy.file.withDescriptor { fstat($0, &found) }, 0)
    XCTAssertEqual(found.st_nlink, 0)

    return OpenedDocumentFile(owning: copy.file, path: file.path, size: copy.size)
  }

  /// Catches a sandbox that will not read or map a passed file which has no name, under which no
  /// document of a network drive would open.
  func testTheShippedSandboxReadsALocalCopyThatHasNoName() async throws {
    guard let helper = shippedHelper else {
      throw XCTSkip(
        "UNITERM_DOCUMENT_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    let scratch = try Scratch(self)
    let cases: [(String, Data, DocumentKind)] = [
      ("rtf", try DocumentFixtures.rtf(body: "copied text", heading: "Title"), .rtf),
      ("doc", try DocumentFixtures.doc(body: "copied text", heading: "Title"), .word97),
      ("docx", try DocumentFixtures.docx(body: "copied text", heading: "Title"), .wordXML),
    ]

    for (name, data, kind) in cases {
      let file = try scratch.write("copied.\(name)", data)
      let job = DocumentHelperJob(
        settings: Harness.settings(location: HelperLocation(url: helper)))

      switch await job.run(kind: kind, file: try copied(file)) {
      case .success(let reply):
        let decoded = try await DocumentReplyDecoder.decode(reply, limits: .standard).get()

        XCTAssertTrue(decoded.text.string.contains("copied text"), name)

      case .failure(let end):
        XCTFail("a copy of a \(name) file did not decode under the sandbox: \(end)")
      }
    }

    let pdf = try scratch.write("copied.pdf", DocumentFixtures.pdfWithOutline())
    let job = DocumentHelperJob(settings: Harness.settings(location: HelperLocation(url: helper)))

    switch await job.pageIndex(file: try copied(pdf)) {
    case .success(let index): XCTAssertEqual(index.pageCount, 3)
    case .failure(let end): XCTFail("a copy was not indexed under the sandbox: \(end)")
    }
  }

  /// Catches a page draw that the helper's sandbox stops. A PDF with text in a font it does not
  /// embed, and an image, must draw under the profile with no added entitlement. The text needs the
  /// system's fonts and the image needs its decoders. Both must leave marks on the white page.
  func testAPageWithPlainTextAndAnImageDrawsUnderTheShippedSandbox() async throws {
    guard let helper = shippedHelper else {
      throw XCTSkip(
        "UNITERM_DOCUMENT_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    try await assertPlainTextAndImageDraw(with: helper)
  }

  /// Catches an outline read that the helper's sandbox stops, or that the shipped helper answers
  /// with another index than the unsandboxed one. The outline walk needs only the descriptor, so
  /// the profile with no added entitlement must give the same three titles.
  func testAnOutlineIsReadUnderTheShippedSandbox() async throws {
    guard let helper = shippedHelper else {
      throw XCTSkip(
        "UNITERM_DOCUMENT_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    try await assertOutline(with: helper)
  }

  /// Catches a fixture whose outline reads wrong, which would let the sandboxed run above pass or
  /// fail for the wrong reason.
  func testTheOutlineFixtureIndexesWithTheUnsandboxedHelper() async throws {
    try await assertOutline(with: DocumentFixtures.packageHelper())
  }

  private func assertOutline(with helper: URL) async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("outline.pdf", DocumentFixtures.pdfWithOutline())
    let opened = try OpenedDocumentFile.open(path: file.path).get()
    let job = DocumentHelperJob(settings: Harness.settings(location: HelperLocation(url: helper)))

    switch await job.pageIndex(file: opened) {
    case .success(let index):
      XCTAssertEqual(index.pageCount, 3)
      XCTAssertEqual(index.titles.map(\.title), ["Intro", "Second", "Third"])
      XCTAssertEqual(index.titles.map(\.page), [1, 2, 3])

    case .failure(let end):
      XCTFail("an outline was not read under the sandbox: \(end)")
    }
  }

  /// Catches a fixture that draws nothing, which would let the sandboxed run above pass or fail for
  /// the wrong reason. The package's own helper draws the same page, unsandboxed.
  func testTheSandboxPageFixtureDrawsWithTheUnsandboxedHelper() async throws {
    try await assertPlainTextAndImageDraw(with: DocumentFixtures.packageHelper())
  }

  private func assertPlainTextAndImageDraw(with helper: URL) async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("page.pdf", DocumentFixtures.pdfWithPlainTextAndImage())
    let opened = try OpenedDocumentFile.open(path: file.path).get()
    let job = DocumentHelperJob(settings: Harness.settings(location: HelperLocation(url: helper)))

    switch await job.drawPage(file: opened, page: 1, width: 400, height: 400) {
    case .success(let image):
      let probe = PixelProbe(width: image.width, height: image.height, pixels: image.pixels)

      XCTAssertEqual(image.width, 400)
      XCTAssertEqual(image.height, 200)
      XCTAssertGreaterThan(probe.darkCount, 200, "the text drew no marks under the sandbox")
      XCTAssertGreaterThan(probe.count(mostly: 0), 100, "the image's red square did not draw")

    case .failure(let end):
      XCTFail("a page did not draw under the sandbox: \(end)")
    }
  }
}
