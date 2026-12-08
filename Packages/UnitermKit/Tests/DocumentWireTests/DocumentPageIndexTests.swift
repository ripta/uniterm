import Foundation
import XCTest

@testable import DocumentWire

/// The page index request and its reply, at the codec and the assembler. The helper's reading of a
/// real PDF is proved in the helper tests. These tests hold the app's side of the trust line: what
/// the app accepts from a helper that may be compromised.
final class DocumentPageIndexTests: XCTestCase {
  private func decode<T>(_ frame: Data, _ using: (UInt8, Data) throws -> T) throws -> T {
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    return try using(type, frame.dropFirst(FrameHeader.size).prefix(length))
  }

  private func titles(_ pages: [Int], text: String = "T") -> [OutlineTitle] {
    pages.map { OutlineTitle(page: $0, title: text) }
  }

  private func assemble(_ messages: [DocumentHelperMessage], maxPages: Int = 5_000) throws
    -> PageIndexReplyAssembler.Step
  {
    var assembler = PageIndexReplyAssembler(request: 9, maxPages: maxPages)
    var step = PageIndexReplyAssembler.Step.pending

    for message in messages { step = try assembler.accept(message) }

    return step
  }

  /// Catches a request or a reply that does not survive its codec, with a title that holds
  /// multibyte text.
  func testThePageIndexMessagesRoundTrip() throws {
    let request = DocumentAppMessage.pageIndex(request: 9)

    XCTAssertEqual(try decode(request.frame(), DocumentAppMessage.decode), request)

    let reply = DocumentHelperMessage.pageIndex(
      request: 9, pageCount: 40,
      titles: [OutlineTitle(page: 1, title: "Caf\u{E9}"), OutlineTitle(page: 7, title: "")])

    XCTAssertEqual(try decode(reply.frame(), DocumentHelperMessage.decode), reply)
  }

  /// Catches a reply body limit too small for a full outline, which would end the helper for a
  /// legal reply, or so large that a small message could declare an archive-sized body.
  func testTheReplyBodyLimitHoldsAFullOutlineAndNoMore() {
    let full = DocumentProtocol.maxOutlineBytes + 12

    XCTAssertGreaterThanOrEqual(DocumentHelperMessage.bodyLimit(type: 7), full)
    XCTAssertLessThan(
      DocumentHelperMessage.bodyLimit(type: 7), DocumentHelperMessage.bodyLimit(type: 2))
  }

  /// Catches a decoder that takes an entry count the body cannot hold or the limits forbid.
  func testTheDecoderRefusesACountItsBodyCannotHold() {
    var body = Data()

    for value: UInt32 in [9, 5, UInt32(DocumentProtocol.maxIndexPages + 1)] {
      body.append(contentsOf: withUnsafeBytes(of: value.bigEndian) { Array($0) })
    }

    XCTAssertThrowsError(try DocumentHelperMessage.decode(type: 7, body: body))
  }

  /// Catches an index the app takes whole: it accepts at each edge and refuses one past it.
  func testTheAssemblerAcceptsAtEachEdgeAndRefusesPastIt() throws {
    let good = DocumentHelperMessage.pageIndex(request: 9, pageCount: 5, titles: titles([1, 5]))

    XCTAssertEqual(
      try assemble([good, .done(request: 9)]),
      .complete(PageIndex(pageCount: 5, titles: titles([1, 5]))))

    let refused: [(String, DocumentHelperMessage)] = [
      ("zero pages", .pageIndex(request: 9, pageCount: 0, titles: [])),
      ("past the page limit", .pageIndex(request: 9, pageCount: 6, titles: [])),
      ("more titles than pages", .pageIndex(request: 9, pageCount: 1, titles: titles([1, 2]))),
      ("page 0", .pageIndex(request: 9, pageCount: 5, titles: titles([0]))),
      ("page past the count", .pageIndex(request: 9, pageCount: 5, titles: titles([6]))),
      ("descending", .pageIndex(request: 9, pageCount: 5, titles: titles([3, 2]))),
      ("repeated", .pageIndex(request: 9, pageCount: 5, titles: titles([2, 2]))),
      (
        "a long title",
        .pageIndex(
          request: 9, pageCount: 5,
          titles: [
            OutlineTitle(
              page: 1,
              title: String(repeating: "x", count: DocumentProtocol.maxOutlineTitleBytes + 1))
          ])
      ),
      ("another request", .pageIndex(request: 8, pageCount: 5, titles: [])),
    ]

    for (name, message) in refused {
      XCTAssertThrowsError(try assemble([message], maxPages: 5), name)
    }

    XCTAssertThrowsError(try assemble([good, good]), "a second index")
    XCTAssertThrowsError(try assemble([.done(request: 9)]), "done with no index")
    XCTAssertThrowsError(try assemble([.pong(nonce: 1)]), "a message nobody asked for")
  }

  /// Catches the outline budget measured loosely. A budget of exactly the limit passes, and one
  /// more byte does not.
  func testTheOutlineBudgetHoldsAtItsEdge() throws {
    let overhead = DocumentProtocol.outlineEntryOverhead
    let entries = 250
    let each = DocumentProtocol.maxOutlineBytes / entries - overhead
    let atEdge = titles(Array(1...entries), text: String(repeating: "x", count: each))

    XCTAssertEqual(
      entries * (each + overhead), DocumentProtocol.maxOutlineBytes,
      "the test's own arithmetic")

    XCTAssertNoThrow(
      try assemble(
        [.pageIndex(request: 9, pageCount: 5_000, titles: atEdge), .done(request: 9)]))

    var over = atEdge

    over[0].title.append("x")

    XCTAssertThrowsError(
      try assemble([.pageIndex(request: 9, pageCount: 5_000, titles: over), .done(request: 9)]))
  }

  /// Catches a helper failure that is dropped instead of reaching the caller with its kind.
  func testAFailureReachesTheCaller() throws {
    XCTAssertEqual(
      try assemble([.failure(request: 9, kind: .limit, text: "Too many pages.")]),
      .failed(.limit, "Too many pages."))
  }

  /// Catches no byte-level mutation of a reply crashing the decoder. Every prefix of a valid reply
  /// either decodes or throws.
  func testEveryPrefixOfAReplyDecodesOrThrows() throws {
    let frame = try DocumentHelperMessage.pageIndex(
      request: 9, pageCount: 3, titles: titles([1, 2, 3], text: "Intro")
    ).frame()

    let body = Data(frame.dropFirst(FrameHeader.size))

    for length in 0..<body.count {
      _ = try? DocumentHelperMessage.decode(type: 7, body: body.prefix(length))
    }

    for position in 0..<body.count {
      var mutated = body

      mutated[position] ^= 0xFF
      _ = try? DocumentHelperMessage.decode(type: 7, body: mutated)
    }
  }
}
