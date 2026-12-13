import AppKit
import CanvasModel
import CoreText
import Theme

/// The fonts a canvas draws text with, and the measure built on them.
///
/// Drawing, the outline a connector meets, a fitted shape's size, and `measure-text` all read the
/// same fonts. They also lay text out the same way.
///
/// So Core Text's font fallback counts the same in each, for a character the font lacks, such as
/// CJK or an emoji.
struct CanvasFonts: CanvasTextMeasuring {
  /// Layouts already made, by text, font, and wrap width. A click tests every clickable label, and
  /// every redraw lays out all the text, so each would otherwise build its lines again.
  ///
  /// NSCache is safe to use from any thread. It drops entries past its count or its cost, and an
  /// entry costs the bytes of its key and its lines.
  nonisolated(unsafe) private static let layouts: NSCache<NSString, LayoutBox> = {
    let cache = NSCache<NSString, LayoutBox>()
    cache.countLimit = 4096
    cache.totalCostLimit = 8 << 20
    return cache
  }()

  private final class LayoutBox {
    let block: CanvasTextBlock

    init(_ block: CanvasTextBlock) {
      self.block = block
    }
  }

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

  /// Breaks each paragraph where Core Text's typesetter suggests at the wrap width, which breaks
  /// inside a word only when the word alone passes it. A wrapped line drops the spaces at its end.
  /// The block's ascent and descent are at least the font's own, so an empty line keeps its height.
  func layout(of string: String, font: CanvasFont, wrapWidth: Double?) -> CanvasTextBlock {
    let key =
      "\(font.size)\u{1}\(font.weight.rawValue)\u{1}\(font.family.rawValue)\u{1}"
      + "\(wrapWidth ?? 0)\u{1}\(string)" as NSString

    if let kept = Self.layouts.object(forKey: key) { return kept.block }

    let nsFont = Self.font(for: font)
    var lines: [String] = []

    for paragraph in CanvasTextBlock.paragraphs(of: string) {
      guard let wrapWidth, !paragraph.isEmpty else {
        lines.append(paragraph)
        continue
      }

      let attributed = NSAttributedString(string: paragraph, attributes: [.font: nsFont])
      let typesetter = CTTypesetterCreateWithAttributedString(attributed)
      let text = attributed.string as NSString
      var start = 0

      while start < text.length {
        let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, wrapWidth))

        lines.append(
          CanvasTextBlock.trimmed(text.substring(with: NSRange(location: start, length: count))))
        start += count
      }
    }

    var block = self.block(of: lines, font: font)

    block.ascent = max(block.ascent, Double(nsFont.ascender))
    block.descent = max(block.descent, Double(-nsFont.descender))

    let cost = (key as String).utf8.count + lines.reduce(0) { $0 + $1.utf8.count + 16 }

    Self.layouts.setObject(LayoutBox(block), forKey: key, cost: cost)

    return block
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

      if let label = shape.label,
        let placement = shape.labelPlacement(in: scene, measure: measure)
      {
        context.saveGState()
        draw(
          label, at: placement, of: shape, in: scene, context: context, flavor: flavor,
          measure: measure)
        context.restoreGState()
      }
    }
  }

  /// Draws a shape's label where the scene model places it, in the theme's text color and the
  /// shape's opacity, right after the shape.
  ///
  /// A label inside a rectangle, circle, or ellipse is clipped to the outline and to the shape's
  /// box less the padding, so it never reaches past its shape. A label along a line, path, or
  /// connector fills its padded box with its background first, and is clipped only to the extent.
  private static func draw(
    _ label: CanvasLabel, at placement: CanvasTextPlacement, of shape: CanvasShape,
    in scene: CanvasScene, context: CGContext, flavor: ThemeFlavor, measure: CanvasFonts
  ) {
    context.setAlpha(CGFloat(shape.style.opacity ?? 1))

    if shape.labelsInside {
      guard let outline = shape.path(in: scene, measure: measure) else { return }

      let inner = shape.bounds(in: scene, measure: measure)
        .insetBy(dx: CGFloat(label.padding), dy: CGFloat(label.padding))

      guard inner.width > 0, inner.height > 0 else { return }

      context.addPath(outline)
      context.clip()
      context.clip(to: inner)
    } else if let background = label.background {
      context.setFillColor(cgColor(background.resolved(in: flavor)))
      context.fill(placement.box)
    }

    let color = cgColor(CanvasColor.token(ThemeToken.text.rawValue).resolved(in: flavor))

    // The context's y grows down, so glyphs are flipped back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

    for (line, origin) in zip(placement.block.lines, placement.origins) {
      context.textPosition = origin
      CTLineDraw(CanvasFonts.line(line.text, font: label.font, color: color), context)
    }
  }

  private static func draw(
    _ shape: CanvasShape, in scene: CanvasScene, context: CGContext, flavor: ThemeFlavor,
    measure: CanvasFonts
  ) {
    let style = shape.style

    context.setAlpha(CGFloat(style.opacity ?? 1))

    let stroke = style.stroke ?? .token(ThemeToken.text.rawValue)

    if case .text(_, _, let font, _) = shape.geometry {
      guard let placement = shape.textPlacement(measure: measure) else { return }

      let fill = cgColor((style.fill ?? .token(ThemeToken.text.rawValue)).resolved(in: flavor))

      // The context's y grows down, so glyphs are flipped back upright.
      context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

      for (line, origin) in zip(placement.block.lines, placement.origins) {
        context.textPosition = origin
        CTLineDraw(CanvasFonts.line(line.text, font: font, color: fill), context)
      }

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
