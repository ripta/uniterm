import CoreGraphics
import Foundation

/// Where text draws: its lines, the baseline origin of each, and its box. The view draws from it, a
/// click tests against it, and `bounds` reports it, so all three agree.
public struct CanvasTextPlacement: Equatable, Sendable {
  public let block: CanvasTextBlock

  /// The point where each line starts on its baseline, in scene coordinates.
  public let origins: [CGPoint]

  /// The box the lines fill. A label's box is grown by its padding on every side. A label along a
  /// shape fills it with its background, and a click inside it hits the shape.
  public let box: CGRect
}

extension CanvasShape {
  /// Where a text shape draws, or nil for any other shape.
  ///
  /// The anchor's y is the first line's baseline, and each later line sits one line height below
  /// the one before. Each line sits by the alignment on its own: it starts at the anchor's x, has
  /// its middle there, or ends there. The box runs from the first line's top to the last line's
  /// bottom, leading included, across every line.
  public func textPlacement(measure: any CanvasTextMeasuring) -> CanvasTextPlacement? {
    guard case .text(let anchor, let string, let font, let align) = geometry else { return nil }

    let block = measure.layout(of: string, font: font, wrapWidth: nil)

    let origins = block.lines.enumerated().map { index, line in
      let shift: Double

      switch align {
      case .start: shift = 0
      case .middle: shift = line.width / 2
      case .end: shift = line.width
      }

      return CGPoint(x: anchor.x - shift, y: anchor.y + block.lineHeight * Double(index))
    }

    let left = origins.map(\.x).min() ?? CGFloat(anchor.x)
    let right = zip(origins, block.lines).map { $0.x + $1.width }.max() ?? CGFloat(anchor.x)

    return CanvasTextPlacement(
      block: block, origins: origins,
      box: CGRect(
        x: left, y: anchor.y - block.baseline(ofLine: 0), width: right - left,
        height: block.height))
  }

  /// True for a rectangle, circle, or ellipse, whose label draws inside it.
  public var labelsInside: Bool {
    switch geometry {
    case .rect, .circle, .ellipse: return true
    case .line, .path, .text, .connector: return false
    }
  }

  /// Where the shape's label draws, or nil when it has none, its text is empty, or it is a
  /// connector that names a shape the scene lacks. It is worked out on each use and never kept, so
  /// a connector's label moves when the shapes it joins do.
  ///
  /// A label inside a shape sits in the middle of the shape's box, less the padding, from top to
  /// bottom, and across it by its alignment. A label along a shape sits with its middle at its
  /// fraction of the shape's length, moved by its offset to the left of the way the shape runs.
  /// Its lines sit in the middle of its box.
  public func labelPlacement(in scene: CanvasScene, measure: any CanvasTextMeasuring)
    -> CanvasTextPlacement?
  {
    guard let label, !label.text.isEmpty else { return nil }

    let block = measure.layout(of: label.text, font: label.font, wrapWidth: nil)
    let padding = label.padding

    if labelsInside {
      let inner = bounds(in: scene, measure: measure).insetBy(dx: padding, dy: padding)
      let top = Double(inner.midY) - block.height / 2

      let origins = block.lines.enumerated().map { index, line in
        let x: Double

        switch label.align {
        case .start: x = Double(inner.minX)
        case .middle: x = Double(inner.midX) - line.width / 2
        case .end: x = Double(inner.maxX) - line.width
        }

        return CGPoint(x: x, y: top + block.baseline(ofLine: index))
      }

      let left = origins.map(\.x).min() ?? inner.midX
      let right = zip(origins, block.lines).map { $0.x + $1.width }.max() ?? inner.midX

      return CanvasTextPlacement(
        block: block, origins: origins,
        box: CGRect(x: left, y: top, width: right - left, height: block.height)
          .insetBy(dx: -padding, dy: -padding))
    }

    guard let track = labelTrack(in: scene, measure: measure) else { return nil }

    let (point, direction) = track.point(atFraction: label.fraction)
    let center = CGPoint(
      x: point.x + direction.dy * label.offset, y: point.y - direction.dx * label.offset)
    let box = CGRect(
      x: center.x - block.width / 2 - padding, y: center.y - block.height / 2 - padding,
      width: block.width + padding * 2, height: block.height + padding * 2)

    let origins = block.lines.enumerated().map { index, line in
      CGPoint(
        x: Double(center.x) - line.width / 2,
        y: Double(box.minY) + padding + block.baseline(ofLine: index))
    }

    return CanvasTextPlacement(block: block, origins: origins, box: box)
  }

  /// The line a label along the shape follows: a line's two ends, an open path flattened to short
  /// straight steps, or a connector's route through its waypoints. Nil for a shape whose label
  /// draws inside it, a closed path, and a connector that names a shape the scene lacks.
  func labelTrack(in scene: CanvasScene, measure: any CanvasTextMeasuring) -> CanvasTrack? {
    switch geometry {
    case .line(let from, let to):
      return CanvasTrack(start: CGPoint(from), steps: [(CGPoint(from), CGPoint(to))])

    case .path(let segments):
      guard isOpen else { return nil }

      return CanvasTrack(segments: segments)

    case .connector:
      guard let route = route(in: scene, measure: measure), let first = route.first else {
        return nil
      }

      return CanvasTrack(start: first, steps: Array(zip(route, route.dropFirst())))

    case .rect, .circle, .ellipse, .text:
      return nil
    }
  }
}

