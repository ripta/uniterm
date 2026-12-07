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
/// text it was given and passes it back. The same place has the same identity for the whole launch,
/// and no identity is ever given to two places.
///
/// The table maps both ways, and keeps an entry until its tab closes or its pane or window leaves.
/// The window prunes a pane's tabs each time the applet reports a tab change. An identity that the
/// table does not know, or whose place has closed, names nothing, the same as one from an earlier
/// launch.
@MainActor
final class PlaceIdentities {
  private let draw: () -> UInt64
  private var identities: [Place: String] = [:]
  private var places: [String: Place] = [:]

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

    return text
  }

  func window(_ window: UInt64) -> String { identity(of: .window(window)) }

  func pane(_ pane: NodeID, in window: UInt64) -> String {
    identity(of: .pane(window: window, pane: pane))
  }

  func tab(_ tab: AppletTabID, in pane: NodeID, of window: UInt64) -> String {
    identity(of: .tab(window: window, pane: pane, tab: tab))
  }

  /// How many identities have been issued and kept. Reading it, or asking `isIssued`, issues
  /// nothing.
  var issuedCount: Int { identities.count }

  func isIssued(_ place: Place) -> Bool { identities[place] != nil }

  /// The place an identity names, or nil for a text this launch never gave out.
  func place(of identity: String) -> Place? {
    places[identity]
  }

  /// Forgets the pane and its tabs. Their identities name nothing from now on.
  func forget(pane: NodeID, in window: UInt64) {
    for place in identities.keys {
      switch place {
      case .pane(window, pane), .tab(window, pane, _): break
      default: continue
      }

      if let text = identities.removeValue(forKey: place) { places[text] = nil }
    }
  }

  /// Forgets the tabs of a pane that its applet no longer publishes. The pane keeps its own
  /// identity and its open tabs keep theirs.
  func forgetTabs(in pane: NodeID, of window: UInt64, except open: Set<AppletTabID>) {
    for place in identities.keys {
      guard case .tab(window, pane, let tab) = place, !open.contains(tab) else { continue }

      if let text = identities.removeValue(forKey: place) { places[text] = nil }
    }
  }

  /// Forgets the window and everything in it.
  func forget(window: UInt64) {
    for place in identities.keys where place.window == window {
      if let text = identities.removeValue(forKey: place) { places[text] = nil }
    }
  }

  private static func hex(_ value: UInt64) -> String {
    let digits = String(value, radix: 16)

    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}
