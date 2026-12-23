import AppletKit
import BrowserModel
import Foundation

/// What a browser pane's restore step hands its build. The step ran off the main thread, so the
/// build decodes nothing.
///
/// `recordTrees` holds one tree per tab, in tab order, each equal to a fresh encode of the tab's
/// record. The build hands each to its tab, so a restore encodes nothing on the main thread. A
/// stored tree is adopted as it is when it equals the canonical tree for its record. Any other
/// is encoded here, off the main thread, and counted in `reencoded`.
struct BrowserRestoreValue: Sendable {
  let description: BrowserDescription
  let recordTrees: [JSONValue]

  /// How many trees this step encoded because the stored one was missing or not canonical.
  let reencoded: Int
  let tabStates: [Data?]
  let closedTabs: [BrowserDescription.ClosedTab]

  init(_ description: AppletDescription) throws {
    guard description.type == BrowserDescription.typeID else {
      throw AppletRestoreError.wrongType(
        expected: BrowserDescription.typeID, found: description.type)
    }

    guard description.version <= BrowserDescription.currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: BrowserDescription.currentVersion)
    }

    let decoded: BrowserDescription

    do {
      decoded = try description.payload.decoded(as: BrowserDescription.self)
        .validated(version: description.version)
    } catch let failure as BrowserDescription.Failure {
      switch failure {
      case .newerVersion(let found, let supported):
        throw AppletRestoreError.newerVersion(found: found, supported: supported)

      case .corrupt(let reason):
        throw AppletRestoreError.corrupt(reason)
      }
    } catch {
      throw AppletRestoreError.corrupt("browser description: \(error)")
    }

    let undo = description.undoState?.value(as: BrowserDescription.UndoState.self)

    // The records line up with the tabs only when the shapes match. Anything else is a description
    // this pane did not write, and its tabs load fresh.
    self.description = decoded
    tabStates =
      undo?.tabStates.count == decoded.tabs.count
      ? undo?.tabStates ?? [] : [Data?](repeating: nil, count: decoded.tabs.count)
    closedTabs = undo?.closedTabs ?? []

    var stored: [JSONValue] = []

    if case .object(let fields) = description.payload, case .array(let trees)? = fields["tabs"],
      trees.count == decoded.tabs.count
    {
      stored = trees
    }

    var trees: [JSONValue] = []
    var reencoded = 0

    for (index, tab) in decoded.tabs.enumerated() {
      if index < stored.count, stored[index] == tab.canonicalTree {
        trees.append(stored[index])
      } else {
        trees.append(tab.encodedTree)
        reencoded += 1
      }
    }

    recordTrees = trees
    self.reencoded = reencoded
  }
}

extension BrowserDescription.Tab {
  /// The record as a tree, by a real encode. Two optional strings cannot fail to encode. A failure
  /// is a programming error, and the fallback holds no fields so the layout still saves.
  var encodedTree: JSONValue {
    if let tree = try? JSONValue(encoding: self) { return tree }

    assertionFailure("a browser tab record failed to encode")

    return .object([:])
  }

  /// The tree a fresh encode of this record gives: an object with `url` and `title` as strings,
  /// each present only when set, and `openedByGroupOwner` as true when the tab is marked. A stored
  /// tree that decodes to this record may still hold an explicit null or a key this build does not
  /// know, and a fresh encode holds neither. The restore adopts a stored tree only when it equals
  /// this one. A field added to the record that this omits makes every stored tree unequal, so each
  /// is encoded, and the result stays right.
  var canonicalTree: JSONValue {
    var fields: [String: JSONValue] = [:]

    if let url { fields["url"] = .string(url) }

    if let title { fields["title"] = .string(title) }

    if openedByGroupOwner { fields["openedByGroupOwner"] = .bool(true) }

    return .object(fields)
  }
}
