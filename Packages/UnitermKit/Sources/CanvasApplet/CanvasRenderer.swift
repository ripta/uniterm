import AppKit
import CanvasModel
import CoreText
import Theme

/// The fonts a canvas draws text with, and the measure built on them. Drawing and the outline a
/// connector meets read the same fonts, so an edge meets the text it draws.
struct CanvasFonts: CanvasTextMeasuring {
  static func font(for font: CanvasFont) -> NSFont {
    let weight: NSFont.Weight = font.weight == .bold ? .bold : .regular
    let size = CGFloat(font.size)

    switch font.family {
    case .system:
      return .systemFont(ofSize: size, weight: weight)

    case .monospaced:
      return .monospacedSystemFont(ofSize: size, weight: weight)

    case .serif:
      let base = NSFont.systemFont(ofSize: size, weight: weight)

      guard let serif = base.fontDescriptor.withDesign(.serif) else { return base }

      return NSFont(descriptor: serif, size: size) ?? base
    }
  }

  static func line(_ string: String, font: CanvasFont, color: CGColor? = nil) -> CTLine {
    var attributes: [NSAttributedString.Key: Any] = [.font: Self.font(for: font)]

    if let color { attributes[.foregroundColor] = color }

    return CTLineCreateWithAttributedString(
      NSAttributedString(string: string, attributes: attributes))
  }

  func size(of string: String, font: CanvasFont) -> (
    width: Double, ascent: Double, descent: Double
  ) {
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0

    let width = CTLineGetTypographicBounds(
      Self.line(string, font: font), &ascent, &descent, &leading)

    return (Double(width), Double(ascent), Double(descent))
  }
}

/// Draws a scene with Core Graphics. The view draws through it, and so does its capture, so a
/// screenshot shows what the pane shows.
enum CanvasRenderer {
  /// Draws `scene` into `context`, whose coordinates have y growing down, under `transform` from
  /// scene coordinates. The background fills the extent, and every shape is clipped to it.
  static func draw(
    _ scene: CanvasScene, in context: CGContext, transform: CGAffineTransform,
    appearance: ThemeFlavor
  ) {
    let flavor = scene.tokenFlavor(appearance: appearance)
    let measure = CanvasFonts()
    let extent = CGRect(
      x: 0, y: 0, width: scene.extent.width, height: scene.extent.height)

    context.saveGState()
    defer { context.restoreGState() }

    context.concatenate(transform)
    context.setFillColor(cgColor(scene.resolvedBackground(appearance: appearance)))
    context.fill(extent)
    context.clip(to: extent)

    for shape in scene.drawOrder {
      context.saveGState()
      draw(shape, in: scene, context: context, flavor: flavor, measure: measure)
      context.restoreGState()

      if let label = shape.label {
        context.saveGState()
        draw(label, of: shape, in: scene, context: context, flavor: flavor, measure: measure)
        context.restoreGState()
      }
    }
  }

  /// Draws a closed shape's label inside it, in the theme's text color. Its lines sit in the
  /// middle of the shape's box from top to bottom, and across it by the label's alignment, less
  /// the padding. Text past the outline is clipped, so the label never reaches past its shape.
  private static func draw(
    _ label: CanvasLabel, of shape: CanvasShape, in scene: CanvasScene, context: CGContext,
    flavor: ThemeFlavor, measure: CanvasFonts
  ) {
    guard !label.text.isEmpty, let outline = shape.path(in: scene, measure: measure) else {
      return
    }

    let box = shape.bounds(in: scene, measure: measure)
      .insetBy(dx: CGFloat(label.padding), dy: CGFloat(label.padding))

    guard box.width > 0, box.height > 0 else { return }

    context.setAlpha(CGFloat(shape.style.opacity ?? 1))
    context.addPath(outline)
    context.clip()
    context.clip(to: box)

    let lines = label.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let sizes = lines.map { measure.size(of: $0, font: label.font) }
    let lineHeight = (sizes.map { $0.ascent + $0.descent }.max() ?? 0) + label.font.size * 0.2
    let top = Double(box.midY) - lineHeight * Double(lines.count) / 2
    let color = cgColor(CanvasColor.token(ThemeToken.text.rawValue).resolved(in: flavor))

    // The context's y grows down, so glyphs are flipped back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

    for (index, line) in lines.enumerated() {
      let size = sizes[index]
      let x: Double

      switch label.align {
      case .start: x = Double(box.minX)
      case .middle: x = Double(box.midX) - size.width / 2
      case .end: x = Double(box.maxX) - size.width
      }

      let baseline =
        top + lineHeight * Double(index) + (lineHeight - size.ascent - size.descent) / 2
        + size.ascent

      context.textPosition = CGPoint(x: x, y: baseline)
      CTLineDraw(CanvasFonts.line(line, font: label.font, color: color), context)
    }
  }

