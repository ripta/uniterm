import Foundation
import SourceAccess

/// The `open` command of the text, image, and map viewers. It opens a file in a tab the caller
/// owns, beside the tabs the pane shows. A pane that shows no file gives its empty tab to the file.
/// It names the pane, since it makes a tab. The host opens its path inside the caller's read scope
/// before the viewer sees the command. It spends the opening kind, keyed by source, and past it the
/// command is refused as `rate-limited`. The user's own opens are never limited.
///
/// The data viewer has no command schema, so no program command adds a data tab. A program fills a
/// data tab with `send` into a tab it names.
public enum ViewerOpen {
  public static let name = "open"

  /// The command's schema for a viewer that opens `what`, such as "a Markdown or text file".
  public static func schema(opening what: String, example path: String) -> AppletMessageSchema {
    let rule =
      "Adds the file as a new tab beside the tabs the pane shows, and selects it. A pane that shows no file gives its empty tab to the file. Use send to a tab to change what that tab shows."

    return AppletMessageSchema(
      name: name,
      summary:
        "Opens \(what) in a new tab the caller owns. \(rule) Names the pane, since it makes a tab. The path must be absolute and inside the caller's read scope. Answers with the new tab's identity, and a handle for its load where the viewer keeps one.",
      arguments: AppletObjectSchema(["path": .init(.path(maxBytes: ReadScope.maxPathBytes))]),
      example: .object(["path": .string(path)]), actsOnPane: true, takes: .opening)
  }

  /// What a viewer tells a program whose generic tab open it refuses. `replacing` names the command
  /// that changes what a tab shows.
  public static func tabOpenRefusal(viewer: String, empty: String, replacing: String) -> String {
    "A program cannot add a blank tab to the \(viewer). Use open to add a \(empty) as a "
      + "tab, or \(replacing)."
  }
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
