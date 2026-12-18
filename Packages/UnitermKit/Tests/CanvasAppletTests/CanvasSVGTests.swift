import CoreGraphics
import Foundation
import Theme
import XCTest

@testable import CanvasModel

/// The SVG an export writes, built from the scene model with the fixed measure, so the numbers do
/// not hang on the fonts a machine has. Every expected value is worked out here by hand from the
/// fixed measure's rule: a character is six tenths of the size wide, a line is 1.2 sizes tall, and
/// the first baseline sits 0.9 sizes below a block's top.
///
/// The file is read back with Foundation's XML parser, so each test also proves it is well formed.
/// These cannot prove that a browser draws the file as the pane does. That is a hand check.
final class CanvasSVGTests: XCTestCase {
  private let measure = CanvasFixedMeasure()

  private func render(
    _ scene: CanvasScene, appearance: ThemeFlavor = .latte,
    maxBytes: Int = CanvasLimits.maxExportBytes
  ) throws -> Data {
    try CanvasSVG.render(scene, appearance: appearance, measure: measure, maxBytes: maxBytes)
  }

  /// A token's color in a flavor, from the theme's own palette.
  private func hex(_ token: ThemeToken, _ flavor: ThemeFlavor = .latte) -> String {
    let color = ThemePalette(flavor: flavor)[token]

    return String(format: "#%02x%02x%02x", color.red, color.green, color.blue)
  }

