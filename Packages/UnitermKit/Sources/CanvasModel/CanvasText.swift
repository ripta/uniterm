import Foundation

/// Measures and lays out text in scene units. The view measures with the fonts it draws with, so a
/// connector meets the text it draws, a fitted shape holds the label it draws, and `measure-text`
/// answers with the sizes the pane draws. A test passes a fixed measure.
public protocol CanvasTextMeasuring {
  /// How wide `string` draws in `font` on one line, and how far it reaches above and below its
  /// baseline, in scene units.
  func size(of string: String, font: CanvasFont) -> (width: Double, ascent: Double, descent: Double)

  /// `string` broken into the lines it draws as: at each line break it holds, and, with a wrap
  /// width, wherever a line would pass that width.
  ///
  /// Every caller that measures or draws text goes through it: text shapes, labels, fitted shapes,
  /// clicks, and `measure-text`. So what is measured is what is drawn.
  func layout(of string: String, font: CanvasFont, wrapWidth: Double?) -> CanvasTextBlock
}

extension CanvasTextMeasuring {
  /// Measures each line and builds the block around them. The block's ascent and descent are the
  /// largest any line reaches, so every line takes the same height.
  public func block(of lines: [String], font: CanvasFont) -> CanvasTextBlock {
    let empty = size(of: "", font: font)
    var ascent = empty.ascent
    var descent = empty.descent
    var measured: [CanvasTextBlock.Line] = []

    for line in lines {
      let size = size(of: line, font: font)

      ascent = max(ascent, size.ascent)
      descent = max(descent, size.descent)
      measured.append(CanvasTextBlock.Line(text: line, width: size.width))
    }

    return CanvasTextBlock(
      lines: measured, ascent: ascent, descent: descent,
      leading: CanvasTextBlock.leading(for: font))
  }
}

/// Text laid out in lines, in scene units. Every line takes the same height: the largest ascent and
/// descent any line reaches, plus a leading of a fifth of the font's size, split above and below.
public struct CanvasTextBlock: Equatable, Sendable {
  public struct Line: Equatable, Sendable {
    public var text: String
    public var width: Double

    public init(text: String, width: Double) {
      self.text = text
      self.width = width
    }
  }

  public var lines: [Line]
  public var ascent: Double
  public var descent: Double
  public var leading: Double

  public init(lines: [Line], ascent: Double, descent: Double, leading: Double) {
    self.lines = lines
    self.ascent = ascent
    self.descent = descent
    self.leading = leading
  }

  /// The leading a font's lines take between them.
  public static func leading(for font: CanvasFont) -> Double { font.size * 0.2 }

  public var lineHeight: Double { ascent + descent + leading }

  /// The widest line's width.
  public var width: Double { lines.map(\.width).max() ?? 0 }

  public var height: Double { lineHeight * Double(lines.count) }

  /// How far below the block's top a line's baseline sits.
  public func baseline(ofLine index: Int) -> Double {
    lineHeight * Double(index) + leading / 2 + ascent
  }

  /// The text cut at each line break it holds. A carriage return and line feed is one break, and
  /// text with no break is one paragraph.
  public static func paragraphs(of string: String) -> [String] {
    string.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
  }

  /// The text without the spaces at its end.
  public static func trimmed(_ text: String) -> String {
    var text = Substring(text)

    while let last = text.last, last.isWhitespace { text = text.dropLast() }

    return String(text)
  }
}

/// A measure that needs no font: each character takes six tenths of the size. Tests use it, so a
/// test's numbers do not hang on the fonts a machine has.
///
/// It breaks lines only at the line breaks the text holds, and ignores a wrap width. No model test
/// needs a wrap, and the fonts' measure owns wrapping.
public struct CanvasFixedMeasure: CanvasTextMeasuring {
  public init() {}

  public func size(of string: String, font: CanvasFont) -> (
    width: Double, ascent: Double, descent: Double
  ) {
    (Double(string.count) * font.size * 0.6, font.size * 0.8, font.size * 0.2)
  }

  public func layout(of string: String, font: CanvasFont, wrapWidth: Double?) -> CanvasTextBlock {
    block(of: CanvasTextBlock.paragraphs(of: string), font: font)
  }
}
