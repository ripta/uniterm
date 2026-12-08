import AppKit
import FileRouting
import Foundation

/// Holds the commands and entry points that arrive before the launch finishes, then replays them
/// as the launch would have run them with no wait.
///
/// While the launch runs, no window exists to take a command. A restored window that shows later
/// takes key from whatever ran. So every app command waits, except Quit, which must work while the
/// launch has no bound.
///
/// `finish` activates the app, then replays the commands in arrival order. The launch has made its
/// own window decision by then. Nothing here counts as a pending open, so the default window
/// decision is the one a launch with no waiting commands makes.
///
/// A held command is replayed by ID. The replay reads the active window and its focused pane when
/// it runs, not when the command arrived. A command that needs a window or a pane is not held.
/// With no window key during the launch, it has nothing to run on.
///
/// A held Dock click answers AppKit that it was handled. It replays as a click that opens a window
/// only when none is open, so a restored launch ends with its saved windows alone.
///
/// A held Hide, and a Hide that came from outside the app such as the Dock menu's, apply once
/// after the whole replay. The activate undoes a Hide, and so does any replayed command that shows
/// a window and activates the app, such as Settings or an open.
///
/// Opens from Finder that arrive before the open coordinator exists are kept here and handed to it
/// when it connects. The coordinator holds them from there until the launch ends.
@MainActor
public final class LaunchGate {
  enum Held: Equatable {
    case command(CommandID)
    case reopen
  }

  /// What waits, in arrival order.
  private(set) var held: [Held] = []

  /// True once the launch has finished and the held items have replayed.
  public private(set) var isFinished = false

  /// Runs an app command the way a menu click would, now. The command menu sets it, so the replay
  /// asks for the active window when it runs.
  public var runCommand: @MainActor (CommandID) -> Void = { _ in }

  /// Opens a window when none is open, and says whether one opened.
  public var openIfNone: @MainActor () -> Bool = { false }

  private var draining = false
  private var hideAfterReplay = false
  private var hideObserver: (any NSObjectProtocol)?
  private let center: NotificationCenter
  private let hide: @MainActor () -> Void
  private let activate: @MainActor () -> Void

  private var earlyOpens: [(urls: [URL], sender: SenderIdentity?)] = []
  private var openSink: (@MainActor ([URL], SenderIdentity?) -> Void)?

  /// `center` announces a Hide, `hide` hides the app, and `activate` brings it forward. The gate
  /// owns the order of the activate before the replay, so tests pass their own.
  public init(
    center: NotificationCenter = .default,
    hide: @escaping @MainActor () -> Void = { NSApp.hide(nil) },
    activate: @escaping @MainActor () -> Void = { NSApp.activate() }
  ) {
    self.center = center
    self.hide = hide
    self.activate = activate

    hideObserver = center.addObserver(
      forName: NSApplication.didHideNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.appDidHide() }
    }
  }

  isolated deinit {
    if let hideObserver {
      center.removeObserver(hideObserver)
    }
  }

  // MARK: Commands

  /// Holds an app command until the launch finishes, and says whether it did. A held command has
  /// not run. Quit is never held.
  func hold(_ id: CommandID) -> Bool {
    guard !isFinished, id != .quit else { return false }

    held.append(.command(id))
    return true
  }

  // MARK: Dock click

  /// The answer to a click on the Dock icon. It is true when AppKit should go on with its own
  /// handling, and false when the click was handled. A click during the launch waits, and AppKit
  /// is told it was handled.
  public func shouldHandleReopen() -> Bool {
    guard isFinished else {
      held.append(.reopen)
      return false
    }

    return !openIfNone()
  }

  // MARK: Opens

  /// Takes the files of one open event. They wait here until the coordinator connects.
  public func receiveOpen(_ urls: [URL], from sender: SenderIdentity?) {
    guard let openSink else {
      earlyOpens.append((urls, sender))
      return
    }

    openSink(urls, sender)
  }

  /// Connects the coordinator that takes opens, and hands it the ones that came first.
  public func connectOpens(_ sink: @escaping @MainActor ([URL], SenderIdentity?) -> Void) {
    openSink = sink

    for early in earlyOpens {
      sink(early.urls, early.sender)
    }

    earlyOpens = []
  }

  // MARK: Finish

  /// Activates the app, ends the hold, and replays what waited, in arrival order. A command that
  /// arrives during the replay goes to the end of the line. A Hide, held or from outside, applies
  /// once at the end.
  public func finish() {
    guard !isFinished, !draining else { return }

    draining = true
    activate()

    while !held.isEmpty {
      switch held.removeFirst() {
      case .command(.hideApp): hideAfterReplay = true
      case .command(let id): runCommand(id)
      case .reopen: _ = openIfNone()
      }
    }

    draining = false
    isFinished = true

    if let hideObserver {
      center.removeObserver(hideObserver)
      self.hideObserver = nil
    }

    if hideAfterReplay {
      hideAfterReplay = false
      hide()
    }
  }

  private func appDidHide() {
    guard !isFinished, !draining else { return }

    hideAfterReplay = true
  }
}
