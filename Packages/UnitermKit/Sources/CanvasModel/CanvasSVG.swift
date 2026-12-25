import CoreGraphics
import Foundation
import ThemeCore

/// Why an SVG export was not made.
public enum CanvasSVGError: Error, Equatable, Sendable {
  /// The file would pass the bound, in bytes. Nothing past the bound was built.
  case tooLarge(maxBytes: Int)

  /// The task that built the file was cancelled, as when its pane closed.
  case cancelled

  /// The output could not take the bytes, as when a disk is full. The text says why.
  case writeFailed(String)

  /// The file at the target was not the one the writer expected, so it was left as it was. The
  /// text says what was found.
  case targetChanged(String)

  /// A sentence tail a reply or a notice carries as it is. It names the bound.
  public var message: String {
    switch self {
    case .tooLarge(let maxBytes):
      return "the scene makes an SVG file larger than \(maxBytes) bytes, the most an export may "
        + "be. Nothing was exported"

    case .cancelled:
      return "the export stopped before it finished. Nothing was exported"

    case .writeFailed(let reason):
      return "the file could not be written: \(reason). Nothing was exported"

    case .targetChanged(let found):
      return found
    }
  }
}

/// Where an SVG export's bytes go, in order. A program's export keeps them in a bounded buffer,
/// and the user's streams them to a file.
public protocol CanvasSVGOutput {
  /// Takes the next bytes of the file. The closing tags, which `finish` takes, are still to come.
  /// Throwing stops the export.
  mutating func append(_ text: String) throws(CanvasSVGError)

  /// Takes the closing tags, the last bytes of the file.
  mutating func finish(_ text: String) throws(CanvasSVGError)
}

/// The whole file in memory, never past `maxBytes`. It refuses the first bytes that would leave no
/// room for the closing tags under the bound, so an oversized file is never built.
public struct CanvasSVGBuffer: CanvasSVGOutput {
  public let maxBytes: Int
  public private(set) var data = Data()

  public init(maxBytes: Int) {
    self.maxBytes = maxBytes
    data.reserveCapacity(min(maxBytes, 1 << 16))
  }

  public mutating func append(_ text: String) throws(CanvasSVGError) {
    guard data.count + text.utf8.count + CanvasSVG.tail.utf8.count <= maxBytes else {
      throw .tooLarge(maxBytes: maxBytes)
    }

    data.append(contentsOf: text.utf8)
  }

  public mutating func finish(_ text: String) throws(CanvasSVGError) {
    data.append(contentsOf: text.utf8)
  }
}

/// Writes a scene as an SVG file, from the scene model, the way the pane draws it.
///
/// The file holds the whole extent, the background painted across it, and every shape in draw
/// order, each followed by its label, clipped to the extent. Colors resolve in the flavor the pane
/// would draw with, and always read `#rrggbb`. Opacity multiplies into each fill and stroke, as the
/// pane draws each one with the shape's alpha.
///
/// Program strings reach the file only as text content, escaped, with any character XML forbids
/// replaced by U+FFFD. Shape ids and layer names never reach it. The only ids are `clip-N`, made
/// here for labels clipped to a round or rounded outline. The file has no DOCTYPE, style, script,
/// foreign object, link, or event attribute.
///
/// Fonts name a generic family last, so any reader has a fallback. Text lines sit where the pane's
/// fonts place them, anchored by their alignment, so a reader's own fonts keep the alignment.
///
/// It needs no AppKit, so it runs off the main thread. It checks for cancellation before each
/// shape. It writes into an output one element at a time, so it holds no more of the file than the
/// output keeps.
public enum CanvasSVG {
  /// The file in memory, refused once it would pass `maxBytes`. A program's export reads this.
  public static func render(
    _ scene: CanvasScene, appearance: ThemeFlavor, measure: any CanvasTextMeasuring,
    maxBytes: Int
  ) throws(CanvasSVGError) -> Data {
    var buffer: any CanvasSVGOutput = CanvasSVGBuffer(maxBytes: maxBytes)

    try render(scene, appearance: appearance, measure: measure, into: &buffer)

    return (buffer as? CanvasSVGBuffer)?.data ?? Data()
  }

