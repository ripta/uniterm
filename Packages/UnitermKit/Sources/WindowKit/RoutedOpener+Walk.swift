import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel

/// One applet's share of an open, in the order its files came.
struct WalkGroup {
  let appletTypeID: String
  var files: [WalkItem]
}

/// One file of a walk. `type` is the file's system type, which a preparation reads. `prepared` is
/// what the applet's preparation read, set once its question is answered.
struct WalkItem {
  let file: URL
  let startDirectory: String
  let type: String
  var prepared: PreparedSource? = nil
}

/// What a batch does, counted before anything opens, so its question can name it.
struct WalkPlan: Equatable {
  /// Files that open as tabs in panes the window already holds.
  var tabs = 0

  /// Files that open in new panes.
  var newPaneFiles = 0

  /// The new panes those files make. A group of an applet that holds tabs makes one, and any other
  /// group makes one for each file.
  var newPanes = 0

  var isEmpty: Bool { tabs == 0 && newPaneFiles == 0 }
}

extension RoutedOpener {
  /// Opens the user's files where the walk sends them. Finder, the Dock, File > Open, and a click
  /// on a path in a terminal come here, so the batch works like a drop.
  ///
  /// The files are grouped by the applet each resolves to, in the order they came. Each group walks
  /// once from the origin, and the nearest pane of its applet adds a tab for each of its files, in
  /// order, so the last one ends selected. A group with no such pane opens in one new pane that
  /// holds its files as tabs. A single file's new pane goes beside the origin, and a batch's splits
  /// the largest pane. An applet that takes no file in place, such as the terminal for a folder,
  /// opens one new pane for each file. A pane that finds no room goes to a new window, and later
  /// panes of the batch follow it there.
  ///
  /// Every question comes first: one chooser for each type several applets claim equally, then the
  /// confirmation when more files would open than the threshold, then each prepared file's own
  /// question in order. The confirmation counts only the files that would open, and names the tabs
  /// and the new panes they make. Nothing opens before the questions close. The origin is checked
  /// again after the last of them, so a pane that closed meanwhile sends the open to the focused
  /// pane of the window that was key last.
  ///
  /// A file the router refused is posted whether or not the user confirms, since the refusal does
  /// not depend on the answer.
  @discardableResult
  public func openNearest(_ files: [URL], from anchor: RouteAnchor?) async -> RoutedOpenReport {
    var report = RoutedOpenReport()

    let groups = await groups(of: files, report: &report)
    let opening = groups.reduce(0) { $0 + $1.files.count }

    if opening > Self.confirmationThreshold {
      let origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)
      let window = origin?.controller.window
      let question = Self.batchQuestion(count: opening, plan: plan(groups, from: origin))

      guard await confirmBatch(question, window) else {
        let live = OpenWalk.origin(for: anchor, in: windows, caller: .user)
        summarize(report.failures, total: files.count, anchor: live)

        return report
      }

      await Self.waitForSheetToDetach(from: window, sleeper: sheetSleeper)
    }

