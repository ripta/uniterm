import ControllerPackage
import Foundation

/// An entry of a pick-one group or a list: the text it shows, an optional SF Symbol, and the value
/// its event carries.
public struct MenuBarEntry: Equatable, Sendable {
  public var title: String
  public var symbol: String?
  public var value: String

  public init(title: String, symbol: String? = nil, value: String) {
    self.title = title
    self.symbol = symbol
    self.value = value
  }
}

/// One element of the script's part of its drop-down.
public enum MenuBarRow: Equatable, Sendable {
  /// The script's title, with a value beside it. At most one, shown first.
  case title(String, value: String?)

  /// A grey line that cannot be chosen.
  case status(String)

  /// A section heading.
  case heading(String)

  case separator

  /// A clickable row for a declared command, titled as the file declared it.
  case action(command: String, title: String)

  /// A pick-one group. The checkmark follows `selected`, and choosing an entry moves nothing.
  case choices(command: String, selected: String?, entries: [MenuBarEntry])

  /// A list that changes while the controller runs.
  case list(command: String, entries: [MenuBarEntry])

  /// How many rows of the cap the element takes. A group or list takes one for each entry.
  var weight: Int {
    switch self {
    case .choices(_, _, let entries), .list(_, let entries): return max(1, entries.count)
    default: return 1
    }
  }
}

/// Reads the layout a script sets for its drop-down. The first rule a layout breaks refuses the
/// whole call, so the drop-down stays as it was.
public enum MenuBarLayout {
  /// The most rows a layout holds. Each element counts for one, and each entry of a group or list
  /// counts for one in place of its element. An empty one still counts for one.
  public static let maxRows = 64

  /// The most bytes of shown text, and of a value. Text is refused past it and never cut. The
  /// presenter cuts the neutralized text to the palette's width when it draws.
  public static let maxTextBytes = 256
  public static let maxValueBytes = 256

  /// The most bytes of an SF Symbol name.
  public static let maxSymbolBytes = 128

  private static let kinds = ["title", "status", "heading", "action", "choices", "list"]

  /// Parses `json`, the layout as the Janet shim wrote it. `commands` are the command declared
  /// under `:menu-bar`, and `hasSymbol` says whether the running macOS has a symbol.
  public static func parse(
    json: String, commands: [DeclaredCommand], hasSymbol: (String) -> Bool
  ) throws -> [MenuBarRow] {
    guard let data = json.data(using: .utf8),
      let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
      let elements = parsed as? [Any]
    else {
      throw ScriptCallError.badArgument("the menu must be a list of elements")
    }

    var rows: [MenuBarRow] = []
    var weight = 0
    var titled = false

    for (index, element) in elements.enumerated() {
      let place = "element \(index + 1) of the menu"
      let row = try read(element, place: place, commands: commands, hasSymbol: hasSymbol)

      if case .title = row {
        guard !titled else {
          throw ScriptCallError.badArgument("the menu has two titles. It may have one")
        }

        titled = true
      }

      weight += row.weight

      guard weight <= maxRows else {
        throw ScriptCallError.badArgument(
          "the menu holds more than \(maxRows) rows. Each element and each entry counts as one")
      }

      rows.append(row)
    }

    return rows
  }

