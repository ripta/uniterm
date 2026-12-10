import Foundation

/// Makes text from a program safe to show in a palette row.
///
/// A program sets a tab's title, and a shell reports its directory, so both are untrusted. A
/// title with a newline could pose as a second row. A title with a right-to-left override could
/// reorder what follows it, so a tab could read as a command. Control characters, line breaks, and
/// spaces of any width become one space. The bidirectional controls and other invisible format
/// characters are dropped, except a joiner inside an emoji sequence. The cap counts unicode scalars,
/// since one letter with thousands of combining marks is a single character.
enum PaletteText {
  /// Longest text a row shows or the matcher reads, in unicode scalars.
  static let maximumLength = 120

  /// A tab's title as a menu or a row shows it: neutralized, or "Untitled" when nothing is left.
  static func tabTitle(_ title: String) -> String {
    let neutral = neutralized(title)

    return neutral.isEmpty ? "Untitled" : neutral
  }

  static func neutralized(_ text: String) -> String {
    neutralized(scalars: text.unicodeScalars)
  }

  /// A tab's details as one neutralized line, as if the parts were joined by a space. A space is a
  /// break, so the join never reads more than the cap, however long a part is.
  static func neutralized(joining parts: [String]) -> String {
    neutralized(
      scalars: parts.enumerated().lazy.flatMap { index, part in
        (index == 0 ? "" : " ").unicodeScalars + part.unicodeScalars
      })
  }

  /// Neutralizes a scalar sequence and stops reading once the cap is passed. A program can set a
  /// title of any length, and a title that long must not cost a pass over all of it. The cut can
  /// land on a space or a joiner, so the end is trimmed after the cut.
  static func neutralized<S: Sequence>(scalars input: S) -> String
  where S.Element == Unicode.Scalar {
    var scalars: [Unicode.Scalar] = []

    for scalar in input {
      if scalars.count > maximumLength { break }

      if isBidirectionalControl(scalar) { continue }

      if isBreak(scalar) {
        if let last = scalars.last, last != " " { scalars.append(" ") }

        continue
      }

      if scalar.properties.generalCategory == .format {
        // A joiner holds an emoji sequence together. Anywhere else it draws nothing.
        guard scalar.value == 0x200D, let last = scalars.last, last != " ", last.value != 0x200D
        else { continue }
      }

      scalars.append(scalar)
    }

    var kept = scalars.prefix(maximumLength)

    while let last = kept.last, last == " " || last.value == 0x200D {
      kept.removeLast()
    }

    var result = ""
    result.unicodeScalars.append(contentsOf: kept)
    return result
  }

  /// The Arabic letter mark, the left and right marks, the embeddings and overrides, and the
  /// isolates.
  private static func isBidirectionalControl(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: return true
    default: return false
    }
  }

  private static func isBreak(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: return true
    default: return scalar == " "
    }
  }
}
