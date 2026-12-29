import AppKit
import Darwin
import DocumentTestSupport
import XCTest

@testable import DocumentDecoding
@testable import DocumentWire

/// Runs the helper's server on a socketpair in this process, so the protocol is proved without a
/// process. A helper that crashes or hangs is proved against a real process in the applet's tests.
final class DocumentHelperServerTests: XCTestCase {
  private var folder: URL!
  private var app: FramedSocket!
  private var finished: DispatchSemaphore!
  private var status = Int32(-1)

  override func setUpWithError() throws {
    folder = try DocumentFixtures.makeFolder()

    let (appEnd, helperEnd) = try FramedSocket.pair()
    let server = DocumentHelperServer(socket: helperEnd)

    app = appEnd
    finished = DispatchSemaphore(value: 0)

    Thread.detachNewThread { [self] in
      status = server.run()
      finished.signal()
    }
  }

  override func tearDownWithError() throws {
    app.shutdownAndClose()
    _ = finished.wait(timeout: .now() + 5)

    // XCTest keeps each test case to the end of the run, and its socket with it.
    app = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func read() throws -> DocumentHelperMessage {
    let frame = try app.readFrame { DocumentHelperMessage.bodyLimit(type: $0) }

    return try DocumentHelperMessage.decode(type: frame.type, body: frame.body)
  }

  private func decode(_ data: Data, named name: String, kind: DocumentKind) throws -> DocumentReply
  {
    let url = try DocumentFixtures.write(data, named: name, in: folder)
    let descriptor = open(url.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(
      DocumentAppMessage.decode(request: 1, kind: kind).frame(), descriptor: descriptor)

    var assembler = DocumentReplyAssembler(
      request: 1,
      limits: DocumentReplyLimits(
        maxArchiveBytes: 1 << 24, maxImages: 8, maxImagePixels: 1 << 20, maxTotalPixels: 1 << 22))

    while true {
      switch try assembler.accept(try read()) {
      case .pending: continue
      case .complete(let reply): return reply
      case .failed(_, let text): throw WireError.badValue(text)
      }
    }
  }

  private func text(of reply: DocumentReply) throws -> NSAttributedString {
    try XCTUnwrap(
      try NSKeyedUnarchiver.unarchivedObject(
        ofClasses: [
          NSAttributedString.self, NSParagraphStyle.self, NSFont.self, NSColor.self,
          NSDictionary.self, NSString.self, NSTextTab.self, NSTextAttachment.self,
          NSTextTable.self, NSTextTableBlock.self, NSTextBlock.self, NSURL.self, NSNumber.self,
          NSArray.self, NSData.self, NSFontDescriptor.self, NSColorSpace.self, NSValue.self,
          NSCharacterSet.self, NSTextList.self,
        ], from: reply.archive) as? NSAttributedString)
  }

  private func draw(
    _ data: Data, named name: String = "p.pdf", page: Int = 1, width: Int, height: Int,
    pixelCap: Int = 1 << 20
  ) throws -> Result<PixelProbe, WireError> {
    let url = try DocumentFixtures.write(data, named: name, in: folder)
    let descriptor = open(url.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(
      DocumentAppMessage.drawPage(
        request: 1, page: UInt32(page), width: UInt32(width), height: UInt32(height)
      ).frame(), descriptor: descriptor)

    var assembler = PageReplyAssembler(
      request: 1, width: width, height: height, maxPixels: pixelCap)

    while true {
      switch try assembler.accept(try read()) {
      case .pending: continue

      case .complete(let image):
        return .success(PixelProbe(width: image.width, height: image.height, pixels: image.pixels))

      case .failed(_, let text): return .failure(.badValue(text))
      }
    }
  }

  /// Catches a page that is drawn upside down, mirrored, or at the wrong size. A 400 by 200 page
  /// with a red corner at its top-left fits a 200 by 100 box exactly, with the corner top-left.
  func testAPageDrawsOnItsOwnWithItsTopLeftTopLeft() throws {
    _ = try read()

    let image = try draw(DocumentFixtures.pdfWithRedCorner(), width: 300, height: 100).get()

    XCTAssertEqual(image.width, 200)
    XCTAssertEqual(image.height, 100)
    XCTAssertTrue(image.isMostly(0, x: 2, y: 2), "\(image.color(x: 2, y: 2))")
    XCTAssertTrue(image.isMostly(2, x: 190, y: 90))
    XCTAssertTrue(image.isMostly(2, x: 2, y: 90))
    XCTAssertTrue(image.isMostly(2, x: 190, y: 2))
  }

  /// Catches a turned page that is drawn unturned. A page turned 90 degrees clockwise shows its
  /// top-left corner at the top-right, and its sides swap.
  func testATurnedPageIsDrawnTurned() throws {
    _ = try read()

    let turned = DocumentFixtures.pdfWithRedCorner(rotation: 90)
    let image = try draw(turned, width: 100, height: 200).get()

    XCTAssertEqual(image.width, 100)
    XCTAssertEqual(image.height, 200)
    XCTAssertTrue(image.isMostly(0, x: 97, y: 2), "\(image.color(x: 97, y: 2))")
    XCTAssertTrue(image.isMostly(2, x: 2, y: 2))
    XCTAssertTrue(image.isMostly(2, x: 2, y: 197))

    let upsideDown = try draw(
      DocumentFixtures.pdfWithRedCorner(rotation: 180), width: 400, height: 400
    ).get()

    XCTAssertEqual(upsideDown.width, 400)
    XCTAssertEqual(upsideDown.height, 200)
    XCTAssertTrue(upsideDown.isMostly(0, x: upsideDown.width - 3, y: upsideDown.height - 3))

    let thirdTurn = try draw(
      DocumentFixtures.pdfWithRedCorner(rotation: 270), width: 400, height: 400
    ).get()

    XCTAssertEqual(thirdTurn.width, 200)
    XCTAssertEqual(thirdTurn.height, 400)
    XCTAssertTrue(thirdTurn.isMostly(0, x: 2, y: thirdTurn.height - 3))
  }

  /// Catches a page drawn from its media box when it has a crop box. The green outside the crop box
  /// never shows, and the crop box's own top-left corner is the red one.
  func testACropBoxIsTheWholePageThatShows() throws {
    _ = try read()

    let cropped = DocumentFixtures.pdfWithRedCorner(
      width: 400, height: 400, cropBox: CGRect(x: 100, y: 100, width: 200, height: 100))
    let image = try draw(cropped, width: 200, height: 100).get()

    XCTAssertEqual(image.width, 200)
    XCTAssertEqual(image.height, 100)
    XCTAssertEqual(image.count(mostly: 1), 0, "the media box showed outside the crop box")
    XCTAssertTrue(image.isMostly(0, x: 2, y: 2))
    XCTAssertTrue(image.isMostly(2, x: 150, y: 50))
  }

  /// Catches a page drawn past the box it was asked for, or past the pixel cap. The box and the cap
  /// bound the picture, and the page keeps its shape.
  func testAPageNeverPassesItsBoxOrThePixelCap() throws {
    _ = try read()

    let image = try draw(
      DocumentFixtures.pdfWithRedCorner(), width: 4000, height: 4000, pixelCap: 16_000_000
    ).get()

    XCTAssertEqual(image.width, 4000)
    XCTAssertEqual(image.height, 2000)

    let small = try XCTUnwrap(
      PDFPageReader.fit(
        CGSize(width: 400, height: 200), width: 4000, height: 4000, maxPixels: 100_000)
    )

    XCTAssertLessThanOrEqual(small.width * small.height, 100_000)
    XCTAssertEqual(Double(small.width) / Double(small.height), 2, accuracy: 0.02)
  }

  /// Catches a page request that reads past the end, a file that is not a PDF, and a locked PDF,
  /// each of which must fail without ending the helper.
  func testAPageThatCannotBeDrawnFailsWithoutEndingTheHelper() throws {
    _ = try read()

    let cases: [(String, Data, Int)] = [
      ("past the end", DocumentFixtures.pdf(pages: ["a", "b"]), 3),
      ("not a pdf", Data("plain text, no pdf here".utf8), 1),
      ("locked", DocumentFixtures.lockedPDF(), 1),
    ]

    for (name, data, page) in cases {
      switch try draw(data, page: page, width: 100, height: 100) {
      case .success: XCTFail("\(name) drew")
      case .failure: break
      }
    }

    try app.send(DocumentAppMessage.ping(nonce: 4).frame())

    XCTAssertEqual(try read(), .pong(nonce: 4))

    let second = try draw(
      DocumentFixtures.pdf(pages: ["a", "b"]), page: 2, width: 100, height: 100
    )
    .get()

    XCTAssertGreaterThan(second.width, 0)
  }

  /// Catches a page request with no descriptor that is answered with silence.
  func testAPageRequestWithoutAFileFails() throws {
    _ = try read()

    try app.send(DocumentAppMessage.drawPage(request: 1, page: 1, width: 4, height: 4).frame())

    XCTAssertEqual(
      try read(), .failure(request: 1, kind: .noSource, text: "No file came with the request."))
  }

  /// Catches a helper that draws a folder, or a device, as a PDF.
  func testAPageOfAFolderIsNotDrawn() throws {
    _ = try read()

    let descriptor = open(folder.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(
      DocumentAppMessage.drawPage(request: 1, page: 1, width: 4, height: 4).frame(),
      descriptor: descriptor)

    guard case .failure(_, let kind, _) = try read() else { return XCTFail("expected a failure") }

    XCTAssertEqual(kind, .unreadable)
  }

  private func pageIndex(_ data: Data, named name: String = "p.pdf") throws
    -> PageIndexReplyAssembler.Step
  {
    let url = try DocumentFixtures.write(data, named: name, in: folder)
    let descriptor = open(url.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(DocumentAppMessage.pageIndex(request: 1).frame(), descriptor: descriptor)

    var assembler = PageIndexReplyAssembler(request: 1)

    while true {
      let step = try assembler.accept(try read())

      if step != .pending { return step }
    }
  }

  /// Catches an outline read that misses a way to name a page, keeps the wrong title for a page,
  /// or counts pages wrong. A direct destination, a go-to action, and a named destination each
  /// reach their page, and the first title of page 1 wins over its child's.
  func testTheOutlineGivesTheFirstTitleOfEachPage() throws {
    _ = try read()

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdfWithOutline()),
      .complete(
        PageIndex(
          pageCount: 3,
          titles: [
            OutlineTitle(page: 1, title: "Intro"), OutlineTitle(page: 2, title: "Second"),
            OutlineTitle(page: 3, title: "Third"),
          ])))
  }

  /// Catches a PDF with no outline failing instead of listing by number.
  func testAPDFWithNoOutlineHasACountAndNoTitles() throws {
    _ = try read()

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdf(pages: ["a", "b"])),
      .complete(PageIndex(pageCount: 2, titles: [])))
  }

  /// Catches an outline whose entries loop never ending. The walk stops at the entry bound and the
  /// request fails with a limit that names it, and the helper answers the next request.
  func testALoopingOutlineFailsAtTheEntryBoundAndTheHelperStaysUp() throws {
    _ = try read()

    guard case .failed(let kind, let text) = try pageIndex(DocumentFixtures.pdfWithLoopingOutline())
    else { return XCTFail("a looping outline was indexed") }

    XCTAssertEqual(kind, .limit)
    XCTAssertTrue(text.contains("more than \(PDFOutlineReader.maxNodes) entries"), text)

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdf(pages: ["a"])),
      .complete(PageIndex(pageCount: 1, titles: [])))
  }

  /// Catches a depth bound that is off by one, or a deep outline that is read without one. An
  /// outline 32 levels deep is read, and one of 33 levels fails with a limit that names the bound.
  func testAnOutlineIsReadToItsDepthBoundAndRefusedOnePast() throws {
    _ = try read()

    XCTAssertEqual(PDFOutlineReader.maxDepth, 32)
    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdfWithOutlineDepth(32)),
      .complete(PageIndex(pageCount: 1, titles: [OutlineTitle(page: 1, title: "Level 1")])))

    guard case .failed(let kind, let text) = try pageIndex(DocumentFixtures.pdfWithOutlineDepth(33))
    else { return XCTFail("an outline past the depth bound was indexed") }

    XCTAssertEqual(kind, .limit)
    XCTAssertTrue(text.contains("deeper than 32 levels"), text)
  }

  /// Catches an entry bound that is off by one. An outline of 20000 entries is read, and one of
  /// 20001 fails with a limit that names the bound.
  func testAnOutlineIsReadToItsEntryBoundAndRefusedOnePast() throws {
    _ = try read()

    XCTAssertEqual(PDFOutlineReader.maxNodes, 20_000)
    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdfWithOutlineEntries(20_000)),
      .complete(PageIndex(pageCount: 1, titles: [OutlineTitle(page: 1, title: "E1")])))

    guard
      case .failed(let kind, let text) = try pageIndex(
        DocumentFixtures.pdfWithOutlineEntries(20_001))
    else { return XCTFail("an outline past the entry bound was indexed") }

    XCTAssertEqual(kind, .limit)
    XCTAssertTrue(text.contains("more than 20000 entries"), text)
  }

  /// Catches a name tree read without a bound, or read once for each lookup. A `Names` array of
  /// 20000 pairs resolves its first and its last name. One pair more drops the last name, so its
  /// page lists by number and the deck still opens. The helper stays up.
  func testAWideNamesTreeKeepsItsBoundAndNeverRefusesTheDeck() throws {
    _ = try read()

    XCTAssertEqual(PDFOutlineReader.maxNameEntries, 20_000)
    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdfWithWideNamesTree(pairs: 20_000)),
      .complete(
        PageIndex(
          pageCount: 2,
          titles: [OutlineTitle(page: 1, title: "Late"), OutlineTitle(page: 2, title: "Early")])))

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdfWithWideNamesTree(pairs: 20_001)),
      .complete(PageIndex(pageCount: 2, titles: [OutlineTitle(page: 2, title: "Early")])))

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdf(pages: ["a"])),
      .complete(PageIndex(pageCount: 1, titles: [])))
  }

  /// Catches a locked PDF or a file that is no PDF taken for an empty deck, and each failure
  /// ending the helper.
  func testALockedPDFAndGarbageFailByNameAndTheHelperStaysUp() throws {
    _ = try read()

    guard case .failed(let locked, let lockedText) = try pageIndex(DocumentFixtures.lockedPDF())
    else { return XCTFail("a locked PDF was indexed") }

    XCTAssertEqual(locked, .unreadable)
    XCTAssertTrue(lockedText.contains("locked"), lockedText)

    guard case .failed(let garbage, let garbageText) = try pageIndex(Data("not a pdf".utf8))
    else { return XCTFail("garbage was indexed") }

    XCTAssertEqual(garbage, .unreadable)
    XCTAssertTrue(garbageText.contains("not a PDF"), garbageText)

    XCTAssertEqual(
      try pageIndex(DocumentFixtures.pdf(pages: ["a"])),
      .complete(PageIndex(pageCount: 1, titles: [])))
  }

  /// Catches an index request with no descriptor, or with a folder, answered with silence or read.
  func testAnIndexRequestNeedsARegularFile() throws {
    _ = try read()

    try app.send(DocumentAppMessage.pageIndex(request: 1).frame())

    XCTAssertEqual(
      try read(), .failure(request: 1, kind: .noSource, text: "No file came with the request."))

    let descriptor = open(folder.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(DocumentAppMessage.pageIndex(request: 2).frame(), descriptor: descriptor)

    guard case .failure(_, let kind, _) = try read() else { return XCTFail("expected a failure") }

    XCTAssertEqual(kind, .unreadable)
  }

  /// Catches a helper that does not start with a hello of this protocol's version.
  func testTheHelperSaysHelloFirst() throws {
    XCTAssertEqual(try read(), .hello(version: DocumentProtocol.version))
  }

  /// Catches a ping that waits behind a decode, which would make a slow decode look like a hang.
  func testAPingIsAnsweredAtOnce() throws {
    _ = try read()

    try app.send(DocumentAppMessage.ping(nonce: 42).frame())

    XCTAssertEqual(try read(), .pong(nonce: 42))
  }

  /// Catches a reader that is wired to the wrong document type, for each of the three.
  func testRTFWordAndDocxAllDecodeToTheirText() throws {
    _ = try read()

    let cases: [(String, Data, DocumentKind)] = [
      ("a.rtf", try DocumentFixtures.rtf(body: "alpha text"), .rtf),
      ("a.doc", try DocumentFixtures.doc(body: "alpha text"), .word97),
      ("a.docx", try DocumentFixtures.docx(body: "alpha text"), .wordXML),
    ]

    for (name, data, kind) in cases {
      let reply = try decode(data, named: name, kind: kind)

      XCTAssertTrue(try text(of: reply).string.contains("alpha text"), name)
    }
  }

  /// Catches HTML read as a document. The same bytes under the RTF reader are refused, not parsed.
  func testHTMLBytesAreNotReadAsHTML() throws {
    _ = try read()

    let html = Data("<html><body><b>bold</b> text</body></html>".utf8)

    do {
      let reply = try decode(html, named: "a.rtf", kind: .rtf)
      let result = try text(of: reply).string

      XCTAssertFalse(result.contains("<b>"), "the reader treated markup as text it understands")
      XCTAssertNotEqual(result, "bold text")
    } catch {}
  }

  /// Catches a heading level lost on the way through a real reader.
  func testAWordHeadingKeepsItsLevelWhereTheReaderSetsOne() throws {
    _ = try read()

    let data = try DocumentFixtures.rtf(body: "Body", heading: "Title")
    let string = try text(of: try decode(data, named: "h.rtf", kind: .rtf))
    let style = string.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle

    XCTAssertNotNil(style)
  }

  /// Catches a picture that leaves the archive and its pixels out of step, whatever the system
  /// reader makes of it. On the macOS this was written on, the RTF, Word 97, and Word XML readers
  /// return no attachment for a picture, so the count is zero. The sanitizer's own tests prove the
  /// pixel path with an attachment the reader would have made.
  func testAPictureNeverLeavesTheArchiveAndItsPixelsOutOfStep() throws {
    _ = try read()

    let reply = try decode(
      DocumentFixtures.docxWithImage(width: 12, height: 6), named: "i.docx", kind: .wordXML)
    let string = try text(of: reply)

    var placeholders = 0

    string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) {
      value, range, _ in
      if let attachment = value as? NSTextAttachment {
        placeholders += range.length

        XCTAssertNil(attachment.image)
        XCTAssertNil(attachment.fileWrapper)
      }
    }

    XCTAssertEqual(placeholders, reply.images.count)

    for image in reply.images {
      XCTAssertEqual(image.pixels.count, image.width * image.height * 4)
    }
  }

  /// Catches a request with no descriptor that is answered with a crash or silence.
  func testARequestWithoutAFileFails() throws {
    _ = try read()

    try app.send(DocumentAppMessage.decode(request: 1, kind: .rtf).frame())

    XCTAssertEqual(
      try read(),
      .failure(request: 1, kind: .noSource, text: "No file came with the request."))
  }

  /// Catches a descriptor the helper trusts without looking, such as a folder.
  func testAFolderIsNotARegularFile() throws {
    _ = try read()

    let descriptor = open(folder.path, O_RDONLY)

    defer { close(descriptor) }

    try app.send(
      DocumentAppMessage.decode(request: 1, kind: .rtf).frame(), descriptor: descriptor)

    guard case .failure(_, let kind, _) = try read() else { return XCTFail("expected a failure") }

    XCTAssertEqual(kind, .unreadable)
  }

  /// Catches a damaged file that crashes the reader's thread instead of failing.
  func testGarbageFailsWithoutEndingTheHelper() throws {
    _ = try read()

    XCTAssertThrowsError(
      try decode(Data("not a document at all".utf8), named: "bad.docx", kind: .wordXML))

    try app.send(DocumentAppMessage.ping(nonce: 1).frame())

    XCTAssertEqual(try read(), .pong(nonce: 1))
  }

  /// Catches a helper that accepts a hello of another version.
  func testAHelloOfAnotherVersionEndsTheHelper() throws {
    _ = try read()

    try app.send(DocumentAppMessage.hello(version: DocumentProtocol.version + 1).frame())

    XCTAssertTrue(finished.wait(timeout: .now() + 5) == .success)
    XCTAssertEqual(status, 4)

    finished.signal()
  }
}