  private static func read(
    _ element: Any, place: String, commands: [DeclaredCommand], hasSymbol: (String) -> Bool
  ) throws -> MenuBarRow {
    if let bare = element as? String {
      guard bare == "separator" else {
        throw ScriptCallError.badArgument(
          "\(place) is a bare string. The only one allowed is :separator")
      }

      return .separator
    }

    guard let fields = element as? [String: Any] else {
      throw ScriptCallError.badArgument("\(place) is neither a struct nor :separator")
    }

    let present = kinds.filter { fields[$0] != nil }

    guard present.count == 1, let kind = present.first else {
      throw ScriptCallError.badArgument(
        present.isEmpty
          ? "\(place) names no kind. Use one of :\(kinds.joined(separator: ", :"))"
          : "\(place) names more than one kind: :\(present.joined(separator: ", :"))")
    }

    let allowed: Set<String>

    switch kind {
    case "title": allowed = ["title", "value"]
    case "choices": allowed = ["choices", "selected", "entries"]
    case "list": allowed = ["list", "entries"]
    default: allowed = [kind]
    }

    if let extra = Set(fields.keys).subtracting(allowed).sorted().first {
      throw ScriptCallError.badArgument("\(place) takes no :\(extra), since its kind is :\(kind)")
    }

    switch kind {
    case "title":
      let text = try shownText(fields["title"], "the :title of \(place)")
      let value = try fields["value"].map { try shownText($0, "the :value of \(place)") }

      return .title(text, value: value)

    case "status":
      return .status(try shownText(fields["status"], "the :status of \(place)"))

    case "heading":
      return .heading(try shownText(fields["heading"], "the :heading of \(place)"))

    case "action":
      let command = try declared(fields["action"], in: commands, place: place)
      let title = commands.first { $0.name == command }?.title ?? command

      return .action(command: command, title: title)

    case "choices":
      let command = try declared(fields["choices"], in: commands, place: place)
      let entries = try readEntries(fields["entries"], place: place, hasSymbol: hasSymbol)
      var selected: String?

      if let chosen = fields["selected"] {
        selected = try plainValue(chosen, "the :selected of \(place)")
      }

      return .choices(command: command, selected: selected, entries: entries)

    default:
      let command = try declared(fields["list"], in: commands, place: place)

      return .list(
        command: command,
        entries: try readEntries(fields["entries"], place: place, hasSymbol: hasSymbol))
    }
  }

  private static func readEntries(
    _ raw: Any?, place: String, hasSymbol: (String) -> Bool
  ) throws -> [MenuBarEntry] {
    guard let list = raw as? [Any] else {
      throw ScriptCallError.badArgument("\(place) needs :entries, a list of structs")
    }

    return try list.enumerated().map { index, entry in
      let entryPlace = "entry \(index + 1) of \(place)"

      guard let fields = entry as? [String: Any] else {
        throw ScriptCallError.badArgument("\(entryPlace) is not a struct")
      }

      if let extra = Set(fields.keys).subtracting(["title", "symbol", "value"]).sorted().first {
        throw ScriptCallError.badArgument(
          "\(entryPlace) takes no :\(extra). An entry has a :title, a :value, and a :symbol. It "
            + "never has a subtitle")
      }

      let title = try shownText(fields["title"], "the :title of \(entryPlace)")

      guard fields["value"] != nil else {
        throw ScriptCallError.badArgument("\(entryPlace) needs a :value, a string")
      }

      let value = try plainValue(fields["value"], "the :value of \(entryPlace)")
      var symbol: String?

      if let named = fields["symbol"] {
        guard let name = named as? String, !name.isEmpty, name.utf8.count <= maxSymbolBytes else {
          throw ScriptCallError.badArgument(
            "the :symbol of \(entryPlace) is a string of at most \(maxSymbolBytes) bytes")
        }

        guard hasSymbol(name) else {
          throw ScriptCallError.badArgument(
            "the running macOS has no SF Symbol named \"\(name)\"")
        }

        symbol = name
      }

      return MenuBarEntry(title: title, symbol: symbol, value: value)
    }
  }

  private static func declared(
    _ raw: Any?, in commands: [DeclaredCommand], place: String
  ) throws -> String {
    guard let name = raw as? String else {
      throw ScriptCallError.badArgument("\(place) names its command with a keyword such as :rerun")
    }

    guard commands.contains(where: { $0.name == name }) else {
      throw ScriptCallError.badArgument(
        "\(place) names :\(name), which the file did not declare under :menu-bar")
    }

    return name
  }

  private static func shownText(_ raw: Any?, _ what: String) throws -> String {
    guard let text = raw as? String,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw ScriptCallError.badArgument("\(what) is a string that is not empty")
    }

    guard text.utf8.count <= maxTextBytes else {
      throw ScriptCallError.badArgument("\(what) is more than \(maxTextBytes) bytes")
    }

    return text
  }

  private static func plainValue(_ raw: Any?, _ what: String) throws -> String {
    guard let value = raw as? String else {
      throw ScriptCallError.badArgument("\(what) is a string")
    }

    guard value.utf8.count <= maxValueBytes else {
      throw ScriptCallError.badArgument(
        "\(what) is more than \(maxValueBytes) bytes. A value is never cut")
    }

    return value
  }
}
