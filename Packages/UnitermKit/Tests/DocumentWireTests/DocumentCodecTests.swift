import Foundation
import XCTest

@testable import DocumentWire

final class DocumentCodecTests: XCTestCase {
  private func decode<T>(_ frame: Data, _ using: (UInt8, Data) throws -> T) throws -> T {
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    return try using(type, frame.dropFirst(FrameHeader.size).prefix(length))
  }

  /// Catches a message that does not survive its own codec.
  func testEveryMessageRoundTrips() throws {
    let app: [DocumentAppMessage] = [
      .hello(version: 1), .decode(request: 7, kind: .wordXML), .ping(nonce: 3),
      .drawPage(request: 7, page: 3, width: 1280, height: 720),
    ]

    for message in app {
      XCTAssertEqual(try decode(message.frame(), DocumentAppMessage.decode), message)
    }

    let helper: [DocumentHelperMessage] = [
      .hello(version: 1), .archive(request: 7, imageCount: 2, bytes: Data([1, 2, 3])),
      .image(request: 7, index: 1, width: 2, height: 1, pixels: Data(repeating: 9, count: 8)),
      .done(request: 7), .failure(request: 7, kind: .limit, text: "Too much."), .pong(nonce: 3),
    ]

    for message in helper {
      XCTAssertEqual(try decode(message.frame(), DocumentHelperMessage.decode), message)
    }
  }

  /// Catches a split send whose frame length does not cover both parts.
  func testASplitSendMakesTheSameFrameAsAJoinedOne() throws {
    let message = DocumentHelperMessage.image(
      request: 1, index: 0, width: 1, height: 1, pixels: Data([1, 2, 3, 4]))
    let parts = try XCTUnwrap(message.parts())

    XCTAssertEqual(parts.prefix + parts.trailer, message.frame())
  }

  /// Catches a body limit that lets a small message declare an archive-sized body.
  func testOnlyTheArchiveAndImagesMayBeBig() {
    XCTAssertEqual(DocumentHelperMessage.bodyLimit(type: 1), DocumentProtocol.maxControlBody)
    XCTAssertEqual(DocumentHelperMessage.bodyLimit(type: 6), DocumentProtocol.maxControlBody)
    XCTAssertGreaterThan(DocumentHelperMessage.bodyLimit(type: 2), DocumentProtocol.maxArchiveBytes)
    XCTAssertGreaterThan(
      DocumentHelperMessage.bodyLimit(type: 3),
      DocumentProtocol.maxImagePixels * DocumentProtocol.bytesPerPixel)
  }

  func testAnUnknownTypeAndATrailingByteAreRefused() {
    XCTAssertThrowsError(try DocumentHelperMessage.decode(type: 99, body: Data()))
    XCTAssertThrowsError(try DocumentHelperMessage.decode(type: 4, body: Data([0, 0, 0, 1, 9])))
    XCTAssertThrowsError(try DocumentAppMessage.decode(type: 2, body: Data([0, 0, 0, 1, 77])))
  }

  /// Catches a page request that the helper's decoder takes at face value. The decoder refuses
  /// page 0, a zero side, and a box past the pixel cap, whatever the app meant to send.
  func testAPageRequestWithAnImpossibleFieldIsRefused() throws {
    func body(page: UInt32, width: UInt32, height: UInt32) -> Data {
      var writer = ByteWriter()
      writer.put(UInt32(1))
      writer.put(page)
      writer.put(width)
      writer.put(height)

      return writer.bytes
    }

    XCTAssertNoThrow(
      try DocumentAppMessage.decode(type: 4, body: body(page: 1, width: 4, height: 4)))

    let side = UInt32(DocumentProtocol.maxImagePixels)

    for (page, width, height) in [
      (0, 4, 4), (1, 0, 4), (1, 4, 0), (1, 4001, 4000), (1, side, 2), (UInt32.max, 4, 4),
      (UInt32(DocumentProtocol.maxPage + 1), 4, 4), (1, UInt32.max, UInt32.max),
    ] as [(UInt32, UInt32, UInt32)] {
      XCTAssertThrowsError(
        try DocumentAppMessage.decode(
          type: 4, body: body(page: page, width: width, height: height)),
        "\(page) \(width) \(height)")
    }

    XCTAssertNoThrow(
      try DocumentAppMessage.decode(type: 4, body: body(page: 1, width: 4000, height: 4000)))
    XCTAssertThrowsError(try DocumentAppMessage.decode(type: 4, body: Data([0, 0, 0, 1])))
  }

  /// Catches a helper left over from an older build that the app takes for a current one. The
  /// page request moved the version, and the page index request moved it again, so versions 1 and
  /// 2 read as a mismatch.
  func testAHelperFromBeforePageDrawsIsRefusedAtItsHello() {
    XCTAssertEqual(DocumentProtocol.version, 3)
    XCTAssertThrowsError(try DocumentHelperMessage.validateHello(.hello(version: 1)))
    XCTAssertThrowsError(try DocumentHelperMessage.validateHello(.hello(version: 2)))
  }

  func testAHelloOfAnotherVersionIsRefused() {
    XCTAssertThrowsError(
      try DocumentHelperMessage.validateHello(.hello(version: DocumentProtocol.version + 1)))
    XCTAssertThrowsError(try DocumentHelperMessage.validateHello(.done(request: 1)))
    XCTAssertNoThrow(
      try DocumentHelperMessage.validateHello(.hello(version: DocumentProtocol.version)))
  }
}
