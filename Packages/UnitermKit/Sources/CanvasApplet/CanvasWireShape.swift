import AppletKit
import CanvasModel

/// A shape as a program writes it to `add`: its type, its id, the fields its type takes, its style,
/// and its label. `CanvasDecoding` reads it back.
///
/// A shape fitted to its label keeps its size fields beside the label's `fit`, which a program may
/// not send. Only the scene file reads that form back.
enum CanvasWireShape {
  static func value(_ shape: CanvasShape) -> JSONValue {
    var fields: [String: JSONValue] = [
      "id": .string(shape.id), "type": .string(shape.geometry.typeName),
    ]

    switch shape.geometry {
    case .line(let from, let to):
      fields["from"] = point(from)
      fields["to"] = point(to)

    case .rect(let origin, let size, let cornerRadius):
      fields["origin"] = point(origin)
      fields["size"] = .object(["width": .number(size.width), "height": .number(size.height)])
      fields["corner-radius"] = .number(cornerRadius)

    case .circle(let center, let radius):
      fields["center"] = point(center)
      fields["radius"] = .number(radius)

    case .ellipse(let center, let radiusX, let radiusY):
      fields["center"] = point(center)
      fields["radius-x"] = .number(radiusX)
      fields["radius-y"] = .number(radiusY)

    case .path(let segments):
      fields["segments"] = .array(segments.map(segment))

    case .text(let anchor, let string, let font, let align):
      fields["anchor"] = point(anchor)
      fields["text"] = .string(string)
      fields["font"] = self.font(font)
      fields["align"] = .string(align.rawValue)

    case .connector(let from, let to, let waypoints, let startMarker, let endMarker):
      fields["from"] = .string(from)
      fields["to"] = .string(to)
      fields["waypoints"] = .array(waypoints.map(point))
      fields["start-marker"] = .string(startMarker.rawValue)
      fields["end-marker"] = .string(endMarker.rawValue)
    }

    fields["style"] = style(shape.style)

    if let label = shape.label {
      fields["label"] = shape.labelsInside ? insideLabel(label) : alongLabel(label)
    }

    return .object(fields)
  }

  private static func point(_ point: CanvasPoint) -> JSONValue {
    .object(["x": .number(point.x), "y": .number(point.y)])
  }

  private static func segment(_ segment: CanvasSegment) -> JSONValue {
    switch segment {
    case .move(let to):
      return .object(["type": .string("move"), "to": point(to)])

    case .line(let to):
      return .object(["type": .string("line"), "to": point(to)])

    case .quad(let control, let to):
      return .object(["type": .string("quad"), "control": point(control), "to": point(to)])

    case .cubic(let control1, let control2, let to):
      return .object([
        "type": .string("cubic"), "control-1": point(control1), "control-2": point(control2),
        "to": point(to),
      ])

    case .close:
      return .object(["type": .string("close")])
    }
  }

  private static func font(_ font: CanvasFont) -> JSONValue {
    .object([
      "size": .number(font.size), "weight": .string(font.weight.rawValue),
      "family": .string(font.family.rawValue),
    ])
  }

  private static func style(_ style: CanvasStyle) -> JSONValue {
    var fields: [String: JSONValue] = ["clickable": .bool(style.clickable)]

    if let stroke = style.stroke { fields["stroke"] = .string(stroke.spelling) }
    if let width = style.strokeWidth { fields["stroke-width"] = .number(width) }
    if let dash = style.dash { fields["dash"] = .array(dash.map(JSONValue.number)) }
    if let fill = style.fill { fields["fill"] = .string(fill.spelling) }
    if let opacity = style.opacity { fields["opacity"] = .number(opacity) }

    return .object(fields)
  }

  /// A rectangle's, circle's, or ellipse's label: its alignment and its fit, and nothing that
  /// places a label along a shape.
  private static func insideLabel(_ label: CanvasLabel) -> JSONValue {
    .object([
      "text": .string(label.text), "font": font(label.font), "align": .string(label.align.rawValue),
      "padding": .number(label.padding), "fit": .bool(label.fit),
    ])
  }

  /// A line's, open path's, or connector's label: where it sits along the shape, and nothing that
  /// sizes the shape.
  private static func alongLabel(_ label: CanvasLabel) -> JSONValue {
    var fields: [String: JSONValue] = [
      "text": .string(label.text), "font": font(label.font), "padding": .number(label.padding),
      "fraction": .number(label.fraction), "offset": .number(label.offset),
    ]

    if let background = label.background { fields["background"] = .string(background.spelling) }

    return .object(fields)
  }
}
