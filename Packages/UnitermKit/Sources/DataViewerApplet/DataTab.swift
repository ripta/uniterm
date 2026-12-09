import AppKit
import AppletKit
import Foundation
import TableData

/// Everything one tab of a data viewer holds: its file, its table, the load beside it, and the
/// view that shows it.
///
/// A tab is a place, not a file. Opening another file into it, as a program's send does, changes
/// what it holds and leaves its identity. The applet keeps the list, the selection, and every report
/// to the host. A tab only changes its own state and asks the applet to refresh.
@MainActor
final class DataTab {
  let id: AppletTabID
  let entry: AppletTabEntry

  /// What the tab saves. The title, the pane listing, and the current directory follow the table
  /// on screen instead, and read `displayed`.
  var record: DataViewerDescription

  /// The tab's own table, the one its description names. While a file loads aside and has taken
  /// over the screen, this is the table that stays in memory under it.
  var primary: TableSession

  /// The view of the tab. It is built the first time the tab is selected, so a restored tab that
  /// is never looked at holds no view and no table.
  var view: DataViewerView?

  var opening: Task<Void, Never>?
  var openGeneration = 0
  var resolvedNotice: String?

  /// The origin of the load shown now. Each load sets its own, so a replacement never inherits a
  /// restore.
  var loadOrigin = LoadOrigin.user

  /// The origin of the sort now in effect. A restored sort carries the restore's origin. A sort the
  /// user makes sets `user`, so its notice posts normally on a restored tab. A filter does not
  /// change it, since a filter cannot cause the skip.
  var sortOrigin = LoadOrigin.user

  /// True until the tab's file is read for the first time after a restore, or a reopen.
  var restoreWaitsForStart: Bool

  /// The origin of the tab's first read when the user made the tab. A reopened tab sets it, since
  /// Reopen Closed Tab is the user's act whatever origin the pane started with.
  var userStartOrigin: StartOrigin?

  /// True while the tab saves its record as it was given, since nothing has loaded to change it.
  var describesFromRecord: Bool

  /// The load beside the table the tab shows, and the task that returns its outcome.
  var aside: DataAside?
  var asideTask: AsideLoad?

  /// The origin of a start that arrived while a file loaded aside, until that load ends.
  var deferredStart: StartOrigin?

  /// What the table on screen carries while a new table covers it. The new table has its own.
  var covered: CoveredTable?

  /// The file of the table on screen while a new table covers the tab's own, and nil otherwise.
  var shownRecord: DataViewerDescription?

  var nested: NestedTable?
  var valuePopover: ValuePopover?
  var revealedRevision = 0
  var closed = false

  /// The tab's record as the layout file holds it, encoded. It is rebuilt only when `keptRecord`
  /// stops matching what the tab holds, so a change check copies a tree and encodes nothing. A tab
  /// restored from a file and never loaded keeps the tree it was read from.
  private(set) var kept: JSONValue
  private var keptRecord: DataViewerDescription

  /// A tab for a file, or for no file, that starts its load itself.
  init(id: AppletTabID = .make(), record: DataViewerDescription, session: TableSession) {
    self.id = id
    self.record = record
    primary = session
    entry = AppletTabEntry(id: id, title: Self.untitled)
    restoreWaitsForStart = false
    describesFromRecord = false
    keptRecord = record
    kept = Self.encode(record)
  }

  /// A tab built from a saved record. Nothing reads its file until it is first selected.
  init(
    id: AppletTabID = .make(), restoring saved: DataViewerPane.Entry, session: TableSession
  ) {
    self.id = id
    record = saved.record
    primary = session
    entry = AppletTabEntry(
      id: id, title: saved.record.path.map { ($0 as NSString).lastPathComponent } ?? Self.untitled)
    restoreWaitsForStart = saved.record.path != nil
    describesFromRecord = true
    keptRecord = saved.record
    kept = saved.tree
  }

  static let untitled = "Data viewer"

  /// The table on screen. It is the tab's own, or the new file's once that has shown its first
  /// rows.
  var session: TableSession {
    if let aside, aside.isShown, let session = aside.session { return session }

    return primary
  }

  /// The file of the table on screen.
  var displayed: DataViewerDescription { shownRecord ?? record }

  var fileName: String? {
    displayed.path.map { ($0 as NSString).lastPathComponent }
  }

  /// The record the tab saves now: its file, plus the sort, filter, and sheet of its own table.
  var savedRecord: DataViewerDescription {
    var description = record

    if !describesFromRecord {
      let query = primary.query

      description.sort = query.sort
      description.filter = query.filter.isEmpty ? nil : query.filter
      description.sheet = primary.selectedSheet ?? record.sheet
    }

    return description
  }

  /// Brings the kept record up to date. True when it changed, so the applet moves its revision.
  func syncSaved() -> Bool {
    let current = savedRecord

    guard current != keptRecord else { return false }

    keptRecord = current
    kept = Self.encode(current)

    return true
  }

  /// The record as a tree. The fields are plain values, so a failure is a programming error, and
  /// the fallback holds no fields so the layout still saves.
  private static func encode(_ record: DataViewerDescription) -> JSONValue {
    if let tree = try? JSONValue(encoding: record) { return tree }

    assertionFailure("a data viewer record failed to encode")

    return .object([:])
  }

  /// Closes the popovers, whichever is open. A tab shows one at a time.
  func closePopovers() {
    nested?.close()
    nested = nil
    valuePopover?.close()
    valuePopover = nil
  }
}
