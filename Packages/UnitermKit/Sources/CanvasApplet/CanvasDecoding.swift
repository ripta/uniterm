import AppletKit
import CanvasModel

/// Turns arguments that shared dispatch already checked into the scene's own values. Dispatch has
/// proven every field's type and bound, so what is left here is what a schema cannot say: a color
/// a theme does not know, an empty id, and a path that does not start with a move.
enum CanvasDecoding {
  static func shapes(_ value: JSONValue?) throws(CanvasError) -> [CanvasShape] {
    guard case .array(let elements)? = value else { return [] }

    var shapes: [CanvasShape] = []

    for element in elements {
      guard case .object(let fields) = element else { continue }

      shapes.append(try shape(fields))
    }

    return shapes
  }

  static func shape(_ fields: [String: JSONValue]) throws(CanvasError) -> CanvasShape {
    let id = try name(fields["id"], what: "a shape's id")
    let style = try style(fields["style"], of: id)
    let type = string(fields["type"]) ?? ""
    let geometry: CanvasGeometry

    switch type {
    case "line":
      geometry = .line(from: point(fields["from"]), to: point(fields["to"]))

    case "rect":
      geometry = .rect(
        origin: point(fields["origin"]), size: size(fields["size"]),
        cornerRadius: number(fields["corner-radius"]) ?? 0)

    case "circle":
      geometry = .circle(center: point(fields["center"]), radius: number(fields["radius"]) ?? 0)

    case "ellipse":
      geometry = .ellipse(
        center: point(fields["center"]), radiusX: number(fields["radius-x"]) ?? 0,
        radiusY: number(fields["radius-y"]) ?? 0)

    case "path":
      geometry = .path(try segments(fields["segments"], of: id))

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

    return CanvasShape(
      id: id, geometry: geometry, style: style, label: try label(fields["label"], of: id))
  }

  /// A closed shape's label. The schema lets only a rectangle, circle, or ellipse carry one.
  private static func label(_ value: JSONValue?, of id: String) throws(CanvasError)
    -> CanvasLabel?
  {
    guard case .object(let fields)? = value else { return nil }

    if bool(fields["fit"]) == true {
      throw CanvasError(
        "the shape \"\(id)\" has a label with fit set to true, which sizes the shape to its "
          + "label. This build does not do that yet. Give the shape its size, and leave fit out")
    }

    return CanvasLabel(
      text: string(fields["text"]) ?? "", font: font(fields["font"]),
      align: string(fields["align"]).flatMap(CanvasTextAlign.init(rawValue:)) ?? .middle,
      padding: number(fields["padding"]) ?? CanvasLabel.defaultPadding)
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

  private static func font(_ value: JSONValue?) -> CanvasFont {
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
