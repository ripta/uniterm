import XCTest

@testable import AppletKit

final class AppletDescriptionTests: XCTestCase {
  /// Catches a payload that changes shape in a round trip. A description that uniterm cannot read
  /// is written back, so the bytes it holds must survive decode and encode.
  func testUnknownPayloadSurvivesARoundTrip() throws {
    let json = """
      {"type":"future","version":9,"payload":{"a":[1,2.5,null,true,"x"],"b":{"c":"d"}}}
      """

    let description = try JSONDecoder().decode(AppletDescription.self, from: Data(json.utf8))
    XCTAssertEqual(description.type, "future")
    XCTAssertEqual(description.version, 9)

    let again = try JSONDecoder().decode(
      AppletDescription.self, from: try JSONEncoder().encode(description))
    XCTAssertEqual(again, description)

    XCTAssertEqual(
      description.payload,
      .object([
        "a": .array([.number(1), .number(2.5), .null, .bool(true), .string("x")]),
        "b": .object(["c": .string("d")]),
      ]))
  }

  func testCodableValuesConvertBothWays() throws {
    struct Sample: Codable, Equatable {
      var name: String
      var count: Int
    }

    let value = try JSONValue(encoding: Sample(name: "n", count: 3))
    XCTAssertEqual(value, .object(["name": .string("n"), "count": .number(3)]))
    XCTAssertEqual(try value.decoded(as: Sample.self), Sample(name: "n", count: 3))
  }

  /// Catches an undo-only part that converts at close or reopen. The part stores the value as it is
  /// and hands it back as its own type. Only `json()` encodes it, so a close and a reopen cost no
  /// conversion.
  func testAnUndoPartEncodesOnlyWhenAsked() throws {
    struct Counted: Equatable, Sendable, Encodable {
      static let encodes = EncodeCounter()

      var name: String

      func encode(to encoder: any Encoder) throws {
        Self.encodes.bump()

        var container = encoder.singleValueContainer()

        try container.encode(name)
      }
    }

    let part = AppletUndoState(Counted(name: "n"))

    XCTAssertEqual(part.value(as: Counted.self), Counted(name: "n"))
    XCTAssertEqual(part, AppletUndoState(Counted(name: "n")))
    XCTAssertNotEqual(part, AppletUndoState(Counted(name: "other")))
    XCTAssertEqual(Counted.encodes.count, 0, "storing or comparing the part encoded it")

    XCTAssertEqual(try part.json(), .string("n"))
    XCTAssertEqual(Counted.encodes.count, 1)
  }

  /// Catches a budgeted encode that grows with the part. Text, keys, elements, and data past the
  /// budget are left out and counted, and the part the budget keeps is the head of the value.
  func testABudgetedEncodeKeepsTheBudgetAndCountsWhatItCut() throws {
    struct Big: Equatable, Sendable, Encodable {
      var text: String
      var items: [String]
      var blob: Data
      var missing: String?
    }

    let value = Big(
      text: String(repeating: "t", count: 1_000), items: Array(repeating: "item", count: 100),
      blob: Data(repeating: 7, count: 3_000), missing: nil)
    let part = AppletUndoState(value)

    let whole = try part.json()
    let bounded = try part.json(budget: 100)

    guard case .object(let fields) = bounded.value else { return XCTFail("not an object") }

    func size(_ json: JSONValue) -> Int {
      switch json {
      case .string(let text): return text.utf8.count
      case .array(let items): return items.reduce(0) { $0 + size($1) }
      case .object(let fields): return fields.reduce(0) { $0 + $1.key.utf8.count + size($1.value) }
      default: return 0
      }
    }

    XCTAssertLessThanOrEqual(size(bounded.value), 100)
    XCTAssertGreaterThan(bounded.cutBytes, 0)
    XCTAssertEqual(size(bounded.value) + bounded.cutBytes, size(whole), "bytes went missing")
    XCTAssertNotNil(fields["text"], "the head of the value was cut")

    let roomy = try part.json(budget: 1_000_000)

    XCTAssertEqual(roomy.cutBytes, 0)
    XCTAssertEqual(roomy.value, whole)
  }
}

private final class EncodeCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func bump() {
    lock.lock()
    defer { lock.unlock() }
    value += 1
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
