import AppKit
import XCTest

@testable import AppletKit

/// A pane whose one command takes a list of shapes, each named by its `type`, and whose drivers
/// have an argument bound. It keeps what reached it.
@MainActor
private final class TaggedFixture: Applet, AppletCommandHandling {
  nonisolated static let fixtureType = "fixture-tagged"

  /// One more byte than this and a driver's arguments are refused.
  nonisolated static let bound = 64

  nonisolated static let shape = AppletValueSchema.tagged(
    field: "type",
    cases: [
      "circle": AppletObjectSchema([
        "radius": .init(.number(minimum: 0, maximum: 100)),
        "where": .init(.path(maxBytes: 256), required: false),
      ]),
      "rect": AppletObjectSchema([
        "width": .init(.number(minimum: 0, maximum: 100)),
        "height": .init(.number(minimum: 0, maximum: 100)),
      ]),
    ])

  nonisolated static let schema = AppletCommandSchema(
    appletType: fixtureType, version: AppletSchemaVersion(0, 0),
    commands: [
      AppletMessageSchema(
        name: "draw", summary: "Takes shapes.",
        arguments: AppletObjectSchema(["shapes": .init(.array(of: shape, maxCount: 8))])),
      AppletMessageSchema(
        name: "note", summary: "Takes text.",
        arguments: AppletObjectSchema(["text": .init(.string(maxBytes: 4096))])),
    ],
    events: [], maxDriverArgumentBytes: bound)

  let typeID = TaggedFixture.fixtureType
  let view = NSView()
  let title = "Tagged"
  let segments: [AppletSegment] = []
  let isRunningSomething = false
  weak var host: (any AppletHost)?
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Tagged"))
  let events = AppletEventOutlet()

  private(set) var arrived: [ValidatedAppletCommand] = []

  var commandSchema: AppletCommandSchema { Self.schema }

  func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    arrived.append(command)
    return .immediate(.object([:]))
  }

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}

  func describe() -> AppletDescription {
    AppletDescription(type: typeID, version: 1, payload: .object([:]))
  }
}

/// The schema case whose fields depend on a `type` field, and the bound on a driver's arguments,
/// through shared dispatch.
///
/// These prove that a value of a known case passes, that an unknown case and a field that belongs
/// to another case are refused by name, that the path walks reach inside a case, and that a
/// driver's arguments over the applet's bound are refused as that one command while a script's
/// are not. Every other applet's own tests prove that the case changes nothing for them.
@MainActor
final class AppletTaggedSchemaTests: XCTestCase {
  private var pending: [@MainActor () -> Void] = []

  private func dispatcher() -> ControlDispatcher {
    ControlDispatcher { [weak self] body in self?.pending.append(body) }
  }

  private func turn() {
    let bodies = pending
    pending = []
    for body in bodies { body() }
  }

  private func draw(_ shapes: [JSONValue]) -> AppletCommandSubmission {
    AppletCommandSubmission(
      appletType: TaggedFixture.fixtureType, schemaVersion: AppletSchemaVersion(0, 0), name: "draw",
      arguments: .object(["shapes": .array(shapes)]))
  }

  private func send(
    _ submission: AppletCommandSubmission, to applet: TaggedFixture,
    kind: AppletCallerKind = .script
  ) -> Result<JSONValue, AppletCommandError>? {
    let dispatch = dispatcher()
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission, to: applet, authority: { nil },
      caller: { CommandCaller(identity: AppletCaller(grant: "g"), kind: kind) },
      reply: { result = $0 })
    turn()

