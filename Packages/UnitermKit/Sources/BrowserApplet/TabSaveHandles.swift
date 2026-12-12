import AppKit
import AppletKit

/// How a program's save of a pane's tabs settled, as `wait-save` reports it.
enum TabSaveOutcome: Equatable {
  /// The file was written at this path.
  case saved(String)

  /// The user cancelled the panel, and nothing was written.
  case cancelled

  /// Nothing usable was written. The message is the one the user saw.
  case failed(String)

  var reply: JSONValue {
    switch self {
    case .saved(let path): return .object(["outcome": .string("saved"), "path": .string(path)])
    case .cancelled: return .object(["outcome": .string("cancelled")])
    case .failed(let text):
      return .object(["outcome": .string("failed"), "message": .string(text)])
    }
  }
}

/// The save handles programs hold, shared by every browser pane of one app.
///
/// A handle names one save, from its panel to the end of its write, and then its outcome until the
/// handle is freed. A connection holds at most `perConnection` handles across all its panes. A new
/// one drops the connection's oldest settled handle at the cap, and a connection whose every
/// handle is still open has no room. A handle is never reused.
@MainActor
final class TabSaveHandles {
  static let perConnection = 32

  enum Phase {
    /// The panel is up. The session is nil only while the panel is being shown.
    case panel(SavePanelSession?)

    /// The user chose a file, and the write runs.
    case writing

    case settled(TabSaveOutcome)
  }

  final class Entry {
    let handle: String
    let caller: AppletCaller
    weak var applet: BrowserApplet?
    let window: ObjectIdentifier?
    var phase: Phase

    /// The one `wait-save` waiting on the handle.
    var waiting: PendingReply?

    init(
      handle: String, caller: AppletCaller, applet: BrowserApplet, window: ObjectIdentifier?
    ) {
      self.handle = handle
      self.caller = caller
      self.applet = applet
      self.window = window
      phase = .panel(nil)
    }

    var isSettled: Bool {
      if case .settled = phase { return true }

      return false
    }

    var holdsPanel: Bool {
      if case .panel = phase { return true }

      return false
    }
  }

  /// What a wait learns when its save ends before the outcome can be reported. It never says the
  /// save was undone, since the write may already have run.
  static let endedText =
    "The save ended before its outcome could be reported. A file the user chose may already be "
    + "written."

  private var entries: [String: Entry] = [:]
  private var order: [String] = []
  private var lastHandle: UInt64 = 0

  func entry(_ handle: String) -> Entry? { entries[handle] }

  /// How many handles the connection holds now, open or settled.
  func count(of caller: AppletCaller) -> Int {
    held(by: caller).count
  }

  private func held(by caller: AppletCaller) -> [Entry] {
    order.compactMap { entries[$0] }.filter { $0.caller == caller }
  }

  /// True when the connection may start another save: it holds fewer than the cap, or one of its
  /// handles has settled.
  func hasRoom(for caller: AppletCaller) -> Bool {
    let held = held(by: caller)

    return held.count < Self.perConnection || held.contains(where: \.isSettled)
  }

  /// True while a program's panel is up in the window.
  func hasPanel(in window: NSWindow) -> Bool {
    let key = ObjectIdentifier(window)

    return entries.values.contains { $0.window == key && $0.holdsPanel }
  }

  /// Adds a handle whose panel is about to show. It drops nothing, so a panel that fails to show
  /// costs the connection no settled handle. `admit` does that once the panel shows.
  func reserve(for caller: AppletCaller, in applet: BrowserApplet, window: NSWindow?) -> Entry {
    lastHandle += 1

    let entry = Entry(
      handle: "s\(lastHandle)", caller: caller, applet: applet,
      window: window.map(ObjectIdentifier.init))

    entries[entry.handle] = entry
    order.append(entry.handle)

    return entry
  }

  /// The panel showed. The connection's oldest settled handle goes when it is past the cap.
  func admit(_ entry: Entry, session: SavePanelSession) {
    if case .panel = entry.phase { entry.phase = .panel(session) }

    let held = held(by: entry.caller)

    if held.count > Self.perConnection, let oldest = held.first(where: \.isSettled) {
      remove(oldest.handle)
    }
  }

  @discardableResult
  func remove(_ handle: String) -> Entry? {
    order.removeAll { $0 == handle }

    return entries.removeValue(forKey: handle)
  }

  /// Records the outcome, and answers the waiting `wait-save`. A handle that was freed meanwhile
  /// takes nothing.
  func settle(_ handle: String, _ outcome: TabSaveOutcome) {
    guard let entry = entries[handle] else { return }

    entry.phase = .settled(outcome)

    let waiting = entry.waiting

    entry.waiting = nil
    waiting?.complete(outcome.reply)
  }

  /// The handles of one pane, for one caller or for every caller.
  func entries(of applet: BrowserApplet, caller: AppletCaller?) -> [Entry] {
    order.compactMap { entries[$0] }.filter {
      $0.applet === applet && (caller == nil || $0.caller == caller)
    }
  }
}