  private static func draw(
    _ shape: CanvasShape, in scene: CanvasScene, context: CGContext, flavor: ThemeFlavor,
    measure: CanvasFonts
  ) {
    let style = shape.style

    context.setAlpha(CGFloat(style.opacity ?? 1))

    let stroke = style.stroke ?? .token(ThemeToken.text.rawValue)

    if case .text(let anchor, let string, let font, let align) = shape.geometry {
      let fill = style.fill ?? .token(ThemeToken.text.rawValue)
      let line = CanvasFonts.line(string, font: font, color: cgColor(fill.resolved(in: flavor)))
      let width = measure.size(of: string, font: font).width
      let shift: Double

      switch align {
      case .start: shift = 0
      case .middle: shift = width / 2
      case .end: shift = width
      }

      // The context's y grows down, so glyphs are flipped back upright.
      context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      context.textPosition = CGPoint(x: anchor.x - shift, y: anchor.y)
      CTLineDraw(line, context)
      return
    }

    guard let path = shape.path(in: scene, measure: measure) else { return }

    if !shape.isOpen, let fill = style.fill {
      context.addPath(path)
      context.setFillColor(cgColor(fill.resolved(in: flavor)))
      context.fillPath()
    }

    let width = CGFloat(style.strokeWidth ?? 1)

    guard width > 0 else { return }

    context.addPath(path)
    context.setStrokeColor(cgColor(stroke.resolved(in: flavor)))
    context.setLineWidth(width)
    context.setLineJoin(.round)
    context.setLineCap(.butt)

    if let dash = style.dash, !dash.isEmpty {
      context.setLineDash(phase: 0, lengths: dash.map { CGFloat($0) })
    }

    context.strokePath()
    context.setLineDash(phase: 0, lengths: [])

    if case .connector(_, _, _, let start, let end) = shape.geometry,
      let route = shape.route(in: scene, measure: measure), route.count >= 2
    {
      let color = cgColor(stroke.resolved(in: flavor))

      drawMarker(
        end, at: route[route.count - 1], from: route[route.count - 2], width: width,
        color: color, in: context)
      drawMarker(start, at: route[0], from: route[1], width: width, color: color, in: context)
    }
  }

  /// Draws a connector's marker at `tip`, pointing away from `from`. Its size grows with the
  /// stroke, so a thick edge keeps a visible head.
  private static func drawMarker(
    _ marker: CanvasMarker, at tip: CGPoint, from: CGPoint, width: CGFloat, color: CGColor,
    in context: CGContext
  ) {
    let dx = tip.x - from.x
    let dy = tip.y - from.y
    let length = (dx * dx + dy * dy).squareRoot()

    guard marker != .none, length > 0 else { return }

    let ux = dx / length
    let uy = dy / length

    context.setFillColor(color)

    switch marker {
    case .none:
      return

    case .arrow:
      let size = max(8, width * 4)
      let back = CGPoint(x: tip.x - ux * size, y: tip.y - uy * size)
      let half = size * 0.45

      context.move(to: tip)
      context.addLine(to: CGPoint(x: back.x - uy * half, y: back.y + ux * half))
      context.addLine(to: CGPoint(x: back.x + uy * half, y: back.y - ux * half))
      context.closePath()
      context.fillPath()

    case .dot:
      let radius = max(3, width * 1.5)

      context.fillEllipse(
        in: CGRect(x: tip.x - radius, y: tip.y - radius, width: radius * 2, height: radius * 2))
    }
  }

  static func cgColor(_ color: CanvasResolvedColor) -> CGColor {
    CGColor(
      srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
      blue: CGFloat(color.blue) / 255, alpha: CGFloat(color.alpha))
  }
}
