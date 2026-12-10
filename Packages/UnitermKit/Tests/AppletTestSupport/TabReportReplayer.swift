import AppletKit
import Foundation

/// Shows that an applet's tab reports describe its published tabs.
///
/// The replayer keeps its own copy of the list, as a host that reads only what reports name would.
/// It applies each report to the copy the way a host does: removes by ID, then inserts read by
/// position, then changes read by ID. After a report it compares the copy with the published list,
/// titles, details, markers, order, and selection included. A report that missed a tab leaves the
/// copy stale, and the comparison says which tab differs.
///
/// A test also compares after a step that sent no report. A change the applet made and never
/// reported shows there. The selection is held to the same rule. A report that does not say the
/// selection moved must leave it where the copy has it.
///
/// What it cannot prove is that the reports were sent at the right moments, or that a report names
/// no more than it needs. The window's own tests cover the cost.
@MainActor
public final class TabReportReplayer {
  public private(set) var tabs: [AppletTab]
  public private(set) var selected: AppletTabID

  /// Starts from the list as it is now.
  public init(_ list: AppletTabList) {
    let snapshot = list.snapshot()

    tabs = snapshot.all
    selected = snapshot.selected
  }

  /// Starts a replayer from `applet`'s list and wires `host` so every tab report the host hears is
  /// replayed against it. `onChange` sees each report first. `onProblem` gets what disagrees.
  @discardableResult
  public static func attach(
    to host: RecordingHost, for applet: any Applet, onChange: ((AppletTabChange) -> Void)? = nil,
    onProblem: @escaping (String) -> Void
  ) -> TabReportReplayer {
    let replayer = TabReportReplayer(applet.publishedTabs)

    host.onTabChange = { reporting, change in
      onChange?(change)

      if let problem = replayer.replay(change, from: reporting.publishedTabs) {
        onProblem(problem)
      }
    }

    return replayer
  }

  /// Applies `change` to the copy, reading the named tabs from `list`. Returns what disagrees with
  /// the published list afterward, or nil when the copy matches.
  public func replay(_ change: AppletTabChange, from list: AppletTabList) -> String? {
    var problems: [String] = []

    if change.isWholeList {
      tabs = list.all
      selected = list.selected
    } else {
      tabs.removeAll { change.removed.contains($0.id) }

      for range in change.inserted {
        for position in range {
          guard let tab = list[position] else {
            problems.append("an insert names position \(position), which the list does not hold")
            continue
          }

          guard position <= tabs.count else {
            problems.append("an insert at \(position) leaves a gap after \(tabs.count) tabs")
            continue
          }

          tabs.insert(tab, at: position)
        }
      }

      for id in change.changed {
        guard let index = tabs.firstIndex(where: { $0.id == id }), let tab = list.tab(for: id)
        else {
          problems.append("a change names \(id), which the copy or the list does not hold")
          continue
        }

        tabs[index] = tab
      }

      if change.selectionMoved { selected = list.selected }
    }

    if let mismatch = mismatch(against: list) { problems.append(mismatch) }

    return problems.isEmpty ? nil : problems.joined(separator: "; ")
  }

  /// What differs between the copy and the published list, or nil when they match.
  public func mismatch(against list: AppletTabList) -> String? {
    let snapshot = list.snapshot()

    guard tabs == snapshot.all else {
      return "the copy holds \(describe(tabs)) and the list holds \(describe(snapshot.all))"
    }

    guard selected == snapshot.selected else {
      return "the copy selects \(selected) and the list selects \(snapshot.selected)"
    }

    return nil
  }

  private func describe(_ tabs: [AppletTab]) -> String {
    let shown = tabs.prefix(8).map { "\($0.id) \"\($0.title)\" \($0.details)" }.joined(
      separator: ", ")

    return tabs.count > 8 ? "\(tabs.count) tabs [\(shown), ...]" : "\(tabs.count) tabs [\(shown)]"
  }
}
