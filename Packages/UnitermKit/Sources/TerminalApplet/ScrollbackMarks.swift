import Foundation
import TerminalSurface

/// The file beside a tab's saved text that holds where each command is in it.
///
/// Its format version is its own, and the saved terminal description does not change, so a build
/// that knows no marks reads the text alone. Any doubt about the file gives no commands: a restore
/// then shows plain text, never a wrong mark.
struct ScrollbackMarks: Codable {
  static let currentVersion = 1

  /// The most bytes of a marks file. A save drops the oldest commands to stay under it, and a
  /// larger file is not read.
  static let limit = 8 << 20

  var version = ScrollbackMarks.currentVersion

  /// The bytes of the text the offsets count in.
  var textLength: Int

  var commands: [TerminalSavedCommand]

  /// The file's bytes, without the oldest commands when all of them would not fit. Nil when none
  /// fits.
  static func encoded(for scrollback: TerminalScrollback, limit: Int = ScrollbackMarks.limit) throws
    -> Data?
  {
    var commands = scrollback.commands[...]
    let encoder = JSONEncoder()

    while !commands.isEmpty {
      let data = try encoder.encode(
        ScrollbackMarks(textLength: scrollback.text.utf8.count, commands: Array(commands)))

      if data.count <= limit { return data }

      commands = commands.dropFirst((commands.count + 1) / 2)
    }

    return nil
  }

  /// The commands a file holds for the text, or none when the file is not one this build can trust:
  /// another version, another text, unreadable, or with commands that do not fit the text.
  static func commands(in data: Data, textBytes: Int, text: String) -> [TerminalSavedCommand] {
    guard data.count <= limit,
      let marks = try? JSONDecoder().decode(ScrollbackMarks.self, from: data),
      marks.version == currentVersion, marks.textLength == textBytes,
      // A byte that was not valid UTF-8 changed length in the decode, and every offset after it.
      text.utf8.count == textBytes,
      TerminalScrollback(text: text, commands: marks.commands).commandsFitText
    else { return [] }

    return marks.commands
  }
}
