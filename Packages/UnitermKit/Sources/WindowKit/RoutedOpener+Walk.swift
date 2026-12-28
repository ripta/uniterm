import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel
import SourceAccess

/// One applet's share of an open, in the order its files came.
struct WalkGroup {
  let appletTypeID: String
  var files: [WalkItem]
}

/// One file of a walk. `type` is the file's system type, which a preparation reads. `prepared` is
/// what the applet's preparation read, set once its question is answered.
struct WalkItem {
  let source: SourceFile
  var file: URL { source.url }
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
  ///
  /// Every file is looked at once, and the ones that answer in time open together. One that takes
  /// longer waits in the window's banner and opens when it answers, on its own walk, so it holds
  /// back no other. The confirmation counts it, and it is not asked about again.
  @discardableResult
  public func openNearest(
    _ files: [URL], from anchor: RouteAnchor?, again: Bool = false
  ) async -> RoutedOpenReport {
    await openNearest(files, from: anchor, again: again, repeating: nil)
  }

  /// Opens a path a pane showed as text, as `openNearest` opens a file, but only when the path still
  /// names the file or folder itself. It returns once the file has opened or been given up. The
  /// end of what showed the path withdraws a look that still waits.
  public func openShown(_ shown: ShownPath, from anchor: RouteAnchor?) async {
    let file = URL(fileURLWithPath: shown.path, isDirectory: false)
    let report = await openNearest(
      [file], from: anchor, again: false, repeating: nil, shown: shown)

    await report.waiting?.value
  }

  private func openNearest(
    _ files: [URL], from anchor: RouteAnchor?, again: Bool, repeating: OpenRequest?,
    shown: ShownPath? = nil
  ) async -> RoutedOpenReport {
    guard shown?.lifetime.hasEnded != true else { return RoutedOpenReport() }

    var report = RoutedOpenReport()
    let request = repeating ?? OpenRequest(isBatch: false)
    let context = context(for: anchor, request: request)
    context.shown = shown
    context.retry = RetryGroup(order: files) { [weak self] failed in
      Task {
        _ = await self?.openNearest(
          failed, from: anchor, again: true, repeating: request, shown: shown)
      }
    }
    let pending = looks(at: files, again: again, shown: shown != nil)
    let ending = shown?.lifetime.onEnd {
      for look in pending { look.task.cancel() }
    }

    await settle(pending)

    shown?.lifetime.removeHandler(ending)

    guard shown?.lifetime.hasEnded != true else { return report }

    let early = pending.filter { $0.result != nil }
    let held = hold(pending.filter { $0.result == nil }, for: context)
    // Only a file that waits has anything to drop when the pane that showed its path ends.
    let dropping =
      held.isEmpty
      ? nil : shown?.lifetime.onEnd { [weak self] in self?.drop(held, for: context) }
    let groups = await groups(of: early, context: context, report: &report)
    let opening = groups.reduce(0) { $0 + $1.files.count } + held.count
    let batch = request.isBatch || opening + context.unchecked.count > 1
    request.isBatch = batch
    showUnchecked(for: context)

    if opening > Self.confirmationThreshold, !request.isApproved {
      let origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)
      let window = origin?.controller.window
      let question = Self.batchQuestion(
        count: opening, plan: plan(groups, from: origin), waiting: held.count)

      let untouched = isUntouched(context)
      let agreed = await confirmBatch(question, window)
      answered(context, wasUntouched: untouched)

      guard agreed else {
        drop(held, for: context)
        shown?.lifetime.removeHandler(dropping ?? nil)

        let live = OpenWalk.origin(for: anchor, in: windows, caller: .user)
        summarize(report.failures, total: files.count, anchor: live)

        return report
      }

      request.isApproved = true
      await Self.waitForSheetToDetach(from: window, sleeper: sheetSleeper)
    }

