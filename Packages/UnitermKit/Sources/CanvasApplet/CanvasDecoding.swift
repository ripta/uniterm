import AppletKit
import CanvasModel

/// Turns arguments that shared dispatch already checked into the scene's own values. Dispatch has
/// proven every field's type and bound, so what is left here is what a schema cannot say: a color
/// a theme does not know, an empty id, a path that does not start with a move, a label on a path
/// that closes, and a shape with no size or with both a size and a fitted label.
///
/// A shape fitted to its label is sized here, with `measure`, before anything stages it. The
/// staging and scene bounds then count the size it takes. A fitted shape that also names a size
/// field, and a shape not fitted that leaves one out, are refused here, so neither stages.
enum CanvasDecoding {
  static func shapes(_ value: JSONValue?, measure: any CanvasTextMeasuring) throws(CanvasError)
    -> [CanvasShape]
  {
    guard case .array(let elements)? = value else { return [] }

    var shapes: [CanvasShape] = []

    for element in elements {
      guard case .object(let fields) = element else { continue }

      shapes.append(try shape(fields, measure: measure))
    }

    return shapes
  }

  /// `keepsSizes` is for a scene read back from its file, where a fitted shape holds the size it was
  /// fitted to. Every shape then names its size, and none is fitted here.
  static func shape(
    _ fields: [String: JSONValue], measure: any CanvasTextMeasuring, keepsSizes: Bool = false
  ) throws(CanvasError) -> CanvasShape {
    let id = try name(fields["id"], what: "a shape's id")
    let style = try style(fields["style"], of: id)
    let type = string(fields["type"]) ?? ""
    let label = try label(fields["label"], of: id)
    let fit = label?.fit == true
    let sized = fit && !keepsSizes
    var geometry: CanvasGeometry

    switch type {
    case "line":
      geometry = .line(from: point(fields["from"]), to: point(fields["to"]))

    case "rect":
      try checkSize(["size"], in: fields, of: id, type: type, fit: sized)

      geometry = .rect(
        origin: point(fields["origin"]), size: size(fields["size"]),
        cornerRadius: number(fields["corner-radius"]) ?? 0)

    case "circle":
      try checkSize(["radius"], in: fields, of: id, type: type, fit: sized)

      geometry = .circle(center: point(fields["center"]), radius: number(fields["radius"]) ?? 0)

    case "ellipse":
      try checkSize(["radius-x", "radius-y"], in: fields, of: id, type: type, fit: sized)

      geometry = .ellipse(
        center: point(fields["center"]), radiusX: number(fields["radius-x"]) ?? 0,
        radiusY: number(fields["radius-y"]) ?? 0)

    case "path":
      let segments = try segments(fields["segments"], of: id)

      if label != nil, segments.contains(.close) {
        throw CanvasError(
          "the path \"\(id)\" has a label and a close segment. A label sits along a line, an "
            + "open path, or a connector. Leave out the label, or the close segment")
      }

      geometry = .path(segments)

    case "text":
      geometry = .text(
        anchor: point(fields["anchor"]), string: string(fields["text"]) ?? "",
        font: font(fields["font"]),
        align: string(fields["align"]).flatMap(CanvasTextAlign.init(rawValue:)) ?? .start)

    case "connector":
      geometry = .connector(
        from: try name(fields["from"], what: "the connector \"\(id)\"'s from"),
        to: try name(fields["to"], what: "the connector \"\(id)\"'s to"),
        waypoints: points(fields["waypoints"]),
        startMarker: string(fields["start-marker"]).flatMap(CanvasMarker.init(rawValue:)) ?? .none,
        endMarker: string(fields["end-marker"]).flatMap(CanvasMarker.init(rawValue:)) ?? .none)

    default:
      throw CanvasError(
        "the shape \"\(id)\" has the type \"\(type)\", which this build does not know")
    }

    if let label, sized { geometry = geometry.fitted(to: label, measure: measure) }

    return CanvasShape(id: id, geometry: geometry, style: style, label: label)
  }

  /// Refuses a shape fitted to its label that also names a size field, and a shape not fitted that
  /// leaves one out. Either way the canvas cannot tell what size the program meant.
  private static func checkSize(
    _ names: [String], in fields: [String: JSONValue], of id: String, type: String, fit: Bool
  ) throws(CanvasError) {
    if fit, let given = names.first(where: { fields[$0] != nil }) {
      throw CanvasError(
        "the \(type) \"\(id)\" has a label with fit set to true and the field \"\(given)\". A "
          + "fitted shape takes its size from its label. Leave out \"\(given)\", or fit")
    }

    if !fit, let missing = names.first(where: { fields[$0] == nil }) {
      throw CanvasError(
        "the \(type) \"\(id)\" has no field \"\(missing)\". Give it one, or give it a label with "
          + "fit set to true")
    }
  }

