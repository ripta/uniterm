import Foundation

/// What changed in an applet's published tabs since the host last heard.
///
/// One value is one event. Applied to the list as the host last read it, the value yields the list as
/// it is published now. A reader applies it in a fixed order: the removes first, then the inserts read
/// by position, then the changes read by ID. The selection is not part of the order. A reader that
/// wants it reads `selected` from the list.
///
/// A value carries several forms at once, since an event often has several parts. Opening a tab
/// inserts one and moves the selection. A question applet's first question removes its placeholder
/// and inserts the question, and the count stays one. Reports sent one form at a time would show the
/// host a list that never existed.
///
/// A value is built only through the factories, `merging`, or an `AppletTabStore`, so no value can
/// name a position and an ID that disagree. A call to `appletTabsDidChange` has no form without one.
public struct AppletTabChange: Sendable, Equatable {
  /// True when the list may differ anywhere. It is the only form that names no ID. Every other field
  /// is empty then.
  public let isWholeList: Bool

  /// IDs the list held at the last report and no longer holds at the same place. An ID that came back
  /// at another place is here and in `inserted`, so the reader drops its old copy first.
  public let removed: Set<AppletTabID>

  /// Positions in the list as published now, ascending and apart. A bulk open is one range.
  public let inserted: [Range<Int>]

  /// IDs whose title, details, or markers changed, and that this value does not insert.
  public let changed: Set<AppletTabID>

  /// True when the selected tab differs from the one at the last report.
  public let selectionMoved: Bool

  init(
    isWholeList: Bool = false, removed: Set<AppletTabID> = [], inserted: [Range<Int>] = [],
    changed: Set<AppletTabID> = [], selectionMoved: Bool = false
  ) {
    if isWholeList {
      self.isWholeList = true
      self.removed = []
      self.inserted = []
      self.changed = []
      self.selectionMoved = false
    } else {
      self.isWholeList = false
      self.removed = removed
      self.inserted = inserted.filter { !$0.isEmpty }
      self.changed = changed
      self.selectionMoved = selectionMoved
    }
  }

  /// Nothing changed. A host that gets it does no work.
  public static let none = AppletTabChange()

  /// The list may differ anywhere. It is for an applet with one tab, and for an event that touches
  /// every tab, such as a change of the pane's authority. A reader reads the whole list.
  public static let all = AppletTabChange(isWholeList: true)

  /// The selected tab changed and no tab did.
  public static let selection = AppletTabChange(selectionMoved: true)

  public static func changed(_ ids: Set<AppletTabID>) -> AppletTabChange {
    AppletTabChange(changed: ids)
  }

  public static func changed(_ id: AppletTabID) -> AppletTabChange {
    AppletTabChange(changed: [id])
  }

  /// Tabs now sit at `range`. The tabs there are new to the host.
  public static func inserted(_ range: Range<Int>) -> AppletTabChange {
    AppletTabChange(inserted: [range])
  }

  public static func removed(_ ids: Set<AppletTabID>) -> AppletTabChange {
    AppletTabChange(removed: ids)
  }

  public static func removed(_ id: AppletTabID) -> AppletTabChange {
    AppletTabChange(removed: [id])
  }

  /// True when the value names no tab. A host that reads tabs by name reads none.
  public var namesNoTab: Bool {
    !isWholeList && removed.isEmpty && inserted.isEmpty && changed.isEmpty
  }

  /// True when the value says nothing changed.
  public var isNone: Bool { namesNoTab && !selectionMoved }

  /// The value for this event followed by `other`, as one.
  ///
  /// The result is exact unless the first inserts and the second inserts or removes. The positions of
  /// the first no longer hold after the second then, so the result is the whole list. That costs the
  /// host a full read and never a wrong one.
  public func merging(_ other: AppletTabChange) -> AppletTabChange {
    if isWholeList || other.isWholeList { return .all }

    if !inserted.isEmpty, !other.inserted.isEmpty || !other.removed.isEmpty { return .all }

    let gone = removed.union(other.removed)

    return AppletTabChange(
      removed: gone, inserted: inserted + other.inserted,
      changed: changed.union(other.changed).subtracting(gone),
      selectionMoved: selectionMoved || other.selectionMoved)
  }
}
