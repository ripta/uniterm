import AppletFixtures
import AppletKit
import XCTest

/// The byte carrier through shared dispatch. A reply that carries bytes reaches a caller that reads
/// bytes as bytes, and a caller that reads JSON gets each byte field as a base64 string.
@MainActor
final class AppletReplyTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []

  private func submit(
    _ applet: ResultFixture, _ name: String, _ arguments: [String: JSONValue],
    kind: AppletCallerKind,
    carrying: Bool
  ) -> Result<AppletReply, AppletCommandError>? {
    let dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
    let submission = AppletCommandSubmission(
      appletType: ResultFixture.typeID, schemaVersion: AppletSchemaVersion(0, 0), name: name,
      arguments: .object(arguments))
    var result: Result<AppletReply, AppletCommandError>?
    let caller = AppletCaller(grant: "g")

    if carrying {
      dispatcher.submitCarryingBytes(
        submission, to: applet, authority: { nil },
        caller: { CommandCaller(identity: caller, kind: kind) }, answer: { result = $0 })
    } else {
      dispatcher.submit(
        submission, to: applet, authority: { nil },
        caller: { CommandCaller(identity: caller, kind: kind) },
        reply: { result = $0.map { AppletReply($0) } })
    }

    for body in turns { body() }
    turns = []

    return result
  }

  /// Catches a byte field that never reaches a caller that reads bytes, or one that a JSON caller
  /// receives as anything but base64 of the same bytes.
  func testBytesReachAByteCallerAsBytesAndAJSONCallerAsBase64() throws {
    let applet = ResultFixture()

    for (kind, carrying) in [(AppletCallerKind.script, true), (.driver, false)] {
      let made = try XCTUnwrap(
        submit(applet, "make-result", ["size": .number(10)], kind: kind, carrying: carrying))
      guard case .success(let reply) = made, case .object(let fields) = reply.value,
        case .string(let handle)? = fields["handle"]
      else { return XCTFail("\(made)") }

      let read = try XCTUnwrap(
        submit(
          applet, "read-result", ["handle": .string(handle), "offset": .number(2)], kind: kind,
          carrying: carrying))
      guard case .success(let chunk) = read else { return XCTFail("\(read)") }

      let expected = Data((2..<10).map { UInt8($0) })

      if carrying {
        XCTAssertEqual(chunk.bytes["data"], expected)
        XCTAssertEqual(chunk.value, .object(["offset": .number(2)]))
      } else {
        XCTAssertTrue(chunk.bytes.isEmpty)
        XCTAssertEqual(
          chunk.value,
          .object(["offset": .number(2), "data": .string(expected.base64EncodedString())]))
      }
    }
  }

  /// Catches a handle that a script made and a driver reads, which would hand the driver text in the
  /// wrong form.
  func testADriverCannotReadAScriptsHandle() throws {
    let applet = ResultFixture()
    let made = try XCTUnwrap(
      submit(applet, "make-result", ["size": .number(4)], kind: .script, carrying: true))

    guard case .success(let reply) = made, case .object(let fields) = reply.value,
      case .string(let handle)? = fields["handle"]
    else { return XCTFail("\(made)") }

    let read = try XCTUnwrap(
      submit(
        applet, "read-result", ["handle": .string(handle), "offset": .number(0)], kind: .driver,
        carrying: false))

    guard case .failure(let error) = read else { return XCTFail("\(read)") }

    XCTAssertEqual(error.code, .refused)
  }
}
