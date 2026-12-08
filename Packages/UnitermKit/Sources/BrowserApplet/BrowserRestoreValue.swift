import AppletKit
import BrowserModel
import Foundation

/// What a browser pane's restore step hands its build. The step ran off the main thread, so the
/// build decodes nothing.
///
/// `recordTrees` holds each tab record's tree from the payload, in tab order. A build that stores
/// each record's encoded form adopts a tree as it is, with no encode. Nothing adopts them yet.
struct BrowserRestoreValue: Sendable {
  let description: BrowserDescription
  let recordTrees: [JSONValue]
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

    if case .object(let fields) = description.payload, case .array(let trees)? = fields["tabs"],
      trees.count == decoded.tabs.count
    {
      recordTrees = trees
    } else {
      recordTrees = []
    }
  }
}
