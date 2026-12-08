import AppKit
import AppletKit
import LayoutKit
import PaneModel

/// One window of a saved layout, ready to become a window controller.
///
/// A window controller built from it restores each pane's applet from its saved description. A
/// description that cannot be restored becomes a placeholder pane that keeps the saved bytes.
public struct RestoredWindow: Sendable {
  let saved: SavedWindow

  /// The applets the launch prepared off the main thread, by pane. A pane with no entry is
  /// prepared on the main thread when the window builds it.
  let prepared: [NodeID: PreparedApplet]

  init(saved: SavedWindow, prepared: [NodeID: PreparedApplet] = [:]) {
    self.saved = saved
    self.prepared = prepared
  }

  /// Prepares every pane of a saved window. It runs each type's off-main step, so the launch calls
  /// it off the main thread. It moves and starts nothing.
  static func preparing(_ saved: SavedWindow, restorers: AppletRestorers) -> RestoredWindow {
    var prepared: [NodeID: PreparedApplet] = [:]

    collect(saved.tree, restorers: restorers, into: &prepared)

    return RestoredWindow(saved: saved, prepared: prepared)
  }

  private static func collect(
    _ node: SavedNode, restorers: AppletRestorers, into prepared: inout [NodeID: PreparedApplet]
  ) {
    switch node {
    case .pane(let id, let description, _):
      prepared[id] = restorers.prepare(description)

    case .split(_, _, let children):
      for child in children {
        collect(child.node, restorers: restorers, into: &prepared)
      }

    case .group(_, _, _, _, let inner):
      collect(inner, restorers: restorers, into: &prepared)
    }
  }
}

/// The panes of a restored window: the tree, one applet per pane, and the focus.
struct RestoredPanes {
  let tree: PaneTree
  let applets: [NodeID: any Applet]
  let focus: NodeID

  /// How many panes show a placeholder because their description could not be restored.
  let placeholders: Int

  /// The control each pane had when the layout was saved. It is inert: every restored pane starts
  /// disconnected, and no group has an owner.
  let intents: [NodeID: SavedPaneControl]

  /// The saved record of each group that had one. A record is a hint, and it may be unreadable.
  let records: [NodeID: SavedGroupRecord]
}

@MainActor
enum PaneRestoration {
  /// Builds the tree and the applets. A description that the restorer refuses becomes a
  /// placeholder. Nothing is started.
  ///
  /// The window starts these applets with the restore origin. A pane reopened by undo goes through
  /// `applet(for:prepared:restorers:)` alone and starts with the user origin.
  static func restore(
    _ window: RestoredWindow, restorers: AppletRestorers, metrics: PaneMetrics = .standard
  ) throws -> RestoredPanes {
    var applets: [NodeID: any Applet] = [:]
    var placeholders = 0
    var intents: [NodeID: SavedPaneControl] = [:]
    var records: [NodeID: SavedGroupRecord] = [:]

    let root = node(
      from: window.saved.tree, window: window, restorers: restorers, applets: &applets,
      placeholders: &placeholders,
      intents: &intents, records: &records)

    let tree = try PaneTree(
      restoring: root, highWaterMark: window.saved.highWaterMark, metrics: metrics)

    let focus = window.saved.focusedPane ?? tree.paneIDs[0]
    return RestoredPanes(
      tree: tree, applets: applets, focus: focus, placeholders: placeholders, intents: intents,
      records: records)
  }

  /// The applet for a description, from its prepared form when the launch made one. Without one,
  /// the step runs here first, on the main thread. A description whose step or build throws
  /// becomes a placeholder that keeps its bytes.
  static func applet(
    for description: AppletDescription, prepared: PreparedApplet?, restorers: AppletRestorers
  ) -> (applet: any Applet, isPlaceholder: Bool) {
    do {
      return (try (prepared ?? restorers.prepare(description)).build(), false)
    } catch {
      return (PlaceholderApplet(keeping: description, reason: reason(for: error)), true)
    }
  }

  private static func node(
    from saved: SavedNode, window: RestoredWindow, restorers: AppletRestorers,
    applets: inout [NodeID: any Applet],
    placeholders: inout Int, intents: inout [NodeID: SavedPaneControl],
    records: inout [NodeID: SavedGroupRecord]
  ) -> Node {
    switch saved {
    case .pane(let id, let description, let control):
      let restored = applet(
        for: description, prepared: window.prepared[id], restorers: restorers)
      applets[id] = restored.applet

      if restored.isPlaceholder {
        placeholders += 1
      }

      if control != .disconnected { intents[id] = control }

      return .pane(Pane(id: id))

    case .split(let id, let axis, let children):
      let nodes = children.map {
        Child(
          node: node(
            from: $0.node, window: window, restorers: restorers, applets: &applets,
            placeholders: &placeholders,
            intents: &intents, records: &records),
          weight: $0.weight)
      }

      return .split(Split(id: id, axis: axis, children: nodes))

    // A restored group has no owner. A live connection must be granted it again by the user.
    case .group(let id, let source, let members, let record, let inner):
      let content = node(
        from: inner, window: window, restorers: restorers, applets: &applets,
        placeholders: &placeholders,
        intents: &intents, records: &records)

      if let record { records[id] = record }

      return .group(
        Group(id: id, owner: nil, source: source, members: Set(members), content: content))
    }
  }

  private static func reason(for error: any Error) -> String {
    switch error as? AppletRestoreError {
    case .newerVersion?:
      return "It was saved by a newer version of uniterm. It is kept as it was."

    case .wrongType?, .unsupported?:
      return "This version of uniterm does not know how to open it. It is kept as it was."

    case .corrupt?:
      return "Its saved state is damaged. It is kept as it was."

    case nil:
      return "\(error). It is kept as it was."
    }
  }
}