  /// Writes the file into `output`, element by element, and finishes it with the closing tags.
  public static func render(
    _ scene: CanvasScene, appearance: ThemeFlavor, measure: any CanvasTextMeasuring,
    into writer: inout any CanvasSVGOutput
  ) throws(CanvasSVGError) {
    let flavor = scene.tokenFlavor(appearance: appearance)
    let width = svgNumber(scene.extent.width)
    let height = svgNumber(scene.extent.height)
    let box = "x=\"0\" y=\"0\" width=\"\(width)\" height=\"\(height)\""

    try writer.append(
      "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" "
        + "viewBox=\"0 0 \(width) \(height)\">\n")
    try writer.append(
      "<rect \(box)\(fill(scene.resolvedBackground(appearance: appearance), opacity: 1))/>\n")
    try writer.append("<svg \(box) viewBox=\"0 0 \(width) \(height)\" overflow=\"hidden\">\n")

    var context = Context(scene: scene, flavor: flavor, measure: measure)

    for shape in scene.drawOrder {
      guard !Task.isCancelled else { throw .cancelled }

      try context.write(shape, to: &writer)
    }

    try writer.finish(Self.tail)
  }

  /// The closing tags every file ends with.
  static let tail = "</svg>\n</svg>\n"

  /// What every shape is written against: the scene, the flavor tokens resolve in, the measure, and
  /// the next clip id.
  private struct Context {
    let scene: CanvasScene
    let flavor: ThemeFlavor
    let measure: any CanvasTextMeasuring
    var clips = 0

    init(scene: CanvasScene, flavor: ThemeFlavor, measure: any CanvasTextMeasuring) {
      self.scene = scene
      self.flavor = flavor
      self.measure = measure
    }

    private var textColor: CanvasResolvedColor {
      CanvasColor.token(ThemeToken.text.rawValue).resolved(in: flavor)
    }

    mutating func write(_ shape: CanvasShape, to writer: inout any CanvasSVGOutput)
      throws(CanvasSVGError)
    {
      let opacity = min(max(shape.style.opacity ?? 1, 0), 1)

      try writeOwn(shape, opacity: opacity, to: &writer)

      guard let label = shape.label,
        let placement = shape.labelPlacement(in: scene, measure: measure)
      else { return }

      if shape.labelsInside {
        try writeInside(label, at: placement, of: shape, opacity: opacity, to: &writer)
      } else {
        if let background = label.background {
          try writer.append(
            "<rect \(CanvasSVG.rectAttributes(placement.box))"
              + "\(CanvasSVG.fill(background.resolved(in: flavor), opacity: opacity))/>\n")
        }

        try writeLines(
          placement, font: label.font, align: .middle, color: textColor, opacity: opacity,
          to: &writer)
      }
    }