  /// The elements of the file in document order, each with its attributes and its text.
  private func parse(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws
    -> [SVGElement]
  {
    let record = SVGRecord()
    let parser = XMLParser(data: data)

    parser.delegate = record
    parser.shouldResolveExternalEntities = false

    XCTAssertTrue(
      parser.parse(), "the file does not parse: \(String(describing: parser.parserError))",
      file: file, line: line)

    return record.elements
  }

  /// The shapes' elements: everything after the root, the background, and the extent's clip.
  private func drawn(_ elements: [SVGElement]) -> [SVGElement] {
    Array(elements.dropFirst(3))
  }

  private func rect(
    _ id: String, x: Double = 0, y: Double = 0, width: Double = 100, height: Double = 60,
    corner: Double = 0, style: CanvasStyle = CanvasStyle(), label: CanvasLabel? = nil
  ) -> CanvasShape {
    CanvasShape(
      id: id,
      geometry: .rect(
        origin: CanvasPoint(x: x, y: y), size: CanvasSize(width: width, height: height),
        cornerRadius: corner), style: style, label: label)
  }

  // MARK: Shapes

  /// Catches a shape type the export leaves out, one drawn out of order, and a style field that is
  /// lost or spelled the way SVG would read differently. The rectangle is added first, to a layer
  /// the layer order then puts on top, so it draws last.
  func testEveryShapeTypeDrawsInLayerThenInsertionOrderWithItsStyles() throws {
    var scene = CanvasScene()
    let red = CanvasColor.token("red")

    try scene.add(
      rect(
        "r", x: 10, y: 20, width: 100, height: 50, corner: 8,
        style: CanvasStyle(
          stroke: .token("peach"), strokeWidth: 2, dash: [4, 2], fill: .token("blue"))),
      toLayer: "top")
    try scene.add(
      CanvasShape(
        id: "c", geometry: .circle(center: CanvasPoint(x: 300, y: 300), radius: 20),
        style: CanvasStyle(fill: red, opacity: 0.5)), toLayer: "bottom")
    try scene.add(
      CanvasShape(
        id: "e", geometry: .ellipse(center: CanvasPoint(x: 500, y: 300), radiusX: 30, radiusY: 10)),
      toLayer: "bottom")
    try scene.add(
      CanvasShape(
        id: "l", geometry: .line(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 5, y: 7.25)),
        style: CanvasStyle(strokeWidth: 0)), toLayer: "bottom")
    try scene.add(
      CanvasShape(
        id: "p",
        geometry: .path([
          .move(to: CanvasPoint(x: 0, y: 0)), .line(to: CanvasPoint(x: 10, y: 0)),
          .quad(control: CanvasPoint(x: 15, y: 5), to: CanvasPoint(x: 20, y: 0)),
          .cubic(
            control1: CanvasPoint(x: 25, y: 5), control2: CanvasPoint(x: 30, y: 5),
            to: CanvasPoint(x: 35, y: 0)),
          .close,
        ]), style: CanvasStyle(fill: .token("green"))), toLayer: "bottom")
    try scene.add(
      CanvasShape(
        id: "t",
        geometry: .text(
          anchor: CanvasPoint(x: 100, y: 200), string: "hi", font: CanvasFont(size: 10),
          align: .middle)), toLayer: "bottom")
    try scene.add(
      CanvasShape(
        id: "k",
        geometry: .connector(
          from: "c", to: "e", waypoints: [], startMarker: .none, endMarker: .arrow)),
      toLayer: "bottom")
    try scene.setLayerOrder(["bottom", "top"])

    let elements = drawn(try parse(render(scene)))

    XCTAssertEqual(
      elements.map(\.name),
      ["circle", "ellipse", "line", "path", "text", "polyline", "polygon", "rect"])

    let circle = elements[0].attributes

    XCTAssertEqual(circle["cx"], "300")
    XCTAssertEqual(circle["r"], "20")
    XCTAssertEqual(circle["fill"], hex(.red))
    XCTAssertEqual(circle["fill-opacity"], "0.5", "the opacity was lost on the fill")
    XCTAssertEqual(circle["stroke"], hex(.text), "the default stroke is not the text token")
    XCTAssertEqual(circle["stroke-width"], "1")
    XCTAssertEqual(circle["stroke-opacity"], "0.5", "the opacity was lost on the stroke")

    XCTAssertEqual(elements[1].attributes["rx"], "30")
    XCTAssertEqual(elements[1].attributes["ry"], "10")
    XCTAssertEqual(elements[1].attributes["fill"], "none", "an unfilled shape fills black")

    XCTAssertEqual(elements[2].attributes["y2"], "7.25")
    XCTAssertEqual(elements[2].attributes["stroke"], "none", "a stroke of width 0 still draws")
    XCTAssertEqual(elements[2].attributes["fill"], "none")

    XCTAssertEqual(elements[3].attributes["d"], "M0 0 L10 0 Q15 5 20 0 C25 5 30 5 35 0 Z")
    XCTAssertEqual(elements[3].attributes["fill"], hex(.green))

    XCTAssertEqual(elements[4].text, "hi")
    XCTAssertEqual(elements[4].attributes["x"], "100", "a middle text is not anchored at its x")
    XCTAssertEqual(elements[4].attributes["y"], "200", "the anchor's y is not the baseline")
    XCTAssertEqual(elements[4].attributes["text-anchor"], "middle")
    XCTAssertEqual(elements[4].attributes["fill"], hex(.text))

    XCTAssertEqual(elements[5].attributes["fill"], "none", "a connector fills its route")

    let box = elements[7].attributes

    XCTAssertEqual(box["x"], "10")
    XCTAssertEqual(box["y"], "20")
    XCTAssertEqual(box["width"], "100")
    XCTAssertEqual(box["height"], "50")
    XCTAssertEqual(box["rx"], "8")
    XCTAssertEqual(box["ry"], "8")
    XCTAssertEqual(box["fill"], hex(.blue))
    XCTAssertEqual(box["stroke"], hex(.peach))
    XCTAssertEqual(box["stroke-width"], "2")
    XCTAssertEqual(box["stroke-dasharray"], "4 2")
    XCTAssertEqual(box["stroke-linejoin"], "round", "SVG's miter join is not the pane's")
  }

  /// Catches a corner radius past half the rectangle's side, which SVG clamps on each axis apart,
  /// while the pane clamps both to the shorter side.
  func testACornerRadiusIsClampedAsThePaneClampsIt() throws {
    var scene = CanvasScene()

    try scene.add(rect("r", width: 100, height: 20, corner: 30), toLayer: "n")

    let box = drawn(try parse(render(scene)))[0].attributes

    XCTAssertEqual(box["rx"], "10")
    XCTAssertEqual(box["ry"], "10")
  }

