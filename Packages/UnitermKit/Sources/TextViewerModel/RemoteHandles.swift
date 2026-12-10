import AppletKit
import Foundation

/// Why a load, a scroll, or a find did not finish. A code is a fixed word. It never carries a file
/// name, a path, or any text of the document, since the reply that holds it crosses to a program.
public enum RemoteFailure: String, Sendable, Equatable, CaseIterable {
  /// The file could not be found, opened, or read.
  case unreadable

  /// The file or the content is past a cap.
  case tooLarge = "too-large"

  /// The file is not a format the viewer shows, or is locked.
  case unsupported

  /// The document reader or the page could not turn the content into a view.
  case renderFailed = "render-failed"

  /// The Markdown page could not start.
  case viewerUnavailable = "viewer-unavailable"

  /// WebKit's content process ended while the page showed the content.
  case processEnded = "process-ended"
}

/// What a scroll or a find reports when it finishes. A field is nil when the command has no such
/// answer. None of it is document text.
public struct RemoteLanding: Equatable, Sendable {
  public var count: Int?
  public var capped: Bool?

  /// The match shown now, counted from zero.
  public var current: Int?
  public var anchor: TextViewerAnchor?

  public init(
    count: Int? = nil, capped: Bool? = nil, current: Int? = nil, anchor: TextViewerAnchor? = nil
  ) {
    self.count = count
    self.capped = capped
    self.current = current
    self.anchor = anchor
  }
}

/// How one command's effect ended.
public enum RemoteOutcome: Equatable, Sendable {
  case loaded
  case done(RemoteLanding)
  case failed(RemoteFailure)

  /// A newer command or load took the place of this one before it finished.
  case superseded
}

