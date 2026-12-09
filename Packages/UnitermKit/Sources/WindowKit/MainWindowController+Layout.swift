import AppKit
import AppletKit
import DirectoryResolution
import PaneModel
import ScriptHost
import StatusKit

/// Fresh applets and their control modes before a presenter window is shown.
@MainActor
public struct PreparedWindowPanes {
  let tree: PaneTree
  let applets: [NodeID: any Applet]
  let requests: [LayoutRequest.NewPane]
  let owner: GroupOwner

  var focus: NodeID { tree.paneIDs[tree.paneIDs.count - 1] }
}

/// A layout's new applets, built and not yet placed or started, with what the layout asked for.
/// Whoever stages one either publishes it or discards it, so no staged applet is left open.
@MainActor
final class StagedLayout {
  let request: LayoutRequest
  let anchor: NodeID
  let owner: GroupOwner

  /// One applet per slot, in slot order.
  var applets: [any Applet] = []

  var published = false

  init(request: LayoutRequest, anchor: NodeID, owner: GroupOwner) {
    self.request = request
    self.anchor = anchor
    self.owner = owner
  }

  /// Closes every applet a layout that will not publish built. Nothing it built has started.
  func discard() {
    guard !published else { return }

    for applet in applets { applet.close() }

    applets = []
  }
}

// MARK: Layout requests

extension MainWindowController {
  /// True when every pane of a window opened with prepared panes keeps its minimum size in the pane
  /// area the window has. A layout into an existing window must fit, and so must one for a new
  /// window.
  func paneAreaHoldsItsPanes() -> Bool {
    contentController.view.layoutSubtreeIfNeeded()

    return paneArea.tree.fits(in: paneArea.bounds.size)
  }

  /// Runs one layout request from a controller, anchored at a pane of this window. Returns the
  /// pane at each leaf of the layout, in order.
  ///
  /// `authorize` throws when the controller may not lay out from the anchor now. It runs before
  /// anything is built, and again right before publication. The directory checks come first and
  /// the applets are built after them, so `authorize` runs again once the checks answer. A grant
  /// revoked, a pane disconnected, a driver's run ended, or the anchor closed while the checks
  /// wait leaves no partial layout: the staged applets close and the tree is as it was.
  ///
  /// An owner has at most one layout in preparation. A second one is refused as busy before
  /// anything is built.
  ///
  /// The layout spends one opening turn of `budget`, however many panes it makes. A source with no
  /// turn is refused before staging builds any applet. The turn is spent in the turn that
  /// publishes, so a layout refused while it waits spends nothing.
  func requestLayout(
    _ request: LayoutRequest, anchor: NodeID, owner: GroupOwner, budget: ProgramBudgetSource,
    authorize: @MainActor () throws -> Void
  ) async throws -> [NodeID] {
    try authorize()

    if let connection = owner.connection, adoptionRequests.request(of: connection) != nil {
      throw ScriptCallError.busy(
        "this program's request to adopt a restored group still waits for an answer. Send the "
          + "layout when it is answered.")
    }

    guard let windowSet else { throw ScriptCallError.refused("uniterm is closing this window") }

    try windowSet.refuseIfSpent(.opening, for: budget)

    guard layoutsInPreparation.insert(owner).inserted else {
      throw ScriptCallError.busy(
        "another layout from this program is still being prepared. Send this one when it is "
          + "answered.")
    }

    defer { layoutsInPreparation.remove(owner) }

    // Each named directory is checked once, before any applet is built, so the applets start in
    // the directory that was checked. A shape error shows after the wait on a slow mount.
    var resolved: [String: ResolvedDirectory] = [:]

    for directory in request.panes.compactMap(\.directory) where resolved[directory] == nil {
      guard let found = await directories.check(directory) else {
        throw ScriptCallError.badArgument("the directory \(directory) does not exist")
      }

      resolved[directory] = found
    }

    try authorize()

    let staged = try stageLayout(request, anchor: anchor, owner: owner, resolved: resolved)

    do {
      try authorize()

      guard let panes = try windowSet.spend(.opening, for: budget, { try publish(staged) }) else {
        throw ScriptCallError.failed("the layout did not publish")
      }

      return panes
    } catch {
      staged.discard()
      throw error
    }
  }

  /// Checks that the controller may place each pane the layout names that is already open: it is
  /// in this window and remote-controlled. The tree checks which group it belongs to, at staging
  /// and again at publication. `reach` says whether the controller may address a pane, and a pane
  /// it may not reach answers as one that is not open.
  func checkPlacedPanes(
    of request: LayoutRequest, reach: (NodeID) -> Bool
  ) throws(ScriptCallError) {
    for pane in request.plan.existingPanes {
      guard contains(pane: pane), reach(pane) else {
        throw .notFound("the pane is not open in that window")
      }

      guard control(of: pane).access == .remoteControlled else {
        throw .refused("The pane is disconnected. The user must enable remote control on it.")
      }
    }
  }

  // MARK: Adopting a restored group

  /// The group a pane's badge offers to give away: the innermost group that holds the pane as a
  /// member and has no owner.
  func unownedGroup(of pane: NodeID) -> PaneModel.Group? {
    paneArea.tree.enclosingGroups(of: pane).last { $0.members.contains(pane) && $0.owner == nil }
  }

  /// The live connections that may be given a group in this window: those that act for one of its
  /// panes now. A connection of another window is never offered, and neither is a driver, since an
  /// exec attachment gains no restored group.
  func adoptionCandidates() -> [GroupOwner] {
    guard let controllerAuthority else { return [] }

    return controllerAuthority.controllers(actingIn: scriptWindowID).sorted().map {
      GroupOwner(connection: $0)
    }
  }

  /// Gives a group with no owner to a live controller. Only the user does this, from pane chrome.
  /// The group's saved record then names the new owner, or none when the call could never offer the
  /// group to it, and a request that waits for the group is withdrawn.
  /// The group's members stay as they are: each keeps its mode, so the user enables the ones the
  /// controller should drive. The controller gains the members the group holds now, and nothing
  /// a saved file listed beyond them.
  func adoptGroup(of pane: NodeID, by owner: GroupOwner) {
    guard let group = unownedGroup(of: pane), adoptionCandidates().contains(owner) else { return }

    guard paneArea.adopt(group.id, by: owner) else { return }

    handOverTabs(ofMembers: group.members.sorted(), to: owner)

    groupRecords[group.id] = recordSelector(for: owner, source: group.source)
    restoredGroups.remove(group.id)
    adoptionRequests.withdraw { $0.window == scriptWindowID && $0.group == group.id }
    adoptionNotes = adoptionNotes.mapValues { $0.filter { $0.group != group.id } }

    refreshControlMarks()
    updateCommandPaletteInPlace()
  }
}
