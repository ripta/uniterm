import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import LookupTestSupport
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// Folders that exist only here: each path with what a listing of it finds. A path not named fails
/// with `ENOENT`.
final class FakeFolders: Sendable {
  private struct State {
    var entries: [String: [FolderEntry]]
    var failures: [String: Int32] = [:]
    var listed: [String] = []
  }

  private let state: Mutex<State>

  init(_ entries: [String: [FolderEntry]]) {
    state = Mutex(State(entries: entries))
  }

  var listed: [String] { state.withLock { $0.listed } }

  func recover(_ path: String) {
    state.withLock { $0.failures[path] = nil }
  }

  func set(_ path: String, to entries: [FolderEntry]) {
    state.withLock { $0.entries[path] = entries }
  }

  func fail(_ path: String, with code: Int32) {
    state.withLock { $0.failures[path] = code }
  }

  var lister: FolderLister { lister(settingApplies: false) }

  func lister(
    settingApplies: Bool, watching: FolderWatching? = nil, info: FakeInfo? = nil,
    reach: FakeReach? = nil, shares: [String] = [],
    dragWaiting: @escaping DragWaiting = DragCheck.systemWaiting
  ) -> FolderLister {
    FolderLister(
      read: { [self] path, _, report in
        let (failure, entries) = state.withLock { state in
          state.listed.append(path)

          return (state.failures[path], state.entries[path])
        }

        if let failure { return failure }
        guard let entries else { return ENOENT }

        report(.opened(realPath: path))
        if !entries.isEmpty { report(.entries(entries)) }

        return 0
      },
      info: info, settingApplies: { _ in settingApplies }, watching: watching, reach: reach,
      shares: shares, dragWaiting: dragWaiting)
  }
}

/// A pane in a window of its own, with a host that records what it is told.
@MainActor
struct ExplorerPane {
  let applet: FileExplorerApplet
  let host = RecordingHost()
  let window: NSWindow

  var view: FileExplorerView { applet.explorer }
  var titles: [String] { applet.publishedTabs.all.map(\.title) }
  var table: NSTableView { view.listing.tableView }
  var tab: ExplorerTab { applet.tab }

  init(
    _ folder: String, lister: FolderLister, home: ResolvedDirectory = testHome,
    scheduler: any WatchScheduler = ManualScheduler(), width: CGFloat = 500, height: CGFloat = 300,
    held: Bool = false
  ) {
    // A held folder is one the pane still has to check.
    applet = FileExplorerApplet(
      start: held ? .held(folder) : .resolved(.testing(folder)), home: home, lister: lister,
      times: .system,
      subscribe: TimeChangeObserver.system, scheduler: scheduler)
    applet.host = host

    // A test of a drag that is refused sets its own. A loaded machine can take longer to answer
    // than the app waits.
    applet.tab.patience = 60

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    applet.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView = applet.view
    applet.view.layoutSubtreeIfNeeded()
  }

  /// Gives the pane the keyboard, starts it, and waits for its listing. A pane that gained focus
  /// after its listing would list its folder again.
  func open() async {
    applet.focus()
    await applet.settle()
    applet.start(origin: .user)
    await applet.settle()
  }

  var names: [String] { view.listing.entries.map(\.name) }

  var picked: [String] {
    table.selectedRowIndexes.map { view.listing.entries[$0].name }
  }

  /// Picks rows as a user's click would, which the table reports.
  func pick(_ names: String...) {
    let rows = view.listing.entries.indices.filter { names.contains(view.listing.entries[$0].name) }
    table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
  }

  func press(
    _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
    isRepeat: Bool = false
  ) throws {
    let event = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: isRepeat, keyCode: keyCode))

    window.firstResponder?.keyDown(with: event)
  }

  /// Clicks `row` through the table's own tracking, with the release sent only once `during` has run
  /// inside it. The window stands far off screen, since a table tracks only in a window on screen.
  func trackedClick(row: Int, during: @escaping @MainActor () -> Void = {}) throws {
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFront(nil)

    let rect = table.rect(ofRow: row)
    let point = table.convert(NSPoint(x: rect.minX + 40, y: rect.midY), to: nil)
    let number = window.windowNumber

    func event(_ type: NSEvent.EventType) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1))
    }

    // A release an earlier press left queued would end this one at once.
    while NSApplication.shared.nextEvent(
      matching: [.leftMouseUp, .leftMouseDragged, .leftMouseDown], until: nil, inMode: .default,
      dequeue: true) != nil
    {}

    let press = try event(.leftMouseDown)
    nonisolated(unsafe) let release = try event(.leftMouseUp)
    var fired = 0

    // A timer of the common modes runs only while the press is tracked, or after it has returned.
    let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        fired += 1
        if fired == 1 { during() }

        // Nothing else ends a press that is still tracked.
        precondition(fired < 600, "the press never ended")
        NSApplication.shared.postEvent(release, atStart: false)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    defer { timer.invalidate() }

    table.mouseDown(with: press)
    XCTAssertGreaterThan(fired, 0, "the press was not tracked until its release")
  }

  func pressReturn() async throws {
    try press("\r", keyCode: 36)
    await applet.settle()
  }
}
