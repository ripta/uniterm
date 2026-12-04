import AppletKit
import Foundation
import XCTest

@testable import ExecDriver

/// The capture frames on the exec wire: how a driver's three frames decode and refuse, the shape
/// of an error that carries a reason, the fixed code each reason rides, and the size of a chunk
/// reply. They cannot prove what the window does with a frame. The window's tests prove that.
final class ExecCaptureFramesTests: XCTestCase {
  private func decode(_ line: String) throws(ExecWireError) -> ExecDriverMessage {
    try ExecWire.decode(Data(line.utf8))
  }

  private func refusal(
    _ line: String, file: StaticString = #filePath, line sourceLine: UInt = #line
  )
    -> ExecWireError?
  {
    do {
      let message = try decode(line)

      XCTFail("decoded \(message)", file: file, line: sourceLine)

      return nil
    } catch {
      return error
    }
  }

  /// Catches a decoder that drops a key a capture frame carries, or reads one in another shape.
  func testTheThreeFramesDecodeWithEveryKey() throws {
    XCTAssertEqual(
      try decode(#"{"type":"capture","id":3,"pane":"p:1","of":"content","tab":"t:1"}"#),
      .capture(id: .number(3), pane: "p:1", of: .content, tab: "t:1"))
    XCTAssertEqual(
      try decode(#"{"type":"capture","id":3,"pane":"p:1","of":"pane"}"#),
      .capture(id: .number(3), pane: "p:1", of: .pane, tab: nil))
    XCTAssertEqual(
      try decode(#"{"type":"capture","id":"x","pane":"p:1","of":"full-page","tab":"t:2"}"#),
      .capture(id: .string("x"), pane: "p:1", of: .fullPage, tab: "t:2"))
    XCTAssertEqual(
      try decode(#"{"type":"read-result","id":4,"handle":"h1","offset":524288}"#),
      .readResult(id: .number(4), handle: "h1", offset: 524_288))
    XCTAssertEqual(
      try decode(#"{"type":"discard","id":5,"handle":"h1"}"#),
      .discard(id: .number(5), handle: "h1"))
  }

  /// Catches a frame that reads an unknown key under its old meaning, and a capture with no pane
  /// that is read as one for the driver's own. Each is refused by name, which ends the driver.
  func testEachFrameRefusesAnUnknownKeyAndACaptureWithNoPaneByName() throws {
    for (type, line) in [
      ("capture", #"{"type":"capture","id":1,"pane":"p:1","of":"pane","scale":2}"#),
      ("read-result", #"{"type":"read-result","id":1,"handle":"h","offset":0,"length":9}"#),
      ("discard", #"{"type":"discard","id":1,"handle":"h","offset":0}"#),
    ] {
      guard case .unrecognized(let text)? = refusal(line) else {
        return XCTFail("\(type) was not refused by name")
      }

      XCTAssertTrue(text.contains("in a \"\(type)\" message"), text)
    }

    guard case .unrecognized(let text)? = refusal(#"{"type":"capture","id":1,"of":"pane"}"#)
    else { return XCTFail("a capture with no pane was not refused by name") }

    XCTAssertTrue(text.contains("names no pane"), text)
  }

  /// Catches a value that is read as another: a target this build lacks, a missing or negative
  /// offset, an empty handle, a request with no ID, and a pane that is not a string.
  func testBadValuesAreMalformedAndEndNothingElse() {
    for line in [
      #"{"type":"capture","id":1,"pane":"p:1","of":"tab"}"#,
      #"{"type":"capture","id":1,"pane":"p:1"}"#,
      #"{"type":"capture","id":1,"pane":7,"of":"pane"}"#,
      #"{"type":"capture","pane":"p:1","of":"pane"}"#,
      #"{"type":"read-result","id":1,"handle":"h","offset":-1}"#,
      #"{"type":"read-result","id":1,"handle":"h"}"#,
      #"{"type":"read-result","id":1,"handle":"","offset":0}"#,
      #"{"type":"discard","id":1,"handle":7}"#,
      #"{"type":"discard","handle":"h"}"#,
    ] {
      guard case .malformed? = refusal(line) else {
        XCTFail("not malformed: \(line), got \(String(describing: refusal(line)))")

        continue
      }
    }
  }

  /// Catches an error object that gains a reason it never had, or loses one it has.
  func testAnErrorCarriesAReasonOnlyWhenItHasOne() throws {
    func object(_ message: ExecAppMessage) throws -> [String: JSONValue] {
      guard
        case .object(let fields) = try JSONDecoder().decode(
          JSONValue.self, from: ExecWire.frame(message).dropLast()),
        case .object(let error)? = fields["error"]
      else { throw XCTSkip("not an error object") }

      return error
    }

    let plain = try object(.error(id: .number(1), code: "refused", message: "m"))

    XCTAssertEqual(Set(plain.keys), ["code", "message"])

    let withReason = try object(
      .error(id: .number(1), code: "refused", message: "m", reason: "ended"))

    XCTAssertEqual(withReason["reason"], .string("ended"))
    XCTAssertEqual(withReason["code"], .string("refused"))
  }

  /// Catches a reason that moves to another code, which would break a driver that acts on the code.
  /// A capture reason that is new needs a row here, and the switch that maps it has no default.
  func testEveryReasonRidesItsFixedCode() {
    let expected: [String: AppletCommandError.Code] = [
      "unselected-tab": .refused, "pane-hidden": .refused, "window-minimized": .refused,
      "unsupported-content": .refused, "outside-tab-scope": .refused,
      "outside-read-scope": .refused, "unknown-tab": .notFound, "no-content": .failed,
      "too-large": .failed, "render-failed": .failed, "timed-out": .failed, "cancelled": .failed,
      "page-blocked": .failed, "tiles-unavailable": .failed, "ended": .refused,
      "denied": .refused,
    ]
    let pairs = Dictionary(
      uniqueKeysWithValues: ExecCaptureReasons.pairs.map { ($0.reason, $0.code) })

    XCTAssertEqual(pairs, expected)
    XCTAssertEqual(ExecCaptureReasons.pairs.count, expected.count, "a reason is listed twice")
  }

  /// Catches documentation that drifts from the pairs. Every reason and its code are in a table row.
  func testTheDocumentationTableHoldsEveryPair() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let whole = try String(
      contentsOf: root.appendingPathComponent("docs/scripting.md"), encoding: .utf8)
    let start = try XCTUnwrap(whole.range(of: "\n### Driver captures\n"), "the section is gone")
    let rest = whole[start.upperBound...]
    let docs = String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])

    for pair in ExecCaptureReasons.pairs {
      XCTAssertTrue(
        docs.contains("| `\(pair.reason)` | `\(pair.code.rawValue)` |"),
        "the table lacks \(pair.reason)")
    }

    for frame in [#""type":"capture""#, #""type":"read-result""#, #""type":"discard""#] {
      XCTAssertTrue(docs.contains(frame), "the documentation never shows \(frame)")
    }
  }

  /// Catches a chunk that does not fit a frame, and encoding that grows past a bounded cost. A chunk
  /// at the ceiling is encoded on the main thread, so its work is bounded by the ceiling. The time
  /// bound is loose on purpose, since it only guards against a quadratic encoder.
  func testAChunkAtTheCeilingFitsAFrameAndEncodesInBoundedTime() throws {
    let chunk = Data((0..<ResultLimits.live.driverChunkBytes).map { UInt8(truncatingIfNeeded: $0) })

    let start = ContinuousClock.now
    let frame = ExecWire.frame(
      .reply(
        id: .number(9),
        result: .object([
          "data": .string(chunk.base64EncodedString()), "offset": .number(0),
        ])))
    let elapsed = ContinuousClock.now - start

    XCTAssertLessThan(frame.count, ExecProtocol.maxFrameBytes)
    XCTAssertLessThan(elapsed, .seconds(1))
    XCTAssertLessThanOrEqual(ExecProtocol.heldReadReserve, ExecProtocol.heldReadThreshold)
    XCTAssertGreaterThanOrEqual(ExecProtocol.heldReadReserve, frame.count)
  }

  /// Catches a read of a kept capture that skips the hold a browser's result read goes through.
  func testAReadResultIsAHeldRead() {
    XCTAssertTrue(ExecProtocol.heldCommands.contains("read-result"))
  }

  func testTheProtocolStaysAtZero() {
    XCTAssertEqual(ExecProtocol.version, 0)
  }
}