  /// Catches a file that draws less or more than the extent, or a background that leaves part of
  /// the extent bare. The root takes the extent, the background fills all of it, and a nested
  /// `svg` of the same size clips every shape to it.
  func testTheRootTakesTheExtentTheBackgroundFillsItAndANestedSVGClipsToIt() throws {
    var scene = CanvasScene()

    scene.setExtent(CanvasSize(width: 640, height: 480.5))
    try scene.add(rect("r", x: 600, y: 400, width: 200, height: 200), toLayer: "n")

    let elements = try parse(render(scene))
    let root = elements[0].attributes
    let background = elements[1].attributes
    let clip = elements[2].attributes

    XCTAssertEqual(elements[0].name, "svg")
    XCTAssertEqual(root["xmlns"], "http://www.w3.org/2000/svg")
    XCTAssertEqual(root["width"], "640")
    XCTAssertEqual(root["height"], "480.5")
    XCTAssertEqual(root["viewBox"], "0 0 640 480.5")

    XCTAssertEqual(elements[1].name, "rect")
    XCTAssertEqual(background["x"], "0")
    XCTAssertEqual(background["y"], "0")
    XCTAssertEqual(background["width"], "640")
    XCTAssertEqual(background["height"], "480.5")
    XCTAssertEqual(background["fill"], hex(.base))

    XCTAssertEqual(elements[2].name, "svg")
    XCTAssertEqual(clip["width"], "640")
    XCTAssertEqual(clip["height"], "480.5")
    XCTAssertEqual(clip["viewBox"], "0 0 640 480.5")
    XCTAssertEqual(clip["overflow"], "hidden")
    XCTAssertEqual(elements[3].depth, 2, "a shape sits outside the extent's clip")
  }

  // MARK: Labels

  /// Catches an inside label that is placed apart from the pane, aligned wrongly, or not clipped to
  /// its padded box. The rectangle is 100 by 60, so the padded box is 92 by 52 from 4,4. The two
  /// lines of size 10 make a block 24 tall, whose top is 30 - 12 = 18, so the baselines sit at
  /// 18 + 9 = 27 and 39.
  func testAnInsideLabelSitsWhereTheModelPlacesItClippedToItsPaddedBox() throws {
    var scene = CanvasScene()

    try scene.add(
      rect("r", label: CanvasLabel(text: "A\nBB", font: CanvasFont(size: 10), align: .start)),
      toLayer: "n")

    let elements = drawn(try parse(render(scene)))

    XCTAssertEqual(elements.map(\.name), ["rect", "svg", "text", "text"])

    let clip = elements[1].attributes

    XCTAssertEqual(clip["x"], "4")
    XCTAssertEqual(clip["y"], "4")
    XCTAssertEqual(clip["width"], "92")
    XCTAssertEqual(clip["height"], "52")
    XCTAssertEqual(clip["viewBox"], "4 4 92 52", "the clip moved the label's coordinates")
    XCTAssertEqual(elements[2].text, "A")
    XCTAssertEqual(elements[2].attributes["x"], "4")
    XCTAssertEqual(elements[2].attributes["y"], "27")
    XCTAssertEqual(elements[2].attributes["fill"], hex(.text))
    XCTAssertEqual(elements[3].text, "BB")
    XCTAssertEqual(elements[3].attributes["y"], "39")
    XCTAssertEqual(elements[3].depth, elements[1].depth + 1, "the line is outside the clip")
  }

