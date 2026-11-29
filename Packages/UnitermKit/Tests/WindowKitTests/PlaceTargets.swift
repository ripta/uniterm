import AppletKit
import PaneModel
import ScriptHost
import ScriptWire

@testable import WindowKit

/// The identities a program names places by, as a test reads and writes them. A test never builds
/// one by hand. It asks the set for the identity of a place, as the answer to a call would.
@MainActor
extension WindowSet {
  func target(_ pane: ScriptPaneReference) -> ScriptTarget {
    .place(placeIdentities.pane(NodeID(rawValue: pane.pane), in: pane.window))
  }

  func target(window: UInt64, pane: NodeID) -> ScriptTarget {
    .place(placeIdentities.pane(pane, in: window))
  }

  func target(window: UInt64, pane: NodeID, tab: AppletTabID) -> ScriptTarget {
    .place(placeIdentities.tab(tab, in: pane, of: window))
  }

  func windowIdentity(_ window: UInt64) -> String {
    placeIdentities.window(window)
  }

  func paneIdentity(_ pane: NodeID, in window: UInt64) -> String {
    placeIdentities.pane(pane, in: window)
  }

  /// The pane an identity in a reply names, or nil for a text that names no pane.
  func pane(of identity: ScriptValue?) -> NodeID? {
    guard case .string(let text)? = identity,
      case .pane(_, let pane)? = placeIdentities.place(of: text)
    else { return nil }

    return pane
  }

  /// The tab an identity in a reply names, or nil for a text that names no tab.
  func tab(of identity: ScriptValue?) -> AppletTabID? {
    guard case .string(let text)? = identity,
      case .tab(_, _, let tab)? = placeIdentities.place(of: text)
    else { return nil }

    return tab
  }
}