    private func writeOwn(
      _ shape: CanvasShape, opacity: Double, to writer: inout any CanvasSVGOutput
    )
      throws(CanvasSVGError)
    {
      let style = shape.style
      let strokeColor = (style.stroke ?? .token(ThemeToken.text.rawValue)).resolved(in: flavor)

      if case .text(_, _, let font, let align) = shape.geometry {
        guard let placement = shape.textPlacement(measure: measure) else { return }

        try writeLines(
          placement, font: font, align: align,
          color: (style.fill ?? .token(ThemeToken.text.rawValue)).resolved(in: flavor),
          opacity: opacity, to: &writer)

        return
      }

      let fillColor = shape.isOpen ? nil : style.fill?.resolved(in: flavor)
      let paint =
        CanvasSVG.fill(fillColor, opacity: opacity)
        + CanvasSVG.stroke(
          strokeColor, width: style.strokeWidth ?? 1, dash: style.dash, opacity: opacity)

      guard let element = CanvasSVG.outline(of: shape, in: scene, measure: measure) else { return }

      try writer.append("<\(element)\(paint)/>\n")

      for figure in shape.markerFigures(in: scene, measure: measure) {
        let markerFill = CanvasSVG.fill(strokeColor, opacity: opacity)

        switch figure {
        case .triangle(let tip, let left, let right):
          let points = [tip, left, right].map(CanvasSVG.pair).joined(separator: " ")

          try writer.append("<polygon points=\"\(points)\"\(markerFill)/>\n")

        case .dot(let center, let radius):
          try writer.append(
            "<circle cx=\"\(svgNumber(center.x))\" cy=\"\(svgNumber(center.y))\" "
              + "r=\"\(svgNumber(radius))\"\(markerFill)/>\n")
        }
      }
    }

    /// A label inside a rectangle, circle, or ellipse, clipped as the pane clips it: to the
    /// shape's box less the padding, and to the outline. A nested `svg` clips to the box. A round or
    /// rounded outline that the box would pass also clips through a `clip-N` path.
    private mutating func writeInside(
      _ label: CanvasLabel, at placement: CanvasTextPlacement, of shape: CanvasShape,
      opacity: Double, to writer: inout any CanvasSVGOutput
    ) throws(CanvasSVGError) {
      let inner = shape.bounds(in: scene, measure: measure)
        .insetBy(dx: label.padding, dy: label.padding)

      guard inner.width > 0, inner.height > 0,
        let outline = CanvasSVG.outline(of: shape, in: scene, measure: measure)
      else { return }

      var clip: String?

      if CanvasSVG.outlineCuts(shape, inner: inner) {
        clips += 1

        let id = "clip-\(clips)"

        try writer.append("<clipPath id=\"\(id)\"><\(outline)/></clipPath>\n")
        try writer.append("<g clip-path=\"url(#\(id))\">\n")
        clip = id
      }

      let viewBox = [inner.minX, inner.minY, inner.width, inner.height].map { svgNumber($0) }
        .joined(separator: " ")

      try writer.append(
        "<svg \(CanvasSVG.rectAttributes(inner)) viewBox=\"\(viewBox)\" overflow=\"hidden\">\n")
      try writeLines(
        placement, font: label.font, align: label.align, color: textColor, opacity: opacity,
        to: &writer)
      try writer.append("</svg>\n")

      if clip != nil { try writer.append("</g>\n") }
    }

    /// One `text` element for each line that draws something, its x at the line's anchor for the
    /// alignment, and its y on the line's baseline.
    private func writeLines(
      _ placement: CanvasTextPlacement, font: CanvasFont, align: CanvasTextAlign,
      color: CanvasResolvedColor, opacity: Double, to writer: inout any CanvasSVGOutput
    ) throws(CanvasSVGError) {
      let fontAttributes = CanvasSVG.fontAttributes(font, align: align)
      let paint = CanvasSVG.fill(color, opacity: opacity)

      for (line, origin) in zip(placement.block.lines, placement.origins) where !line.text.isEmpty {
        let x: Double

        switch align {
        case .start: x = Double(origin.x)
        case .middle: x = Double(origin.x) + line.width / 2
        case .end: x = Double(origin.x) + line.width
        }

        try writer.append(
          "<text x=\"\(svgNumber(x))\" y=\"\(svgNumber(origin.y))\"\(fontAttributes)\(paint) "
            + "xml:space=\"preserve\">\(CanvasSVG.escaped(line.text))</text>\n")
      }
    }
  }

  // MARK: Elements