/// The results a pane keeps for the commands that changed it.
///
/// A command with an effect answers at once with a handle, and the result waits under that handle
/// for the `wait` command. The pane numbers its handles from one counter, but each tab holds its
/// own load slots and its own room. A load that ends in one tab never settles another tab's
/// handle, and a tab that fills its room never starves another. Each tab's room is small and holds
/// its newest results. When it is full, that tab's oldest finished one is dropped. A handle still
/// running is never dropped, so a command is refused before it starts when its tab has no room.
public struct RemoteHandleTable: Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable {
    case load, scroll, find
  }

  public struct Entry: Sendable, Equatable {
    public let id: Int
    public let kind: Kind

    /// The tab the handle belongs to, or nil for a handle that names none.
    public let tab: AppletTabID?
    public var outcome: RemoteOutcome?

    /// True for the load of Markdown a program sent, while it loads beside what the pane shows.
    /// The content is the caller's own, so a reply about it is never redacted by the scope of the
    /// file the pane keeps showing.
    public var isHeld = false

    public var isSettled: Bool { outcome != nil }
  }

  public static let capacity = 32

  public private(set) var entries: [Entry] = []

  private var activeLoads: [AppletTabID?: Int] = [:]
  private var asideLoads: [AppletTabID?: Int] = [:]
  private var nextID = 1

  public init() {}

  /// The handle of the load that is running in `tab` now, if a command started it.
  public func activeLoad(for tab: AppletTabID?) -> Int? { activeLoads[tab] }

  /// The handle of a program's content that loads beside what `tab` shows, while it does. A
  /// reload or a file's own load never settles it. Only its own commit, failure, or a later load
  /// of the same kind does.
  public func asideLoad(for tab: AppletTabID?) -> Int? { asideLoads[tab] }

  /// The handle of the load that is running for a handle that names no tab.
  public var activeLoad: Int? { activeLoad(for: nil) }

  /// The handle of an aside load that names no tab.
  public var asideLoad: Int? { asideLoad(for: nil) }

  /// True when `tab` can make a new handle, since it has a free slot or a finished entry to drop.
  public func hasRoom(for tab: AppletTabID? = nil) -> Bool {
    let mine = entries.filter { $0.tab == tab }

    return mine.count < Self.capacity || mine.contains { $0.isSettled }
  }

  public var hasRoom: Bool { hasRoom(for: nil) }

  /// Makes a handle for `tab`. Returns nil when the tab's room is full of handles still running.
  /// A held handle is a load that runs beside what the tab shows, so it does not become the tab's
  /// active load.
  public mutating func open(_ kind: Kind, held: Bool = false, tab: AppletTabID? = nil) -> Int? {
    let mine = entries.indices.filter { entries[$0].tab == tab }

    if mine.count >= Self.capacity {
      guard let oldest = mine.first(where: { entries[$0].isSettled }) else { return nil }

      entries.remove(at: oldest)
    }

    let id = nextID

    nextID += 1
    entries.append(Entry(id: id, kind: kind, tab: tab, outcome: nil, isHeld: held))

    if kind == .load {
      if held {
        asideLoads[tab] = id
      } else {
        activeLoads[tab] = id
      }
    }

    return id
  }

  /// Ends a closed tab's handles. Each one still running ends as superseded, and the tab's entries
  /// go. Returns the ids that were running, so the caller can answer their waits.
  public mutating func close(tab: AppletTabID) -> [Int] {
    let running = entries.filter { $0.tab == tab && !$0.isSettled }.map(\.id)

    entries.removeAll { $0.tab == tab }
    activeLoads[tab] = nil
    asideLoads[tab] = nil

    return running
  }

  public func entry(_ id: Int) -> Entry? {
    entries.first { $0.id == id }
  }

  /// Records how a handle ended. Returns false when the handle is unknown or already ended.
  @discardableResult
  public mutating func settle(_ id: Int, _ outcome: RemoteOutcome) -> Bool {
    guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].isSettled
    else { return false }

    entries[index].outcome = outcome

    let tab = entries[index].tab

    if activeLoads[tab] == id { activeLoads[tab] = nil }

    if asideLoads[tab] == id { asideLoads[tab] = nil }

    return true
  }

  /// Every handle still running.
  public var running: [Int] {
    entries.filter { !$0.isSettled }.map(\.id)
  }

  /// Every handle of `tab` still running.
  public func running(in tab: AppletTabID?) -> [Int] {
    entries.filter { $0.tab == tab && !$0.isSettled }.map(\.id)
  }

  /// What `wait` answers for a handle. A handle still running answers `pending`.
  ///
  /// A reply for a caller that may not see the pane's file carries no detail from it. A finished
  /// find or scroll answers `done` with nothing else, and every failure answers `unreadable`, so
  /// the caller cannot tell a missing file from a large one or a locked one. A held handle is
  /// about the caller's own content, so it is never redacted.
  public static func reply(for entry: Entry, redacted: Bool = false) -> JSONValue {
    let redacted = redacted && !entry.isHeld
    var fields: [String: JSONValue] = [:]

    switch entry.outcome {
    case nil:
      fields["state"] = .string("pending")

    case .loaded?:
      fields["state"] = .string("loaded")

    case .superseded?:
      fields["state"] = .string("superseded")

    case .failed(let failure)?:
      fields["state"] = .string("failed")
      fields["code"] = .string(redacted ? RemoteFailure.unreadable.rawValue : failure.rawValue)

    case .done(let landing)?:
      fields["state"] = .string("done")

      if redacted { break }

      if let count = landing.count { fields["count"] = .number(Double(count)) }

      if let capped = landing.capped { fields["capped"] = .bool(capped) }

      if let current = landing.current { fields["current"] = .number(Double(current)) }

      if let anchor = landing.anchor, let value = RemoteAnchor.json(of: anchor) {
        fields["anchor"] = value
      }
    }

    return .object(fields)
  }

  /// The reply of a handle that is still running, for a wait that ran out of time.
  public static let pendingReply: JSONValue = .object(["state": .string("pending")])
}