    return result
  }

  private func message(_ result: Result<JSONValue, AppletCommandError>?) -> String {
    guard case .failure(let error)? = result else {
      return "no failure: \(String(describing: result))"
    }

    return error.message
  }

  /// Catches a tagged value of a known case that the case refuses, or one whose tag reaches the
  /// applet stripped. Both cases pass whole.
  func testAValueOfAKnownCasePassesWithItsTag() {
    let applet = TaggedFixture()
    let shapes: [JSONValue] = [
      .object(["type": .string("circle"), "radius": .number(3)]),
      .object(["type": .string("rect"), "width": .number(1), "height": .number(2)]),
    ]

    guard case .success? = send(draw(shapes), to: applet) else { return XCTFail("refused") }

    XCTAssertEqual(applet.arrived.first?.arguments["shapes"], .array(shapes))
  }

  /// Catches a field of another case that is silently taken, which is what a plain object schema
  /// listing every case's fields would do. The refusal names the case and the field.
  func testAFieldThatBelongsToAnotherCaseIsRefusedByName() {
    let applet = TaggedFixture()
    let result = send(
      draw([.object(["type": .string("circle"), "radius": .number(3), "width": .number(1)])]),
      to: applet)

    XCTAssertTrue(
      message(result).contains("is a circle, which has no field \"width\""), message(result))
    XCTAssertTrue(applet.arrived.isEmpty)
  }

  /// Catches an unknown case that falls through to some default, a missing tag, and a tag that is
  /// not a string. Each is refused, and the unknown name and the known names are both in the text.
  func testAnUnknownMissingOrMistypedTagIsRefusedByName() {
    let applet = TaggedFixture()

    let unknown = message(send(draw([.object(["type": .string("hexagon")])]), to: applet))

    XCTAssertTrue(unknown.contains("\"hexagon\", which this build does not know"), unknown)
    XCTAssertTrue(unknown.contains("circle, rect"), unknown)

    let missing = message(send(draw([.object(["radius": .number(1)])]), to: applet))

    XCTAssertTrue(missing.contains("needs the field \"type\""), missing)

    let mistyped = message(send(draw([.object(["type": .number(1)])]), to: applet))

    XCTAssertTrue(mistyped.contains(".type must be one of circle, rect"), mistyped)

    let notObject = message(send(draw([.string("circle")]), to: applet))

    XCTAssertTrue(notObject.contains("an object with a \"type\" field"), notObject)
    XCTAssertTrue(applet.arrived.isEmpty)
  }

  /// Catches a required field of the named case that may be left out.
  func testARequiredFieldOfTheNamedCaseIsRequired() {
    let applet = TaggedFixture()
    let result = message(
      send(draw([.object(["type": .string("rect"), "width": .number(1)])]), to: applet))

    XCTAssertTrue(result.contains("needs the field \"height\""), result)
  }

  /// Catches path walks that stop at a tagged value, so a path inside one would reach the applet
  /// unopened. The walk lists the path, and the stripped arguments read it as null.
  func testThePathWalksReachInsideTheNamedCase() {
    let applet = TaggedFixture()
    let dispatch = dispatcher()
    let submission = draw([
      .object(["type": .string("circle"), "radius": .number(1), "where": .string("/tmp/a")])
    ])

    let paths = dispatch.pathArguments(of: submission, for: applet)

    XCTAssertEqual(paths.map(\.name), ["shapes[0].where"])
    XCTAssertEqual(paths.map(\.path), ["/tmp/a"])

    let moved = dispatch.transformingPaths(of: submission, for: applet) { $0 + "/b" }

    guard case .object(let fields) = moved.arguments, case .array(let shapes)? = fields["shapes"],
      case .object(let shape)? = shapes.first
    else { return XCTFail("the arguments changed shape") }

    XCTAssertEqual(shape["where"], .string("/tmp/a/b"))

    let stripped = TaggedFixture.shape.strippingPaths(from: shapes[0])

    guard case .object(let strippedShape) = stripped else { return XCTFail("not an object") }

    XCTAssertEqual(strippedShape["where"], .null)
    XCTAssertEqual(strippedShape["type"], .string("circle"))
  }

  /// Catches a driver bound that is off by one, that cuts the arguments, that ends more than the one
  /// command, or that reaches a script. The arguments are compact JSON: `{"text":"` and `"}` take
  /// eleven bytes, so a text of bound minus eleven bytes fits exactly.
  func testADriversArgumentsOverTheBoundAreRefusedAsThatOneCommand() {
    let applet = TaggedFixture()
    let wrapper = #"{"text":""}"#.utf8.count

    func note(_ length: Int) -> AppletCommandSubmission {
      AppletCommandSubmission(
        appletType: TaggedFixture.fixtureType, schemaVersion: AppletSchemaVersion(0, 0),
        name: "note",
        arguments: .object(["text": .string(String(repeating: "a", count: length))]))
    }

    let fits = TaggedFixture.bound - wrapper

    guard case .success? = send(note(fits), to: applet, kind: .driver) else {
      return XCTFail("arguments at the bound were refused")
    }

    let over = send(note(fits + 1), to: applet, kind: .driver)

    guard case .failure(let error)? = over else { return XCTFail("arguments past the bound ran") }

    XCTAssertEqual(error.code, .badArgument)
    XCTAssertTrue(error.message.contains("\(TaggedFixture.bound + 1) bytes"), error.message)
    XCTAssertTrue(error.message.contains("is \(TaggedFixture.bound) bytes"), error.message)
    XCTAssertEqual(applet.arrived.count, 1, "the refused command reached the applet")

    guard case .success? = send(note(fits + 1), to: applet, kind: .script) else {
      return XCTFail("the driver bound reached a script")
    }

    guard case .success? = send(note(1), to: applet, kind: .driver) else {
      return XCTFail("the driver's next command was refused too")
    }
  }
}
