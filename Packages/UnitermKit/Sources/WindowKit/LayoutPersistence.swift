import AppletKit
import Foundation
import LayoutKit
import OSLog
import StatusKit

/// Restores the saved layout at launch and keeps it saved while the app runs.
///
/// It owns the layout store for one app. At launch it takes the single-writer lock, reads the file
/// off the main thread, and opens the saved windows, or one default window when there is nothing to
/// restore. It then saves after every layout change once the changes stop for a moment, and at once
/// on quit.
///
/// The read decodes the file and prepares each applet's typed restore value on a thread of its own.
/// It moves nothing aside. The main thread commits the launch once it has seen that no quit is
/// pending, so a quit during the read leaves the file where it is. Opening the windows and
/// calling the completion happen in one main-actor turn, with no suspension between them, so no
/// path reaches an app command in a window that the launch has not finished.
///
/// Saving stays off while the launch runs, so a half-restored layout never replaces the file. It
/// stays off for the whole run when this instance could not take the lock, or when the file could
/// not be set aside. The file is then left exactly as it was.
@MainActor
public final class LayoutPersistence {
  /// What the launch did, for tests and the log.
  public enum Outcome: Equatable, Sendable {
    /// The saved windows were restored.
    case restored(windows: Int)

    /// There was nothing to restore, or the file was set aside. A default window opened.
    case fresh

    /// Another running instance owns the layout. A default window opened, and nothing is saved.
    case secondInstance

    /// The layout could not be read or kept safe. A default window opened, and nothing is saved.
    case unavailable
  }

  /// How a launch ended.
  public enum LaunchEnd: Sendable {
    /// The windows are open. The outcome says which.
    case finished(Outcome)

    /// A quit came during the read. No window opened and nothing moved. The quit has been
    /// answered.
    case quit

    /// Not even a default window opened.
    case failed(any Error)
  }

  /// What a request to quit found.
  public enum QuitRequest: Equatable {
    /// No read runs. The caller handles the quit itself.
    case notReading

    /// The read runs. The quit waits for it, and the reply is called once the launch has ended.
    case holding

    /// A quit already waits. This one changes nothing.
    case alreadyHolding
  }