  /// A shape's outline as an element's name and geometry, with no paint, or nil for text and for a
  /// connector whose route cannot be drawn.
  static func outline(
    of shape: CanvasShape, in scene: CanvasScene, measure: any CanvasTextMeasuring
  )
    -> String?
  {
    switch shape.geometry {
    case .line(let from, let to):
      return
        "line x1=\"\(svgNumber(from.x))\" y1=\"\(svgNumber(from.y))\" x2=\"\(svgNumber(to.x))\" "
        + "y2=\"\(svgNumber(to.y))\""

    case .rect(let origin, let size, let radius):
      let corner = min(radius, size.width / 2, size.height / 2)
      let box = CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
      let rounded = corner > 0 ? " rx=\"\(svgNumber(corner))\" ry=\"\(svgNumber(corner))\"" : ""

      return "rect \(rectAttributes(box))\(rounded)"

    case .circle(let center, let radius):
      return
        "circle cx=\"\(svgNumber(center.x))\" cy=\"\(svgNumber(center.y))\" r=\"\(svgNumber(radius))\""

    case .ellipse(let center, let radiusX, let radiusY):
      return "ellipse cx=\"\(svgNumber(center.x))\" cy=\"\(svgNumber(center.y))\" "
        + "rx=\"\(svgNumber(radiusX))\" ry=\"\(svgNumber(radiusY))\""

    case .path(let segments):
      return "path d=\"\(pathData(segments))\""

    case .text:
      return nil

    case .connector:
      guard let route = shape.route(in: scene, measure: measure), !route.isEmpty else {
        return nil
      }

      return "polyline points=\"\(route.map(pair).joined(separator: " "))\""
    }
  }

  static func pathData(_ segments: [CanvasSegment]) -> String {
    segments.map { segment in
      switch segment {
      case .move(let to):
        return "M\(svgNumber(to.x)) \(svgNumber(to.y))"

      case .line(let to):
        return "L\(svgNumber(to.x)) \(svgNumber(to.y))"

      case .quad(let control, let to):
        return
          "Q\(svgNumber(control.x)) \(svgNumber(control.y)) \(svgNumber(to.x)) \(svgNumber(to.y))"

      case .cubic(let one, let two, let to):
        return "C\(svgNumber(one.x)) \(svgNumber(one.y)) \(svgNumber(two.x)) \(svgNumber(two.y)) "
          + "\(svgNumber(to.x)) \(svgNumber(to.y))"

      case .close:
        return "Z"
      }
    }.joined(separator: " ")
  }

  /// True when a label's box reaches outside its shape's outline, so the outline must clip it too.
  /// A circle and an ellipse always count. A rectangle counts only when a rounded corner cuts the
  /// box's corner, which happens when the padding is under the corner radius times 1 - 1/sqrt(2).
  static func outlineCuts(_ shape: CanvasShape, inner: CGRect) -> Bool {
    switch shape.geometry {
    case .circle, .ellipse:
      return true

    case .rect(let origin, let size, let radius):
      let corner = min(radius, size.width / 2, size.height / 2)

      guard corner > 0 else { return false }

      let padding = min(inner.minX - origin.x, inner.minY - origin.y)

      return padding < corner * (1 - 1 / 2.0.squareRoot())

    case .line, .path, .text, .connector:
      return false
    }
  }

  static func rectAttributes(_ box: CGRect) -> String {
    "x=\"\(svgNumber(box.minX))\" y=\"\(svgNumber(box.minY))\" width=\"\(svgNumber(box.width))\" "
      + "height=\"\(svgNumber(box.height))\""
  }

  static func pair(_ point: CGPoint) -> String {
    "\(svgNumber(point.x)),\(svgNumber(point.y))"
  }

  // MARK: Paint

  /// A fill, or none. The color's alpha and the shape's opacity multiply into `fill-opacity`, which
  /// is left out at 1.
  static func fill(_ color: CanvasResolvedColor?, opacity: Double) -> String {
    guard let color else { return " fill=\"none\"" }

    return " fill=\"\(hex(color))\"" + alpha("fill-opacity", color.alpha * opacity)
  }