    let ready = await prepared(
      groups, over: anchor, report: &report, context: context,
      gate: gates(for: context, batch: batch),
      late: landingRead(batch: batch, total: files.count, context: context))
    var origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)

    if !ready.isEmpty {
      var placed = report
      var adds: [Task<Void, Never>] = []

      await placeInTurn(context) { [self] in
        origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)

        // A late file of this open may have its pane by now, and it keeps the keyboard.
        adds = land(
          ready, from: origin, batch: batch, context: context,
          focus: !context.landed && mayFocusAtOnce(context), report: &placed)
        context.landed = context.landed || !placed.opened.isEmpty
      }

      report = placed

      for add in adds { await add.value }
    }

    summarize(report.failures, total: files.count, anchor: origin)

    let looks = follow(held, for: context) { [weak self] item in
      await self?.openNearestLate(item, batch: batch, total: files.count, context: context)
    }
    let waiting = waiting(for: context, after: looks)

    report.waiting = waiting.map { waiting in
      Task { @MainActor in
        await waiting.value

        shown?.lifetime.removeHandler(dropping ?? nil)
      }
    }

    return report
  }

  /// Opens one of the user's files that waited.
  private func openNearestLate(
    _ item: PendingLook, batch: Bool, total: Int, context: OpenContext
  ) async {
    var report = RoutedOpenReport()
    let groups = await groups(of: [item], context: context, report: &report)
    showUnchecked(for: context)

    let ready = await prepared(
      groups, over: lateAnchor(context), report: &report, context: context,
      gate: gates(for: context, batch: batch),
      late: landingRead(batch: batch, total: total, context: context))

    // A window closed on a question leaves the file to the window that was key last.
    var origin = lateAnchor(context) ?? windows.launchAnchor()

    if !ready.isEmpty {
      var placed = report
      var adds: [Task<Void, Never>] = []

      await placeInTurn(context) { [self] in
        origin = lateAnchor(context) ?? windows.launchAnchor()
        adds = land(
          ready, from: origin, batch: batch, context: context, focus: mayFocus(context),
          report: &placed)
        context.landed = context.landed || !placed.opened.isEmpty
      }

      report = placed

      for add in adds { await add.value }
    }

    summarizeLate(report.failures, total: total, anchor: origin, for: context)
    discardRefused(report, for: context)
  }

  /// Places a file of the user's open whose read took long enough to wait in the banner. Returns the
  /// tabs still being added.
  func landingRead(
    batch: Bool, total: Int, context: OpenContext
  ) -> @MainActor (WalkGroup, inout RoutedOpenReport) -> [Task<Void, Never>] {
    { [weak self] group, report in
      guard let self else { return [] }

      let origin = lateAnchor(context) ?? windows.launchAnchor()
      var adds: [Task<Void, Never>] = []

      if !group.files.isEmpty {
        adds = land(
          [group], from: origin, batch: batch, context: context, focus: mayFocus(context),
          report: &report)
        context.landed = context.landed || !report.opened.isEmpty
      }

      summarizeLate(report.failures, total: total, anchor: origin, for: context)

      return adds
    }
  }

  /// How the questions of one of the user's opens are asked.
  func gates(
    for context: OpenContext, batch: Bool
  ) -> (String, WalkItem) -> QuestionGate {
    { typeID, item in
      QuestionGate(context: context) { [weak self] source in
        self?.offerQuestion(about: item.file, source, typeID: typeID, for: context) { prepared in
          await self?.openAsked(
            item, typeID: typeID, prepared: prepared, batch: batch, context: context)
        }
      }
    }
  }

  /// Places one of the user's files whose question they asked for from the banner.
  private func openAsked(
    _ item: WalkItem, typeID: String, prepared: PreparedSource, batch: Bool, context: OpenContext
  ) async {
    var item = item
    item.prepared = prepared

    var report = RoutedOpenReport()
    let origin = lateAnchor(context) ?? windows.launchAnchor()

    await deliver(
      [WalkGroup(appletTypeID: typeID, files: [item])], from: origin, batch: batch,
      context: context, report: &report)
    summarize(report.failures, total: 1, anchor: origin)
  }

  /// The batch confirmation. It says how many files open as tabs in panes already open, and how
  /// many new panes the rest make.
  static func batchQuestion(count: Int, plan: WalkPlan, waiting: Int = 0) -> CloseConfirmation {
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

    if waiting == 1 {
      sentences.append("1 more is still being checked.")
    } else if waiting > 1 {
      sentences.append("\(waiting) more are still being checked.")
    }

    return CloseConfirmation(
      title: "Open \(count) files?", detail: sentences.joined(separator: " "),
      confirmTitle: "Open", cancelTitle: "Cancel")
  }

  /// Resolves the applet of every file that has answered, asks the chooser once for each type
  /// several applets claim equally, and groups the files by applet. A refused file becomes a
  /// failure, and so does one that could not be checked, which the banner also offers to try
  /// again. A type whose chooser the user cancelled opens none of its files.
  private func groups(
    of looks: [PendingLook], context: OpenContext, report: inout RoutedOpenReport
  ) async -> [WalkGroup] {
    var groups: [WalkGroup] = []

    func add(_ source: SourceFile, _ start: String, _ type: String, to typeID: String) {
      let item = WalkItem(source: source, startDirectory: start, type: type)

      if let index = groups.firstIndex(where: { $0.appletTypeID == typeID }) {
        groups[index].files.append(item)
      } else {
        groups.append(WalkGroup(appletTypeID: typeID, files: [item]))
      }
    }

    let router = fileRouter()

    for item in looks {
      let file = item.file
      let decision: RouteDecision
      var source = SourceFile(file)

      let answer = item.handOver()

      // The pane that showed the path judges it once more, now that the path was checked. It says
      // why itself when it stops the open.
      if case .found = answer, let shown = context.shown,
        shown.lifetime.hasEnded || !shown.admit()
      {
        continue
      }

      switch answer {
      case nil:
        continue

      case .refused(let refusal):
        decision = .refused(file: file, refusal)

      case .unchecked(let reason):
        report.failures.append(couldNotCheck(file, reason: reason, for: context))
        continue

      case .found(let facts):
        source = self.source(for: file, facts: facts, shown: context.shown != nil)
        decision = router.decide(file, facts: facts)
      }

      switch decision {
      case .refused(let file, let refusal):
        report.failures.append(refusal.message(for: file))

      case .open(let file, let typeID, let start, let type):
        add(source, start, type, to: typeID)

      case .choose(let file, let candidates, let start, let type):
        guard let chooser else {
          report.failures.append(Self.ambiguity(of: file, type: type, candidates: candidates))
          continue
        }

        let picked: String?

        if let earlier = context.picks[type] {
          picked = earlier
        } else {
          let untouched = isUntouched(context)
          picked = await chooser(RouteChoice(file: file, type: type, candidates: candidates))
          answered(context, wasUntouched: untouched)
          context.picks[type] = .some(picked)
        }

        if let picked { add(source, start, type, to: picked) }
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
    _ groups: [WalkGroup], from origin: RouteAnchor?, batch: Bool, context: OpenContext? = nil,
    focus: Bool = true, report: inout RoutedOpenReport
  ) async {
    let adds = land(
      groups, from: origin, batch: batch, context: context, focus: focus, report: &report)

    for add in adds { await add.value }
  }

  /// Gives each group its panes at once, and returns the tabs still being added to a pane that was
  /// there.
  func land(
    _ groups: [WalkGroup], from origin: RouteAnchor?, batch: Bool, context: OpenContext?,
    focus: Bool, report: inout RoutedOpenReport
  ) -> [Task<Void, Never>] {
    var adds: [Task<Void, Never>] = []
    var overflow = context?.request.overflow.flatMap { windows.holds($0) ? $0 : nil }

    for group in groups {
      if let origin, let pane = tabbedDestination(of: group, from: origin),
        let added = origin.controller.addRoutedTabs(
          group.files, to: pane, focus: focus)
      {
        adds += added

        for item in group.files {
          report.opened.append(
            RoutedPane(file: item.file, controller: origin.controller, pane: pane))
        }

        continue
      }

      openInNewPanes(
        group, origin: origin, batch: batch, focus: focus, overflow: &overflow, adds: &adds,
        report: &report)
    }

    context?.request.overflow = overflow

    for pane in report.opened { releaseHolding(pane.controller) }

    return adds
  }

  /// Opens a group with no capable pane. The first file that its applet opens makes the new pane,
  /// and the rest join it as tabs when the applet holds a tab for each file. Otherwise each file
  /// makes a pane of its own.
  private func openInNewPanes(
    _ group: WalkGroup, origin: RouteAnchor?, batch: Bool, focus: Bool,
    overflow: inout MainWindowController?, adds: inout [Task<Void, Never>],
    report: inout RoutedOpenReport
  ) {
    var holder: (applet: any TabAdding, placed: RoutedPane)?

    for item in group.files {
      if let holder {
        adds.append(
          holder.applet.addTab(chosen: item.source, startDirectory: item.startDirectory))
        report.opened.append(
          RoutedPane(
            file: item.file, controller: holder.placed.controller, pane: holder.placed.pane))
        continue
      }

      var ready: [Ready] = []
      make(
        item.source, typeID: group.appletTypeID, startDirectory: item.startDirectory,
        prepared: item.prepared, into: &ready, report: &report)

      guard let made = ready.first,
        let placed = placeNewPane(
          made, origin: origin, batch: batch, focus: focus, overflow: &overflow, report: &report)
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
    _ item: Ready, origin: RouteAnchor?, batch: Bool, focus: Bool,
    overflow: inout MainWindowController?, report: inout RoutedOpenReport
  ) -> RoutedPane? {
    if let origin {
      let placed =
        batch
        ? placeInLargest(item, in: origin.controller, focus: focus)
        : placeBeside(item, anchor: origin, focus: focus)

      if let placed { return placed }
    }

    if let overflow, let placed = placeInLargest(item, in: overflow, focus: focus) {
      return placed
    }

    do {
      let controller = try openWindow(routing: item.applet, for: item.file, focus: focus)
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
