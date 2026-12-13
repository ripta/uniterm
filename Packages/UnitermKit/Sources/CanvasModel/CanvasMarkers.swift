import CoreGraphics
import Foundation

/// The figure a connector's marker draws at one end, in scene coordinates. The pane and an SVG
/// export both draw from it, so a marker looks the same in each.
public enum CanvasMarkerFigure: Equatable, Sendable {
  /// A filled triangle whose first point is the tip.
  case triangle(CGPoint, CGPoint, CGPoint)

  /// A filled circle.
  case dot(center: CGPoint, radius: Double)
}

extension CanvasMarker {
  /// The figure this marker draws at `tip`, pointing away from `from`, or nil for no marker or an
  /// end with no direction. Its size grows with the stroke, so a thick edge keeps a visible head.
  public func figure(at tip: CGPoint, from: CGPoint, strokeWidth width: Double)
    -> CanvasMarkerFigure?
  {
    let dx = tip.x - from.x
    let dy = tip.y - from.y
    let length = (dx * dx + dy * dy).squareRoot()

    guard length > 0 else { return nil }

    let ux = dx / length
    let uy = dy / length

    switch self {
    case .none:
      return nil

    case .arrow:
      let size = max(8, width * 4)
      let back = CGPoint(x: tip.x - ux * size, y: tip.y - uy * size)
      let half = size * 0.45

      return .triangle(
        tip, CGPoint(x: back.x - uy * half, y: back.y + ux * half),
        CGPoint(x: back.x + uy * half, y: back.y - ux * half))

    case .dot:
      return .dot(center: tip, radius: max(3, width * 1.5))
    }
  }
}

extension CanvasShape {
  /// The figures a connector's markers draw, the end's first and then the start's, or none for a
  /// shape that is not a connector, one whose route cannot be drawn, and one with no stroke.
  public func markerFigures(in scene: CanvasScene, measure: any CanvasTextMeasuring)
    -> [CanvasMarkerFigure]
  {
    let width = style.strokeWidth ?? 1

    guard case .connector(_, _, _, let start, let end) = geometry, width > 0,
      let route = route(in: scene, measure: measure), route.count >= 2
    else { return [] }

    return [
      end.figure(at: route[route.count - 1], from: route[route.count - 2], strokeWidth: width),
      start.figure(at: route[0], from: route[1], strokeWidth: width),
    ].compactMap { $0 }
  }
}