  /// What the window's layout slot says in a second instance. The state holds for as long as the
  /// instance runs, in every window, so it is a slot and not a message.
  static let secondInstanceText =
    "Another uniterm is running, so this window's layout is not saved."

  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "layout")

  private let store: LayoutStore
  private let windows: WindowSet
  private let saver: LayoutSaver
  private let afterLaunch: @MainActor (@escaping @MainActor () -> Void) -> Void
  private let restorers: AppletRestorers
  private let readHold: @Sendable () -> Void
  private let maintenance: [any AppletMaintenance]
  private let tidyQueue = DispatchQueue(label: "dev.uniterm.layout-tidy", qos: .utility)

  private var readInFlight = false
  private var quitReply: (@MainActor () -> Void)?

  /// True once the maintenance hooks heard that this instance holds the lock, until they hear that
  /// it lets the lock go. A second instance never sets it, so it runs no hook.
  private var maintains = false

  /// When this launch began, before it took the lock. A file the launch's own panes write is newer.
  private var launchStartedAt = Date()

  /// Stops the launch's tidy, once it has started.
  private var launchTidyStop: AppletMaintenanceStop?

  /// The stack of the thread that reads the layout. The decode recurses with the file's nesting, so
  /// the thread gets at least as much stack as the main thread, not a secondary thread's default.
  static var readStackSize: Int { max(Thread.main.stackSize, 8 << 20) }

  /// `directory` holds the layout file. The debounce is how long the layout must stay unchanged
  /// before it is written. `restorers` turn each saved description into an applet. `readHold`
  /// runs on the read's thread after the launch marker is written and before any applet is
  /// prepared. The app passes nothing but a debug hook. `maintenance` keeps the files applets
  /// store beside the layout.
  public convenience init(
    directory: URL, windows: WindowSet, restorers: AppletRestorers, debounce: TimeInterval = 1,
    maintenance: [any AppletMaintenance] = [], readHold: @escaping @Sendable () -> Void = {}
  ) {
    self.init(
      store: LayoutStore(directory: directory), windows: windows, restorers: restorers,
      debounce: debounce, maintenance: maintenance, readHold: readHold)
  }

  init(
    store: LayoutStore, windows: WindowSet, restorers: AppletRestorers = AppletRestorers([]),
    debounce: TimeInterval = 1,
    scheduler: @escaping LayoutScheduler = LayoutSaver.defaultScheduler,
    afterLaunch: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { action in
      DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
    },
    maintenance: [any AppletMaintenance] = [],
    readHold: @escaping @Sendable () -> Void = {}
  ) {
    self.store = store
    self.windows = windows
    self.afterLaunch = afterLaunch
    self.restorers = restorers.adding(LauncherApplet.restoration)
    self.readHold = readHold
    self.maintenance = maintenance

    saver = LayoutSaver(
      debounce: debounce, scheduler: scheduler,
      snapshot: { windows.savedLayout() },
      write: { [store] layout in try store.save(layout) },
      onFailure: { error in
        Self.logger.error("the layout was not saved: \(String(describing: error))")
        windows.post(
          level: .error, text: "The layout was not saved: \(error)")
      })
  }

  /// `~/Library/Application Support/uniterm`, where the layout file lives.
  public static func defaultDirectory() throws -> URL {
    try LayoutStore.defaultDirectory()
  }

  /// Opens the windows for this launch, and calls `completion` once they are open. The completion
  /// runs on the main actor, in the same turn that opened the windows. It runs at once when the
  /// launch never reads: another instance owns the layout, or the folder cannot be locked.
  ///
  /// `.failed` means not even a default window opened. Such a launch is not a crash, so it clears
  /// the launch marker and does not count toward the bound.
  ///
  /// `hasPendingOpen` is asked each time the launch is about to open a default window. When it says
  /// yes, the launch opens none, because a routed open waits to make the window. Whoever holds that
  /// open must open a window if it ends with none. A restored window still opens as saved.
  public func launch(
    hasPendingOpen: @escaping @MainActor () -> Bool = { false },
    completion: @escaping @MainActor (LaunchEnd) -> Void
  ) {
    precondition(!readInFlight, "a launch is already reading")

    launchStartedAt = Date()

    let writer: Bool

    do {
      writer = try store.acquire()
    } catch {
      finish(completion) {
        try self.openDefault(
          .unavailable, level: .error,
          notice: "The layout could not be restored or saved: \(error)",
          hasPendingOpen: hasPendingOpen)
      }

      return
    }

    guard writer else {
      windows.setWindowState(.layoutNotSaved, text: Self.secondInstanceText)

      finish(completion) {
        try self.openDefault(
          .secondInstance, level: .info, notice: nil, hasPendingOpen: hasPendingOpen)
      }

      return
    }

    maintains = true

    for hook in maintenance { hook.launchWillRestore(directory: store.directory) }

    readInFlight = true

    let store = store
    let restorers = restorers
    let hold = readHold

    let reader = Thread {
      let result = Result<LaunchRead<[RestoredWindow]>, any Error> {
        try store.readForLaunch(
          afterMarker: hold,
          prepare: { layout in
            layout.windows.map { RestoredWindow.preparing($0, restorers: restorers) }
          })
      }

      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self.readEnded(result, hasPendingOpen: hasPendingOpen, completion: completion)
        }
      }
    }

    reader.name = "dev.uniterm.layout-read"
    reader.stackSize = Self.readStackSize
    reader.qualityOfService = .userInitiated
    reader.start()
  }

  /// The launch as an async call, for callers that wait on its end.
  public func launch(hasPendingOpen: @escaping @MainActor () -> Bool = { false }) async
    -> LaunchEnd
  {
    await withCheckedContinuation { continuation in
      launch(hasPendingOpen: hasPendingOpen) { continuation.resume(returning: $0) }
    }
  }

  /// Whether a quit waits for the read. A caller that can reach `NSApp.terminate` by another route
  /// drops a second terminate while this holds, since AppKit would otherwise end the process.
  public var isHoldingQuit: Bool { quitReply != nil }

  /// Asks the read to hold a quit. While a read runs, the quit waits for it, and `reply` is called
  /// once the launch has ended without opening a window. The first reply is kept, and a second
  /// request neither replaces it nor cancels the quit.
  public func requestQuit(_ reply: @escaping @MainActor () -> Void) -> QuitRequest {
    guard readInFlight else { return .notReading }

    guard quitReply == nil else { return .alreadyHolding }

    quitReply = reply
    return .holding
  }

  private func finish(
    _ completion: @MainActor (LaunchEnd) -> Void, _ open: () throws -> Outcome
  ) {
    do {
      completion(.finished(try open()))
    } catch {
      completion(.failed(error))
    }
  }

  /// The commit, on the main thread. A quit that came during the read ends the launch here with no
  /// window, no move, and the marker at its earlier count.
  private func readEnded(
    _ result: Result<LaunchRead<[RestoredWindow]>, any Error>,
    hasPendingOpen: @escaping @MainActor () -> Bool,
    completion: @escaping @MainActor (LaunchEnd) -> Void
  ) {
    readInFlight = false

    if let reply = quitReply {
      quitReply = nil

      if case .success(let read) = result {
        store.abandonLaunch(markerBefore: read.markerBefore)
      }

      releaseLock()
      completion(.quit)
      reply()
      return
    }

    switch result {
    case .failure(let error):
      releaseLock()

      finish(completion) {
        try self.openDefault(
          .unavailable, level: .error,
          notice: "The layout could not be restored or saved: \(error)",
          hasPendingOpen: hasPendingOpen)
      }

    case .success(let read):
      commit(read, hasPendingOpen: hasPendingOpen, completion: completion)
    }
  }

  private func commit(
    _ read: LaunchRead<[RestoredWindow]>, hasPendingOpen: @escaping @MainActor () -> Bool,
    completion: @escaping @MainActor (LaunchEnd) -> Void
  ) {
    let outcome: Outcome

    do {
      switch read {
      case .restored(let layout, let prepared, _):
        outcome = try restore(layout, prepared: prepared, hasPendingOpen: hasPendingOpen)

      case .fresh:
        outcome = try openDefault(
          .fresh, level: .warning, notice: nil, hasPendingOpen: hasPendingOpen)

      case .unusable, .crashBound:
        let notice: String?

        do {
          notice = try store.commitMoveAside(read)
        } catch {
          releaseLock()

          finish(completion) {
            try self.openDefault(
              .unavailable, level: .error,
              notice: "The layout could not be restored or saved: \(error)",
              hasPendingOpen: hasPendingOpen)
          }

          return
        }

        outcome = try openDefault(
          .fresh, level: .warning, notice: notice, hasPendingOpen: hasPendingOpen)
      }
    } catch {
      store.finishLaunch()
      releaseLock()
      completion(.failed(error))
      return
    }

    windows.onLayoutChange = { [weak self] in self?.saver.layoutDidChange() }
    saver.enable()
    startTidy(.launch(startedAt: launchStartedAt))

    completion(.finished(outcome))
    afterLaunch { [store] in store.finishLaunch() }
  }

  /// Blocks until every write started so far has finished. A save runs on a background queue, so
  /// a test that reads the file after a debounce waits here first.
  func waitForWrites() {
    saver.waitForWrites()
  }

  /// Blocks until the tidy the launch started has finished.
  func waitForTidy() {
    tidyQueue.sync {}
  }

  /// Writes the layout now, waits for it to reach the disk, stops further saves, and lets go of the
  /// lock. Quitting calls it, so a change made an instant before the quit is still on disk.
  ///
  /// When this instance saves, each applet hears that the app is quitting first, so its last
  /// description can hold what it saves only at quit.
  ///
  /// The files applets keep beside the layout finish their writes next, before the lock goes. They
  /// are tidied only when the final layout save reached the disk. A layout file that failed to save
  /// may name too few of them, and the tidy would remove a live pane's file.
  ///
  /// The quit never waits for the launch's tidy. It stops it, which waits at most for one removal
  /// under way. The quit's own tidy runs on the main thread within `LayoutDescriptionScan.Limit.quit`,
  /// and a folder past it is left to the next launch's tidy.
  public func saveForQuit() {
    let saving = saver.isEnabled

    if saving {
      windows.prepareLayoutForQuit()
    }

    saver.saveNow()

    let saved = saver.waitForWrites()

    if maintains {
      launchTidyStop?.stop()

      for hook in maintenance { hook.finishWrites() }

      if saving && saved { runQuitTidy() }
    }

    saver.disable()
    windows.onLayoutChange = nil
    releaseLock()
  }

  /// Tells the hooks that nothing more is written, then lets go of the lock.
  private func releaseLock() {
    if maintains {
      for hook in maintenance { hook.disableWrites() }

      maintains = false
    }

    store.release()
  }

  /// Starts the launch's tidy on its own queue, so the launch's windows never wait for it. It reads
  /// every layout file with no bound. The quit stops it.
  private func startTidy(_ phase: AppletMaintenancePhase) {
    guard maintains, !maintenance.isEmpty else { return }

    let hooks = maintenance
    let stop = AppletMaintenanceStop()
    let directory = store.directory
    let context = AppletMaintenanceContext(
      directory: directory, phase: phase, stop: stop,
      descriptions: { type in
        LayoutDescriptionScan.scan(
          directory: directory, type: type, shouldStop: { stop.isStopped })
      })

    launchTidyStop = stop

    tidyQueue.async {
      for hook in hooks { hook.run(context) }
    }
  }

  /// Runs the quit's tidy now, on the main thread, within the quit's bound.
  private func runQuitTidy() {
    guard !maintenance.isEmpty else { return }

    let directory = store.directory
    let context = AppletMaintenanceContext(
      directory: directory, phase: .quit,
      descriptions: { type in
        LayoutDescriptionScan.scan(directory: directory, type: type, limit: .quit)
      })

    for hook in maintenance { hook.run(context) }
  }

  // MARK: Restore

  /// Opens every window of the layout in file order. A window the reader kept as bytes opens as a
  /// stand-in window. Opening cannot fail, since the reader is the one check of whether this build
  /// can use a window. A launch with no readable window also opens a default one.
  private func restore(
    _ layout: SavedLayout, prepared: [RestoredWindow], hasPendingOpen: () -> Bool
  ) throws -> Outcome {
    var ready = prepared.makeIterator()
    var opened = 0

    windows.keptMembers = layout.keptMembers

    for entry in layout.entries {
      switch entry {
      case .window:
        guard let restored = ready.next() else { continue }

        windows.open(restoring: restored)
        opened += 1

      case .kept(let kept):
        windows.open(keeping: kept)
      }
    }

    if opened == 0 && !hasPendingOpen() {
      try windows.open()
    }

    return .restored(windows: opened)
  }

  private func openDefault(
    _ outcome: Outcome, level: StatusLevel, notice: String?, hasPendingOpen: () -> Bool
  ) throws -> Outcome {
    if !hasPendingOpen() {
      try windows.open()
    }

    if let notice {
      windows.post(level: level, text: notice)
    }

    return outcome
  }
}
