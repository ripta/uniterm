import Foundation
import XCTest

@testable import BrowserModel

final class ContentBlockingConversionTests: XCTestCase {
  private func detect(_ text: String, subscription: Bool = false) throws -> ContentBlockingFormat {
    try ContentBlockingFormat.detect(Data(text.utf8), forSubscription: subscription)
  }

  /// Catches a list sent to the wrong reader, so that a rule list reaches the converter or a filter
  /// list reaches the JSON checks.
  func testTheFormatComesFromTheFirstBytes() throws {
    let json = [#"[{"trigger":{}}]"#, "[]", "  \n[ {", "[1]", "{\"a\":1}", #"["x"]"#]
    let text = [
      "[Adblock Plus 2.0]\n||a^", "[uBlock Origin]\n", "! comment\n||a^", "||a^", "##.ad",
    ]

    for sample in json { XCTAssertEqual(try detect(sample), .webKitJSON, sample) }

    for sample in text { XCTAssertEqual(try detect(sample), .filterText, sample) }
  }

  func testAByteOrderMarkIsIgnored() throws {
    XCTAssertEqual(
      try ContentBlockingFormat.detect(
        Data([0xEF, 0xBB, 0xBF] + Array("[{}]".utf8)), forSubscription: false),
      .webKitJSON)
    XCTAssertEqual(
      try ContentBlockingFormat.detect(
        Data([0xEF, 0xBB, 0xBF] + Array("! x\n||a^".utf8)), forSubscription: true),
      .filterText)
  }

  func testAWebPageAndABinaryFileAreRefusedByName() {
    for sample in [
      Data("<!DOCTYPE html><html>".utf8), Data("  <html>".utf8),
      Data([0x25, 0x50, 0x44, 0x46, 0x00, 0x01]),
    ] {
      XCTAssertThrowsError(try ContentBlockingFormat.detect(sample, forSubscription: false)) {
        guard case .notAFilterList = $0 as? ContentBlockingError else { return XCTFail("\($0)") }
      }
    }
  }

  func testASubscriptionNeedsASignOfAFilterListInItsFirstLines() throws {
    XCTAssertThrowsError(try detect("just text\nmore text\n", subscription: true))
    XCTAssertEqual(try detect("[Adblock Plus 2.0]\n||a^\n", subscription: true), .filterText)
    XCTAssertEqual(try detect("||a^\n! Title: x\n", subscription: true), .filterText)
    XCTAssertEqual(try detect("just text\n", subscription: false), .filterText)

    let late = String(repeating: "||a^\n", count: 80) + "! too late\n"

    XCTAssertThrowsError(try detect(late, subscription: true))
  }

  /// Catches the legacy errors for input that is not a list at all.
  func testEmptyOversizedAndBlankInputKeepTheirOwnErrors() {
    XCTAssertThrowsError(try ContentBlockingFormat.detect(Data(), forSubscription: false)) {
      XCTAssertEqual($0 as? ContentBlockingError, .empty)
    }

    let big = Data(repeating: 0x20, count: ContentBlockingBounds.maxListBytes + 1)

    XCTAssertThrowsError(try ContentBlockingFormat.detect(big, forSubscription: false)) {
      XCTAssertEqual($0 as? ContentBlockingError, .tooLarge(bytes: big.count))
    }

    XCTAssertEqual(
      try? ContentBlockingFormat.detect(Data("   \n".utf8), forSubscription: false), .webKitJSON)
  }

  func testAConversionRecordRoundTripsAndRefusesFieldsOutsideTheirBounds() throws {
    let source = ContentBlockingSource(
      id: UUID(), name: "x", hash: String(repeating: "a", count: 64), byteCount: 10, ruleCount: 1,
      added: 5,
      conversion: ContentBlockingConversion(
        textHash: String(repeating: "b", count: 64), textBytes: 20, converter: 3, attempted: 9,
        problem: "nope"))

    let document = ContentBlockingCatalogDocument(items: [.source(source)])

    guard case .document(let read) = ContentBlockingCatalogDocument.parse(document.encoded())
    else { return XCTFail("the catalog did not parse") }

    XCTAssertEqual(read.sources, [source])
    XCTAssertEqual(source.kind, "easylist")

    let text = String(decoding: document.encoded(), as: UTF8.self)

    for (name, bad) in [
      ("textBytes 0", text.replacingOccurrences(of: "\"textBytes\":20", with: "\"textBytes\":0")),
      (
        "converter huge",
        text.replacingOccurrences(of: "\"converter\":3", with: "\"converter\":70000")
      ),
      ("short hash", text.replacingOccurrences(of: String(repeating: "b", count: 64), with: "bb")),
      (
        "extra key",
        text.replacingOccurrences(of: "\"attempted\":9", with: "\"attempted\":9,\"x\":1")
      ),
      (
        "kind without record",
        text.replacingOccurrences(of: "\"kind\":\"easylist\"", with: "\"kind\":\"webkit-json\"")
      ),
    ] {
      guard case .document(let found) = ContentBlockingCatalogDocument.parse(Data(bad.utf8))
      else { return XCTFail(name) }

      XCTAssertEqual(found.unreadableCount, 1, name)
    }
  }

  func testTheFileNamesCarryTheHashesAndTheConverter() {
    let id = UUID()
    let hash = String(repeating: "c", count: 64)

    XCTAssertEqual(
      ContentBlockingSource.textFileName(id: id, textHash: hash),
      "\(id.uuidString.lowercased())-cccccccccccccccc.txt")
    XCTAssertEqual(
      ContentBlockingSource.reportFileName(id: id, textHash: hash, converter: 3),
      "\(id.uuidString.lowercased())-cccccccccccccccc-c3.report")
  }
}
