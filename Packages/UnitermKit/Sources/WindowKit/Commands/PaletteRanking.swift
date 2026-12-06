import AppletKit
import Foundation
import PaneModel

/// What a palette entry stands for. Choosing it acts on this, never on a row or an index, so a
/// list that re-sorts under the keyboard still acts on the entry that was highlighted.
enum PaletteEntryID: Hashable, Sendable {
  case command(CommandID)
  case tab(pane: NodeID, tab: AppletTabID)

  /// Runs one command a controller declared. It holds the owner and the command's name, never a
  /// title, so a controller that ended is found gone when the row is chosen.
  case controllerCommand(owner: GroupOwner, name: String)

  /// Revokes one controller of a pane. It holds the owner, never the name, so two controllers of
  /// one name stay apart and a controller that ended is found gone.
  case revoke(pane: NodeID, owner: GroupOwner)

  /// Suspends or resumes one controller uniterm started. It holds the target and which of the two
  /// the row offered, so a controller that changed state since is found out when the row is chosen.
  case suspension(pane: NodeID, target: SuspendTarget, resuming: Bool)

  /// Goes to a tab a controller runs in, or a tab it can act on. The link holds the controller and
  /// the tab the offer was made on, so a controller that ended is found gone when chosen.
  case goTo(GoToLink)

  /// A hint that completes a filter's keyword, such as `applet:`.
  case filterKeyword(PaletteFilter.Category)

  /// A filter that becomes the field's chip when chosen.
  case filter(PaletteFilter)

  /// A line that says why a filtered list is empty.
  case notice
}

/// One row of the palette.
struct PaletteEntry: Equatable, Sendable {
  enum Kind: Sendable, Equatable {
    case command

    /// A command a controller declared. Its title is the controller's own text.
    case controller
    case tab
    case filterKeyword
    case filter
    case notice

    /// The word the row shows, so a program-set title can never pass for a command.
    var label: String {
      switch self {
      case .command: "Command"
      case .controller: "Controller"
      case .tab: "Tab"
      case .filterKeyword: "Tab to complete"
      case .filter, .notice: ""
      }
    }

    /// The word VoiceOver reads for the kind. Filter and notice rows show no kind word, but a
    /// value without one would read as ", enabled".
    var spokenLabel: String {
      switch self {
      case .filter: "Filter"
      case .notice: "Notice"
      case .command, .controller, .tab, .filterKeyword: label
      }
    }
  }

  var id: PaletteEntryID
  var kind: Kind
  var title: String

  /// The name of the applet type a tab or a command belongs to, such as "Browser". It comes from
  /// the type's declaration and never from the applet, so a program cannot set it. Several applet
  /// types declare a command with the same title, such as "Open…", and this tells their rows
  /// apart. Nil for uniterm's own commands, and for a type with no declaration.
  var appletName: String? = nil

  /// The SF Symbol the row shows before its title. Nil leaves the icon's place empty.
  var symbolName: String? = nil

  /// The type of the applet a tab or an applet's command belongs to, which an applet filter
  /// matches. Nil for uniterm's own rows.
  var appletTypeID: String? = nil

  /// The pane an applet command of another type will run in, as the window resolved it. The palette
  /// outlines it while the row is selected. Nil for every other row, and for a foreign row with no
  /// pane to show.
  var walkTarget: NodeID? = nil

  /// The walked pane's name from the layout, such as "Terminal 2 of 2". It never comes from a tab
  /// title or other program-set text, and the query never matches it.
  var targetName: String? = nil

  /// Why a foreign row cannot run, in uniterm's own words. The query never matches it.
  var reason: String? = nil

  /// Extra text the query also searches, such as a working directory. A match in the title
  /// outranks a match only here.
  var detail: String?

  /// A row for something that cannot run now still shows, dimmed, and Enter ignores it.
  var isEnabled: Bool

  /// True for the tab that was showing in the pane that had focus before the palette. With no
  /// query, Return skips it, since the user came to leave it.
  var isCurrent = false

  /// The word on the row's right: the applet's name for a tab or an applet's command, or the kind
  /// when there is none.
  var label: String { appletName ?? kind.label }

  /// The kind VoiceOver reads in the row's value, such as "Browser command" or "Browser tab". It
  /// is the kind alone where the row names no applet.
  var spokenLabel: String {
    guard let appletName else { return kind.spokenLabel }

    switch kind {
    case .command, .controller, .tab: return "\(appletName) \(kind.spokenLabel.lowercased())"
    case .filterKeyword, .filter, .notice: return kind.spokenLabel
    }
  }

  /// What VoiceOver reads after the row's label: its kind, the pane a foreign command runs in, why
  /// it cannot run, and whether it can.
  var spokenValue: String {
    var parts = [spokenLabel]

    if let targetName { parts.append("runs in \(targetName)") }
    if let reason { parts.append(reason) }

    parts.append(isEnabled ? "enabled" : "disabled")

    return parts.joined(separator: ", ")
  }

  /// Whether the highlight can rest on the row. A keyword hint shows but never takes it, so
  /// Return keeps running the best result while Tab completes the hint.
  var isSelectable: Bool {
    switch kind {
    case .command, .controller, .tab, .filter: isEnabled
    case .filterKeyword, .notice: false
    }
  }

  /// The symbol every command row shows.
  static let commandSymbol = "command"
}

/// An entry together with what ranking needs to know about it.
struct PaletteCandidate: Sendable {
  var entry: PaletteEntry

  /// 0 for the most recently used entry of its kind, nil for one with no recency.
  var recencyRank: Int?

  /// The entry's place in its natural order, such as tree order for tabs. It breaks ties among
  /// entries with no recency.
  var order: Int

