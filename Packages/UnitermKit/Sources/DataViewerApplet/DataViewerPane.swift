import AppletKit
import Foundation

/// A data viewer pane as its saved description holds it: the tabs in order and the selected one.
///
/// A pane with one tab is the version 1 record itself, so an older build reads it. A pane with
/// two or more tabs is version 2, an object that holds only `tabs` and `selected`. Each entry of
/// `tabs` has the version 1 shape. One entry that fails the version 1 checks refuses the whole
/// payload, since dropping it would lose a file the user opened.
///
/// The restore step builds this off the main thread. Each entry keeps the tree it was read from,
/// so a tab that is never selected saves exactly what it was given.
struct DataViewerPane: Sendable, Equatable {
  struct Entry: Sendable, Equatable {
    var record: DataViewerDescription
    var tree: JSONValue
  }

  var tabs: [Entry]
  var selected: Int

  /// What undo brings back: the tabs the user closed, newest first.
  var closed: [ClosedTab] = []

  init(tabs: [Entry], selected: Int, closed: [ClosedTab] = []) {
    self.tabs = tabs
    self.selected = selected
    self.closed = closed
  }

  init(_ description: AppletDescription) throws {
    guard description.type == DataViewerDescription.typeID else {
      throw AppletRestoreError.wrongType(
        expected: DataViewerDescription.typeID, found: description.type)
    }

    guard description.version <= DataViewerDescription.currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: DataViewerDescription.currentVersion)
    }

    let closed =
      description.undoState?.value(as: UndoState.self)?.closedTabs.prefix(
        DataViewerDescription.closedTabDepth) ?? []

    switch description.version {
    case DataViewerDescription.singleTabVersion:
      let record = try DataViewerDescription.decode(entry: description.payload)

      self.init(
        tabs: [Entry(record: record, tree: description.payload)], selected: 0,
        closed: Array(closed))

    case DataViewerDescription.currentVersion:
      guard case .object(let fields) = description.payload, case .array(let trees)? = fields["tabs"]
      else { throw AppletRestoreError.corrupt("data viewer description has no tab list") }

      guard !trees.isEmpty else {
        throw AppletRestoreError.corrupt("data viewer description has no tab")
      }

      guard case .number(let place)? = fields["selected"], place == place.rounded(),
        place >= 0, place < Double(trees.count)
      else { throw AppletRestoreError.corrupt("data viewer description selects no tab") }

      var tabs: [Entry] = []

      for tree in trees {
        tabs.append(Entry(record: try DataViewerDescription.decode(entry: tree), tree: tree))
      }

      self.init(tabs: tabs, selected: Int(place), closed: Array(closed))

    default:
      throw AppletRestoreError.corrupt(
        "data viewer description has version \(description.version)")
    }
  }

  /// A tab the user closed, as undo needs it. The stamp orders it against every other close in the
  /// window. The index is where the tab sat. The record holds the file, the sheet, the sort, and
  /// the filter, and no rows.
  struct ClosedTab: Codable, Equatable, Sendable {
    var stamp: UInt64
    var index: Int
    var title: String
    var record: DataViewerDescription
  }

  /// The undo-only part of a description. It lives in memory with the window's undo state, and a
  /// layout file never holds it.
  struct UndoState: Codable, Equatable, Sendable {
    var closedTabs: [ClosedTab]
  }
}