    let ready = await prepared(groups, over: anchor, report: &report)
    let origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)

    await deliver(ready, from: origin, batch: opening > 1, report: &report)
    summarize(report.failures, total: files.count, anchor: origin)

    return report
  }

  /// The batch confirmation. It says how many files open as tabs in panes already open, and how
  /// many new panes the rest make.
  static func batchQuestion(count: Int, plan: WalkPlan) -> CloseConfirmation {
    var sentences: [String] = []

    if plan.tabs == 1 {
      sentences.append("1 opens as a tab in a pane already in this window.")
    } else if plan.tabs > 1 {
      sentences.append("\(plan.tabs) open as tabs in panes already in this window.")
    }

    if plan.newPaneFiles > 0 {
      let verb = plan.newPaneFiles == 1 ? "opens" : "open"
      let panes = plan.newPanes == 1 ? "a new pane" : "\(plan.newPanes) new panes"
      sentences.append("\(plan.newPaneFiles) \(verb) in \(panes).")
    }

    return CloseConfirmation(
      title: "Open \(count) files?", detail: sentences.joined(separator: " "),
      confirmTitle: "Open", cancelTitle: "Cancel")
  }

  /// Resolves every file's applet, asks the chooser once for each type several applets claim
  /// equally, and groups the files by applet. A refused file becomes a failure. A type whose
  /// chooser the user cancelled opens none of its files.
  func groups(of files: [URL], report: inout RoutedOpenReport) async -> [WalkGroup] {
    var picks: [String: String?] = [:]
    var groups: [WalkGroup] = []

    func add(_ file: URL, _ start: String, _ type: String, to typeID: String) {
      let item = WalkItem(file: file, startDirectory: start, type: type)

      if let index = groups.firstIndex(where: { $0.appletTypeID == typeID }) {
        groups[index].files.append(item)
      } else {
        groups.append(WalkGroup(appletTypeID: typeID, files: [item]))
      }
    }

    for decision in await fileRouter().decisions(for: files) {
      switch decision {
      case .refused(let file, let refusal):
        report.failures.append(refusal.message(for: file))

      case .open(let file, let typeID, let start, let type):
        add(file, start, type, to: typeID)

      case .choose(let file, let candidates, let start, let type):
        guard let chooser else {
          report.failures.append(Self.ambiguity(of: file, type: type, candidates: candidates))
          continue
        }

        let picked: String?

        if let earlier = picks[type] {
          picked = earlier
        } else {
          picked = await chooser(RouteChoice(file: file, type: type, candidates: candidates))
          picks[type] = .some(picked)
        }

        if let picked { add(file, start, type, to: picked) }
      }
    }

    return groups
  }

  /// The pane in the origin's window that adds a tab for each of a group's files, or nil when the
  /// group needs a new pane.
  func tabbedDestination(of group: WalkGroup, from origin: RouteAnchor?) -> NodeID? {
    guard let origin,
      let pane = OpenWalk.destination(
        appletTypeID: group.appletTypeID, kind: .file, from: origin, caller: .user),
      origin.controller.paneArea.applet(for: pane) is any TabAdding
    else { return nil }

    return pane
  }

  func plan(_ groups: [WalkGroup], from origin: RouteAnchor?) -> WalkPlan {
    var plan = WalkPlan()

    for group in groups {
      if tabbedDestination(of: group, from: origin) != nil {
        plan.tabs += group.files.count
      } else {
        plan.newPaneFiles += group.files.count
        plan.newPanes += tabbedTypes.contains(group.appletTypeID) ? 1 : group.files.count
      }
    }

    return plan
  }

  /// Opens each group where the walk sends it, and returns once every tab is in its pane's list.
  func deliver(
    _ groups: [WalkGroup], from origin: RouteAnchor?, batch: Bool, report: inout RoutedOpenReport
  ) async {
    var adds: [Task<Void, Never>] = []
    var overflow: MainWindowController?

    for group in groups {
      if let origin, let pane = tabbedDestination(of: group, from: origin),
        let added = origin.controller.addRoutedTabs(group.files.map(\.file), to: pane)
      {
        adds += added

        for item in group.files {
          report.opened.append(
            RoutedPane(file: item.file, controller: origin.controller, pane: pane))
        }

        continue
      }

      openInNewPanes(
        group, origin: origin, batch: batch, overflow: &overflow, adds: &adds, report: &report)
    }

    for add in adds { await add.value }
  }

  /// Opens a group with no capable pane. The first file that its applet opens makes the new pane,
  /// and the rest join it as tabs when the applet holds a tab for each file. Otherwise each file
  /// makes a pane of its own.
  private func openInNewPanes(
    _ group: WalkGroup, origin: RouteAnchor?, batch: Bool,
    overflow: inout MainWindowController?, adds: inout [Task<Void, Never>],
    report: inout RoutedOpenReport
  ) {
    var holder: (applet: any TabAdding, placed: RoutedPane)?

    for item in group.files {
      if let holder {
        adds.append(holder.applet.addTab(chosen: item.file))
        report.opened.append(
          RoutedPane(
            file: item.file, controller: holder.placed.controller, pane: holder.placed.pane))
        continue
      }

      var ready: [Ready] = []
      make(
        item.file, typeID: group.appletTypeID, startDirectory: item.startDirectory,
        prepared: item.prepared, into: &ready, report: &report)

      guard let made = ready.first,
        let placed = placeNewPane(
          made, origin: origin, batch: batch, overflow: &overflow, report: &report)
      else { continue }

      report.opened.append(placed)

      if tabbedTypes.contains(group.appletTypeID), let adding = made.applet as? any TabAdding {
        holder = (adding, placed)
      }
    }
  }

  /// Places a new pane in the origin's window, or in the window an earlier pane of the batch
  /// overflowed to, or else in a new window.
  private func placeNewPane(
    _ item: Ready, origin: RouteAnchor?, batch: Bool, overflow: inout MainWindowController?,
    report: inout RoutedOpenReport
  ) -> RoutedPane? {
    if let origin {
      let placed =
        batch ? placeInLargest(item, in: origin.controller) : placeBeside(item, anchor: origin)

      if let placed { return placed }
    }

    if let overflow, let placed = placeInLargest(item, in: overflow) { return placed }

    do {
      let controller = try windows.open(routing: item.applet)
      overflow = controller

      guard let pane = controller.paneIDs.first else { return nil }

      return RoutedPane(file: item.file, controller: controller, pane: pane)
    } catch {
      item.applet.close()
      report.failures.append(
        "\u{201C}\(item.file.lastPathComponent)\u{201D} could not be opened: "
          + error.localizedDescription)
      return nil
    }
  }
}