  /// True for a command that the focused pane's own applet type declares. With no query, these
  /// come before the commands never run.
  var isFocusedApplet = false

  /// True for an applet command whose type differs from the pane the palette opened from. A query
  /// scores it lower than its match and recency would give it.
  var isForeign = false

  /// The edge distance from the origin pane to the row's walked pane. Zero for a row that is not
  /// foreign, and the largest value for a foreign row with no pane, or with the origin gone.
  var distance = 0
}

/// Orders the palette's entries for a query.
///
/// Match quality comes first. A match in the title outranks any match found only in the detail.
///
/// A foreign applet command loses more than the largest recency boost, so recency can never lift it
/// above the focused applet's own match. Among entries that match equally well, recency breaks the
/// tie, then the distance to the pane a foreign row runs in, then registration order, then title.
/// With no query, recently used entries come first, then the rest.
enum PaletteRanking {
  /// The title tier sits above the detail tier by more than any quality score can reach.
  static let titleTier = 100_000
  static let detailTier = 50_000

  /// The boost for the most recent entry, and how much each older rank loses.
  static let recencyBoost = 24
  static let recencyStep = 6

  /// What a foreign applet command loses. It is more than the largest recency boost.
  static let foreignPenalty = recencyBoost + 1

  /// A query of only spaces ranks and highlights as no query.
  static func isEmpty(_ query: String) -> Bool {
    query.trimmingCharacters(in: .whitespaces).isEmpty
  }

  static func rank(_ candidates: [PaletteCandidate], query: String) -> [PaletteEntry] {
    let trimmed = query.trimmingCharacters(in: .whitespaces)

    guard !isEmpty(query) else {
      return emptyQueryOrder(candidates)
    }

    var scored: [(candidate: PaletteCandidate, quality: Int, score: Int)] = []

    for candidate in candidates {
      let penalty = candidate.isForeign ? foreignPenalty : 0

      if let match = PaletteMatcher.match(query: trimmed, in: candidate.entry.title) {
        let quality = titleTier + match.score - penalty
        scored.append((candidate, quality, quality + boost(candidate)))
      } else if let detail = candidate.entry.detail,
        let match = PaletteMatcher.match(query: trimmed, in: detail)
      {
        let quality = detailTier + match.score - penalty
        scored.append((candidate, quality, quality + boost(candidate)))
      }
    }

    // One total key: the match quality with the foreign penalty, then the same with recency, then
    // the natural order with distance. Every term is a plain integer or a total order, so the sort
    // stays a strict weak ordering when a uniterm row ties a foreign one.
    return scored.sorted { lhs, rhs in
      if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }

      if lhs.score != rhs.score { return lhs.score > rhs.score }

      return naturalOrder(lhs.candidate, rhs.candidate, byDistance: true)
    }.map(\.candidate.entry)
  }

  private static func boost(_ candidate: PaletteCandidate) -> Int {
    guard let rank = candidate.recencyRank else { return 0 }

    return max(0, recencyBoost - rank * recencyStep)
  }

  /// Tabs focused before, newest first. Then commands run before, newest first. Then the tabs never
  /// focused in tree order, and the commands never run in registration order.
  private static func emptyQueryOrder(_ candidates: [PaletteCandidate]) -> [PaletteEntry] {
    candidates.sorted { lhs, rhs in
      let left = emptyQueryGroup(lhs)
      let right = emptyQueryGroup(rhs)

      if left != right { return left < right }

      if lhs.isFocusedApplet != rhs.isFocusedApplet { return lhs.isFocusedApplet }

      return naturalOrder(lhs, rhs, byDistance: false)
    }.map(\.entry)
  }

  private static func emptyQueryGroup(_ candidate: PaletteCandidate) -> Int {
    switch (candidate.entry.kind, candidate.recencyRank != nil) {
    case (.tab, true): 0
    case (.command, true): 1
    case (.tab, false): 2
    case (.command, false), (.controller, _): 3
    case (.filterKeyword, _), (.filter, _), (.notice, _): 4
    }
  }

  /// Recent entries first, newest first. Then the rest in their natural order, with titles
  /// breaking a tie. A query also puts the nearer walked pane first, ahead of registration order.
  private static func naturalOrder(
    _ lhs: PaletteCandidate, _ rhs: PaletteCandidate, byDistance: Bool
  ) -> Bool {
    switch (lhs.recencyRank, rhs.recencyRank) {
    case (let left?, let right?) where left != right:
      return left < right

    case (_?, nil):
      return true

    case (nil, _?):
      return false

    default:
      if byDistance, lhs.distance != rhs.distance { return lhs.distance < rhs.distance }

      if lhs.order != rhs.order { return lhs.order < rhs.order }

      return lhs.entry.title.localizedCaseInsensitiveCompare(rhs.entry.title) == .orderedAscending
    }
  }
}

/// How a key binding behaves while the palette shows. The rules are pure so a test reads them
/// without a window.
enum PaletteDispatch: Equatable {
  /// The palette is not showing, so the binding runs as it always does.
  case run

  /// The palette hides and the binding runs nothing.
  case dismissOnly

  /// The palette hides and the binding runs on the pane that had focus before the palette.
  case dismissThenRun

  /// The palette's own toggle and Cmd-W only dismiss. Any other binding dismisses and then runs.
  /// Text-editing chords are not commands, so they never reach this decision.
  static func rule(for id: CommandID, paletteShown: Bool) -> PaletteDispatch {
    guard paletteShown else { return .run }

    switch id {
    case .showCommandPalette, .close: return .dismissOnly
    default: return .dismissThenRun
    }
  }
}
