import WebKit
import XCTest

@testable import BrowserInspector

/// The adapter's recursive schemas. The pure tests pin what the validator refuses. The live test
/// feeds it what this WebKit actually sends, so a field the schema forgot ends a real session
/// here and not in a user's.
final class InspectorSchemaTests: XCTestCase {
  private func message(_ text: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(text.utf8))
  }

  private let log = """
    {"column":12,"level":"log","line":1,"parameters":[{"type":"string","value":"hi"},
    {"className":"Object","description":"Object","objectId":"{}","type":"object","preview":
    {"description":"Object","lossless":true,"type":"object","properties":[
    {"name":"c","type":"object","subtype":"array","valuePreview":{"description":"Array",
    "lossless":true,"type":"object","size":1,"properties":[{"name":"0","type":"number",
    "value":"1"}]}}]}}],"repeatCount":1,"source":"console-api","text":"hi","timestamp":1.5,
    "type":"log","url":"https://example.com/","stackTrace":{"callFrames":[{"columnNumber":12,
    "functionName":"f","lineNumber":1,"scriptId":"3","url":"https://example.com/"}],
    "parentStackTrace":{"callFrames":[],"topCallFrameIsBoundary":true}}}
    """

  func testAMessageInTheShapeWebKitSendsPasses() throws {
    let schema = try XCTUnwrap(InspectorSchemas.events["Console.messageAdded"])

    XCTAssertNoThrow(
      try InspectorSchemas.validate(try message("{\"message\":\(log)}"), against: schema))
  }

  func testAFieldTheSchemaDoesNotNameIsAViolationAtAnyDepth() throws {
    let schema = try XCTUnwrap(InspectorSchemas.events["Console.messageAdded"])
    let top = log.replacingOccurrences(
      of: "\"level\":\"log\",", with: "\"level\":\"log\",\"extra\":1,")
    let nested = log.replacingOccurrences(
      of: "\"scriptId\":\"3\"", with: "\"scriptId\":\"3\",\"extra\":1")

    for text in [top, nested] {
      XCTAssertThrowsError(
        try InspectorSchemas.validate(try message("{\"message\":\(text)}"), against: schema)
      ) {
        XCTAssertEqual(($0 as? InspectorValueViolation)?.reason, "unknown field")
      }
    }
  }

  func testAWrongTypeAMissingFieldAndANonIntegerAreViolations() throws {
    let schema = try XCTUnwrap(InspectorSchemas.events["Console.messageAdded"])
    let cases: [(String, String, String)] = [
      (
        "text is a number", log.replacingOccurrences(of: "\"text\":\"hi\"", with: "\"text\":5"),
        "not a string"
      ),
      (
        "line is fractional", log.replacingOccurrences(of: "\"line\":1", with: "\"line\":1.5"),
        "not an integer"
      ),
      (
        "line is a boolean", log.replacingOccurrences(of: "\"line\":1", with: "\"line\":true"),
        "not an integer"
      ),
      (
        "repeatCount is a string",
        log.replacingOccurrences(of: "\"repeatCount\":1", with: "\"repeatCount\":\"1\""),
        "not an integer"
      ),
      (
        "no source", log.replacingOccurrences(of: "\"source\":\"console-api\",", with: ""),
        "missing field"
      ),
      (
        "callFrames is an object",
        log.replacingOccurrences(
          of: "\"callFrames\":[{\"columnNumber\":12,", with: "\"callFrames\":{\"columnNumber\":12,"
        ).replacingOccurrences(
          of: "\"url\":\"https://example.com/\"}],", with: "\"url\":\"https://example.com/\"},"),
        "not an array"
      ),
    ]

    for (label, text, reason) in cases {
      let value = try message("{\"message\":\(text)}")

      XCTAssertThrowsError(try InspectorSchemas.validate(value, against: schema), label) {
        XCTAssertEqual(($0 as? InspectorValueViolation)?.reason, reason, label)
      }
    }

    XCTAssertThrowsError(try InspectorSchemas.validate(["message": 5], against: schema))
    XCTAssertThrowsError(try InspectorSchemas.validate(NSNull(), against: schema))
    XCTAssertThrowsError(try InspectorSchemas.validate([String: Any](), against: schema))
  }

  func testDepthNodeStringAndArrayCapsBoundWhatAValueCanCost() throws {
    var deep: Any = "leaf"

    for _ in 0..<40 { deep = ["x": deep] }

    XCTAssertThrowsError(try InspectorSchemas.validateBounded(deep)) {
      XCTAssertTrue(($0 as? InspectorValueViolation)?.reason.contains("deeper") ?? false)
    }

    var chain: [String: Any] = ["type": "object", "className": "Object"]

    for _ in 0..<40 { chain = ["type": "object", "classPrototype": chain] }

    XCTAssertThrowsError(
      try InspectorSchemas.validate(chain, against: .reference("Runtime.RemoteObject")),
      "a schema that refers to itself still stops at the depth cap")

    let wide = (0..<5000).map { "k\($0)" }.reduce(into: [String: Any]()) { $0[$1] = 1 }

    XCTAssertThrowsError(try InspectorSchemas.validateBounded(wide))
    XCTAssertThrowsError(
      try InspectorSchemas.validateBounded(String(repeating: "x", count: 17_000)))
    XCTAssertThrowsError(try InspectorSchemas.validateBounded(Array(repeating: 1, count: 2000)))
    XCTAssertNoThrow(try InspectorSchemas.validateBounded(["a": [1, "two", NSNull(), true]]))
  }

  func testEveryAdmittedMethodAndEventHasASchema() {
    for method in InspectorAdmission.established.methods ?? [] {
      XCTAssertNotNil(InspectorSchemas.results[method], "no result schema for \(method)")
    }

    for event in InspectorAdmission.established.events ?? []
    where event != NetworkEvents.dataReceived {
      XCTAssertNotNil(InspectorSchemas.events[event], "no event schema for \(event)")
    }
  }

  func testEveryReferenceNamesADefinition() {
    func references(_ schema: InspectorSchema) -> [String] {
      switch schema {
      case .reference(let name): return [name]
      case .array(let element): return references(element)
      case .object(let fields): return fields.values.flatMap { references($0.schema) }
      default: return []
      }
    }

    let all =
      Array(InspectorSchemas.definitions.values) + Array(InspectorSchemas.results.values)
      + Array(InspectorSchemas.events.values)

    for name in all.flatMap(references) {
      XCTAssertNotNil(InspectorSchemas.definitions[name], "no definition \(name)")
    }
  }

  func testTheCanonicalFormIsStableAndMovesWithAShape() {
    XCTAssertEqual(InspectorSchemas.canonical, InspectorSchemas.canonical)
    XCTAssertTrue(InspectorSchemas.canonical.contains("result Console.getLoggingChannels"))
    XCTAssertTrue(
      InspectorSchemas.canonical.contains("definition Console.Channel {level:string,source:string}")
    )
  }
}

