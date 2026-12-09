import Foundation
import SourceAccess

/// The `open` command of the text, image, and map viewers. It opens a file in a tab the caller
/// owns. A viewer holds one tab until it gains tabs, so for now `open` works on a pane that shows
/// no file and is refused on one that does. It names the pane, since it makes a tab, and the host
/// opens its path inside the caller's read scope before the viewer sees the command. It spends the opening kind,
/// keyed by source, and past it the command is refused as `rate-limited`. The user's own opens are
/// never limited.
///
/// The data viewer has no command schema, so no program command adds a data tab. A program fills a
/// data tab with `send` into a tab it names.
public enum ViewerOpen {
  public static let name = "open"

  /// The command's schema for a viewer that opens `what`, such as "a Markdown or text file".
  public static func schema(opening what: String, example path: String) -> AppletMessageSchema {
    AppletMessageSchema(
      name: name,
      summary:
        "Opens \(what) in a new tab the caller owns. Works only on a pane that shows no file, and is refused on a pane that already shows one until the viewer holds several tabs. Use send to change what an occupied pane shows. Names the pane, since it makes a tab. The path must be absolute and inside the caller's read scope. Answers with the new tab's identity, and a handle for its load where the viewer keeps one.",
      arguments: AppletObjectSchema(["path": .init(.path(maxBytes: ReadScope.maxPathBytes))]),
      example: .object(["path": .string(path)]), actsOnPane: true, takes: .opening)
  }

  /// What a viewer tells a program whose generic tab open it refuses. `replacing` names the command
  /// that changes what an occupied pane shows.
  public static func tabOpenRefusal(viewer: String, empty: String, replacing: String) -> String {
    "A program cannot add a tab to the \(viewer) yet. Use open on a pane that shows no \(empty), "
      + "or \(replacing)."
  }

  /// Why a viewer that cannot hold a second file yet refuses an open on a pane that shows one. It
  /// never replaces the document, since replacing is not what `open` means.
  public static let occupiedRefusal =
    "The pane already shows a file, and this viewer holds one file until it gains tabs. "
    + "Use send to change the file, or open a new pane."
}

extension JSONValue {
  /// This reply with the identity of the tab it opened or filled beside its other fields. The host
  /// replaces the applet-side ID with the tab's script identity before a program reads it.
  public func naming(tab: AppletTabID) -> JSONValue {
    guard case .object(var fields) = self else { return self }

    fields["tab"] = .string(tab.replyText)

    return .object(fields)
  }
}
