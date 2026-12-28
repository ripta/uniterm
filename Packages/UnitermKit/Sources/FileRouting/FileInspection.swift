import AppletKit
import Foundation

/// What kind of thing a path names, found without opening it.
public enum FileKind: Sendable, Equatable {
  case regularFile
  case folder
}

/// Why a path was not routed.
public enum RouteRefusal: Error, Sendable, Equatable {
  /// The path does not exist, or a symlink on it dangles.
  case missing

  /// The system could not be asked about the path.
  case unreadable

  /// A FIFO, a device node, or a socket. The router never opens one, since opening a FIFO can
  /// block and opening a device can have side effects.
  case special(kind: String)

  /// No applet declares the file's type. The type is nil when the system gave none.
  case unsupported(type: String?)

  /// The path a terminal showed leads through a link or a rename to something else, so what would
  /// open is not what the user read.
  case leadsElsewhere

  /// Nothing at a path a terminal showed can be opened.
  case nothingThere

  /// More than one applet claims the type equally, and the caller has no way to ask.
  case ambiguous(type: String, applets: [String])

  /// The sentence a window posts, naming the file and its type where there is one.
  public func message(for file: URL) -> String {
    let name = "\u{201C}\(file.lastPathComponent)\u{201D}"

    switch self {
    case .missing:
      return "\(name) does not exist."

    case .unreadable:
      return "\(name) could not be read."

    case .special(let kind):
      return "\(name) is \(kind), which uniterm does not open."

    case .unsupported(let type):
      return "uniterm has no applet that opens \(name), whose type is \(type ?? "unknown")."

    case .leadsElsewhere:
      return "Not opened: that path leads to a different file than the one shown."

    case .nothingThere:
      return "Not opened: nothing there can be opened."

    case .ambiguous(let type, let applets):
      let names = applets.joined(separator: ", ")
      return "\(name) has type \(type), which more than one applet opens equally: \(names)."
    }
  }
}

/// The result of looking at a path before routing it.
public enum FileInspection: Sendable, Equatable {
  case ready(kind: FileKind, type: String, startDirectory: String)
  case refused(RouteRefusal)
}

enum PathInspector {
  /// The folder a routed pane starts in. The rule is shared with the pane-local Open.
  static func startDirectory(of url: URL, kind: FileKind) -> String {
    SourceStartDirectory.of(url, isFolder: kind == .folder)
  }
}
