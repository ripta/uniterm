import Foundation

/// The restorable state of a browser pane.
///
/// It is inert. Each tab holds the last committed URL and title, and one tab is selected. It holds
/// no back or forward history, no form data, and no website data. The payload has a tab array and a
/// selected tab from the first version, so adding tabs to the pane needs no version bump.
///
/// The applet wraps this in the layout file's description envelope. This type has no AppKit and
/// no applet types, so its rules test on their own.
public struct BrowserDescription: Codable, Equatable, Sendable {
  public static let typeID = "browser"

  /// The version of a payload with no marked tab.
  public static let baseVersion = 1

  /// The version of a payload with a tab the pane's group owner opened. It adds that tab's mark,
  /// which an older build would read and drop on its next save, so it keeps the exact bytes of such
  /// a pane instead.
  public static let markVersion = 2

  /// The newest version this build reads. A change an older build cannot round-trip bumps it.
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

  /// The longest title kept. A page chooses its title, and the layout file holds it.
  public static let maximumTitleCharacters = 512

  /// The longest URL kept, in UTF-8 bytes. A longer one is not stored.
  public static let maximumURLBytes = 32 * 1024

  public struct Tab: Codable, Equatable, Sendable {
    /// The last committed URL. Nil for a tab that has loaded nothing.
    public var url: String?

    public var title: String?

    /// True when the owner of the pane's group opened the tab. It records who opened the tab and
    /// grants nothing. A description written before this field existed reads as false, and a
    /// false value is left out of the coding. A tab-set file never holds it. Version 2 added it.
    public var openedByGroupOwner: Bool

    public init(url: String? = nil, title: String? = nil, openedByGroupOwner: Bool = false) {
      self.url = url
      self.title = title
      self.openedByGroupOwner = openedByGroupOwner
    }

    private enum CodingKeys: String, CodingKey {
      case url
      case title
      case openedByGroupOwner
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)

      url = try container.decodeIfPresent(String.self, forKey: .url)
      title = try container.decodeIfPresent(String.self, forKey: .title)
      openedByGroupOwner =
        try container.decodeIfPresent(Bool.self, forKey: .openedByGroupOwner) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)

      try container.encodeIfPresent(url, forKey: .url)
      try container.encodeIfPresent(title, forKey: .title)

      if openedByGroupOwner { try container.encode(true, forKey: .openedByGroupOwner) }
    }

    /// The tab as a closed-tab entry keeps it. The mark never comes back with Reopen Closed Tab.
    public var forClosedEntry: Tab {
      Tab(url: url, title: title)
    }
  }

  /// The most closed tabs a pane remembers. A policy value with no setting, equal to the window's
  /// pane undo depth.
  public static let closedTabDepth = 20

  /// A tab the user closed, as undo needs it. The stamp orders it against every other close in the
  /// window. The index is where the tab sat. The interaction state is WebKit's opaque history and
  /// scroll record. It stays in memory with the window's undo state, and a layout file never holds
  /// it.
  public struct ClosedTab: Codable, Equatable, Sendable {
    public var stamp: UInt64
    public var index: Int
    public var title: String
    public var tab: Tab
    public var interactionState: Data?

    public init(stamp: UInt64, index: Int, title: String, tab: Tab, interactionState: Data?) {
      self.stamp = stamp
      self.index = index
      self.title = title
      self.tab = tab
      self.interactionState = interactionState
    }
  }

  /// The undo-only part of a description: the closed tabs, newest first, and WebKit's history record
  /// for each open tab. A pane that closes and reopens takes its tabs' history back from the second.
  /// The records line up with `tabs` by index, and nil marks a tab with no history to bring back.
  /// A layout file never holds either part. The part lives in memory with the window's undo state,
  /// so it carries no version of its own.
  public struct UndoState: Codable, Equatable, Sendable {
    public var closedTabs: [ClosedTab]
    public var tabStates: [Data?]

    public init(closedTabs: [ClosedTab], tabStates: [Data?] = []) {
      self.closedTabs = closedTabs
      self.tabStates = tabStates
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)

      closedTabs = try container.decodeIfPresent([ClosedTab].self, forKey: .closedTabs) ?? []
      tabStates = try container.decodeIfPresent([Data?].self, forKey: .tabStates) ?? []
    }

    /// Whether there is nothing to bring back, so the description carries no undo-only part.
    public var isEmpty: Bool {
      closedTabs.isEmpty && tabStates.allSatisfy { $0 == nil }
    }
  }

  public var tabs: [Tab]

  /// The index of the selected tab in `tabs`.
  public var selected: Int

  public init(tabs: [Tab] = [Tab()], selected: Int = 0) {
    self.tabs = tabs
    self.selected = selected
  }

  /// Why a payload was not accepted. The caller keeps the original bytes.
  public enum Failure: Error, Equatable {
    case newerVersion(found: Int, supported: Int)
    case corrupt(String)
  }

  /// Checks the version and the shape of a payload this build decoded. A later version is refused
  /// so its bytes survive a round trip. A version below 1 never existed.
  public func validated(version: Int) throws(Failure) -> BrowserDescription {
    guard version <= Self.currentVersion else {
      throw .newerVersion(found: version, supported: Self.currentVersion)
    }

    guard version >= 1 else {
      throw .corrupt("browser description has version \(version)")
    }

    guard !tabs.isEmpty else {
      throw .corrupt("browser description has no tab")
    }

    guard tabs.indices.contains(selected) else {
      throw .corrupt("browser description selects tab \(selected) of \(tabs.count)")
    }

    return self
  }

  /// A title cut to the bound, or nil when empty.
  public static func boundedTitle(_ title: String?) -> String? {
    guard let title, !title.isEmpty else { return nil }

    return String(title.prefix(maximumTitleCharacters))
  }

  /// The string to store for a committed URL. Nil when the URL is one no restore would load, or one
  /// over the bound, and the caller then keeps what it held.
  public static func storableURL(_ url: URL?) -> String? {
    guard let url, SchemePolicy.isLoadable(url) else { return nil }

    let text = url.absoluteString

    return text.utf8.count <= maximumURLBytes ? text : nil
  }
}
