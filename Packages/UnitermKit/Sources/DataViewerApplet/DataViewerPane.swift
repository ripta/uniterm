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

    let closed = ClosedViewerTabs(
      description.undoState?.value(as: UndoState.self)?.closedTabs ?? []
    ).items

    switch description.version {
    case DataViewerDescription.singleTabVersion:
      let record = try DataViewerDescription.decode(entry: description.payload)

      self.init(
        tabs: [Entry(record: record, tree: description.payload)], selected: 0, closed: closed)

    case DataViewerDescription.currentVersion:
      let envelope = try ViewerTabsPayload.decode(description.payload, viewer: "data viewer")
      var tabs: [Entry] = []

      for tree in envelope.trees {
        tabs.append(Entry(record: try DataViewerDescription.decode(entry: tree), tree: tree))
      }

      self.init(tabs: tabs, selected: envelope.selected, closed: closed)

    default:
      throw AppletRestoreError.corrupt(
        "data viewer description has version \(description.version)")
    }
  }

  /// A tab the user closed, as undo needs it. The record holds the file, the sheet, the sort, and
  /// the filter, and no rows.
  typealias ClosedTab = ClosedViewerTab<DataViewerDescription>

  /// The undo-only part of a description. It lives in memory with the window's undo state, and a
  /// layout file never holds it.
  struct UndoState: Codable, Equatable, Sendable {
    var closedTabs: [ClosedTab]
  }
}
