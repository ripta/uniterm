import AppKit
import AppletKit
import Foundation
import OSLog

/// What a run leaves in its tabs, and what ends it.
///
/// A script can add a listener or a timer to a controller tab's document. When the run ends or its
/// grant is revoked, the tab passes to the user, and that code keeps running until the document
/// unloads. So every tab whose documents the run scripted is rebuilt: a fresh web view at the same
/// history, with no page code and no back-forward cache. A tab that holds unsent input or that
/// shows a post result is spared, with a marker and a "Rebuild Tab" action. A rebuild never resends
/// a form and never asks. A dialog on the page is the one thing it waits for.
///
/// `BrowserTab.rebuildAfterRun` says when a rebuild ends the old page's content process.
extension BrowserApplet {
  /// The tabs the run owned, and the pop-ups its scripted pages opened.
  private func tabs(endedBy caller: AppletCaller?) -> [BrowserTab] {
    var ids: Set<AppletTabID>

    if let caller {
      ids = Set(ownedTabs(of: caller))
      ids.formUnion(popupOwners.filter { $0.value == caller }.keys)
    } else {
      ids = Set(ownerTable.keys)
      ids.formUnion(popupOwners.keys)
    }

    return ids.compactMap { tabByID[$0] }.sorted { $0.entry.position < $1.entry.position }
  }

  /// A grant's run ended, or the pane's control moved on, so every grant's did. `caller` is nil for
  /// the second.
  ///
  /// The run's saves end first. Then the run's injections go, so a fresh document runs none of
  /// them, and its results and its record of workers end.
  ///
  /// Every ended tab gets its user agent, zoom, and media type back, since a tab that is spared or
  /// never scripted keeps its web view. Then each scripted tab is rebuilt or marked.
  ///
  /// The call returns the tabs it marked and did not rebuild, which a rebuild would have
  /// refreshed, so the caller can report them.
  @discardableResult
  func endRun(of caller: AppletCaller?) -> [BrowserTab] {
    let ended = tabs(endedBy: caller)

    if caller == nil { noteEndedHandles(of: ended) }

    endSaves(of: caller)

    for tab in ended { tab.scripts.removeInjections() }

    if let caller {
      forgetResults(ownedBy: caller)
      endWorkers(of: caller)
    } else {
      forgetResults(all: true)

      for owner in Set(tabOwners.values).union(popupOwners.values) { endWorkers(of: owner) }
    }

    for tab in ended {
      tab.resetPageSettings()
      tab.endDirectControl()
    }

    rawHub.endChangeOfControl()

    var marked: [BrowserTab] = []

    for tab in ended where tab.scriptedThisRun {
      popupOwners[tab.id] = nil

      if tab.hasUnsentInput || tab.showsPostResult {
        // A post result came from a scripted flow, so the page on screen counts as scripted. Its
        // marker then follows it, and returns with it from the back-forward cache.
        tab.noteScripted()
        sparedTabs.insert(tab.id)
        marked.append(tab)
      } else if dialogs.first(for: tab) != nil {
        rebuildWaiting.insert(tab.id)
        marked.append(tab)
      } else {
        rebuild(tab)
      }
    }

    for tab in ended { popupOwners[tab.id] = nil }

    return marked
  }

  /// Records the handles a change of control is about to end, each with the number the change took
  /// in its tab. A command that names one later is refused with the change named. A save belongs to
  /// the whole pane, so it carries the newest number of any tab. A tab the event hub gave no number
  /// has no run state a controller could name.
  ///
  /// Workers have no handle a command names, so none is recorded for them.
  private func noteEndedHandles(of ended: [BrowserTab]) {
    for tab in ended {
      guard let change = eventHub.change(of: tab.id) else { continue }

      for injection in tab.scripts.injections {
        endedHandles.record(
          EndedHandles.Key(kind: .injection, tab: tab.id, id: injection.id), change: change)
      }

      for rule in tab.controlRuleReferences {
        endedHandles.record(
          EndedHandles.Key(kind: .rule, tab: tab.id, id: rule), change: change)
      }

      for breakpoint in tab.breakpointReferences {
        endedHandles.record(
          EndedHandles.Key(kind: .breakpoint, tab: tab.id, id: breakpoint), change: change)
      }
    }

    for (handle, tab) in results.heldHandles {
      guard let change = eventHub.change(of: tab) else { continue }

      endedHandles.record(EndedHandles.Key(kind: .result, tab: tab, id: handle), change: change)
    }

    if let change = eventHub.latestChange {
      for handle in heldSaveHandles {
        endedHandles.record(EndedHandles.Key(kind: .save, tab: nil, id: handle), change: change)
      }
    }

    rawHub.noteChangeOfControl(eventHub.changesByTab)
  }

  /// Starts the removal of the registrations a run added. It never waits, and it is bounded, so a
  /// store that does not answer cannot outlive the pane. One that cannot finish is recorded.
  func endWorkers(of owner: AppletCaller) {
    workers.end(owner, data: serviceWorkerData, schedule: services.waitScheduler) {
      [weak self] outcome in
      self?.noteWorkerRemoval(outcome)
    }
  }

  private func noteWorkerRemoval(_ outcome: WorkerRemoval) {
    workerRemovals.append(outcome)

    if workerRemovals.count > 16 { workerRemovals.removeFirst() }

    if outcome == .timedOut {
      Logger(subsystem: "dev.uniterm.app", category: "browser")
        .error("a run's service worker removal did not finish in time, so it did not run")
    }
  }

  /// Rebuilds a tab now. A rebuild answers no question but an open dialog, which it waits for, so a
  /// download, an external-app, or a resend question open at run end is answered no by the rebuild
  /// itself, as recovery from a lost content process answers it. Which processes the rebuild ends
  /// is in `BrowserTab.rebuildAfterRun`.
  func rebuild(_ tab: BrowserTab) {
    sparedTabs.remove(tab.id)
    rebuildWaiting.remove(tab.id)

    tab.rebuildAfterRun()
    refresh(.changed(tab.id))
  }

  /// Whether the run-end marker shows on a tab: its run ended, the tab was spared or waits for a
  /// dialog, and the document on screen is one the run scripted.
  func showsRunEnded(_ tab: BrowserTab) -> Bool {
    (sparedTabs.contains(tab.id) || rebuildWaiting.contains(tab.id)) && tab.isScripted
  }

  // MARK: Marker action

  public func performMarkerAction(
    _ action: AppletMarkerAction, kind: AppletMarkerKind, on id: AppletTabID
  ) -> Bool {
    guard !closed, action == .rebuildTab, kind == .runEnded,
      let target = tabByID[id], showsRunEnded(target)
    else { return false }

    // The call returns at once. The question about unsent input waits for the user in a task, so
    // it never holds the menu or the palette that asked.
    Task { @MainActor [weak self, weak target] in
      guard let self, let target, !closed, holds(target),
        showsRunEnded(target)
      else { return }

      guard target.hasUnsentInput else { return rebuild(target) }

      guard !isQuestionUp, let host else { return }

      isQuestionUp = true
      defer { isQuestionUp = false }

      let request = AppletConfirmation(
        title: "Rebuild this tab?",
        detail:
          "\u{201C}\(Self.title(of: target))\u{201D} has text that was not sent. Rebuilding the "
          + "tab loses it.",
        confirmTitle: "Rebuild Tab", cancelTitle: "Keep Tab")

      guard await host.applet(self, confirm: request), !closed,
        holds(target), showsRunEnded(target)
      else { return }

      rebuild(target)
    }

    return true
  }
}