  /// Catches a label along a line that is placed apart from the pane, or whose background is lost
  /// or drawn over its text. The line runs from 0,100 to 200,100, so the label's middle is 100,100.
  /// "mid" in size 10 is 18 wide and 12 tall, so with a padding of 2 its box is 22 by 16 from
  /// 89,92, and its baseline sits at 92 + 2 + 9 = 103.
  func testALabelAlongALineSitsWhereTheModelPlacesItOverItsBackground() throws {
    var scene = CanvasScene()

    try scene.add(
      CanvasShape(
        id: "l", geometry: .line(from: CanvasPoint(x: 0, y: 100), to: CanvasPoint(x: 200, y: 100)),
        label: CanvasLabel(
          text: "mid", font: CanvasFont(size: 10), padding: 2, background: .token("surface1"))),
      toLayer: "n")

    let elements = drawn(try parse(render(scene)))

    XCTAssertEqual(elements.map(\.name), ["line", "rect", "text"])

    let background = elements[1].attributes

    XCTAssertEqual(background["x"], "89")
    XCTAssertEqual(background["y"], "92")
    XCTAssertEqual(background["width"], "22")
    XCTAssertEqual(background["height"], "16")
    XCTAssertEqual(background["fill"], hex(.surface1))
    XCTAssertEqual(elements[2].text, "mid")
    XCTAssertEqual(elements[2].attributes["x"], "100")
    XCTAssertEqual(elements[2].attributes["y"], "103")
    XCTAssertEqual(elements[2].attributes["text-anchor"], "middle")
  }

  /// Catches a label on a round or rounded outline whose corners show past the outline, as the pane
  /// never lets them. A circle always clips through a path. A rectangle does only when its corner
  /// cuts the padded box: at a padding of 4, a radius of 20 cuts it and a radius of 8 does not.
  func testALabelOnARoundOutlineIsClippedToTheOutline() throws {
    var scene = CanvasScene()
    let label = CanvasLabel(text: "x", font: CanvasFont(size: 10))

    try scene.add(
      CanvasShape(
        id: "c", geometry: .circle(center: CanvasPoint(x: 50, y: 50), radius: 30), label: label),
      toLayer: "n")
    try scene.add(rect("tight", y: 100, corner: 20, label: label), toLayer: "n")
    try scene.add(rect("loose", y: 200, corner: 8, label: label), toLayer: "n")

    let elements = drawn(try parse(render(scene)))
    let clips = elements.filter { $0.name == "clipPath" }

    XCTAssertEqual(clips.map { $0.attributes["id"] }, ["clip-1", "clip-2"])
    XCTAssertEqual(
      elements.filter { $0.name == "g" }.map { $0.attributes["clip-path"] },
      ["url(#clip-1)", "url(#clip-2)"])

    let outlines = elements.indices.filter { elements[$0].name == "clipPath" }.map {
      elements[$0 + 1].name
    }

    XCTAssertEqual(outlines, ["circle", "rect"])
  }

  // MARK: Markers

  /// Catches markers drawn apart from the pane's. The boxes' centers sit at 20,15 and 120,15, so
  /// the route runs from 40,15 to 100,15. At a stroke of 2 the arrow is 8 long and 3.6 to each
  /// side, and the dot's radius is 3. The pane draws the same figures from the same model code.
  func testMarkersUseTheSharedGeometry() throws {
    var scene = CanvasScene()

    try scene.add(rect("a", width: 40, height: 30), toLayer: "n")
    try scene.add(rect("b", x: 100, width: 40, height: 30), toLayer: "n")

    let edge = CanvasShape(
      id: "edge",
      geometry: .connector(from: "a", to: "b", waypoints: [], startMarker: .dot, endMarker: .arrow),
      style: CanvasStyle(stroke: .token("mauve"), strokeWidth: 2))

    try scene.add(edge, toLayer: "n")

    let elements = drawn(try parse(render(scene)))

    XCTAssertEqual(elements.map(\.name), ["rect", "rect", "polyline", "polygon", "circle"])
    XCTAssertEqual(elements[2].attributes["points"], "40,15 100,15")
    XCTAssertEqual(elements[3].attributes["points"], "100,15 92,18.6 92,11.4")
    XCTAssertEqual(elements[3].attributes["fill"], hex(.mauve))
    XCTAssertEqual(elements[4].attributes["cx"], "40")
    XCTAssertEqual(elements[4].attributes["cy"], "15")
    XCTAssertEqual(elements[4].attributes["r"], "3")
  }

