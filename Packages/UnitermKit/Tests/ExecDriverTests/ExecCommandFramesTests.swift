import AppletKit
import ControllerPackage
import Foundation
import XCTest

@testable import ExecDriver

/// The command frames of the exec wire, apart from any process: the declaration a driver sends, the
/// rules its list of commands must keep, and the two frames the app pushes. A test here cannot
/// prove the user's answer or the window's liveness. The window tests prove those.
final class ExecCommandFramesTests: XCTestCase {
  private func commands(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
  }

  private func refusal(_ json: String, file: StaticString = #filePath, line: UInt = #line)
    -> String
  {
    do {
      let list = try commands(json)

      _ = try ExecWire.declaredCommands(list)

      XCTFail("read \(json)", file: file, line: line)

      return ""
    } catch let error as ExecCommandsRefusal {
      return error.description
    } catch {
      XCTFail("not a refusal: \(error)", file: file, line: line)

      return ""
    }
  }

  private func object(_ frame: Data) throws -> [String: JSONValue] {
    XCTAssertEqual(frame.filter { $0 == 0x0A }.count, 1)
    XCTAssertEqual(frame.last, 0x0A)

    guard
      case .object(let fields) = try JSONDecoder().decode(JSONValue.self, from: frame.dropLast())
    else {
      XCTFail("not an object")

      return [:]
    }

    return fields
  }

  /// Catches a declaration read with its list parsed too early, so a list that breaks a rule fails
  /// the whole wire. The decoder passes the list on unread, and the channel answers a bad one with
  /// an error the driver can fix. A declaration with no id has no request to answer, so it fails.
  func testADeclarationDecodesWithItsListUnreadAndNeedsAnID() throws {
    let list = try commands(#"[{"name":"rerun","title":"Rerun"}]"#)

    XCTAssertEqual(
      try ExecWire.decode(
        Data(
          #"{"type":"declare-commands","id":4,"commands":[{"name":"rerun","title":"Rerun"}]}"#.utf8)
      ),
      .declareCommands(id: .number(4), commands: list))

    XCTAssertEqual(
      try ExecWire.decode(Data(#"{"type":"declare-commands","id":"d","commands":3}"#.utf8)),
      .declareCommands(id: .string("d"), commands: .number(3)))

    XCTAssertEqual(
      try ExecWire.decode(Data(#"{"type":"declare-commands","id":5}"#.utf8)),
      .declareCommands(id: .number(5), commands: .null))

    XCTAssertThrowsError(
      try ExecWire.decode(Data(#"{"type":"declare-commands","commands":[]}"#.utf8)))
  }

  /// Catches a list that reads a key as written and not as canonical, or that makes keys required.
  /// A key is one string with no colon, and two spellings of one key are one key.
  func testAListReadsNamesTitlesAndCanonicalKeys() throws {
    let read = try ExecWire.declaredCommands(
      try commands(
        #"""
        [{"name":"rerun","title":"Rerun","keys":["shift-cmd-r","ctrl-k"]},
         {"name":"step","title":"Step"}]
        """#))

    XCTAssertEqual(read.map(\.name), ["rerun", "step"])
    XCTAssertEqual(read.map(\.title), ["Rerun", "Step"])
    XCTAssertEqual(read[0].keys.map(\.spelling), ["cmd-shift-r", "ctrl-k"])
    XCTAssertEqual(read[1].keys, [])
  }

  /// Catches a malformed list that traps or is read in part. Each shape is refused, and the text
  /// says which part is wrong, so the driver's author can fix it. A key this build does not know in
  /// a command is refused by name, as the wire refuses one in a message.
  func testAMalformedListIsRefusedWithTheShapeThatIsWrong() {
    let cases: [(json: String, says: String)] = [
      (#"3"#, "not a list"),
      (#"{"name":"a"}"#, "not a list"),
      (#"null"#, "not a list"),
      (#"[3]"#, "not an object"),
      (#"[{"name":"a","title":"A","tab":1}]"#, "the key \"tab\" in a command"),
      (#"[{"title":"A"}]"#, "name is not a string"),
      (#"[{"name":3,"title":"A"}]"#, "name is not a string"),
      (#"[{"name":"a"}]"#, "the title of \"a\" is not a string"),
      (#"[{"name":"a","title":["A"]}]"#, "the title of \"a\" is not a string"),
      (#"[{"name":"a","title":"A","keys":"cmd-a"}]"#, "keys of \"a\" are not a list"),
      (#"[{"name":"a","title":"A","keys":[3]}]"#, "a key of \"a\" is not a string"),
      (#"[{"name":"a","title":"A","keys":["cmd-nonsense"]}]"#, "the key cmd-nonsense is not one"),
      (#"[{"name":"a","title":"A","keys":["cmd-cmd-a"]}]"#, "the key cmd-cmd-a names cmd twice"),
      (#"[{"name":"a","title":"A","keys":[""]}]"#, "such as cmd-shift-g"),
    ]

    for (json, says) in cases {
      let text = refusal(json)

      XCTAssertTrue(text.contains(says), "\(json): \(text)")
      XCTAssertFalse(text.contains(" :"), "a keyword's colon in \(json): \(text)")
    }
  }

  /// Catches a bound that drifts from a Janet controller's, or a refusal that names a keyword or a
  /// colon a driver never writes. Each bound is checked at its edge.
  func testTheBoundsAreAJanetControllersAndTheTextNamesNoKeyword() throws {
    XCTAssertTrue(refusal("[]").contains("needs at least one command"))

    let many = (0...ControllerCommandSet.maxCommands)
      .map { #"{"name":"c\#($0)","title":"C"}"# }.joined(separator: ",")
    let atBound = (1..<ControllerCommandSet.maxCommands)
      .map { #"{"name":"c\#($0)","title":"C"}"# }.joined(separator: ",")

    XCTAssertNoThrow(try ExecWire.declaredCommands(try commands("[\(atBound)]")))

    let tooMany = refusal("[\(many)]")

    XCTAssertTrue(tooMany.contains("the most it takes is 32"), tooMany)

    let keys = (0...ControllerCommandSet.maxKeysPerCommand).map {
      #""cmd-\#(Character(UnicodeScalar(97 + $0)!))""#
    }
    .joined(separator: ",")
    let crowded = refusal(#"[{"name":"a","title":"A","keys":[\#(keys)]}]"#)

    XCTAssertTrue(crowded.contains("the most one command takes is 10"), crowded)

    var spread: [String] = []

    for command in 0..<9 {
      let own = (0..<8).map { index -> String in
        let letter = Character(UnicodeScalar(97 + (command * 8 + index) % 26)!)
        let modifier = ["cmd", "ctrl", "opt"][(command * 8 + index) / 26]

        return #""\#(modifier)-\#(letter)""#
      }

      spread.append(#"{"name":"c\#(command)","title":"C","keys":[\#(own.joined(separator: ","))]}"#)
    }

    let all = refusal("[\(spread.joined(separator: ","))]")

    XCTAssertTrue(all.contains("binds 72 keys"), all)
    XCTAssertTrue(all.contains("a declaration"), all)
    XCTAssertFalse(all.contains("controller-commands"), all)

    let long = String(repeating: "a", count: ControllerCommandSet.maxNameBytes + 1)

    XCTAssertTrue(refusal(#"[{"name":"\#(long)","title":"A"}]"#).contains("a string of at most 64"))
    XCTAssertTrue(refusal(#"[{"name":"Rerun","title":"A"}]"#).contains("lowercase"))

    let wide = String(repeating: "t", count: ControllerCommandSet.maxTitleBytes + 1)

    XCTAssertTrue(refusal(#"[{"name":"a","title":"\#(wide)"}]"#).contains("at most 80 bytes"))
    XCTAssertTrue(refusal(#"[{"name":"a","title":"  "}]"#).contains("it is not empty"))
  }

  /// Catches a repeated command name or a repeated key that is read, which would leave two
  /// commands answering one name or one key. Two spellings of one key are one key.
  func testARepeatedNameOrKeyIsRefusedByName() {
    let name = refusal(#"[{"name":"a","title":"A"},{"name":"a","title":"B"}]"#)

    XCTAssertTrue(name.contains("the command a is declared twice"), name)

    let key = refusal(
      #"[{"name":"a","title":"A","keys":["cmd-shift-r"]},{"name":"b","title":"B","keys":["shift-cmd-r"]}]"#
    )

    XCTAssertTrue(key.contains("bound twice"), key)
  }

  /// Catches an invocation frame that loses a field the driver reads, or that spells a key with
  /// the colon a driver never writes. A palette invocation has no key. Each frame is one line.
  func testAnInvocationFrameCarriesTheCommandThePaneAndTheInput() throws {
    let palette = try object(
      ExecWire.frame(.invocation(command: "rerun", pane: "p:abc", input: .palette)))

    XCTAssertEqual(
      palette,
      [
        "type": .string("invocation"), "command": .string("rerun"), "pane": .string("p:abc"),
        "input": .object(["kind": .string("palette")]),
      ])

    let key = try object(
      ExecWire.frame(
        .invocation(
          command: "rerun", pane: "p:abc", input: .key(try ControllerKey(spelling: "shift-cmd-g"))))
    )

    XCTAssertEqual(
      key["input"], .object(["kind": .string("key"), "key": .string("cmd-shift-g")]))
  }

  /// Catches a revocation frame that names no reason, or that is built as an invocation. A driver
  /// reads its state and its reason.
  func testTheCommandsFrameTellsADriverItsCommandsEnded() throws {
    XCTAssertEqual(
      try object(ExecWire.frame(.commandsEnded(.revoked))),
      [
        "type": .string("commands"), "state": .string("ended"), "reason": .string("revoked"),
      ])
  }

  /// Catches a frame or a field renamed in the code while the wire's documentation keeps the old
  /// name. The fields come from the frames the app writes, so a rename shows here. Only the
  /// "Driver commands" section counts, so a name that another section uses never covers for it. It
  /// cannot prove the documentation's sentences are true. A reviewer reads those.
  func testTheDocumentationNamesEveryFrameFieldAndRefusalCodeOfTheCommandFrames() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let whole = try String(
      contentsOf: root.appendingPathComponent("docs/scripting.md"), encoding: .utf8)
    let start = try XCTUnwrap(whole.range(of: "\n### Driver commands\n"), "the section is gone")
    let rest = whole[start.upperBound...]
    let docs = String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])

    let written = [
      try object(ExecWire.frame(.invocation(command: "c", pane: "p:x", input: .palette))),
      try object(
        ExecWire.frame(
          .invocation(command: "c", pane: "p:x", input: .key(try ControllerKey(spelling: "cmd-g"))))
      ),
      try object(ExecWire.frame(.commandsEnded(.revoked))),
    ]

    for fields in written {
      for name in fields.keys {
        XCTAssertTrue(docs.contains("\"\(name)\""), "the documentation never names \(name)")
      }

      guard case .string(let type)? = fields["type"] else { return XCTFail("no type") }

      XCTAssertTrue(docs.contains("\"type\":\"\(type)\""), "the documentation never shows \(type)")
    }

    XCTAssertTrue(docs.contains(#""type":"declare-commands""#))
    XCTAssertTrue(docs.contains(#""state":"ended""#))
    XCTAssertTrue(docs.contains(#""reason":"revoked""#))
    XCTAssertTrue(docs.contains(#""kind":"palette""#))
    XCTAssertTrue(docs.contains(#""kind":"key""#))

    for code in ["refused", "bad-argument", "busy"] {
      XCTAssertTrue(docs.contains("`\(code)`"), "the documentation never names \(code)")
    }
  }

  /// Catches a protocol bump that sneaks in with the command frames. The frames land in place at
  /// version 0, and the app's hello is the same one it always sent.
  func testTheProtocolStaysAtZeroAndTheHelloIsUnchanged() throws {
    XCTAssertEqual(ExecProtocol.version, 0)

    let hello = try object(
      ExecWire.frame(
        .hello(
          protocolVersion: ExecProtocol.version, appletType: "fixture-notes",
          schemaVersion: AppletSchemaVersion(1, 0), paneID: "p:abc")))

    XCTAssertEqual(Set(hello.keys), ["type", "protocol", "applet", "pane-id", "schema"])
    XCTAssertEqual(hello["protocol"], .number(0))
  }
}
