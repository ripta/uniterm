import CoreGraphics
import Foundation

/// Measures a text shape's box in scene units. The view measures with the fonts it draws with, so
/// a connector meets the text it draws. A test passes a fixed measure.
public protocol CanvasTextMeasuring {
  /// How wide `string` draws in `font`, and how far it reaches above and below its baseline, in
  /// scene units.
  func size(of string: String, font: CanvasFont) -> (width: Double, ascent: Double, descent: Double)
}

/// A measure that needs no font: each character takes six tenths of the size. Tests use it, so a
/// test's numbers do not hang on the fonts a machine has.
public struct CanvasFixedMeasure: CanvasTextMeasuring {
  public init() {}

  public func size(of string: String, font: CanvasFont) -> (
    width: Double, ascent: Double, descent: Double
  ) {
    (Double(string.count) * font.size * 0.6, font.size * 0.8, font.size * 0.2)
  }
}

extension CGPoint {
  init(_ point: CanvasPoint) {
    self.init(x: point.x, y: point.y)
  }
}

extension CanvasShape {
  /// The shape's box in scene coordinates, stroke left out. A connector's box is its route's.
  public func bounds(in scene: CanvasScene, measure: any CanvasTextMeasuring) -> CGRect {
    switch geometry {
    case .line(let from, let to):
      return CGRect(origin: CGPoint(from), size: .zero).union(
        CGRect(origin: CGPoint(to), size: .zero))

    case .rect(let origin, let size, _):
      return CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)

    case .circle(let center, let radius):
      return CGRect(
        x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

    case .ellipse(let center, let radiusX, let radiusY):
      return CGRect(
        x: center.x - radiusX, y: center.y - radiusY, width: radiusX * 2, height: radiusY * 2)

    case .path:
      return path(in: scene, measure: measure)?.boundingBoxOfPath ?? .null

    case .text(let anchor, let string, let font, let align):
      let size = measure.size(of: string, font: font)
      let shift: Double

      switch align {
      case .start: shift = 0
      case .middle: shift = size.width / 2
      case .end: shift = size.width
      }

      return CGRect(
        x: anchor.x - shift, y: anchor.y - size.ascent, width: size.width,
        height: size.ascent + size.descent)

    case .connector:
      let points = route(in: scene, measure: measure) ?? []

      return points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
  }

  /// The point where a ray from the shape's center toward `target` leaves its outline. A circle and
  /// an ellipse meet the ray on their curve. Every other shape meets it on its box, a rounded
  /// rectangle included.
  public func outlinePoint(
    toward target: CGPoint, in scene: CanvasScene, measure: any CanvasTextMeasuring
  ) -> CGPoint {
    let box = bounds(in: scene, measure: measure)

    guard !box.isNull else { return target }

    let center = CGPoint(x: box.midX, y: box.midY)
    let dx = target.x - center.x
    let dy = target.y - center.y

    guard dx != 0 || dy != 0 else { return center }

    switch geometry {
    case .circle(_, let radius):
      let length = (dx * dx + dy * dy).squareRoot()

      return CGPoint(x: center.x + dx / length * radius, y: center.y + dy / length * radius)

    case .ellipse(_, let radiusX, let radiusY):
      guard radiusX > 0, radiusY > 0 else { return center }

      let scale =
        1
        / ((dx * dx) / (radiusX * radiusX) + (dy * dy) / (radiusY * radiusY))
        .squareRoot()

      return CGPoint(x: center.x + dx * scale, y: center.y + dy * scale)

    default:
      let halfWidth = box.width / 2
      let halfHeight = box.height / 2
      let scaleX = dx == 0 ? Double.infinity : halfWidth / abs(dx)
      let scaleY = dy == 0 ? Double.infinity : halfHeight / abs(dy)
      let scale = min(scaleX, scaleY)

      return CGPoint(x: center.x + dx * scale, y: center.y + dy * scale)
    }
  }

  /// A connector's route: from the outline of the shape it starts at, through its waypoints, to the
  /// outline of the shape it ends at. Nil for a shape that is not a connector, or one that names a
  /// shape the scene lacks.
  public func route(in scene: CanvasScene, measure: any CanvasTextMeasuring) -> [CGPoint]? {
    guard case .connector(let fromID, let toID, let waypoints, _, _) = geometry,
      let from = scene.shape(fromID), let to = scene.shape(toID), !from.geometry.isConnector,
      !to.geometry.isConnector
    else { return nil }

    let fromBox = from.bounds(in: scene, measure: measure)
    let toBox = to.bounds(in: scene, measure: measure)

    guard !fromBox.isNull, !toBox.isNull else { return nil }

    let bends = waypoints.map(CGPoint.init)
    let toCenter = CGPoint(x: toBox.midX, y: toBox.midY)
    let fromCenter = CGPoint(x: fromBox.midX, y: fromBox.midY)

    let start = from.outlinePoint(toward: bends.first ?? toCenter, in: scene, measure: measure)
    let end = to.outlinePoint(toward: bends.last ?? fromCenter, in: scene, measure: measure)

    return [start] + bends + [end]
  }

  /// The shape's outline as a path in scene coordinates, or nil for text, which draws glyphs. A
  /// line, an open path, and a connector are open paths that only stroke.
  public func path(in scene: CanvasScene, measure: any CanvasTextMeasuring) -> CGPath? {
    let path = CGMutablePath()

    switch geometry {
    case .line(let from, let to):
      path.move(to: CGPoint(from))
      path.addLine(to: CGPoint(to))

    case .rect(let origin, let size, let radius):
      let rect = CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
      let corner = min(radius, size.width / 2, size.height / 2)

      if corner > 0 {
        path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
      } else {
        path.addRect(rect)
      }

    case .circle(let center, let radius):
      path.addEllipse(
        in: CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

    case .ellipse(let center, let radiusX, let radiusY):
      path.addEllipse(
        in: CGRect(
          x: center.x - radiusX, y: center.y - radiusY, width: radiusX * 2, height: radiusY * 2))

    case .path(let segments):
      for segment in segments {
        switch segment {
        case .move(let to): path.move(to: CGPoint(to))
        case .line(let to): path.addLine(to: CGPoint(to))
        case .quad(let control, let to):
          path.addQuadCurve(to: CGPoint(to), control: CGPoint(control))
        case .cubic(let control1, let control2, let to):
          path.addCurve(to: CGPoint(to), control1: CGPoint(control1), control2: CGPoint(control2))
        case .close: path.closeSubpath()
        }
      }

    case .text:
      return nil

    case .connector:
      guard let points = route(in: scene, measure: measure), let first = points.first else {
        return nil
      }

      path.move(to: first)

      for point in points.dropFirst() { path.addLine(to: point) }
    }

    return path
  }

  /// True for a shape that only strokes: a line, a connector, and a path that never closes.
  public var isOpen: Bool {
    switch geometry {
    case .line, .connector: return true
    case .path(let segments): return !segments.contains(.close)
    case .rect, .circle, .ellipse, .text: return false
    }
  }

  /// True when `point` hits the shape. A closed shape takes a click anywhere inside it, whether it
  /// fills or not. An open shape takes one within `tolerance` of its stroke, or half its stroke
  /// width when that is wider. Text takes one inside its box.
  public func contains(
    _ point: CGPoint, tolerance: Double, in scene: CanvasScene, measure: any CanvasTextMeasuring
  ) -> Bool {
    if case .text = geometry { return bounds(in: scene, measure: measure).contains(point) }

    guard let outline = path(in: scene, measure: measure) else { return false }

    let reach = max(tolerance, (style.strokeWidth ?? 1) / 2)

    if !isOpen, outline.contains(point) { return true }

    return outline.copy(
      strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 10
    )
    .contains(point)
  }
}

extension CanvasScene {
  /// The topmost clickable shape at `point`, which is the last clickable one drawn there. A shape a
  /// program did not mark clickable never takes a click, and never hides one below it.
  public func clickableShape(
    at point: CGPoint, tolerance: Double, measure: any CanvasTextMeasuring
  ) -> CanvasShape? {
    drawOrder.reversed().first { shape in
      shape.style.clickable
        && shape.contains(point, tolerance: tolerance, in: self, measure: measure)
    }
  }
}
