import AppletKit
import Foundation
import SourceAccess
import XCTest

@testable import ExecDriver

/// The read frames of the exec wire, apart from any process: the request a driver sends, the bounds
/// its list keeps, and the frame the app pushes. A test here cannot prove the user's answer or the
/// window's liveness. The window tests prove those.
final class ExecReadFramesTests: XCTestCase {
  private func list(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
  }

  private func refusal(_ value: JSONValue, file: StaticString = #filePath, line: UInt = #line)
    -> String
  {
    do {
      let read = try ExecWire.readDirectories(value)

      XCTFail("read \(read)", file: file, line: line)

      return ""
    } catch {
      return error.description
    }
  }

  private func strings(_ count: Int, bytes: Int = 8) -> JSONValue {
    .array((0..<count).map { .string("/" + String(format: "%0\(bytes - 1)d", $0)) })
  }

  /// Catches a request read with its list parsed too early, so a list that breaks a rule fails the
  /// whole wire. The decoder passes the list on unread, and the channel answers a bad one with an
  /// error the driver can fix. A request with no id has nothing to answer, so it fails.
  func testARequestDecodesWithItsListUnreadAndNeedsAnID() throws {
    XCTAssertEqual(
      try ExecWire.decode(Data(#"{"type":"request-read","id":4,"directories":["/a"]}"#.utf8)),
      .requestRead(id: .number(4), directories: try list(#"["/a"]"#)))
    XCTAssertEqual(
      try ExecWire.decode(Data(#"{"type":"request-read","id":"r"}"#.utf8)),
      .requestRead(id: .string("r"), directories: .null))

    XCTAssertThrowsError(
      try ExecWire.decode(Data(#"{"type":"request-read","directories":[]}"#.utf8)))
  }

  /// Catches a request that takes a key the build does not know, which a driver written for a later
  /// meaning would then run under the old one.
  func testARequestRefusesAKeyItDoesNotKnowByName() {
    do {
      _ = try ExecWire.decode(
        Data(#"{"type":"request-read","id":1,"directories":["/a"],"depth":2}"#.utf8))
      XCTFail("decoded")
    } catch {
      guard case .unrecognized(let text) = error else { return XCTFail("\(error)") }

      XCTAssertTrue(text.contains("the key \"depth\" in a \"request-read\" message"), text)
    }
  }

  /// Catches an app that gives a frame it does not know a meaning. An app built before the request
  /// frame reads it through the decoder's default branch. A sibling spelling takes that branch in
  /// this build, so the refusal by name is what an older app writes for `request-read` itself. The
  /// old build cannot run here.
  func testAFrameThisBuildDoesNotHaveIsRefusedByNameBeforeAnyEffect() {
    do {
      _ = try ExecWire.decode(Data(#"{"type":"request-reads","id":1,"directories":["/a"]}"#.utf8))
      XCTFail("decoded")
    } catch {
      guard case .unrecognized(let text) = error else { return XCTFail("\(error)") }

      XCTAssertTrue(text.contains("the message type \"request-reads\""), text)
    }
  }

  /// Catches bounds that drift from a read scope's. One to 32 directories of at most 1024 bytes
  /// read. Zero, 33, and 1025 bytes do not. A list that is not strings, an empty string, and a NUL
  /// refuse with the part that is wrong.
  func testTheBoundsAreTheReadScopes() throws {
    XCTAssertEqual(ReadScope.maxDirectories, 32)
    XCTAssertEqual(ReadScope.maxPathBytes, 1024)
    XCTAssertEqual(try ExecWire.readDirectories(strings(1)).count, 1)
    XCTAssertEqual(try ExecWire.readDirectories(strings(32)).count, 32)

    XCTAssertTrue(refusal(strings(0)).contains("1 to 32 directories"))
    XCTAssertTrue(refusal(strings(33)).contains("lists 33"))

    let long = "/" + String(repeating: "a", count: 1023)

    XCTAssertEqual(try ExecWire.readDirectories(.array([.string(long)])), [long])
    XCTAssertTrue(refusal(.array([.string(long + "a")])).contains("1025 bytes"))

    XCTAssertTrue(refusal(.null).contains("not a list"))
    XCTAssertTrue(refusal(.array([.number(1)])).contains("not a string"))
    XCTAssertTrue(refusal(.array([.string("")])).contains("is empty"))
    XCTAssertTrue(refusal(.array([.string("/a\u{0}b")])).contains("NUL"))
  }

  /// Catches a relative directory that resolves against the wrong folder, or that climbs out. A
  /// relative path goes under the folder the driver started in, `.` and empty names go, and a `..`
  /// stays so the scope refuses it. An absolute path and an empty one stay as they are.
  func testARelativePathResolvesAgainstTheStartingFolder() throws {
    let declaration = try ExecDeclaration(
      arguments: ["/usr/bin/true"], directory: "/Users/me/Pictures", environmentKeys: [])
    let launch = try ExecLaunch(declaration: declaration, environment: [:], home: "/Users/me")

    XCTAssertEqual(launch.resolving("./trip"), "/Users/me/Pictures/trip")
    XCTAssertEqual(launch.resolving("trip//2024/"), "/Users/me/Pictures/trip/2024")
    XCTAssertEqual(launch.resolving("."), "/Users/me/Pictures")
    XCTAssertEqual(launch.resolving("../x"), "/Users/me/Pictures/../x")
    XCTAssertEqual(launch.resolving("/etc/hosts"), "/etc/hosts")
    XCTAssertEqual(launch.resolving(""), "")

    XCTAssertThrowsError(try ReadScope(directories: [launch.resolving("../x")]))

    let homed = try ExecLaunch(
      declaration: try ExecDeclaration(
        arguments: ["/usr/bin/true"], directory: nil, environmentKeys: []),
      environment: [:], home: "/Users/me")

    XCTAssertEqual(homed.resolving("trip"), "/Users/me/trip")

    let root = try ExecLaunch(
      declaration: try ExecDeclaration(
        arguments: ["/usr/bin/true"], directory: "/", environmentKeys: []),
      environment: [:], home: "/Users/me")

    XCTAssertEqual(root.resolving("trip"), "/trip")
  }

  /// Catches a revocation frame with another shape than the one the documentation shows.
  func testTheReadFrameTellsADriverItsGrantEnded() throws {
    let frame = ExecWire.frame(.readEnded(.revoked))

    XCTAssertEqual(frame.last, 0x0A)
    XCTAssertEqual(
      try JSONDecoder().decode(JSONValue.self, from: frame.dropLast()),
      .object(["type": .string("read"), "state": .string("ended"), "reason": .string("revoked")]))
  }

  /// Catches documentation that drifts from the frames. Every key the app writes, the request frame,
  /// and every refusal code are in the section.
  func testTheDocumentationNamesTheRequestTheEndedFrameAndTheRefusalCodes() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let whole = try String(
      contentsOf: root.appendingPathComponent("docs/scripting.md"), encoding: .utf8)
    let start = try XCTUnwrap(whole.range(of: "\n### Driver read access\n"), "the section is gone")
    let rest = whole[start.upperBound...]
    let docs = String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])

    guard
      case .object(let ended) = try JSONDecoder().decode(
        JSONValue.self, from: ExecWire.frame(.readEnded(.revoked)).dropLast())
    else { return XCTFail("not an object") }

    for name in ended.keys {
      XCTAssertTrue(docs.contains("\"\(name)\""), "the documentation never names \(name)")
    }

    XCTAssertTrue(docs.contains(#""type":"read""#))
    XCTAssertTrue(docs.contains(#""state":"ended""#))
    XCTAssertTrue(docs.contains(#""reason":"revoked""#))
    XCTAssertTrue(docs.contains(#""type":"request-read""#))
    XCTAssertTrue(docs.contains(#""directories""#))

    for code in ["refused", "bad-argument", "busy"] {
      XCTAssertTrue(docs.contains("`\(code)`"), "the documentation never names \(code)")
    }
  }

  /// Catches a protocol bump that sneaks in with the read frames.
  func testTheProtocolStaysAtZero() {
    XCTAssertEqual(ExecProtocol.version, 0)
  }
}
