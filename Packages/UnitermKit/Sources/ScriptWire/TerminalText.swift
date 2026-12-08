import Foundation

/// Text that is going to the user's terminal.
public enum TerminalText {
  /// Replaces every control character, a line break included, with a space. The Unicode line and
  /// paragraph separators go too, since a terminal may break a line on them. Refusal text from the
  /// app, a helper, or a file's own name is not trusted to hold none.
  public static func printable(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        text.unicodeScalars.map {
          $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}"
            ? " " : $0
        }))
  }
}