  /// A shape's label. The schema gives a rectangle, circle, or ellipse a label with an alignment
  /// and a fit, and a line, path, or connector one with a fraction, an offset, and a background,
  /// so a field of the other kind never reaches here.
  private static func label(_ value: JSONValue?, of id: String) throws(CanvasError)
    -> CanvasLabel?
  {
    guard case .object(let fields)? = value else { return nil }

    let background: CanvasColor?

    do throws(CanvasError) {
      background = try color(fields["background"])
    } catch {
      throw CanvasError("the shape \"\(id)\" has a label where \(error.message)")
    }

    return CanvasLabel(
      text: string(fields["text"]) ?? "", font: font(fields["font"]),
      align: string(fields["align"]).flatMap(CanvasTextAlign.init(rawValue:)) ?? .middle,
      padding: number(fields["padding"]) ?? CanvasLabel.defaultPadding,
      fit: bool(fields["fit"]) ?? false,
      fraction: number(fields["fraction"]) ?? CanvasLabel.defaultFraction,
      offset: number(fields["offset"]) ?? 0, background: background)
  }

  /// A shape id or a layer name: text of one byte or more.
  static func name(_ value: JSONValue?, what: String) throws(CanvasError) -> String {
    guard let text = string(value), !text.isEmpty else { throw CanvasError("\(what) is empty") }

    return text
  }

  static func names(_ value: JSONValue?, what: String) throws(CanvasError) -> [String] {
    guard case .array(let elements)? = value else { return [] }

    var names: [String] = []

    for element in elements { names.append(try name(element, what: what)) }

    return names
  }

  static func color(_ value: JSONValue?) throws(CanvasError) -> CanvasColor? {
    guard let text = string(value) else { return nil }

    return try CanvasColor(spelling: text)
  }

  private static func style(_ value: JSONValue?, of id: String) throws(CanvasError) -> CanvasStyle {
    guard case .object(let fields)? = value else { return CanvasStyle() }

    var dash: [Double]?

    if case .array(let lengths)? = fields["dash"] {
      dash = lengths.compactMap { if case .number(let length) = $0 { length } else { nil } }

      guard dash?.contains(where: { $0 > 0 }) != false else {
        throw CanvasError("the shape \"\(id)\" has a dash whose lengths are all zero")
      }
    }

    do throws(CanvasError) {
      return CanvasStyle(
        stroke: try color(fields["stroke"]), strokeWidth: number(fields["stroke-width"]),
        dash: dash, fill: try color(fields["fill"]), opacity: number(fields["opacity"]),
        clickable: bool(fields["clickable"]) ?? false)
    } catch {
      throw CanvasError("the shape \"\(id)\" has a style where \(error.message)")
    }
  }

  private static func segments(_ value: JSONValue?, of id: String) throws(CanvasError)
    -> [CanvasSegment]
  {
    guard case .array(let elements)? = value else { return [] }

    var segments: [CanvasSegment] = []

    for element in elements {
      guard case .object(let fields) = element else { continue }

      switch string(fields["type"]) {
      case "move": segments.append(.move(to: point(fields["to"])))
      case "line": segments.append(.line(to: point(fields["to"])))
      case "quad":
        segments.append(.quad(control: point(fields["control"]), to: point(fields["to"])))
      case "cubic":
        segments.append(
          .cubic(
            control1: point(fields["control-1"]), control2: point(fields["control-2"]),
            to: point(fields["to"])))
      default: segments.append(.close)
      }
    }

    guard case .move? = segments.first else {
      throw CanvasError("the path \"\(id)\" does not start with a move")
    }

    return segments
  }

  /// A font, or the default font when the value names none.
  static func font(_ value: JSONValue?) -> CanvasFont {
    guard case .object(let fields)? = value else { return CanvasFont() }

    return CanvasFont(
      size: number(fields["size"]) ?? 14,
      weight: string(fields["weight"]).flatMap(CanvasFontWeight.init(rawValue:)) ?? .regular,
      family: string(fields["family"]).flatMap(CanvasFontFamily.init(rawValue:)) ?? .system)
  }

  private static func points(_ value: JSONValue?) -> [CanvasPoint] {
    guard case .array(let elements)? = value else { return [] }

    return elements.map { point($0) }
  }

  private static func point(_ value: JSONValue?) -> CanvasPoint {
    guard case .object(let fields)? = value else { return CanvasPoint(x: 0, y: 0) }

    return CanvasPoint(x: number(fields["x"]) ?? 0, y: number(fields["y"]) ?? 0)
  }

  private static func size(_ value: JSONValue?) -> CanvasSize {
    guard case .object(let fields)? = value else { return CanvasSize(width: 0, height: 0) }

    return CanvasSize(width: number(fields["width"]) ?? 0, height: number(fields["height"]) ?? 0)
  }

  static func number(_ value: JSONValue?) -> Double? {
    if case .number(let number)? = value { return number }
    return nil
  }

  static func string(_ value: JSONValue?) -> String? {
    if case .string(let text)? = value { return text }
    return nil
  }

  private static func bool(_ value: JSONValue?) -> Bool? {
    if case .bool(let flag)? = value { return flag }
    return nil
  }
}
