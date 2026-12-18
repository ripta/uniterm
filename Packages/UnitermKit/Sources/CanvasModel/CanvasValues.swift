import Foundation
import ThemeCore

/// A point in the scene's own coordinates. The origin is the extent's top left, and y grows down.
public struct CanvasPoint: Codable, Hashable, Sendable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

/// A width and a height in scene units.
public struct CanvasSize: Codable, Hashable, Sendable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

/// A color a style names: one of uniterm's theme tokens, or a literal sRGB value.
///
/// A token follows the pane's light or dark appearance. A literal stays as the program wrote it,
/// so a scene that uses one must declare a literal background, or a stroke could vanish against
/// the pane.
public enum CanvasColor: Codable, Hashable, Sendable {
  /// A theme token by its name, such as `peach` or `text`. Only names `ThemeToken` knows are made.
  case token(String)

  /// An sRGB color with an alpha, 8 bits each.
  case literal(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)

  /// Reads a color as a program spells it: a theme token's name, `#rrggbb`, or `#rrggbbaa`. The
  /// error names what was wrong, and lists the forms.
  public init(spelling text: String) throws(CanvasError) {
    if let token = ThemeToken(rawValue: text) {
      self = .token(token.rawValue)
      return
    }

    let digits = text.dropFirst()

    guard text.hasPrefix("#"), digits.count == 6 || digits.count == 8,
      digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16)
    else {
      throw CanvasError(
        "the color \"\(text.prefix(32))\" is neither a theme token, such as peach or text, nor "
          + "#rrggbb or #rrggbbaa")
    }

    let alpha = digits.count == 8 ? UInt8(value & 0xFF) : 0xFF
    let rgb = digits.count == 8 ? value >> 8 : value

    self = .literal(
      red: UInt8((rgb >> 16) & 0xFF), green: UInt8((rgb >> 8) & 0xFF), blue: UInt8(rgb & 0xFF),
      alpha: alpha)
  }

  public var isLiteral: Bool {
    if case .literal = self { return true }
    return false
  }

  /// The color as a program spells it, for an error that names it.
  public var spelling: String {
    switch self {
    case .token(let name):
      return name

    case .literal(let red, let green, let blue, let alpha):
      let rgb = String(format: "#%02x%02x%02x", red, green, blue)

      return alpha == 0xFF ? rgb : rgb + String(format: "%02x", alpha)
    }
  }
}

/// How a shape is stroked and filled, and whether a click on it names it. A field left out takes
/// the shape type's default when the scene is drawn.
public struct CanvasStyle: Codable, Hashable, Sendable {
  public var stroke: CanvasColor?
  public var strokeWidth: Double?
  public var dash: [Double]?
  public var fill: CanvasColor?
  public var opacity: Double?
  public var clickable: Bool

  public init(
    stroke: CanvasColor? = nil, strokeWidth: Double? = nil, dash: [Double]? = nil,
    fill: CanvasColor? = nil, opacity: Double? = nil, clickable: Bool = false
  ) {
    self.stroke = stroke
    self.strokeWidth = strokeWidth
    self.dash = dash
    self.fill = fill
    self.opacity = opacity
    self.clickable = clickable
  }

  /// Every color the style names.
  public var colors: [CanvasColor] { [stroke, fill].compactMap { $0 } }
}

/// The family a text's font draws from. Each names a generic family, so an exported file names a
/// fallback any reader has.
public enum CanvasFontFamily: String, Codable, Hashable, Sendable, CaseIterable {
  case system
  case monospaced
  case serif
}

public enum CanvasFontWeight: String, Codable, Hashable, Sendable, CaseIterable {
  case regular
  case bold
}

public struct CanvasFont: Codable, Hashable, Sendable {
  public var size: Double
  public var weight: CanvasFontWeight
  public var family: CanvasFontFamily

  public init(
    size: Double = 14, weight: CanvasFontWeight = .regular, family: CanvasFontFamily = .system
  ) {
    self.size = size
    self.weight = weight
    self.family = family
  }
}

/// Where a text's anchor sits along its line: at the start, the middle, or the end. The anchor's y
/// is the baseline.
public enum CanvasTextAlign: String, Codable, Hashable, Sendable, CaseIterable {
  case start
  case middle
  case end
}

/// What a connector draws at one of its ends.
public enum CanvasMarker: String, Codable, Hashable, Sendable, CaseIterable {
  case none
  case arrow
  case dot
}

/// One step of a path.
public enum CanvasSegment: Codable, Hashable, Sendable {
  case move(to: CanvasPoint)
  case line(to: CanvasPoint)
  case quad(control: CanvasPoint, to: CanvasPoint)
  case cubic(control1: CanvasPoint, control2: CanvasPoint, to: CanvasPoint)
  case close
}

