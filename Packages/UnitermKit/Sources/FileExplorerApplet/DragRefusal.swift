import AppKit
import AppletKit
import LookupPool
import StatusKit

/// Why a drag was refused. A drag goes whole or not at all, so nothing of a refused one travels.
///
/// The status line and the popover beside the pressed row word it from here, so both read the same.
struct DragRefusal: Equatable {
  static let title = "Nothing was dragged"

  /// The most names listed. The rest are counted.
  static let namesListed = 5

  /// The most bytes of one listed name.
  static let nameBytes = 80

  enum Cause: Equatable {
    case tooMany
    case unknownPath(folder: String)
    /// `what` is the folder or the first row that did not answer, and `others` counts the further
    /// rows that did not.
    case noAnswer(what: String, others: Int)

    case noPlace

    /// `what` is the folder or the row that could not be looked at.
    case notChecked(LookupUnchecked, what: String)

    /// Some names are repaired for display. A repaired name could be another file's.
    case names
  }

  let cause: Cause

  /// The rows the drag would have carried.
  let dragged: [FolderEntry]

  /// Those of them that the refusal names.
  private var named: [FolderEntry] {
    cause == .names ? dragged.filter { !$0.hasExactName } : []
  }

  /// The row keys of the entries Deselect Them takes out of the pick. None when none of the drag
  /// would be left, so there is nothing to offer.
  var deselects: Set<[UInt8]> {
    named.count < dragged.count ? Set(named.map(\.rowKey)) : []
  }

  var listedNames: [String] {
    named.prefix(Self.namesListed).map { StatusText.bounded($0.name, maximumBytes: Self.nameBytes) }
  }

  /// The count of the named entries that `listedNames` leaves out.
  var unlisted: Int { max(0, named.count - Self.namesListed) }

  /// The reason, as it follows "Nothing was dragged, since".
  private var reason: String {
    switch cause {
    case .tooMany:
      return
        "a drag carries at most \(ExplorerTab.dragLimit) items, and this one had \(dragged.count)"

    case .unknownPath(let folder):
      return "the real path of \(folder) is not known"

    case .noAnswer(let what, 0):
      return "\(what) has not answered in time"

    case .noAnswer(let what, let others):
      let noun = others == 1 ? "item" : "items"

      return "\(what) and \(others.formatted()) other \(noun) have not answered in time"

    case .noPlace:
      return "earlier drags still wait for files that do not answer"

    case .notChecked(let reason, let what):
      // As a pane words it, so one failure reads the same in both places.
      return "\(what) could not be checked. \(reason.message)"

    case .names:
      guard dragged.count > 1 else { return "the name has invalid characters" }

      let noun = dragged.contains(where: \.isFolder) ? "items" : "files"
      let has = named.count == 1 ? "has a name" : "have names"

      return "\(named.count.formatted()) of \(dragged.count.formatted()) \(noun) "
        + "\(has) with invalid characters"
    }
  }

  /// True when the reason is in words of its own, which are whole sentences already.
  private var isWorded: Bool {
    switch cause {
    case .notChecked: true
    default: false
    }
  }

  /// The reason as a sentence of its own. A name keeps its own case.
  var sentence: String {
    if isWorded { return reason }

    switch cause {
    case .noAnswer: return "\(reason)."
    default: return "\(reason.prefix(1).uppercased())\(reason.dropFirst())."
    }
  }

  var statusText: String {
    switch cause {
    case .tooMany:
      return "\(Self.title). \(sentence.dropLast())"

    case .names:
      let more = unlisted > 0 ? ", and \(unlisted.formatted()) more" : ""

      return "\(Self.title), since \(reason): \(listedNames.joined(separator: ", "))\(more)"

    default:
      return isWorded ? "\(Self.title). \(sentence)" : "\(Self.title), since \(reason)"
    }
  }
}