/// What the shipped frontend sends for every kind of console call, through the real connection.
/// A violation ends the session, so a session that stays ready and delivers every event proves each
/// payload passed.
@MainActor
final class InspectorLiveSchemaTests: XCTestCase {
  func testEveryKindOfConsoleCallPassesTheSchemaThroughARealSession() async throws {
    let fixture = InspectorFixture()

    await fixture.load()

    let connection = InspectorConnection(webView: fixture.webView)

    _ = try await connection.connect()

    try await connection.subscribe(to: ["Console.messageAdded"])

    let reply = try await connection.send("Console.getLoggingChannels")

    XCTAssertTrue(reply.resultJSON.contains("channels"))

    let calls = [
      "console.log('plain')",
      "console.log('obj', {a: 1, b: 'x', c: [1,2,3], d: {e: null}}, [1,'two',{three:3}])",
      "console.warn('warn', new Map([[1,2]]), new Set([1]), function foo(){}, Symbol('s'), 10n, new Date(0), /re/g, document.body)",
      "console.error(new Error('boom'))",
      "(function f(){ console.trace('tr') })()",
      "console.assert(false, 'asserted')",
      "console.table([{a:1},{a:2}]); console.group('g'); console.info('in'); console.groupEnd()",
      "console.debug('dbg'); console.dir({q:1}); console.count(); console.time('t'); console.timeEnd('t')",
      "setTimeout(function(){ throw new Error('uncaught') }, 0)",
      "console.log(new Proxy({}, {}), [undefined, NaN, Infinity, -0], {get x(){return 1}}, new Array(300).fill(1))",
      "console.log('x'.repeat(40000))",
    ]

    for call in calls { _ = try await fixture.webView.evaluateJavaScript("\(call); 0") }

    let finalMarker = "console.log('the last one'); 0"

    _ = try await fixture.webView.evaluateJavaScript(finalMarker)

    let delivered = await events(of: connection, through: "the last one")

    XCTAssertEqual(connection.state, .ready, "a payload broke its schema")
    XCTAssertGreaterThanOrEqual(delivered.count, calls.count)
    XCTAssertTrue(delivered.contains { $0.oversizedBytes != nil }, "the oversized notice passed")

    await connection.close()
  }

  /// Reads events until one carries `marker`, or until the limit passes.
  private func events(of connection: InspectorConnection, through marker: String) async
    -> [InspectorEvent]
  {
    let stream = connection.events

    return await withTaskGroup(of: [InspectorEvent].self) { group in
      group.addTask {
        var seen: [InspectorEvent] = []

        for await event in stream {
          seen.append(event)

          if event.paramsJSON?.contains(marker) ?? false { break }
        }

        return seen
      }

      group.addTask {
        try? await Task.sleep(for: .seconds(20))

        return []
      }

      let first = await group.next() ?? []

      group.cancelAll()

      return first
    }
  }
}
