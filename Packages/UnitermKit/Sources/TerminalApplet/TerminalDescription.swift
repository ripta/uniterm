import AppletKit
import Foundation
import TerminalSurface
import os

/// The restorable state of a terminal applet.
///
/// It is inert. Restoring a terminal starts a fresh shell in each tab's directory. It never runs a
/// program. A program-mode terminal keeps its command here and shows it with a Run action. A shell
/// tab saved at quit shows its earlier output again above its first prompt, with each command marked
/// as it was.
public struct TerminalDescription: Codable, Equatable, Sendable {
  public enum Mode: String, Codable, Sendable {
    case shell
    case program
  }

  public struct Tab: Codable, Equatable, Sendable {
    /// The directory the shell reported last, or the directory the tab started in.
    public var workingDirectory: String?

    /// The directory the tab was launched in. A restore falls back to it when the reported
    /// directory is gone or was never local. A description written before this field existed
    /// reads as nil.
    public var startDirectory: String?

    /// The ID of the tab's scrollback in the `ScrollbackStore`, written as the app quit. A
    /// description made at any other time has none. Version 2 added it.
    public var scrollback: String?

    /// True when the owner of the pane's group opened the tab. It records who opened the tab and
    /// grants nothing. A description written before this field existed reads as false, and a
    /// false value is left out of the coding. Version 3 added it.
    public var openedByGroupOwner: Bool

    public init(
      workingDirectory: String?, startDirectory: String? = nil, scrollback: String? = nil,
      openedByGroupOwner: Bool = false
    ) {
      self.workingDirectory = workingDirectory
      self.startDirectory = startDirectory
      self.scrollback = scrollback
      self.openedByGroupOwner = openedByGroupOwner
    }

    private enum CodingKeys: String, CodingKey {
      case workingDirectory
      case startDirectory
      case scrollback
      case openedByGroupOwner
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)

      workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory)
      startDirectory = try container.decodeIfPresent(String.self, forKey: .startDirectory)
      scrollback = try container.decodeIfPresent(String.self, forKey: .scrollback)
      openedByGroupOwner =
        try container.decodeIfPresent(Bool.self, forKey: .openedByGroupOwner) ?? false
    }

    /// Writes the same keys the synthesized coding would, and counts the call. A test reads the
    /// count to show that a save or a change check encodes no tab. A test also checks the key set.
    public func encode(to encoder: any Encoder) throws {
      TabEncodeProbe.record()

      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encodeIfPresent(workingDirectory, forKey: .workingDirectory)
      try container.encodeIfPresent(startDirectory, forKey: .startDirectory)
      try container.encodeIfPresent(scrollback, forKey: .scrollback)

      if openedByGroupOwner { try container.encode(true, forKey: .openedByGroupOwner) }
    }
  }

  /// Counts the encodes of a tab. It exists for tests, since no other count can tell a save that
  /// reuses each tab's kept record from one that encodes every tab again.
  enum TabEncodeProbe {
    private static let counter = OSAllocatedUnfairLock(initialState: 0)

    static func record() { counter.withLock { $0 += 1 } }

    static var count: Int { counter.withLock { $0 } }
  }

  public var mode: Mode
  public var command: String?
  public var tabs: [Tab]
  public var selectedTab: Int

  public init(mode: Mode, command: String? = nil, tabs: [Tab], selectedTab: Int = 0) {
    self.mode = mode
    self.command = command
    self.tabs = tabs
    self.selectedTab = selectedTab
  }

  public static let typeID = "terminal"

  /// The version of a payload with no marked tab. Version 2 added each tab's scrollback ID. Version
  /// 1 reads as tabs with none.
  public static let baseVersion = 2

  /// The version of a payload with a tab the pane's group owner opened. It adds that tab's mark,
  /// which an older build would read and drop on its next save, so it keeps the exact bytes of such
  /// a pane instead.
  public static let markVersion = 3

  /// The newest version this build reads.
  public static let currentVersion = markVersion

  /// The version a payload with these tabs is written at. A pane with no marked tab writes the
  /// base version, so an older build reads it as it always did.
  public static func version(writing tabs: [Tab]) -> Int {
    version(hasMarkedTab: tabs.contains { $0.openedByGroupOwner })
  }

  /// The version for a pane that knows only whether some open tab is marked, as the applet does.
  public static func version(hasMarkedTab: Bool) -> Int {
    hasMarkedTab ? markVersion : baseVersion
  }

  /// The description, with the closed tabs in its undo-only part when there are any. The payload
  /// is the same either way.
  public func appletDescription(closedTabs: [ClosedTab] = []) throws -> AppletDescription {
    AppletDescription(
      type: Self.typeID, version: Self.version(writing: tabs),
      payload: try JSONValue(encoding: self),
      undoState: closedTabs.isEmpty ? nil : AppletUndoState(UndoState(closedTabs: closedTabs)))
  }

  /// A tab the user closed, as undo needs it. The stamp orders it against every other close in the
  /// window. The index is where the tab sat after the close dialog returned.
  public struct ClosedTab: Equatable, Sendable, Encodable {
    public var stamp: UInt64
    public var index: Int
    public var title: String
    public var tab: Tab

    /// The tab's output as it closed, which the reopened tab shows above its first prompt, with its
    /// commands. It lives only in memory, with the rest of the undo state.
    public var scrollback: TerminalScrollback?

    public init(
      stamp: UInt64, index: Int, title: String, tab: Tab, scrollback: TerminalScrollback? = nil
    ) {
      self.stamp = stamp
      self.index = index
      self.title = title
      self.tab = tab
      self.scrollback = scrollback
    }

    private enum CodingKeys: String, CodingKey {
      case stamp
      case index
      case title
      case tab
      case scrollback
    }

    /// The text alone stands for the scrollback, so the Pane Inspector shows no command marks.
    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(stamp, forKey: .stamp)
      try container.encode(index, forKey: .index)
      try container.encode(title, forKey: .title)
      try container.encode(tab, forKey: .tab)
      try container.encodeIfPresent(scrollback?.text, forKey: .scrollback)
    }
  }

  /// Held as the value itself, since a closed tab's scrollback can be large and a description is
  /// made on every layout save. It is `Encodable` so the Pane Inspector can show it. Only the
  /// inspector encodes it, off the main thread.
  struct UndoState: Equatable, Sendable, Encodable {
    var closedTabs: [ClosedTab]
  }

  /// The closed tabs a description carries, newest first. A description with no undo-only part, or
  /// one this build cannot read, carries none. That part is never saved, so nothing older exists.
  public static func closedTabs(in description: AppletDescription) -> [ClosedTab] {
    guard description.type == typeID,
      let state = description.undoState?.value(as: UndoState.self)
    else { return [] }

    return state.closedTabs
  }

  /// Reads a description. A description of another type, a newer version, or a shape that does not
  /// decode is refused, and the caller keeps the original.
  public static func decode(_ description: AppletDescription) throws -> TerminalDescription {
    guard description.type == typeID else {
      throw AppletRestoreError.wrongType(expected: typeID, found: description.type)
    }

    guard description.version <= currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: currentVersion)
    }

    let decoded: TerminalDescription
    do {
      decoded = try description.payload.decoded(as: TerminalDescription.self)
    } catch {
      throw AppletRestoreError.corrupt("terminal description: \(error)")
    }

    guard !decoded.tabs.isEmpty else {
      throw AppletRestoreError.corrupt("terminal description has no tabs")
    }

    guard decoded.tabs.indices.contains(decoded.selectedTab) else {
      throw AppletRestoreError.corrupt("terminal description selects a missing tab")
    }

    return decoded
  }
}

/// What a terminal's restore step hands its build: the decoded description and the closed tabs an
/// undo reopen carries. It holds nothing the build still decodes. The one filesystem access is the
/// read of each shell tab's saved scrollback, which leaves the file in place. The session start
/// owns the directory check.
public struct TerminalRestoreValue: Sendable {
  let description: TerminalDescription
  let closedTabs: [TerminalDescription.ClosedTab]

  /// The saved scrollback of each tab, in tab order. Nil for a tab with none, and for every tab of a
  /// program description, whose files the build deletes unread.
  let scrollback: [TerminalScrollback?]

  public init(_ description: AppletDescription, scrollbackStore: ScrollbackStore? = nil) throws {
    let decoded = try TerminalDescription.decode(description)

    self.description = decoded
    closedTabs = TerminalDescription.closedTabs(in: description)

    scrollback = decoded.tabs.map { tab in
      guard decoded.mode == .shell,
        let id = tab.scrollback, let scrollbackStore
      else { return nil }

      return scrollbackStore.peek(id)
    }
  }
}
