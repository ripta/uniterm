/// The handle a caller sees for work an applet numbers inside.
///
/// A handle is a string in every applet: a caller keeps it and passes it back, and never reads
/// meaning into it. An applet that counts its work turns the count into text here, and reads it
/// back only from the exact text it made.
public enum HandleText {
  /// The most bytes a handle takes, as the schema of a command that takes one says.
  public static let maxBytes = 32

  public static func text(_ serial: Int) -> String {
    "h\(serial)"
  }

  /// The count behind `text`, or nil when `text` is not a handle as `text(_:)` writes one. Another
  /// spelling of the same number, such as `h01`, is no handle, so one piece of work has one handle.
  public static func serial(_ text: String) -> Int? {
    guard text.utf8.count <= maxBytes, text.hasPrefix("h"), let serial = Int(text.dropFirst()),
      serial >= 1, self.text(serial) == text
    else { return nil }

    return serial
  }
}
