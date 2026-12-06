import Foundation
import ThemeCore

/// Why a program's pin values were refused. The applet turns it into a structured error.
public struct CommandPinError: Error, Equatable, Sendable {
  public let message: String

  init(_ message: String) {
    self.message = message
  }
}

/// The bounds on what a program may place on a map, and the one rule that sizes the largest.
///
/// Every text bound counts UTF-8 bytes, never graphemes. A grapheme can hold any number of code
/// points, so a count of them bounds nothing.
public enum CommandPinLimits {
  public static let maxIDBytes = 64
  public static let maxLabelBytes = 128
  public static let maxGlyphBytes = 64

  /// The longest prefix a scoped command names, as written. Its scope is the prefix and a slash, and
  /// an ID in the scope needs at least one byte past that. A 62-byte prefix gives a 63-byte scope,
  /// which leaves that byte inside the ID bound.
  public static let maxPrefixBytes = maxIDBytes - 2

  /// The most pins one `set-pins` carries. It is the largest count whose worst-case command still
  /// fits one exec frame. See `CommandFrameSizing`.
  public static let maxPinsPerCommand = CommandFrameSizing.pinsFitting(
    frameBytes: CommandFrameSizing.frameBytes, maxValues: CommandFrameSizing.maxValues,
    retainedBytes: CommandFrameSizing.retainedBytes)
}

/// The rule that sizes the per-command pin cap from the exec wire's bounds.
///
/// The wire bounds a frame, the values in a frame, and the bytes retained for a driver. A full
/// `set-pins` must pass all three, whatever its text. The worst case is a pin whose every text
/// byte JSON escapes to six bytes, as `\u00XX` does, with each number at a fixed canonical length.
/// The cap is the smallest count any bound allows.
///
/// The bounds below mirror the exec protocol's. A test pins each against the protocol's own
/// constant, so a change there fails here.
public enum CommandFrameSizing {
  public static let frameBytes = 1 << 20
  public static let maxValues = 65_536
  public static let retainedBytes = 4 << 20

  /// The longest request ID a driver may choose, in UTF-8 bytes.
  public static let requestIDBytes = 64

  /// The longest pane or tab identity a command frame names, in UTF-8 bytes.
  public static let identityBytes = 64

  /// The most bytes JSON spends on one byte of text.
  public static let escapedBytesPerByte = 6

  /// The length a number is counted at. It fits the shortest form that round-trips a double, such
  /// as `-1.2345678901234567e-300`. A longer spelling takes room from the command's pins.
  public static let canonicalNumberBytes = 24

  /// What the frame spends on a pin before its text and numbers: the keys, the punctuation, a
  /// longest accent name, and the comma that follows it.
  static let pinFixedBytes =
    #"{"id":,"coordinate":{"latitude":,"longitude":},"label":,"accent":"rosewater","glyph":},"#
    .utf8.count

  /// The values the wire counts in one pin: its braces, each key and string, and each comma. A
  /// number is counted by the comma that follows it, not by itself.
  static let pinValues = 20

  /// What the wire counts in a command that carries a pin array, beyond the pins. It covers a
  /// command addressed to a tab of another pane, which holds the most fields.
  static let envelopeValues = 64

  /// The bytes of the worst-case command around its pins: a command to a pane and a tab, with the
  /// longest request ID, identities, and prefix.
  static var envelopeBytes: Int {
    let fixed =
      #"{"type":"command","id":,"pane-id":,"tab-id":,"applet":"map-viewer","schema":[2147483647,2147483647],"name":"set-pins","arguments":{"prefix":,"pins":[]}}"#
      .utf8.count

    return fixed + escaped(requestIDBytes) + 2 * (identityBytes + 2)
      + escaped(CommandPinLimits.maxPrefixBytes)
  }

  /// The bytes of one string of `bytes` text bytes, with its quotes.
  static func escaped(_ bytes: Int) -> Int {
    bytes * escapedBytesPerByte + 2
  }

  /// The bytes of the worst-case pin, with the comma after it.
  public static var worstPinBytes: Int {
    pinFixedBytes + escaped(CommandPinLimits.maxIDBytes) + escaped(CommandPinLimits.maxLabelBytes)
      + escaped(CommandPinLimits.maxGlyphBytes) + 2 * canonicalNumberBytes
  }

  /// The bytes of a worst-case `set-pins` holding `pins` pins.
  public static func worstCommandBytes(pins: Int) -> Int {
    envelopeBytes + pins * worstPinBytes
  }

