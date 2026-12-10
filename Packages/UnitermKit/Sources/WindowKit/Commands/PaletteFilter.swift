import AppletKit
import Foundation

/// An applet type the palette can filter by, as its declaration names it.
struct PaletteAppletType: Hashable, Sendable {
  let typeID: String
  let name: String
  let symbolName: String

  init(_ declaration: AppletTypeDeclaration) {
    typeID = declaration.typeID
    name = declaration.displayName
    symbolName = declaration.symbolName
  }
}

/// What the palette's chip narrows the list to. The field holds at most one, and choosing another
/// replaces it.
enum PaletteFilter: Hashable, Sendable {
  /// The tabs and the commands of one applet type.
  case applet(PaletteAppletType)

  case tabs
  case commands

  /// The word typed before the colon. Each category offers its own values.
  enum Category: String, CaseIterable, Sendable {
    case applet
    case kind

    var keyword: String { rawValue + ":" }
  }

  var category: Category {
    switch self {
    case .applet: .applet
    case .tabs, .commands: .kind
    }
  }

  /// What the chip and the suggestion row say.
  var name: String {
    switch self {
    case .applet(let type): type.name
    case .tabs: "Tabs"
    case .commands: "Commands"
    }
  }

  var symbolName: String {
    switch self {
    case .applet(let type): type.symbolName
    case .tabs: "rectangle.on.rectangle"
    case .commands: PaletteEntry.commandSymbol
    }
  }

  /// What the empty field says while the chip is in it.
  var placeholder: String {
    switch self {
    case .applet(let type): "Search \(type.name)"
    case .tabs: "Search tabs"
    case .commands: "Search commands"
    }
  }

  func admits(_ entry: PaletteEntry) -> Bool {
    switch self {
    case .applet(let type):
      (entry.kind == .tab || entry.kind == .command) && entry.appletTypeID == type.typeID
    case .tabs: entry.kind == .tab
    case .commands: entry.kind == .command || entry.kind == .controller
    }
  }

  /// What the list says when the filter leaves nothing.
  func emptyNotice(queryIsEmpty: Bool) -> String {
    switch self {
    case .applet(let type):
      queryIsEmpty
        ? "Nothing from \(type.name) in this window" : "Nothing from \(type.name) matches"
    case .tabs: "No tabs match"
    case .commands: "No commands match"
    }
  }
}

/// Builds the palette's rows from the candidates, the text, and the chip.
///
/// Text that starts with a keyword, such as `applet:br`, lists that category's values instead of
/// results. Two or more letters that start a keyword add a hint row above the results. The chip
/// keeps only the candidates it admits, and the text then searches among those.
enum PaletteListing {
  /// The rows on show, each replaced by its entry in `current` where that entry still exists. The
  /// rows keep their order and their number. A row whose entry is gone, and a row the listing made
  /// itself such as a keyword hint, stays as it was.
  static func updatedInPlace(_ shown: [PaletteEntry], from current: [PaletteEntry])
    -> [PaletteEntry]
  {
    let byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    return shown.map { byID[$0.id] ?? $0 }
  }

  /// The entry Return runs for a fresh list. With no query it is the most recent tab other than the
  /// current one, so Return goes back to where the user was. With no other tab it is the first other
  /// entry that can run. A query takes the first entry that can run.
  static func firstChoice(in entries: [PaletteEntry], emptyQuery: Bool) -> PaletteEntryID? {
    let enabled = entries.filter(\.isSelectable)

    guard emptyQuery else { return enabled.first?.id }

    let others = enabled.filter { !$0.isCurrent }

    return (others.first { $0.kind == .tab } ?? others.first ?? enabled.first)?.id
  }

  /// The fewest letters that offer a keyword. One letter would offer one on most queries.
  static let hintMinimumLength = 2

  static let hintSymbol = "line.3.horizontal.decrease.circle"

  static func entries(
    _ candidates: [PaletteCandidate], query: String, filter: PaletteFilter?,
    appletTypes: [PaletteAppletType]
  ) -> [PaletteEntry] {
    let typed = query.trimmingCharacters(in: .whitespaces).lowercased()

    for category in PaletteFilter.Category.allCases where typed.hasPrefix(category.keyword) {
      let rest = String(typed.dropFirst(category.keyword.count))
        .trimmingCharacters(in: .whitespaces)

      return suggestions(category, matching: rest, appletTypes: appletTypes)
    }

    var rows: [PaletteEntry] = []

    if typed.count >= hintMinimumLength, !typed.contains(":") {
      for category in PaletteFilter.Category.allCases where category.keyword.hasPrefix(typed) {
        rows.append(
          PaletteEntry(
            id: .filterKeyword(category), kind: .filterKeyword, title: category.keyword,
            symbolName: hintSymbol, detail: nil, isEnabled: true))
      }
    }

    let admitted = filter.map { filter in candidates.filter { filter.admits($0.entry) } }
    let ranked = PaletteRanking.rank(admitted ?? candidates, query: query)

    if let filter, ranked.isEmpty {
      rows.append(
        notice(filter.emptyNotice(queryIsEmpty: PaletteRanking.isEmpty(query))))
    }

    return rows + ranked
  }

  /// The values of a category whose name has a word that starts with `rest`, such as `data` or
  /// `viewer` for Data Viewer. An applet's type ID matches too.
  private static func suggestions(
    _ category: PaletteFilter.Category, matching rest: String,
    appletTypes: [PaletteAppletType]
  ) -> [PaletteEntry] {
    let values: [PaletteFilter]

    switch category {
    case .applet: values = appletTypes.map { .applet($0) }
    case .kind: values = [.tabs, .commands]
    }

    let matching = values.filter { value in
      if case .applet(let type) = value, type.typeID.hasPrefix(rest) { return true }

      return startsAWord(rest, in: value.name)
    }

    guard !matching.isEmpty else {
      let shown = PaletteText.neutralized(rest)

      return [notice("No \(category.rawValue) named \u{201C}\(shown)\u{201D}")]
    }

    return matching.map { value in
      PaletteEntry(
        id: .filter(value), kind: .filter, title: value.name, symbolName: value.symbolName,
        detail: nil, isEnabled: true)
    }
  }

  private static func startsAWord(_ prefix: String, in name: String) -> Bool {
    let lower = name.lowercased()

    return lower.hasPrefix(prefix)
      || lower.split(separator: " ").contains { $0.hasPrefix(prefix) }
  }

  private static func notice(_ text: String) -> PaletteEntry {
    PaletteEntry(id: .notice, kind: .notice, title: text, detail: nil, isEnabled: true)
  }
}
