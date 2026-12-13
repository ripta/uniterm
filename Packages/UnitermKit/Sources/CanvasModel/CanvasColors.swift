import ThemeCore

/// A color ready to draw: sRGB channels and an alpha from 0 to 1.
public struct CanvasResolvedColor: Equatable, Sendable {
  public let red: UInt8
  public let green: UInt8
  public let blue: UInt8
  public let alpha: Double

  public init(red: UInt8, green: UInt8, blue: UInt8, alpha: Double = 1) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  init(_ color: ThemeColor) {
    self.init(red: color.red, green: color.green, blue: color.blue)
  }

  var themeColor: ThemeColor {
    ThemeColor(hex: UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
  }
}

extension CanvasColor {
  /// The color in a flavor. A token takes the flavor's value, and a literal stays as written.
  public func resolved(in flavor: ThemeFlavor) -> CanvasResolvedColor {
    switch self {
    case .token(let name):
      let token = ThemeToken(rawValue: name) ?? .text

      return CanvasResolvedColor(ThemePalette(flavor: flavor)[token])

    case .literal(let red, let green, let blue, let alpha):
      return CanvasResolvedColor(red: red, green: green, blue: blue, alpha: Double(alpha) / 255)
    }
  }
}

extension CanvasScene {
  /// The flavor the scene's theme tokens resolve in. With a declared literal background it is the
  /// flavor that suits that background's brightness, whatever the app's appearance is: a light
  /// background takes Latte's dark text, and a dark one takes Mocha's light text. Otherwise it is
  /// the appearance's own flavor.
  ///
  /// A background is light when black text on it has more contrast than white text. That point is
  /// a relative luminance of about 0.179.
  public func tokenFlavor(appearance: ThemeFlavor) -> ThemeFlavor {
    guard case .literal(let red, let green, let blue, _)? = background else { return appearance }

    let color = CanvasResolvedColor(red: red, green: green, blue: blue).themeColor
    let black = ThemeColor(hex: 0x000000)
    let white = ThemeColor(hex: 0xFFFFFF)

    return color.contrastRatio(with: black) >= color.contrastRatio(with: white) ? .latte : .mocha
  }

  /// The color painted across the extent: the declared background, or the theme's `base`.
  public func resolvedBackground(appearance: ThemeFlavor) -> CanvasResolvedColor {
    (background ?? .token(ThemeToken.base.rawValue)).resolved(
      in: tokenFlavor(appearance: appearance))
  }
}