  /// The most pins whose worst-case command fits every bound.
  public static func pinsFitting(frameBytes: Int, maxValues: Int, retainedBytes: Int) -> Int {
    let bound = min(frameBytes, retainedBytes)
    let byBytes = (bound - envelopeBytes) / worstPinBytes
    let byValues = (maxValues - envelopeValues) / pinValues

    return max(0, min(byBytes, byValues))
  }
}

/// The checks a program's pin values pass before they become a pin or a patch.
public enum CommandPins {
  /// A pin's ID. It must be a non-empty name of visible text, since a driver and a person both
  /// read it.
  public static func pinID(_ raw: String) throws(CommandPinError) -> String {
    guard !raw.isEmpty else { throw CommandPinError("the pin ID is empty") }

    guard raw.utf8.count <= CommandPinLimits.maxIDBytes else {
      throw CommandPinError(
        "the pin ID is \(raw.utf8.count) bytes, and the most is \(CommandPinLimits.maxIDBytes)")
    }

    guard !raw.unicodeScalars.contains(where: \.isHiddenControl) else {
      throw CommandPinError("the pin ID holds a control or invisible character")
    }

    return raw
  }

  /// The scope a prefix names. The prefix must be non-empty text with no control or invisible
  /// character, and short enough that an ID can be longer than it.
  public static func scope(_ raw: String) throws(CommandPinError) -> PinIDScope {
    guard !raw.isEmpty, !raw.utf8.elementsEqual("/".utf8) else {
      throw CommandPinError(
        "the prefix is empty, or a bare slash. Name the pins' shared start, such as trucks")
    }

    guard !raw.unicodeScalars.contains(where: \.isHiddenControl) else {
      throw CommandPinError("the prefix holds a control or invisible character")
    }

    guard let scope = PinIDScope(prefix: raw) else {
      throw CommandPinError(
        "the prefix is \(raw.utf8.count) bytes, and the most is \(CommandPinLimits.maxPrefixBytes), "
          + "so an ID can be longer than the prefix and its slash")
    }

    return scope
  }

  /// What a program's pin fields change. An omitted field keeps the pin's value. An empty label,
  /// accent, or glyph sets the field back to its default, as the user's editor does when it
  /// clears one.
  public static func patch(
    latitude: Double?, longitude: Double?, label: String?, accent: String?, glyph: String?,
    storedID: String? = nil
  ) throws(CommandPinError) -> PinPatch {
    var coordinate: GeoCoordinate?

    if latitude != nil || longitude != nil {
      guard let latitude, let longitude else {
        throw CommandPinError("the coordinate needs a latitude and a longitude")
      }

      guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else {
        throw CommandPinError("the coordinate is off the globe")
      }

      coordinate = GeoCoordinate(latitude: latitude, longitude: longitude)
    }

    var patch = PinPatch(coordinate: coordinate, storedID: storedID)

    if let label { patch.label = .set(try labelText(label)) }

    if let accent { patch.accent = .set(try accentToken(accent.isEmpty ? nil : accent)) }

    if let glyph { patch.glyph = .set(try glyphValue(glyph.isEmpty ? nil : glyph)) }

    return patch
  }

  static func labelText(_ raw: String?) throws(CommandPinError) -> String? {
    guard let raw else { return nil }

    guard raw.utf8.count <= CommandPinLimits.maxLabelBytes else {
      throw CommandPinError(
        "the label is \(raw.utf8.count) bytes, and the most is \(CommandPinLimits.maxLabelBytes)")
    }

    let cleaned = String(
      String.UnicodeScalarView(
        raw.unicodeScalars.map { $0.isHiddenControl ? " " : $0 }
      )
    ).trimmingCharacters(in: .whitespaces)

    return cleaned.isEmpty ? nil : cleaned
  }

  static func accentToken(_ raw: String?) throws(CommandPinError) -> ThemeToken? {
    guard let raw else { return nil }

    guard let token = ThemeToken(accent: raw) else {
      throw CommandPinError("\"\(raw.prefix(32))\" is not an accent")
    }

    return token
  }

  static func glyphValue(_ raw: String?) throws(CommandPinError) -> PinGlyph? {
    guard let raw else { return nil }

    guard raw.utf8.count <= CommandPinLimits.maxGlyphBytes else {
      throw CommandPinError(
        "the glyph is \(raw.utf8.count) bytes, and the most is \(CommandPinLimits.maxGlyphBytes)")
    }

    guard let glyph = PinGlyph(raw) else {
      throw CommandPinError("the glyph must be one or two characters, or an SF Symbol name")
    }

    return glyph
  }
}
