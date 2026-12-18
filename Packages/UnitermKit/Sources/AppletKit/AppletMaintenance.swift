import Foundation

/// What an applet type keeps beside the layout file, and how it tidies it, as one app-wide hook.
///
/// An applet that stores files of its own beside the layout, such as a canvas's scene, has no
/// per-pane event that tells it when a file is no longer named anywhere. Undo can still reopen a
/// closed pane, and a kept-aside layout can still name a pane this launch never built. So the host
/// calls this hook at points only it knows: when the layout lock is taken, once the launch has
/// settled, and at quit.
///
/// Only the instance that holds the layout lock calls it. A second instance calls nothing, so it
/// never writes or removes such a file.
public protocol AppletMaintenance: Sendable {
  /// The applet type whose files the hook keeps.
  var typeID: String { get }

  /// The layout lock is held, and no applet has been built yet. The hook may write from now on.
  /// It is called on the main thread.
  func launchWillRestore(directory: URL)

  /// Tidies the type's files while the lock is held. The context names the phase and reads every
  /// saved description of the type. The hook removes nothing when the read is incomplete, and
  /// removes each file through the context's stop, so a stopped tidy removes nothing more.
  ///
  /// The launch's tidy runs off the main thread and does the full work. The quit's tidy runs on the
  /// main thread, so the hook bounds its own work there, as the host bounds the scan.
  func run(_ context: AppletMaintenanceContext)

  /// Writes what is pending and waits for every write to end. Quit calls it on the main thread
  /// before the quit's tidy and before the lock goes.
  func finishWrites()

  /// The lock is about to go, or the launch ended without it. Nothing is written afterwards.
  func disableWrites()
}

/// When a tidy runs.
public enum AppletMaintenancePhase: Sendable, Equatable {
  /// After the launch restored its windows and the layout saver started. A file this launch wrote
  /// is newer than `startedAt`, and the layout file may not name it yet, so the tidy spares it.
  case launch(startedAt: Date)

  /// After the final layout save at quit succeeded and every write finished. The layout file then
  /// names every file a live pane uses.
  case quit
}

/// Every saved description of one type that the layout folder's files hold, or why they could not
/// all be read.
public enum AppletDescriptionScan: Sendable, Equatable {
  /// Every description of the type in the current layout and in each kept-aside copy, as its
  /// version and payload.
  case complete([SavedDescriptionPayload])

  /// Some file, window, node, or description could not be read, so a description of the type may
  /// be missing from the list. A tidy removes nothing.
  case incomplete(String)
}

/// One saved description's version and payload, as the layout file holds them.
public struct SavedDescriptionPayload: Sendable, Equatable {
  public let version: Int
  public let payload: JSONValue

  public init(version: Int, payload: JSONValue) {
    self.version = version
    self.payload = payload
  }
}

/// Stops a tidy that runs off the main thread, so a quit never waits for it.
///
/// A tidy removes each file through `removeUnlessStopped`, which runs under the same lock that
/// `stop` takes. Once `stop` returns, the tidy removes nothing more, and only stops sooner than it
/// would have. Removing less is always safe.
public final class AppletMaintenanceStop: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false

  public init() {}

  public var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }

    return stopped
  }

  /// Stops the tidy. It waits at most for one removal already under way.
  public func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
  }

  /// Runs `remove` unless the tidy was stopped, and returns what it returned, or false.
  public func removeUnlessStopped(_ remove: () -> Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return stopped ? false : remove()
  }
}

/// What a tidy reads: the layout folder, the phase, and the saved descriptions of its type.
public struct AppletMaintenanceContext: Sendable {
  public let directory: URL
  public let phase: AppletMaintenancePhase

  /// Stops the tidy early. A quit stops the launch's tidy instead of waiting for it.
  public let stop: AppletMaintenanceStop

  private let scan: @Sendable (String) -> AppletDescriptionScan

  public init(
    directory: URL, phase: AppletMaintenancePhase, stop: AppletMaintenanceStop = .init(),
    descriptions scan: @escaping @Sendable (String) -> AppletDescriptionScan
  ) {
    self.directory = directory
    self.phase = phase
    self.stop = stop
    self.scan = scan
  }

  /// Reads the folder's layout files now and lists the descriptions of `type`. A quit reads them
  /// only within its bound, and answers incomplete past it.
  public func descriptions(ofType type: String) -> AppletDescriptionScan {
    scan(type)
  }
}