/// A shape's geometry, which fits its type. Every point is in scene coordinates.
public enum CanvasGeometry: Codable, Hashable, Sendable {
  case line(from: CanvasPoint, to: CanvasPoint)
  case rect(origin: CanvasPoint, size: CanvasSize, cornerRadius: Double)
  case circle(center: CanvasPoint, radius: Double)
  case ellipse(center: CanvasPoint, radiusX: Double, radiusY: Double)
  case path([CanvasSegment])
  case text(anchor: CanvasPoint, string: String, font: CanvasFont, align: CanvasTextAlign)

  /// A line from one shape's outline to another's, bent through the waypoints. It names the shapes
  /// by id, so it follows them when they move.
  case connector(
    from: String, to: String, waypoints: [CanvasPoint], startMarker: CanvasMarker,
    endMarker: CanvasMarker)

  /// The type name a program writes for this geometry.
  public var typeName: String {
    switch self {
    case .line: return "line"
    case .rect: return "rect"
    case .circle: return "circle"
    case .ellipse: return "ellipse"
    case .path: return "path"
    case .text: return "text"
    case .connector: return "connector"
    }
  }

  public var isConnector: Bool {
    if case .connector = self { return true }
    return false
  }
}

/// A shape's label. It comes in two kinds, and the shape's type picks the kind.
///
/// A rectangle, circle, or ellipse draws its label inside itself, clipped to its outline. It lies
/// inside the shape, so it is part of the shape for clicks and for the outline a connector meets.
/// Such a shape may fit itself to its label. Only `align` and `fit` apply to this kind.
///
/// A line, an open path, or a connector draws its label along its length, at `fraction` of the way
/// from its start, moved `offset` to one side, over an optional `background`. A click on it counts
/// as a click on its shape. Only `fraction`, `offset`, and `background` apply to this kind.
public struct CanvasLabel: Codable, Hashable, Sendable {
  /// The padding a label keeps from its shape's box, or around its text along a shape, when the
  /// program names none.
  public static let defaultPadding = 4.0

  /// Where along its shape a label sits when the program names no fraction: the midpoint.
  public static let defaultFraction = 0.5

  public var text: String
  public var font: CanvasFont

  /// Where each line sits across the shape's box, less its padding. The lines sit in the middle
  /// of the box from top to bottom.
  public var align: CanvasTextAlign

  public var padding: Double

  /// True when the shape sizes itself to this label. The shape keeps the size that fits, and
  /// refits whenever a program sends the shape again.
  public var fit: Bool

  /// How far along its shape the label sits, from 0 at the start to 1 at the end, measured along
  /// the shape's length.
  public var fraction: Double

  /// How far the label's middle sits from its shape, in scene units. A positive offset moves it to
  /// the left of the way the shape runs, so above a line drawn left to right. A negative one moves
  /// it to the right.
  public var offset: Double

  /// What fills the label's padded box behind its text. Nil draws no box.
  public var background: CanvasColor?

  public init(
    text: String, font: CanvasFont = CanvasFont(), align: CanvasTextAlign = .middle,
    padding: Double = CanvasLabel.defaultPadding, fit: Bool = false,
    fraction: Double = CanvasLabel.defaultFraction, offset: Double = 0,
    background: CanvasColor? = nil
  ) {
    self.text = text
    self.font = font
    self.align = align
    self.padding = padding
    self.fit = fit
    self.fraction = fraction
    self.offset = offset
    self.background = background
  }
}

/// One shape of a scene, named by the id its program chose.
public struct CanvasShape: Codable, Hashable, Sendable {
  public var id: String
  public var geometry: CanvasGeometry
  public var style: CanvasStyle

  /// The label inside a rectangle, circle, or ellipse, or along a line, an open path, or a
  /// connector. Text takes none.
  public var label: CanvasLabel?

  public init(
    id: String, geometry: CanvasGeometry, style: CanvasStyle = CanvasStyle(),
    label: CanvasLabel? = nil
  ) {
    self.id = id
    self.geometry = geometry
    self.style = style
    self.label = label
  }

  /// Every color the shape names: its style's, and its label's background.
  public var colors: [CanvasColor] { style.colors + [label?.background].compactMap { $0 } }
}

/// Why a scene change or a commit was refused. The message is a sentence tail a reply carries as
/// it is, and names the bound, the shape, or the id it is about.
public struct CanvasError: Error, Equatable, Sendable {
  public enum Kind: Sendable, Equatable {
    /// The program sent something the canvas cannot take, such as an id the scene holds, or a
    /// payload past a bound.
    case invalid

    /// The program may not do this now: another run owns the scene, or the user cleared it.
    case refused
  }

  public let kind: Kind
  public let message: String

  public init(_ message: String, kind: Kind = .invalid) {
    self.kind = kind
    self.message = message
  }
}
