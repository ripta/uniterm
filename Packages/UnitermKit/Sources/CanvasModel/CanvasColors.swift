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

extension CanvasResolvedColor {
  /// The opaque color this one shows as when drawn over `under`, each channel blended by alpha.
  public func composited(over under: CanvasResolvedColor) -> CanvasResolvedColor {
    let alpha = min(max(self.alpha, 0), 1)

    func blend(_ top: UInt8, _ bottom: UInt8) -> UInt8 {
      UInt8((Double(top) * alpha + Double(bottom) * (1 - alpha)).rounded())
    }

    return CanvasResolvedColor(
      red: blend(red, under.red), green: blend(green, under.green), blue: blend(blue, under.blue))
  }
}

extension CanvasScene {
  /// What the pane shows around and under the extent: the appearance's `mantle`.
  public static func surround(appearance: ThemeFlavor) -> CanvasResolvedColor {
    CanvasResolvedColor(ThemePalette(flavor: appearance)[.mantle])
  }

  /// A declared literal background as the pane shows it: blended over the surround when it is
  /// translucent. Nil when the scene declares no literal background.
  private func shownLiteralBackground(appearance: ThemeFlavor) -> CanvasResolvedColor? {
    guard case .literal(let red, let green, let blue, let alpha)? = background else { return nil }

    return CanvasResolvedColor(red: red, green: green, blue: blue, alpha: Double(alpha) / 255)
      .composited(over: Self.surround(appearance: appearance))
  }

  /// The flavor the scene's theme tokens resolve in. With a declared literal background it is the
  /// flavor that suits the brightness of the background as the pane shows it, whatever the app's
  /// appearance is: a light background takes Latte's dark text, and a dark one takes Mocha's light
  /// text. A translucent background is judged after blending over the surround, since that is the
  /// color under the drawing. Otherwise it is the appearance's own flavor.
  ///
  /// A background is light when black text on it has more contrast than white text. That point is
  /// a relative luminance of about 0.179.
  public func tokenFlavor(appearance: ThemeFlavor) -> ThemeFlavor {
    guard let shown = shownLiteralBackground(appearance: appearance) else { return appearance }

    let color = shown.themeColor
    let black = ThemeColor(hex: 0x000000)
    let white = ThemeColor(hex: 0xFFFFFF)

    return color.contrastRatio(with: black) >= color.contrastRatio(with: white) ? .latte : .mocha
  }

  /// The opaque color painted across the extent: a declared literal background blended over the
  /// surround, a declared token, or the theme's `base`. The pane and an export both paint it, so
  /// a translucent background looks the same in each.
  public func resolvedBackground(appearance: ThemeFlavor) -> CanvasResolvedColor {
    shownLiteralBackground(appearance: appearance)
      ?? (background ?? .token(ThemeToken.base.rawValue)).resolved(
        in: tokenFlavor(appearance: appearance))
  }
}