  /// A stroke, or none at a width of 0. The pane joins strokes round and ends them flat.
  static func stroke(
    _ color: CanvasResolvedColor, width: Double, dash: [Double]?, opacity: Double
  ) -> String {
    guard width > 0 else { return " stroke=\"none\"" }

    var text =
      " stroke=\"\(hex(color))\" stroke-width=\"\(svgNumber(width))\" stroke-linejoin=\"round\""
      + alpha("stroke-opacity", color.alpha * opacity)

    if let dash, !dash.isEmpty {
      text += " stroke-dasharray=\"\(dash.map { svgNumber($0) }.joined(separator: " "))\""
    }

    return text
  }

  private static func alpha(_ name: String, _ value: Double) -> String {
    value >= 1 ? "" : " \(name)=\"\(svgNumber(max(value, 0)))\""
  }

  static func hex(_ color: CanvasResolvedColor) -> String {
    let digits = Array("0123456789abcdef")

    return "#"
      + [color.red, color.green, color.blue].map {
        String([digits[Int($0 >> 4)], digits[Int($0 & 0xF)]])
      }.joined()
  }

  // MARK: Text

  /// The font family a reader falls back through, ending in a generic family.
  static func fontFamily(_ family: CanvasFontFamily) -> String {
    switch family {
    case .system: return "system-ui, -apple-system, sans-serif"
    case .monospaced: return "ui-monospace, Menlo, monospace"
    case .serif: return "ui-serif, Georgia, serif"
    }
  }

  static func fontAttributes(_ font: CanvasFont, align: CanvasTextAlign) -> String {
    var text =
      " font-family=\"\(fontFamily(font.family))\" font-size=\"\(svgNumber(font.size))\""

    if font.weight == .bold { text += " font-weight=\"bold\"" }

    switch align {
    case .start: break
    case .middle: text += " text-anchor=\"middle\""
    case .end: text += " text-anchor=\"end\""
    }

    return text
  }

  /// Text as XML character data, safe in content and in a quoted attribute. The five markup
  /// characters become entities, and any character XML 1.0 forbids becomes U+FFFD.
  static func escaped(_ text: String) -> String {
    var out = ""

    out.reserveCapacity(text.utf8.count)

    for scalar in text.unicodeScalars {
      switch scalar {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"": out += "&quot;"
      case "'": out += "&apos;"
      default: out.unicodeScalars.append(isAllowedInXML(scalar) ? scalar : "\u{FFFD}")
      }
    }

    return out
  }

  /// XML 1.0's Char production: tab, line feed, carriage return, and every other scalar but the
  /// C0 controls, the surrogates, and U+FFFE and U+FFFF.
  static func isAllowedInXML(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x9, 0xA, 0xD: return true
    case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return true
    default: return false
    }
  }
}

/// A number as an SVG attribute writes it: at most three decimals, with no trailing zeros, no
/// exponent, and no locale. A value that is not finite writes 0, so the file always parses.
func svgNumber(_ value: Double) -> String {
  guard value.isFinite else { return "0" }

  // Scene coordinates stay far inside this, so the clamp only keeps the conversion from trapping.
  let whole = Int64(min(max((value * 1000).rounded(), -9e18), 9e18))

  guard whole != 0 else { return "0" }

  let sign = whole < 0 ? "-" : ""
  let magnitude = whole.magnitude
  let integer = magnitude / 1000
  var fraction = magnitude % 1000

  guard fraction != 0 else { return "\(sign)\(integer)" }

  var digits = 3

  while fraction % 10 == 0 {
    fraction /= 10
    digits -= 1
  }

  let padded = String(repeating: "0", count: digits - String(fraction).count) + String(fraction)

  return "\(sign)\(integer).\(padded)"
}

func svgNumber(_ value: CGFloat) -> String {
  svgNumber(Double(value))
}
