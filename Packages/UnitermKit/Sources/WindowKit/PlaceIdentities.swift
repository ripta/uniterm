import AppletKit
import Foundation
import PaneModel

/// A window, a pane, or a tab that a program can name.
enum Place: Hashable, Sendable {
  case window(UInt64)
  case pane(window: UInt64, pane: NodeID)
  case tab(window: UInt64, pane: NodeID, tab: AppletTabID)

  var window: UInt64 {
    switch self {
    case .window(let window), .pane(let window, _), .tab(let window, _, _): return window
    }
  }

  var kindName: String {
    switch self {
    case .window: return "window"
    case .pane: return "pane"
    case .tab: return "tab"
    }
  }
}

/// The opaque identities programs name places by.
///
/// An identity is a letter for the kind of place, a colon, and 128 random bits in hex. A program
/// never builds one, and cannot read a window, a pane, or another place out of one. It holds the
/// text it was given and passes it back. The same place has the same identity for the whole launch.
/// Two live places never share one. The table checks each draw against the identities it holds, so
/// a dropped identity is not remembered. A new draw repeating one is as unlikely as any 128-bit
/// collision.
///
/// The table maps both ways, and keeps an entry until its tab closes or its pane or window leaves.
/// The window drops a tab's identity when the applet's report names the tab as removed, and prunes a
/// pane's tabs when a report names the whole list. An identity that the table does not know, or
/// whose place has closed, names nothing, the same as one from an earlier launch.
///
/// A second index holds each pane's tab identities, so a drop costs the tabs it drops and a prune
/// costs the pane's own identities. Neither walks the identities of every other pane and window.
@MainActor
final class PlaceIdentities {
  private struct PaneKey: Hashable {
    let window: UInt64
    let pane: NodeID
  }

  private let draw: () -> UInt64
  private var identities: [Place: String] = [:]
  private var places: [String: Place] = [:]
  private var tabsByPane: [PaneKey: Set<AppletTabID>] = [:]

  /// `draw` is only a test's to change. The default draws from the system generator.
  init(draw: @escaping () -> UInt64 = { .random(in: .min ... .max) }) {
    self.draw = draw
  }

  /// The identity of a place. A place seen before gets the same one.
  func identity(of place: Place) -> String {
    if let known = identities[place] { return known }

    let prefix: String

    switch place {
    case .window: prefix = "w"
    case .pane: prefix = "p"
    case .tab: prefix = "t"
    }

    var text: String

    repeat {
      text = prefix + ":" + Self.hex(draw()) + Self.hex(draw())
    } while places[text] != nil

    identities[place] = text
    places[text] = place

    if case .tab(let window, let pane, let tab) = place {
      tabsByPane[PaneKey(window: window, pane: pane), default: []].insert(tab)
    }

    return text
  }

  func window(_ window: UInt64) -> String { identity(of: .window(window)) }

  func pane(_ pane: NodeID, in window: UInt64) -> String {
    identity(of: .pane(window: window, pane: pane))
  }

  func tab(_ tab: AppletTabID, in pane: NodeID, of window: UInt64) -> String {
    identity(of: .tab(window: window, pane: pane, tab: tab))
  }

  /// The place an identity names, or nil for a text this launch never gave out.
  func place(of identity: String) -> Place? {
    places[identity]
  }

  /// How many tab identities the table holds for the pane.
  func tabIdentityCount(in pane: NodeID, of window: UInt64) -> Int {
    tabsByPane[PaneKey(window: window, pane: pane)]?.count ?? 0
  }

  /// Forgets the pane and its tabs. Their identities name nothing from now on.
  func forget(pane: NodeID, in window: UInt64) {
    forget(tabs: tabsByPane[PaneKey(window: window, pane: pane)] ?? [], in: pane, of: window)

    drop(.pane(window: window, pane: pane))
  }

  /// Forgets the identities of the tabs named. The pane keeps its own identity and its other tabs
  /// keep theirs. A tab that never had an identity costs nothing.
  func forget(tabs: some Sequence<AppletTabID>, in pane: NodeID, of window: UInt64) {
    for tab in tabs { drop(.tab(window: window, pane: pane, tab: tab)) }
  }

  /// Forgets the tabs of a pane that `open` says its applet no longer publishes. The pane keeps its
  /// own identity and its open tabs keep theirs. It reads only this pane's identities.
  func forgetTabs(in pane: NodeID, of window: UInt64, keeping open: (AppletTabID) -> Bool) {
    let known = tabsByPane[PaneKey(window: window, pane: pane)] ?? []

    for tab in known where !open(tab) { drop(.tab(window: window, pane: pane, tab: tab)) }
  }

  /// Forgets the window and everything in it.
  func forget(window: UInt64) {
    for place in identities.keys where place.window == window { drop(place) }
  }

  private func drop(_ place: Place) {
    guard let text = identities.removeValue(forKey: place) else { return }

    places[text] = nil

    guard case .tab(let window, let pane, let tab) = place else { return }

    let key = PaneKey(window: window, pane: pane)

    tabsByPane[key]?.remove(tab)

    if tabsByPane[key]?.isEmpty == true { tabsByPane[key] = nil }
  }

  private static func hex(_ value: UInt64) -> String {
    let digits = String(value, radix: 16)

    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}