/// A shape's length as straight steps, so a fraction of it names a point. A path's move between
/// two of its pieces is not a step, so a jump adds no length.
struct CanvasTrack {
  /// How many straight steps stand in for one curve.
  static let curveSteps = 16

  let start: CGPoint
  let steps: [(CGPoint, CGPoint)]

  init(start: CGPoint, steps: [(CGPoint, CGPoint)]) {
    self.start = start
    self.steps = steps
  }

  init(segments: [CanvasSegment]) {
    var steps: [(CGPoint, CGPoint)] = []
    var start: CGPoint?
    var pen = CGPoint.zero

    func step(to point: CGPoint) {
      steps.append((pen, point))
      pen = point
    }

    for segment in segments {
      switch segment {
      case .move(let to):
        pen = CGPoint(to)
        if start == nil { start = pen }

      case .line(let to):
        step(to: CGPoint(to))

      case .quad(let control, let to):
        let from = pen
        let control = CGPoint(control)
        let to = CGPoint(to)

        for index in 1...Self.curveSteps {
          let t = Double(index) / Double(Self.curveSteps)
          let u = 1 - t

          step(
            to: CGPoint(
              x: u * u * from.x + 2 * u * t * control.x + t * t * to.x,
              y: u * u * from.y + 2 * u * t * control.y + t * t * to.y))
        }

      case .cubic(let control1, let control2, let to):
        let from = pen
        let one = CGPoint(control1)
        let two = CGPoint(control2)
        let to = CGPoint(to)

        for index in 1...Self.curveSteps {
          let t = Double(index) / Double(Self.curveSteps)
          let u = 1 - t
          let a = u * u * u
          let b = 3 * u * u * t
          let c = 3 * u * t * t
          let d = t * t * t

          step(
            to: CGPoint(
              x: a * from.x + b * one.x + c * two.x + d * to.x,
              y: a * from.y + b * one.y + c * two.y + d * to.y))
        }

      case .close:
        continue
      }
    }

    self.init(start: start ?? .zero, steps: steps)
  }

  /// The point at `fraction` of the track's length, and the unit direction the track runs there.
  /// A track with no length gives its start, running to the right.
  func point(atFraction fraction: Double) -> (CGPoint, CGVector) {
    let lengths = steps.map { hypot($0.1.x - $0.0.x, $0.1.y - $0.0.y) }
    let total = lengths.reduce(0, +)

    guard total > 0 else { return (steps.first?.0 ?? start, CGVector(dx: 1, dy: 0)) }

    var left = min(max(fraction, 0), 1) * total

    for (index, step) in steps.enumerated() where lengths[index] > 0 {
      let length = lengths[index]
      let direction = CGVector(
        dx: (step.1.x - step.0.x) / length, dy: (step.1.y - step.0.y) / length)

      if left <= length || index == steps.count - 1 {
        let along = min(left, length)

        return (
          CGPoint(x: step.0.x + direction.dx * along, y: step.0.y + direction.dy * along),
          direction
        )
      }

      left -= length
    }

    // The last step with length ends the track. Steps of no length after it add nothing.
    let last = steps.indices.last { lengths[$0] > 0 } ?? 0
    let step = steps[last]
    let length = lengths[last]

    return (
      step.1, CGVector(dx: (step.1.x - step.0.x) / length, dy: (step.1.y - step.0.y) / length)
    )
  }
}

extension CanvasLabel {
  /// The padded box a shape fitted to this label holds: its lines as written, with no wrap, plus
  /// the padding on every side.
  public func fittedBox(measure: any CanvasTextMeasuring) -> CanvasSize {
    let block = measure.layout(of: text, font: font, wrapWidth: nil)

    return CanvasSize(width: block.width + padding * 2, height: block.height + padding * 2)
  }
}

extension CanvasGeometry {
  /// The geometry sized to hold `label`'s padded box, each length rounded up to a whole unit.
  ///
  /// A rectangle keeps its origin and takes the box's size.
  ///
  /// A circle and an ellipse keep their centers and pass through the box's corners. A circle's
  /// radius is half the box's diagonal. An ellipse's radii are the box's half sides times the square
  /// root of two.
  ///
  /// Every other geometry is returned as it is.
  public func fitted(to label: CanvasLabel, measure: any CanvasTextMeasuring) -> CanvasGeometry {
    let box = label.fittedBox(measure: measure)

    switch self {
    case .rect(let origin, _, let cornerRadius):
      return .rect(
        origin: origin,
        size: CanvasSize(width: box.width.rounded(.up), height: box.height.rounded(.up)),
        cornerRadius: cornerRadius)

    case .circle(let center, _):
      return .circle(center: center, radius: (hypot(box.width, box.height) / 2).rounded(.up))

    case .ellipse(let center, _, _):
      return .ellipse(
        center: center, radiusX: (box.width / 2.0.squareRoot()).rounded(.up),
        radiusY: (box.height / 2.0.squareRoot()).rounded(.up))

    case .line, .path, .text, .connector:
      return self
    }
  }
}