  // MARK: Colors

  /// Catches tokens resolved in one flavor whatever the appearance, and a literal background whose
  /// tokens follow the app instead of the background's brightness.
  func testTokensResolveInTheAppearanceAndALiteralBackgroundPicksItsOwnFlavor() throws {
    var scene = CanvasScene()

    try scene.add(rect("r", style: CanvasStyle(fill: .token("blue"))), toLayer: "n")

    let latte = try parse(render(scene, appearance: .latte))
    let mocha = try parse(render(scene, appearance: .mocha))

    XCTAssertEqual(latte[1].attributes["fill"], hex(.base, .latte))
    XCTAssertEqual(latte[3].attributes["fill"], hex(.blue, .latte))
    XCTAssertEqual(mocha[1].attributes["fill"], hex(.base, .mocha))
    XCTAssertEqual(mocha[3].attributes["fill"], hex(.blue, .mocha))

    scene.setBackground(.literal(red: 0, green: 0, blue: 0, alpha: 0xFF))

    let dark = try parse(render(scene, appearance: .latte))

    XCTAssertEqual(dark[1].attributes["fill"], "#000000")
    XCTAssertEqual(
      dark[3].attributes["fill"], hex(.blue, .mocha), "a black background took Latte's tokens")
  }

  /// Catches a translucent background written with an opacity and nothing under it, which a reader
  /// shows over its own page, while the pane shows it over its surround. The file writes the blend
  /// the pane shows. Black at a fifth of full alpha over Latte's mantle keeps four fifths of the
  /// mantle in each channel.
  ///
  /// It also catches tokens that resolve by the background's own color, black here, rather than by
  /// the light blend the drawing sits on.
  func testATranslucentBackgroundIsWrittenAsThePaneShowsIt() throws {
    var scene = CanvasScene()
    let mantle = ThemePalette(flavor: .latte)[.mantle]
    let blend = { (channel: UInt8) in Int((Double(channel) * 0.8).rounded()) }

    scene.setBackground(.literal(red: 0, green: 0, blue: 0, alpha: 0x33))
    try scene.add(rect("r", style: CanvasStyle(fill: .token("blue"))), toLayer: "n")

    let elements = try parse(render(scene, appearance: .latte))

    XCTAssertEqual(
      elements[1].attributes["fill"],
      String(format: "#%02x%02x%02x", blend(mantle.red), blend(mantle.green), blend(mantle.blue)))
    XCTAssertNil(elements[1].attributes["fill-opacity"], "the background is not opaque")
    XCTAssertEqual(
      elements[3].attributes["fill"], hex(.blue, .latte),
      "tokens resolved by the black, not the light blend")
    XCTAssertEqual(scene.tokenFlavor(appearance: .latte), .latte)
    XCTAssertEqual(scene.tokenFlavor(appearance: .mocha), .mocha, "over Mocha's mantle it is dark")
  }

  // MARK: Safety

