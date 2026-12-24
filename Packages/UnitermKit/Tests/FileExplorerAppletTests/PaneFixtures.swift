import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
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

  func lister(settingApplies: Bool, watching: FolderWatching? = nil) -> FolderLister {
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
      settingApplies: { _ in settingApplies }, watching: watching)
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
    _ folder: String, lister: FolderLister, directories: DirectoryResolver = .testing(),
    scheduler: any WatchScheduler = ManualScheduler(), width: CGFloat = 500, height: CGFloat = 300
  ) {
    applet = FileExplorerApplet(
      start: .resolved(.testing(folder)), directories: directories, lister: lister, times: .system,
      subscribe: TimeChangeObserver.system, scheduler: scheduler)
    applet.host = host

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

  func pressReturn() async throws {
    try press("\r", keyCode: 36)
    await applet.settle()
  }
}
