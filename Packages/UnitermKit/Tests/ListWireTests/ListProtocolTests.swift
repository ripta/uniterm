import Foundation
import XCTest

@testable import ListWire

final class ListProtocolTests: XCTestCase {
  private func summary() -> ConversionSummary {
    var found = ConversionSummary(
      converter: 3, filtersRead: 90, filtersConverted: 70, ruleCount: 55)

    found.skipped = [
      ReasonEntry(reason: .regularExpression, count: 4, examples: ["/ad\\d+/", "/x+/"]),
      ReasonEntry(reason: .unsupportedOption, count: 16),
    ]
    found.bounded = [
      ReasonEntry(reason: .pageExceptionNotOneHost, count: 1, examples: ["@@||a/$document"])
    ]
    found.unbounded = [
      ReasonEntry(reason: .unknownExceptionOption, count: 2, examples: ["@@||b$x"])
    ]

    return found
  }

  private func roundTrip(_ message: ListHelperMessage) throws -> ListHelperMessage {
    let frame = message.frame()
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    XCTAssertLessThanOrEqual(length, ListHelperMessage.bodyLimit(type: type))

    return try ListHelperMessage.decode(type: type, body: frame.dropFirst(FrameHeader.size))
  }

  /// Catches a count read as plural when it is one, such as "1 filters left out".
  func testTheLinesReadRightForOneAndForMany() {
    var many = summary()

    many.filtersRead = 2
    many.filtersConverted = 1
    many.ruleCount = 1

    XCTAssertEqual(
      many.lines().first, "Converted by converter 3: 1 of 2 filters, 1 rule.")

    var one = ConversionSummary(converter: 3, filtersRead: 1, filtersConverted: 0, ruleCount: 0)

    XCTAssertEqual(one.lines(), ["Converted by converter 3: 0 of 1 filter, 0 rules."])

    one.skipped = [ReasonEntry(reason: .regularExpression, count: 1)]
    one.bounded = [ReasonEntry(reason: .pageExceptionNotOneHost, count: 1)]
    one.unbounded = [ReasonEntry(reason: .unknownExceptionOption, count: 1)]

    let sentences = Set(one.lines())

    XCTAssertTrue(sentences.contains("1 filter was left out."), "\(sentences)")
    XCTAssertTrue(
      sentences.contains("1 exception was written more broadly than the filter says."),
      "\(sentences)")
    XCTAssertTrue(sentences.contains("1 exception could not be bounded."), "\(sentences)")

    XCTAssertTrue(
      summary().lines().contains("20 filters were left out."), "\(summary().lines())")
  }

  /// Catches a field one side writes and the other reads another way.
  func testEveryHelperMessageSurvivesTheWire() throws {
    let messages: [ListHelperMessage] = [
      .hello(version: 1, converter: 3), .report(request: 7, summary: summary()),
      .converted(request: 7, ruleCount: 2, json: Data("[{}]".utf8)), .done(request: 7),
      .failure(request: 7, kind: .rejected, text: "No."), .pong(nonce: 9),
    ]

    for message in messages { XCTAssertEqual(try roundTrip(message), message) }
  }

  func testEveryAppMessageSurvivesTheWire() throws {
    let messages: [ListAppMessage] = [
      .hello(version: 1, converter: 3), .convert(request: 2, text: Data("! x\n".utf8)),
      .ping(nonce: 4),
    ]

    for message in messages {
      let frame = message.frame()
      let (type, _) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

      XCTAssertEqual(
        try ListAppMessage.decode(type: type, body: frame.dropFirst(FrameHeader.size)), message)
    }
  }

  func testTheSummaryDecodesToWhatItEncoded() throws {
    XCTAssertEqual(try ConversionSummary.decode(summary().encoded()), summary())
  }

  /// Catches a decoder that takes a count or a code the app never wrote.
  func testTheSummaryDecoderRefusesWhatAHelperMustNotSend() throws {
    var duplicate = summary()

    duplicate.skipped.append(ReasonEntry(reason: .regularExpression, count: 1))

    var many = Array(summary().encoded())

    many[14 + 2 + 1 + 4] = 4

    var odd = summary()

    odd.skipped[0].examples = ["caf\u{E9}"]

    for (name, bad) in [("a reason twice", duplicate), ("non-ASCII", odd)] {
      XCTAssertThrowsError(try ConversionSummary.decode(bad.encoded()), name)
    }

    XCTAssertThrowsError(try ConversionSummary.decode(Data(many)), "four examples")

    var unknown = Array(summary().encoded())

    unknown[2 + 4 + 4 + 4 + 2] = 0xEE

    XCTAssertThrowsError(try ConversionSummary.decode(Data(unknown)), "an unknown code")
    XCTAssertThrowsError(try ConversionSummary.decode(Data(summary().encoded().dropLast())))
    XCTAssertThrowsError(try ConversionSummary.decode(summary().encoded() + [0]))
  }

  func testAnExampleIsEscapedAndCut() {
    XCTAssertEqual(ConversionSummary.example(from: "a\u{E9}b\tc"), "a\\u{e9}b\\u{9}c")
    XCTAssertEqual(
      ConversionSummary.example(from: String(repeating: "x", count: 500)).count,
      ListProtocol.maxExampleLength)
  }

  func testAHelloOfAnotherVersionOrConverterIsRefused() {
    XCTAssertNoThrow(
      try ListHelperMessage.validateHello(
        .hello(version: ListProtocol.version, converter: ListProtocol.converterVersion)))
    XCTAssertThrowsError(
      try ListHelperMessage.validateHello(
        .hello(version: ListProtocol.version + 1, converter: ListProtocol.converterVersion)))
    XCTAssertThrowsError(
      try ListHelperMessage.validateHello(
        .hello(version: ListProtocol.version, converter: ListProtocol.converterVersion + 1)))
    XCTAssertThrowsError(try ListHelperMessage.validateHello(.done(request: 1)))
  }

  func testTheFrameLimitsAdmitTheirLargestMessageAndNothingMore() {
    XCTAssertGreaterThan(ListAppMessage.bodyLimit(type: 2), ListProtocol.maxTextBytes)
    XCTAssertGreaterThan(ListHelperMessage.bodyLimit(type: 3), ListProtocol.maxJSONBytes)
    XCTAssertGreaterThan(ListHelperMessage.bodyLimit(type: 2), ListProtocol.maxReportBytes)
    XCTAssertEqual(ListHelperMessage.bodyLimit(type: 4), ListProtocol.maxControlBody)
  }

  func testAnUnknownTypeIsRefused() {
    XCTAssertThrowsError(try ListHelperMessage.decode(type: 99, body: Data()))
    XCTAssertThrowsError(try ListAppMessage.decode(type: 99, body: Data()))
  }
}