  /// Catches a program string that breaks out of its text, a script or a foreign object in the
  /// file, an event or link attribute, an id built from program data, and a character XML forbids
  /// that would stop a reader. Every string comes back as it was sent, except the forbidden
  /// characters, which read as U+FFFD.
  func testHostileStringsComeOutEscapedAndTheFileRunsNoScript() throws {
    var scene = CanvasScene()
    let markup = "</text><script>alert(1)</script>"
    let quotes = "\"' & <b onload=\"x\">"
    let forbidden = "a\u{1}b\u{FFFE}c"

    try scene.add(
      rect(
        "\"><script>alert(2)</script>", label: CanvasLabel(text: markup, font: CanvasFont(size: 4))
      ), toLayer: "onload=\"alert(3)\"")
    try scene.add(
      CanvasShape(
        id: "<foreignObject>",
        geometry: .text(
          anchor: CanvasPoint(x: 0, y: 300), string: quotes + "\n" + forbidden, font: CanvasFont(),
          align: .start)), toLayer: "href=\"javascript:alert(4)\"")
    try scene.add(
      CanvasShape(
        id: "round", geometry: .circle(center: CanvasPoint(x: 300, y: 300), radius: 50),
        label: CanvasLabel(text: markup)), toLayer: "style")

    let data = try render(scene)
    let elements = try parse(data)
    let names = Set(elements.map { $0.name.lowercased() })

    XCTAssertTrue(
      names.isDisjoint(with: ["script", "foreignobject", "style", "a", "use"]), "\(names)")

    for element in elements {
      for name in element.attributes.keys {
        XCTAssertFalse(name.lowercased().hasPrefix("on"), "an event attribute: \(name)")
        XCTAssertFalse(name.lowercased().contains("href"), "a link attribute: \(name)")
      }

      if let id = element.attributes["id"] {
        XCTAssertNotNil(id.wholeMatch(of: /clip-\d+/), "an id from program data: \(id)")
      }
    }

    let texts = elements.filter { $0.name == "text" }.map(\.text)

    XCTAssertEqual(texts, [markup, quotes, "a\u{FFFD}b\u{FFFD}c", markup])
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("DOCTYPE"))
  }

  /// Catches a shape id or a layer name that reaches the file, in an id, a class, or a comment.
  func testNoShapeIDOrLayerNameAppearsInTheFile() throws {
    var scene = CanvasScene()

    try scene.add(rect("zq-box-7781", label: CanvasLabel(text: "box")), toLayer: "zq-layer-4412")
    try scene.add(
      CanvasShape(
        id: "zq-dot-5523", geometry: .circle(center: CanvasPoint(x: 300, y: 300), radius: 20),
        label: CanvasLabel(text: "dot")), toLayer: "zq-layer-9934")
    try scene.add(
      CanvasShape(
        id: "zq-edge-1187",
        geometry: .connector(
          from: "zq-box-7781", to: "zq-dot-5523", waypoints: [], startMarker: .none,
          endMarker: .arrow), label: CanvasLabel(text: "edge")), toLayer: "zq-layer-4412")

    let text = String(decoding: try render(scene), as: UTF8.self)

    XCTAssertFalse(text.contains("zq-"), text)
  }

  /// Catches an id the export adds where no clip needs one. A scene of rectangles, a labeled one
  /// included, and lines clips with nested `svg` elements alone.
  func testARectangleAndLineSceneHasNoID() throws {
    var scene = CanvasScene()

    try scene.add(rect("r", label: CanvasLabel(text: "box")), toLayer: "n")
    try scene.add(
      CanvasShape(
        id: "l", geometry: .line(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 50, y: 50)),
        label: CanvasLabel(text: "line")), toLayer: "n")

    XCTAssertFalse(String(decoding: try render(scene), as: UTF8.self).contains("id="))
  }

  /// Catches a font that names only a face a reader may lack. Each family ends in a generic one,
  /// and bold reads as bold.
  func testEveryFontEndsInAGenericFamily() throws {
    var scene = CanvasScene()
    let generic: [CanvasFontFamily: String] = [
      .system: "sans-serif", .monospaced: "monospace", .serif: "serif",
    ]

    for (index, family) in CanvasFontFamily.allCases.enumerated() {
      try scene.add(
        CanvasShape(
          id: "t\(index)",
          geometry: .text(
            anchor: CanvasPoint(x: 0, y: Double(index) * 20 + 20), string: family.rawValue,
            font: CanvasFont(weight: .bold, family: family), align: .start)), toLayer: "n")
    }

    let texts = drawn(try parse(render(scene)))

    XCTAssertEqual(texts.count, CanvasFontFamily.allCases.count)

    for (element, family) in zip(texts, CanvasFontFamily.allCases) {
      let last = element.attributes["font-family"]?.split(separator: ",").last?
        .trimmingCharacters(in: .whitespaces)

      XCTAssertEqual(last, generic[family], "\(family)")
      XCTAssertEqual(element.attributes["font-weight"], "bold")
      XCTAssertEqual(element.attributes["xml:space"], "preserve")
    }
  }

  // MARK: The bound

  /// Catches an export that builds a file past the bound before refusing it, or that cuts it to
  /// fit. Each text shape's 2,048 lines write about 250 KiB, so 100 of them pass 16 MiB. The
  /// build stops at the first element past the bound, long before it lays out the last shape.
  func testAnExportPastTheBoundIsRefusedByNameAndStopsEarly() throws {
    var scene = CanvasScene()
    let text = String(repeating: "x\n", count: 2048)

    for index in 0..<100 {
      try scene.add(
        CanvasShape(
          id: "t\(index)",
          geometry: .text(
            anchor: CanvasPoint(x: 0, y: 20), string: text, font: CanvasFont(), align: .start)),
        toLayer: "n")
    }

    let counting = CountingMeasure()

    XCTAssertThrowsError(
      try CanvasSVG.render(
        scene, appearance: .latte, measure: counting, maxBytes: CanvasLimits.maxExportBytes)
    ) { error in
      XCTAssertEqual(
        error as? CanvasSVGError, .tooLarge(maxBytes: CanvasLimits.maxExportBytes))
      XCTAssertTrue(
        (error as? CanvasSVGError)?.message.contains("16777216 bytes") == true, "\(error)")
    }

    XCTAssertGreaterThan(counting.layouts, 0)
    XCTAssertLessThan(counting.layouts, 100, "the build went on past the bound")
  }

  /// Catches a bound that refuses the largest scene a canvas may hold of plain shapes.
  func testTwentyThousandPlainShapesFit() throws {
    var scene = CanvasScene()

    for index in 0..<CanvasLimits.maxShapes {
      try scene.add(
        rect(
          "r\(index)", x: Double(index % 200) * 4, y: Double(index / 200) * 6, width: 3, height: 5,
          style: CanvasStyle(fill: .token("blue"))), toLayer: "n")
    }

    let text = String(decoding: try render(scene), as: UTF8.self)

    XCTAssertEqual(text.components(separatedBy: "<rect ").count - 1, CanvasLimits.maxShapes + 1)
  }

  /// Catches a number written with a locale's decimal comma, an exponent, a trailing zero, a
  /// negative zero, or a value that is not finite, any of which a reader may refuse.
  func testNumbersAreWrittenWithoutLocaleOrExponent() {
    let cases: [(Double, String)] = [
      (1234.5, "1234.5"), (-0.25, "-0.25"), (2, "2"), (0.1 + 0.2, "0.3"), (0.0004, "0"),
      (-0.0004, "0"), (-0.0, "0"), (10_000_000, "10000000"), (1e-7, "0"), (3.05, "3.05"),
      (.nan, "0"), (.infinity, "0"),
    ]

    for (value, expected) in cases {
      XCTAssertEqual(svgNumber(value), expected, "\(value)")
    }
  }
}

/// One element of a parsed file: its name, its attributes, its text, and how deep it sits.
struct SVGElement {
  let name: String
  let attributes: [String: String]
  let depth: Int
  var text = ""
}

/// Collects a file's elements in document order.
final class SVGRecord: NSObject, XMLParserDelegate {
  private(set) var elements: [SVGElement] = []
  private var open: [Int] = []

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
  ) {
    elements.append(SVGElement(name: elementName, attributes: attributeDict, depth: open.count))
    open.append(elements.count - 1)
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    guard let index = open.last else { return }

    elements[index].text += string
  }

  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    open.removeLast()
  }
}

/// The fixed measure, counting the layouts asked of it.
final class CountingMeasure: CanvasTextMeasuring, @unchecked Sendable {
  private let fixed = CanvasFixedMeasure()
  private(set) var layouts = 0

  func size(of string: String, font: CanvasFont) -> (width: Double, ascent: Double, descent: Double)
  {
    fixed.size(of: string, font: font)
  }

  func layout(of string: String, font: CanvasFont, wrapWidth: Double?) -> CanvasTextBlock {
    layouts += 1

    return fixed.layout(of: string, font: font, wrapWidth: wrapWidth)
  }
}
