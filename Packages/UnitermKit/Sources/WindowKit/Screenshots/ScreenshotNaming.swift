import Foundation
import PathNames

/// The default name and folder of a saved screenshot.
public enum ScreenshotNaming {
  /// The file name's limit on common volumes, in bytes of UTF-8.
  static let nameLimit = 255

  /// The timestamp as macOS screenshots spell it, with a space before it.
  private static let stampFormat = " yyyy-MM-dd 'at' HH.mm.ss"

  static let extensionText = ".png"

  /// `title` made safe for a file name, a timestamp, and `.png`. `/` and `:` become `-`. Control
  /// characters are stripped, leading dots are dropped, and the title is cut on a character boundary
  /// so the whole name fits `nameLimit` bytes. An empty title falls back to `fallback`.
  public static func fileName(
    title: String, fallback: String, date: Date, timeZone: TimeZone = .current
  ) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = stampFormat

    let stamp = formatter.string(from: date)
    let room = nameLimit - stamp.utf8.count - extensionText.utf8.count

    var safe = safeTitle(title, room: room)

    if safe.isEmpty { safe = safeTitle(fallback, room: room) }

    if safe.isEmpty { safe = "Screenshot" }

    return safe + stamp + extensionText
  }

  static func safeTitle(_ title: String, room: Int) -> String {
    var scalars = String.UnicodeScalarView()

    for scalar in title.unicodeScalars {
      switch scalar {
      case "/", ":":
        scalars.append("-")
      default:
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: continue
        default: break
        }

        scalars.append(scalar)
      }
    }

    var text = String(scalars)

    while let first = text.first, first == "." || first.isWhitespace { text.removeFirst() }

    var kept = ""
    var used = 0

    for character in text {
      let size = String(character).utf8.count
      guard used + size <= room else { break }

      kept.append(character)
      used += size
    }

    return kept.trimmingCharacters(in: .whitespaces)
  }

  /// The folder the save panel is asked to open in: the system screenshot folder, which
  /// Screenshot.app keeps as `location`. Nil for a missing value, or one that is not an absolute
  /// path after `~` expands. It looks at no file. The `target` key, which macOS uses for Save to
  /// Clipboard, is not read.
  public static func candidate(location: String?) -> String? {
    guard let location, !location.isEmpty else { return nil }

    let expanded = (location as NSString).expandingTildeInPath

    return PathNames.isAbsolute(expanded) ? expanded : nil
  }

  /// Reads `location` from the system's screenshot preferences.
  public static let systemLocation: @Sendable () -> String? = {
    CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString)
      as? String
  }
}
