import AppKit
import AppletKit
import CanvasModel
import CoreText
import Theme
import XCTest

@testable import CanvasApplet

/// Text measurement and self-sizing: `measure-text`, labels along lines, paths, and connectors,
/// shapes fitted to their labels, `bounds` on the staged scene, and the one font fallback that
/// measuring and drawing share.
///
/// The commands go through shared dispatch. The placement rules are also checked on the scene model
/// with the fixed measure, so their numbers do not hang on the fonts a machine has. These cannot
/// prove that a real driver's click on a label reaches it in the app. `CanvasUITests` proves that.
@MainActor
final class CanvasMeasureTests: XCTestCase {
  private func harness() -> CanvasHarness {
    let harness = CanvasHarness()

    addTeardownBlock { @MainActor in harness.close() }

    return harness
  }

  private static func sizes(_ reply: JSONValue) -> [JSONValue] {
    guard case .array(let sizes)? = reply["sizes"] else { return [] }
    return sizes
  }

  private static func number(_ value: JSONValue?, _ key: String) -> Double {
    value?[key]?.numberValue ?? .nan
  }

  /// A string's width on one line in the system font, built here with Core Text, not through the
  /// canvas.
  private static func lineWidth(_ text: String, size: Double) -> Double {
    let font = NSFont.systemFont(ofSize: size)
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: [.font: font]))

    return CTLineGetTypographicBounds(line, nil, nil, nil)
  }

  private static func measured(
    _ text: String, font: [String: JSONValue]? = nil, wrap: Double? = nil
  )
    -> JSONValue
  {
    var fields: [String: JSONValue] = ["text": .string(text)]

    if let font { fields["font"] = .object(font) }
    if let wrap { fields["wrap-width"] = .number(wrap) }

    return .object(fields)
  }

  // MARK: measure-text

  /// Catches a reply that drops a string, answers out of order, or measures with something other
  /// than the font a string names. Each width matches a Core Text line built here, and the font
  /// defaults to the label's.
  func testMeasureTextAnswersEveryStringInOneReplyInOrder() {
    let canvas = harness()
    let reply = canvas.ok(
      "measure-text",
      [
        "strings": .array([
          Self.measured("Start"),
          Self.measured("Start and end", font: ["size": .number(28)]),
          Self.measured(""),
        ])
      ])
    let sizes = Self.sizes(reply)

    XCTAssertEqual(sizes.count, 3)
    XCTAssertEqual(
      Self.number(sizes[0], "width"), Self.lineWidth("Start", size: 14), accuracy: 0.01)
    XCTAssertEqual(
      Self.number(sizes[1], "width"), Self.lineWidth("Start and end", size: 28), accuracy: 0.01)
    XCTAssertEqual(Self.number(sizes[2], "width"), 0)

    for size in sizes {
      XCTAssertEqual(Self.number(size, "lines"), 1)
      XCTAssertGreaterThan(Self.number(size, "baseline"), 0)
      XCTAssertLessThan(Self.number(size, "baseline"), Self.number(size, "height"))
    }

    XCTAssertGreaterThan(Self.number(sizes[1], "height"), Self.number(sizes[0], "height"))
    XCTAssertEqual(Self.number(sizes[2], "height"), Self.number(sizes[0], "height"), accuracy: 0.01)
    XCTAssertFalse(canvas.applet.board.hasStaged(AppletCaller(grant: "driver 1")))
  }

  /// Catches a wrap width that is ignored, a line count that is wrong, a wrapped line that passes
  /// the width, and a line break in the text that is lost or doubled with a wrap width. A break of
  /// carriage return and line feed is one break.
  func testMeasureTextWrapsAtTheWidthAndCountsLines() {
    let canvas = harness()
    let text = "alpha beta gamma delta epsilon zeta"
    let wrap = Self.lineWidth("alpha beta", size: 14) + 1
    let reply = canvas.ok(
      "measure-text",
      [
        "strings": .array([
          Self.measured(text), Self.measured(text, wrap: wrap), Self.measured("one\ntwo"),
          Self.measured("one\ntwo", wrap: 1000), Self.measured("one\r\ntwo"),
        ])
      ])
    let sizes = Self.sizes(reply)
    let single = Self.number(sizes[0], "height")
    let wrapped = sizes[1]
    let lines = Self.number(wrapped, "lines")

    XCTAssertEqual(Self.number(sizes[0], "lines"), 1)
    XCTAssertGreaterThanOrEqual(lines, 3, "the wrap width was ignored")
    XCTAssertLessThanOrEqual(Self.number(wrapped, "width"), wrap)
    XCTAssertEqual(Self.number(wrapped, "height"), single * lines, accuracy: 0.01)
    XCTAssertEqual(
      Self.number(wrapped, "baseline"), Self.number(sizes[0], "baseline"), accuracy: 0.01)

    for size in sizes[2...] {
      XCTAssertEqual(Self.number(size, "lines"), 2, "\(size)")
      XCTAssertEqual(Self.number(size, "height"), single * 2, accuracy: 0.01)
    }
  }

  /// Catches a list past its bound that is cut or measured in part. It is refused by name.
  func testMeasureTextPastItsBoundIsRefusedByName() {
    let canvas = harness()
    let strings = Array(repeating: Self.measured("x"), count: CanvasSchema.maxMeasured + 1)
    let refused = canvas.failure("measure-text", ["strings": .array(strings)])

    XCTAssertEqual(refused.code, .badArgument)
    XCTAssertTrue(
      refused.message.contains("holds 257 values, and the most is 256"), refused.message)
  }

  /// Catches an example a driver author copies that the schema would refuse.
  func testTheMeasureAndBoundsExamplesFitTheirSchemas() throws {
    for name in ["measure-text", "bounds"] {
      let declared = try XCTUnwrap(CanvasSchema.schema.command(named: name))

      guard case .object(let example) = declared.example else { return XCTFail("\(name)") }

      XCTAssertNoThrow(try declared.arguments.validate(example, at: "the example"), name)
    }
  }

  /// Catches a read that does not hear the user's clear, which would leave a program staging on
  /// changes that are gone, or that hears it twice.
  func testMeasureTextHearsAUserClearOnce() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")
    canvas.applet.clearCanvas()

    let arguments: [String: JSONValue] = ["strings": .array([Self.measured("x")])]
    let refused = canvas.failure("measure-text", arguments)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertTrue(refused.message.contains("cleared the canvas"), refused.message)
    canvas.ok("measure-text", arguments)
  }

  // MARK: Drawing what was measured

  /// The texts of a reply's lines.
  private static func lineTexts(_ size: JSONValue?) -> [String] {
    guard case .array(let lines)? = size?["line-texts"] else { return [] }

    return lines.compactMap { if case .string(let text) = $0 { text } else { nil } }
  }

  /// Catches a wrapped measure a program cannot draw at the same breaks. The reply carries each
  /// line, with no spaces left at a wrapped line's end. Joined with line breaks, the lines measure
  /// the same with no wrap, and a text shape that draws them takes the same box.
  func testTheLinesMeasureTextReturnsDrawAtTheSameSize() throws {
    let canvas = harness()
    let text = "alpha beta gamma delta epsilon zeta"
    let wrap = Self.lineWidth("alpha beta", size: 14) + 1
    let wrapped = Self.sizes(
      canvas.ok("measure-text", ["strings": .array([Self.measured(text, wrap: wrap)])])
    )
    .first
    let lines = Self.lineTexts(wrapped)

    XCTAssertEqual(Double(lines.count), Self.number(wrapped, "lines"))
    XCTAssertEqual(lines.joined(separator: " "), text)
    XCTAssertFalse(lines.contains { $0.hasSuffix(" ") }, "\(lines)")

    let joined = lines.joined(separator: "\n")
    let again = Self.sizes(canvas.ok("measure-text", ["strings": .array([Self.measured(joined)])]))
      .first

    for key in ["width", "height", "lines", "baseline"] {
      XCTAssertEqual(Self.number(again, key), Self.number(wrapped, key), accuracy: 0.001, key)
    }

    XCTAssertEqual(Self.lineTexts(again), lines)

    canvas.ok(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("text"), "id": .string("t"), "anchor": Draw.point(100, 100),
          "text": .string(joined),
        ])))

    let box = bounds(canvas, "t").box

    XCTAssertEqual(Double(box.width), Self.number(wrapped, "width"), accuracy: 0.001)
    XCTAssertEqual(Double(box.height), Self.number(wrapped, "height"), accuracy: 0.001)
    XCTAssertEqual(
      Double(box.minY), 100 - Self.number(wrapped, "baseline"), accuracy: 0.001,
      "the anchor is not the first line's baseline")
  }

  /// Catches a text shape that draws text with line breaks on one line, or takes a box of another
  /// height than `measure-text` gives. A three-line text shape lays out to the same line count and
  /// height, and each line sits by its alignment at the anchor.
  func testATextShapeAndMeasureTextAgreeOnLinesAndHeight() throws {
    let canvas = harness()
    let text = "a\nbb\nccc"
    let size = Self.sizes(
      canvas.ok(
        "measure-text", ["strings": .array([Self.measured(text, font: ["size": .number(20)])])])
    ).first

    canvas.ok(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("text"), "id": .string("t"), "anchor": Draw.point(300, 200),
          "text": .string(text), "font": .object(["size": .number(20)]),
          "align": .string("end"),
        ])))

    let scene = canvas.applet.board.stagedScene(of: AppletCaller(grant: "driver 1"))
    let placement = try XCTUnwrap(scene.shape("t")?.textPlacement(measure: CanvasFonts()))

    XCTAssertEqual(Double(placement.origins.count), Self.number(size, "lines"))
    XCTAssertEqual(Double(placement.box.height), Self.number(size, "height"), accuracy: 0.001)
    XCTAssertEqual(placement.origins.first?.y, 200, "the first baseline left the anchor")

    for (origin, line) in zip(placement.origins, ["a", "bb", "ccc"]) {
      XCTAssertEqual(
        Double(origin.x) + Self.lineWidth(line, size: 20), 300, accuracy: 0.01,
        "\(line) does not end at the anchor")
    }

    XCTAssertEqual(bounds(canvas, "t").box, placement.box)
  }

  // MARK: Labels along a shape, on the model

  private static let small = CanvasFont(size: 10)

  /// A label "ab" in the fixed measure at size 10 with padding 4 is 12 wide and 12 tall, so its
  /// padded box is 20 by 20.
  private static func placement(
    of geometry: CanvasGeometry, fraction: Double = 0.5, offset: Double = 0,
    others: [CanvasShape] = []
  ) throws -> CanvasTextPlacement? {
    var scene = CanvasScene()

    for shape in others { try scene.add(shape, toLayer: "n") }

    let shape = CanvasShape(
      id: "s", geometry: geometry,
      label: CanvasLabel(text: "ab", font: small, fraction: fraction, offset: offset))

    try scene.add(shape, toLayer: "n")

    return scene.shape("s")?.labelPlacement(in: scene, measure: CanvasFixedMeasure())
  }

  /// Catches a label that does not sit at its fraction along a line, or sits at the start. By
  /// default it sits at the midpoint, with its lines in the middle of its padded box.
  func testALabelSitsAtTheMidpointByDefaultAndAtItsFraction() throws {
    let line = CanvasGeometry.line(from: CanvasPoint(x: 0, y: 100), to: CanvasPoint(x: 200, y: 100))

    let middle = try XCTUnwrap(Self.placement(of: line))

    XCTAssertEqual(middle.box, CGRect(x: 90, y: 90, width: 20, height: 20))
    XCTAssertEqual(middle.origins, [CGPoint(x: 94, y: 103)])

    let quarter = try XCTUnwrap(Self.placement(of: line, fraction: 0.25))

    XCTAssertEqual(quarter.box, CGRect(x: 40, y: 90, width: 20, height: 20))
  }

  /// Catches an offset whose sign picks no side, or the same side for every direction. A positive
  /// offset sits to the left of the way the shape runs: above a line drawn left to right, and to
  /// the right of a line drawn top to bottom, since y grows down. A negative one sits across.
  func testTheOffsetSignPicksTheSide() throws {
    let across = CanvasGeometry.line(
      from: CanvasPoint(x: 0, y: 100), to: CanvasPoint(x: 200, y: 100))
    let down = CanvasGeometry.line(from: CanvasPoint(x: 50, y: 0), to: CanvasPoint(x: 50, y: 200))

    XCTAssertEqual(try Self.placement(of: across, offset: 30)?.box.midY, 70)
    XCTAssertEqual(try Self.placement(of: across, offset: -30)?.box.midY, 130)
    XCTAssertEqual(try Self.placement(of: down, offset: 30)?.box.midX, 80)
    XCTAssertEqual(try Self.placement(of: down, offset: -30)?.box.midX, 20)
  }

  /// Catches a label on an open path that cuts across a curve's chord instead of following the
  /// curve, and a move between two pieces of a path that counts as length. A symmetric curve's
  /// midpoint is its apex. A path of two 100-unit pieces 500 units apart puts three quarters of
  /// its length in the middle of the second piece.
  func testALabelFollowsAnOpenPathsCurvesAndSkipsItsJumps() throws {
    let curve = CanvasGeometry.path([
      .move(to: CanvasPoint(x: 0, y: 0)),
      .quad(control: CanvasPoint(x: 100, y: 200), to: CanvasPoint(x: 200, y: 0)),
    ])
    let apex = try XCTUnwrap(Self.placement(of: curve))

    XCTAssertEqual(apex.box.midX, 100, accuracy: 0.5)
    XCTAssertEqual(apex.box.midY, 100, accuracy: 0.5)

    let pieces = CanvasGeometry.path([
      .move(to: CanvasPoint(x: 0, y: 0)), .line(to: CanvasPoint(x: 100, y: 0)),
      .move(to: CanvasPoint(x: 500, y: 500)), .line(to: CanvasPoint(x: 600, y: 500)),
    ])
    let late = try XCTUnwrap(Self.placement(of: pieces, fraction: 0.75))

    XCTAssertEqual(late.box.midX, 550, accuracy: 0.001)
    XCTAssertEqual(late.box.midY, 500, accuracy: 0.001)
  }

  /// Catches a line of no length whose label gets a direction that is not a number. The label sits
  /// on the point.
  func testALabelOnALineOfNoLengthSitsOnItsPoint() throws {
    let point = CanvasGeometry.line(from: CanvasPoint(x: 40, y: 40), to: CanvasPoint(x: 40, y: 40))
    let placement = try XCTUnwrap(Self.placement(of: point, offset: 10))

    XCTAssertEqual(placement.box.midX, 40)
    XCTAssertEqual(placement.box.midY, 30)
  }

  // MARK: Labels along a shape, through the canvas

  /// A line with a label, as a program writes it.
  private static func labeledLine(
    _ id: String, from: (Double, Double), to: (Double, Double), label: [String: JSONValue],
    clickable: Bool = false
  ) -> JSONValue {
    .object([
      "type": .string("line"), "id": .string(id), "from": Draw.point(from.0, from.1),
      "to": Draw.point(to.0, to.1), "label": .object(label),
      "style": .object(["clickable": .bool(clickable), "stroke-width": .number(6)]),
    ])
  }

  private static func labeledConnector(
    _ id: String, _ from: String, _ to: String, label: [String: JSONValue],
    waypoints: [JSONValue] = [], clickable: Bool = false
  ) -> JSONValue {
    .object([
      "type": .string("connector"), "id": .string(id), "from": .string(from), "to": .string(to),
      "waypoints": .array(waypoints), "label": .object(label),
      "style": .object(["clickable": .bool(clickable)]),
    ])
  }

  /// The box a `bounds` reply gives for one id, and its label's box.
  private func bounds(_ canvas: CanvasHarness, _ id: String, as grant: String = "driver 1")
    -> (box: CGRect, label: CGRect?)
  {
    let reply = canvas.ok("bounds", ["ids": .array([.string(id)])], as: grant)

    guard case .array(let list)? = reply["bounds"], let entry = list.first else {
      XCTFail("no bounds for \(id): \(reply)")
      return (.null, nil)
    }

    func rect(_ value: JSONValue?) -> CGRect? {
      guard let value else { return nil }

      return CGRect(
        x: Self.number(value, "x"), y: Self.number(value, "y"), width: Self.number(value, "width"),
        height: Self.number(value, "height"))
    }

    XCTAssertEqual(entry["id"], .string(id))

    return (rect(entry) ?? .null, rect(entry["label"]))
  }

  /// Catches a connector's label that cuts the bend instead of following the route, and one that
  /// stays put when a shape it joins moves. The bent route is the same on both sides of its
  /// waypoint, so its midpoint is the waypoint. A straight route from 140 to 400 has its midpoint
  /// at 270, and from 140 to 500 at 320.
  func testAConnectorLabelFollowsTheBentRouteAndMovesWithItsEnds() throws {
    let canvas = harness()
    let label: [String: JSONValue] = ["text": .string("edge")]

    canvas.ok(
      "add",
      Draw.add(
        "n", Draw.rect("a", x: 100, y: 200, width: 40, height: 40),
        Draw.rect("b", x: 400, y: 200, width: 40, height: 40),
        Self.labeledConnector("bent", "a", "b", label: label, waypoints: [Draw.point(270, 500)]),
        Self.labeledConnector("straight", "a", "b", label: label)))

    let bent = try XCTUnwrap(bounds(canvas, "bent").label)

    XCTAssertEqual(bent.midX, 270, accuracy: 0.001)
    XCTAssertEqual(bent.midY, 500, accuracy: 0.001)

    let straight = try XCTUnwrap(bounds(canvas, "straight").label)

    XCTAssertEqual(straight.midX, 270, accuracy: 0.001)
    XCTAssertEqual(straight.midY, 220, accuracy: 0.001)

    canvas.ok("update", ["shapes": .array([Draw.rect("b", x: 500, y: 200, width: 40, height: 40)])])

    let moved = try XCTUnwrap(bounds(canvas, "straight").label)

    XCTAssertEqual(moved.midX, 320, accuracy: 0.001, "the label stayed when its end moved")
  }

  /// Catches a label on a path that closes, which has no open length to sit along. It is refused
  /// by name, and nothing is staged.
  func testALabelOnAClosedPathIsRefused() {
    let canvas = harness()
    let refused = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("path"), "id": .string("loop"),
          "segments": .array([
            .object(["type": .string("move"), "to": Draw.point(0, 0)]),
            .object(["type": .string("line"), "to": Draw.point(50, 0)]),
            .object(["type": .string("close")]),
          ]),
          "label": .object(["text": .string("loop")]),
        ])))

    XCTAssertTrue(
      refused.message.contains("\"loop\" has a label and a close segment"), refused.message)
    XCTAssertFalse(canvas.applet.board.hasStaged(AppletCaller(grant: "driver 1")))
  }

  /// Catches a label along a line that does not draw, or whose background draws under the line
  /// instead of over it. Inside the label's box the capture shows the background and the text, and
  /// none of the blue line that runs through it.
  func testACaptureShowsALineLabelAndItsBackground() throws {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("line"), "id": .string("rule"), "from": Draw.point(100, 300),
          "to": Draw.point(700, 300),
          "style": .object(["stroke": .string("blue"), "stroke-width": .number(8)]),
          "label": .object([
            "text": .string("Label"), "font": .object(["size": .number(60)]),
            "padding": .number(16), "background": .string("peach"),
          ]),
        ])))
    canvas.ok("commit")

    let label = try XCTUnwrap(bounds(canvas, "rule").label)
    let image = try capture(canvas, CaptureRequest(target: .pane, scale: 1))
    let box = label.insetBy(dx: 3, dy: 3).applying(canvas.applet.canvas.sceneTransform)
    let outside = CGRect(x: 120, y: 290, width: 60, height: 20)
      .applying(canvas.applet.canvas.sceneTransform)

    XCTAssertGreaterThan(count(ThemePalette.latte[.peach], in: box, of: image), 100)
    XCTAssertGreaterThan(count(ThemePalette.latte[.text], in: box, of: image), 20)
    XCTAssertEqual(count(ThemePalette.latte[.blue], in: box, of: image), 0, "the line drew over")
    XCTAssertGreaterThan(count(ThemePalette.latte[.blue], in: outside, of: image), 5)
  }

  /// Catches a label background in a literal color that commits with no literal background, which
  /// could vanish against the pane.
  func testALiteralLabelBackgroundNeedsALiteralSceneBackground() {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n",
        Self.labeledLine(
          "l", from: (0, 0), to: (100, 0),
          label: ["text": .string("x"), "background": .string("#ff0000")])))

    let refused = canvas.failure("commit")

    XCTAssertTrue(refused.message.contains("literal color #ff0000"), refused.message)

    canvas.ok("set-background", ["color": .string("#ffffff")])
    canvas.ok("commit")
  }

  // MARK: Fitted shapes

  private static func fitted(
    _ type: String, _ id: String, text: String, padding: Double = 6,
    extra: [String: JSONValue] = [:]
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "type": .string(type), "id": .string(id),
      "label": .object([
        "text": .string(text), "font": .object(["size": .number(20)]),
        "padding": .number(padding), "fit": .bool(true),
      ]),
    ]

    fields[type == "rect" ? "origin" : "center"] = Draw.point(300, 300)

    return .object(fields.merging(extra) { $1 })
  }

  /// The width and height `measure-text` gives a label at size 20.
  private func measuredSize(_ canvas: CanvasHarness, _ text: String) -> (Double, Double) {
    let reply = canvas.ok(
      "measure-text", ["strings": .array([Self.measured(text, font: ["size": .number(20)])])])
    let size = Self.sizes(reply).first

    return (Self.number(size, "width"), Self.number(size, "height"))
  }

  /// Catches a fitted rectangle sized by anything other than the measure a program reads, or one
  /// that drops its padding. Its size is what `measure-text` answers plus the padding on each side,
  /// rounded up, for plain text and for text that needs font fallback alike.
  func testAFittedRectangleMatchesMeasureTextPlusItsPadding() throws {
    let canvas = harness()

    for (id, text) in [("plain", "Hello there"), ("mixed", "Hello 世界 😀")] {
      canvas.ok("add", Draw.add("n", Self.fitted("rect", id, text: text)))

      let (width, height) = measuredSize(canvas, text)
      let shape = canvas.applet.board.stagedScene(of: AppletCaller(grant: "driver 1")).shape(id)

      XCTAssertEqual(
        shape?.geometry,
        .rect(
          origin: CanvasPoint(x: 300, y: 300),
          size: CanvasSize(width: (width + 12).rounded(.up), height: (height + 12).rounded(.up)),
          cornerRadius: 0), id)
      XCTAssertEqual(shape?.label?.fit, true)
    }
  }

  /// Catches a fitted circle or ellipse too small to hold its padded label box. Every corner of the
  /// box lies inside the outline.
  func testAFittedCircleOrEllipseHoldsItsPaddedLabelBox() throws {
    let canvas = harness()
    let text = "Wide label"

    canvas.ok(
      "add",
      Draw.add("n", Self.fitted("circle", "c", text: text), Self.fitted("ellipse", "e", text: text))
    )

    let (width, height) = measuredSize(canvas, text)
    let halfWidth = (width + 12) / 2
    let halfHeight = (height + 12) / 2
    let scene = canvas.applet.board.stagedScene(of: AppletCaller(grant: "driver 1"))

    guard case .circle(_, let radius)? = scene.shape("c")?.geometry else { return XCTFail() }
    guard case .ellipse(_, let rx, let ry)? = scene.shape("e")?.geometry else { return XCTFail() }

    XCTAssertLessThanOrEqual(hypot(halfWidth, halfHeight), radius)
    XCTAssertLessThanOrEqual(
      halfWidth * halfWidth / (rx * rx) + halfHeight * halfHeight / (ry * ry), 1 + 1e-9)
  }

  /// Catches a fitted shape that keeps its first size when its label changes. An update that sends
  /// a longer label refits it, and a connector to it meets its new outline.
  func testUpdatingAFittedLabelRefitsAndAConnectorFollows() throws {
    let canvas = harness()
    let caller = AppletCaller(grant: "driver 1")

    canvas.ok(
      "add",
      Draw.add(
        "n", Self.fitted("rect", "node", text: "Hi"),
        Draw.rect("far", x: 100, y: 600, width: 20, height: 20),
        Draw.connector("edge", "far", "node")))

    let before = canvas.applet.board.stagedScene(of: caller)
    let firstRoute = try XCTUnwrap(before.shape("edge")?.route(in: before, measure: CanvasFonts()))

    canvas.ok(
      "update", ["shapes": .array([Self.fitted("rect", "node", text: "A much longer label")])])

    let (width, _) = measuredSize(canvas, "A much longer label")
    let after = canvas.applet.board.stagedScene(of: caller)
    let node = try XCTUnwrap(after.shape("node"))
    let box = node.bounds(in: after, measure: CanvasFonts())
    let route = try XCTUnwrap(after.shape("edge")?.route(in: after, measure: CanvasFonts()))
    let end = try XCTUnwrap(route.last)

    XCTAssertEqual(Double(box.width), (width + 12).rounded(.up), "the label did not refit")
    XCTAssertNotEqual(route.last, firstRoute.last, "the connector stayed on the old outline")

    let onEdge =
      abs(end.y - box.maxY) < 0.001 || abs(end.y - box.minY) < 0.001
      || abs(end.x - box.minX) < 0.001 || abs(end.x - box.maxX) < 0.001

    XCTAssertTrue(onEdge && box.insetBy(dx: -0.001, dy: -0.001).contains(end), "\(end) \(box)")
  }

  /// Catches a shape whose size the canvas would have to guess: fitted with a size of its own, or
  /// with no size and no fit, or an ellipse given one radius. Each is refused by name, and nothing
  /// is staged.
  func testFitWithASizeOrNoSizeWithoutFitIsRefusedByName() {
    let canvas = harness()

    let both = canvas.failure(
      "add",
      Draw.add(
        "n",
        Self.fitted(
          "rect", "a", text: "x",
          extra: ["size": .object(["width": .number(10), "height": .number(10)])])))

    XCTAssertTrue(
      both.message.contains("fit set to true and the field \"size\""), both.message)

    let radius = canvas.failure(
      "add", Draw.add("n", Self.fitted("circle", "c", text: "x", extra: ["radius": .number(4)])))

    XCTAssertTrue(radius.message.contains("the field \"radius\""), radius.message)

    let none = canvas.failure(
      "add",
      Draw.add(
        "n", .object(["type": .string("rect"), "id": .string("a"), "origin": Draw.point(0, 0)])))

    XCTAssertTrue(none.message.contains("the rect \"a\" has no field \"size\""), none.message)

    let half = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("ellipse"), "id": .string("e"), "center": Draw.point(0, 0),
          "radius-x": .number(5),
        ])))

    XCTAssertTrue(half.message.contains("has no field \"radius-y\""), half.message)
    XCTAssertFalse(canvas.applet.board.hasStaged(AppletCaller(grant: "driver 1")))
  }

  /// Catches a fit that only `add` runs. `replace-layer` fits a shape too.
  func testReplaceLayerFitsItsShapes() {
    let canvas = harness()

    canvas.ok("replace-layer", Draw.add("n", Self.fitted("rect", "a", text: "Hello")))

    let (width, _) = measuredSize(canvas, "Hello")
    let shape = canvas.applet.board.stagedScene(of: AppletCaller(grant: "driver 1")).shape("a")

    guard case .rect(_, let size, _)? = shape?.geometry else {
      return XCTFail("\(String(describing: shape))")
    }

    XCTAssertEqual(size.width, (width + 12).rounded(.up))
  }

  // MARK: bounds

  /// Catches a program that cannot size its nodes before it commits. `bounds` answers for a shape
  /// that is staged and fitted while the canvas still shows revision 0, and gives a line's label
  /// its own box, but not a rectangle's inside label.
  func testBoundsAnswersForAStagedFittedShapeBeforeTheCommit() throws {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n", Self.fitted("rect", "node", text: "Hello"),
        Self.labeledLine("rule", from: (0, 50), to: (100, 50), label: ["text": .string("x")])))

    let (width, height) = measuredSize(canvas, "Hello")
    let node = bounds(canvas, "node")

    XCTAssertEqual(
      node.box,
      CGRect(x: 300, y: 300, width: (width + 12).rounded(.up), height: (height + 12).rounded(.up)))
    XCTAssertNil(node.label, "an inside label got a box of its own")

    let rule = bounds(canvas, "rule")

    XCTAssertEqual(rule.box, CGRect(x: 0, y: 50, width: 100, height: 0))
    XCTAssertEqual(try XCTUnwrap(rule.label).midX, 50, accuracy: 0.001)

    XCTAssertEqual(canvas.ok("status")["revision"], .number(0))
  }

  /// Catches an id that is skipped or answered with a made-up box, and a connector with a missing
  /// end answered with a box that is not finite. Each is refused by name.
  func testBoundsNamesAnUnknownIdAndAConnectorsMissingEnd() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a"), Draw.connector("edge", "a", "gone")))

    let unknown = canvas.failure("bounds", ["ids": .array([.string("a"), .string("nope")])])

    XCTAssertTrue(unknown.message.contains("holds no id \"nope\""), unknown.message)

    let missing = canvas.failure("bounds", ["ids": .array([.string("edge")])])

    XCTAssertTrue(
      missing.message.contains("\"edge\" names the shape \"gone\""), missing.message)
  }

  /// Catches a `bounds` that shows one program another program's scene. While the first program
  /// owns it, a second program reads a fresh canvas, and the first program's id is unknown to it.
  func testASecondProgramsBoundsSeesNothingOfTheOwnersScene() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("box")))
    canvas.ok("commit")

    let refused = canvas.failure("bounds", ["ids": .array([.string("box")])], as: "driver 2")

    XCTAssertTrue(refused.message.contains("holds no id \"box\""), refused.message)
    XCTAssertEqual(bounds(canvas, "box").box, CGRect(x: 10, y: 10, width: 40, height: 30))
  }

  // MARK: One font fallback

  /// Catches measuring and drawing that pick fonts apart for characters the system font lacks. A
  /// string of Latin, CJK, and an emoji measures as wide as a Core Text line built here, wider than
  /// its Latin part alone, and every pixel it draws lies inside the box `measure-text` gives it. The emoji draws in its own colors, so any pixel that is not
  /// the background counts as ink.
  func testMeasuringAndDrawingShareOneFontFallback() throws {
    let canvas = harness()
    let mixed = "Hello 世界 😀"
    let reply = canvas.ok(
      "measure-text",
      [
        "strings": .array([
          Self.measured(mixed, font: ["size": .number(40)]),
          Self.measured("Hello", font: ["size": .number(40)]),
        ])
      ])
    let sizes = Self.sizes(reply)
    let width = Self.number(sizes[0], "width")

    XCTAssertEqual(width, Self.lineWidth(mixed, size: 40), accuracy: 0.01)
    XCTAssertGreaterThan(width, Self.number(sizes[1], "width") + 40)

    var scene = CanvasScene()

    try scene.add(
      CanvasShape(
        id: "t",
        geometry: .text(
          anchor: CanvasPoint(x: 100, y: 300), string: mixed, font: CanvasFont(size: 40),
          align: .start)),
      toLayer: "n")

    let image = try XCTUnwrap(Self.render(scene))
    let data = rgba(image)
    let base = ThemePalette.latte[.base]
    let box = CGRect(
      x: 100, y: 300 - Self.number(sizes[0], "baseline"), width: width,
      height: Self.number(sizes[0], "height")
    ).insetBy(dx: -2, dy: -2)
    var inside = 0
    var outside = 0

    for y in 0..<image.height {
      for x in 0..<image.width {
        let at = (y * image.width + x) * 4

        guard !close((data[at], data[at + 1], data[at + 2]), base) else { continue }

        if box.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
          inside += 1
        } else {
          outside += 1
        }
      }
    }

    XCTAssertGreaterThan(inside, 200, "the text drew nothing")
    XCTAssertEqual(outside, 0, "the text drew past the box measure-text gave it")
  }

  /// The scene drawn by the renderer at one pixel per scene unit, over its 800 by 600 extent.
  private static func render(_ scene: CanvasScene) -> CGImage? {
    guard
      let context = CGContext(
        data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 800 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    context.translateBy(x: 0, y: 600)
    context.scaleBy(x: 1, y: -1)
    CanvasRenderer.draw(scene, in: context, transform: .identity, appearance: .latte)

    return context.makeImage()
  }

  // MARK: Clicks on labels

  private func view(_ canvas: CanvasHarness, _ x: Double, _ y: Double) -> CGPoint {
    CGPoint(x: x, y: y).applying(canvas.applet.canvas.sceneTransform)
  }

  private func target(_ canvas: CanvasHarness, _ x: Double, _ y: Double) -> CanvasClickTarget? {
    canvas.applet.clickTarget(atViewPoint: view(canvas, x, y))
  }

  /// Catches a label along a line or a connector that takes no click, which would leave the text a
  /// user sees dead. Each label sits 40 units off its shape, past the stroke's reach, and a click
  /// on it names its shape.
  func testAClickOnALineOrConnectorLabelNamesItsShape() {
    let canvas = harness()
    let label: [String: JSONValue] = ["text": .string("edge"), "offset": .number(40)]

    canvas.ok(
      "add",
      Draw.add(
        "n",
        Self.labeledLine("rule", from: (100, 100), to: (300, 100), label: label, clickable: true),
        Draw.rect("a", x: 100, y: 300, width: 40, height: 40),
        Draw.rect("b", x: 400, y: 300, width: 40, height: 40),
        Self.labeledConnector("edge", "a", "b", label: label, clickable: true)))
    canvas.ok("commit")

    XCTAssertEqual(target(canvas, 200, 60)?.shapeID, "rule")
    XCTAssertEqual(target(canvas, 270, 280)?.shapeID, "edge")
    XCTAssertNil(target(canvas, 200, 30)?.shapeID, "a click past the label hit the line")
  }

  /// Catches a label of a shape that is not clickable that takes a click, or hides a clickable
  /// shape below it, and a label whose click ignores the drawing order. The topmost clickable shape
  /// a click hits takes it, label and all.
  func testALabelTakesClicksOnlyForAClickableShapeInDrawingOrder() {
    let canvas = harness()
    let label: [String: JSONValue] = ["text": .string("edge"), "offset": .number(40)]
    let clickable: [String: JSONValue] = ["clickable": .bool(true)]

    canvas.ok(
      "add",
      Draw.add(
        "n", Draw.rect("under", x: 150, y: 30, width: 100, height: 60, style: clickable),
        Self.labeledLine("quiet", from: (100, 100), to: (300, 100), label: label),
        Self.labeledLine("loud", from: (400, 100), to: (600, 100), label: label, clickable: true),
        Draw.rect("over", x: 450, y: 30, width: 100, height: 60, style: clickable),
        Self.labeledLine("top", from: (100, 400), to: (300, 400), label: label, clickable: true)))
    canvas.ok(
      "add",
      [
        "layer": .string("lower"),
        "shapes": .array([
          Draw.rect("low", x: 150, y: 330, width: 100, height: 60, style: clickable)
        ]),
      ])
    canvas.ok("set-layer-order", ["layers": .array([.string("lower"), .string("n")])])
    canvas.ok("commit")

    XCTAssertEqual(target(canvas, 200, 60)?.shapeID, "under", "a quiet label took the click")
    XCTAssertEqual(target(canvas, 500, 60)?.shapeID, "over", "a label below took the click")
    XCTAssertEqual(target(canvas, 200, 360)?.shapeID, "top", "a label above lost the click")
  }

  /// Catches a label of an ended run that still takes a click. A scene from an earlier run takes
  /// none.
  func testAnEndedRunsLabelTakesNoClick() {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n",
        Self.labeledLine(
          "rule", from: (100, 100), to: (300, 100),
          label: ["text": .string("edge"), "offset": .number(40)], clickable: true)))
    canvas.ok("commit")

    XCTAssertEqual(target(canvas, 200, 60)?.shapeID, "rule")

    canvas.applet.grantDidEnd(AppletCaller(grant: "driver 1"))

    XCTAssertNil(target(canvas, 200, 60))
  }
}
