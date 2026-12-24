import Darwin
import Foundation
import Synchronization

/// A directory that the resolver checked and found to be a directory on this machine, or the home
/// folder the resolver was given. Only the resolver in this file makes one, so a terminal launch
/// that asks for one cannot be handed a raw path.
///
/// The type has no `Codable` conformance and no string-literal conformance, so a saved layout or a
/// literal cannot forge one either. `scripts/check-resolved-directory.sh` keeps it that way.
public struct ResolvedDirectory: Sendable, Hashable {
  public let path: String

  fileprivate init(path: String) {
    self.path = path
  }
}

/// The directories an applet reports for itself, in the order the resolver tries them. A directory
/// an applet reports is only a hint. It may be gone, unreachable, or from another machine after an
/// ssh login.
public struct DirectoryHint: Sendable, Hashable {
  /// The directory the shell reported last, such as through OSC 7.
  public var reported: String?

  /// The directory the tab started in.
  public var starting: String?

  public init(reported: String? = nil, starting: String? = nil) {
    self.reported = reported
    self.starting = starting
  }
}

/// What a caller hands an applet factory as the place a new applet starts. A resolved directory
/// starts at once. A held path is checked off the main thread first, as the terminal does before
/// it starts a session.
public enum StartDirectory: Sendable, Hashable {
  case resolved(ResolvedDirectory)
  case held(String)

  public var path: String {
    switch self {
    case .resolved(let directory): return directory.path
    case .held(let path): return path
    }
  }
}

/// What an open or save panel starts in.
public enum PanelStart: Sendable, Equatable {
  /// The folder answered in time and is a directory.
  case folder(ResolvedDirectory)

  /// The panel starts in home. `didNotAnswer` names the folder that did not answer in time, or is
  /// nil when the folder was missing or never named.
  case home(ResolvedDirectory, didNotAnswer: String?)
}

/// Waits for the bound a panel gives its start folder. Tests replace it, so no test sleeps.
public typealias PanelWait = @Sendable () async -> Void

/// The one place the app checks a directory. Every directory a terminal starts in, every start folder
/// of an open or save panel, and every directory a script or layout names comes through it. File
/// Explorer panes check through a second instance, so their parked paths take no slot from those.
///
/// A check can park its thread for as long as a dead network mount takes to time out, and a hard
/// mount may never answer. A check therefore runs on a dispatch queue, never on the main thread
/// and never on Swift's cooperative pool. Checks of one path share one check in flight.
///
/// At most `maximumChecksInFlight` distinct paths are checked at once, so parked paths cannot use
/// up every thread. A check beyond the bound waits in the order it arrived for a slot to free. It is
/// never refused, since a refusal would send a shell to home without the user's press. A live local
/// folder still answers while up to `maximumChecksInFlight - 1` other paths are parked.
///
/// A waiting check stays in line when its task is cancelled. Only `checkUnlessCancelled` withdraws
/// one, for a caller that cancels when nothing wants the answer.
public final class DirectoryResolver: Sendable {
  public typealias Exists = @Sendable (String) -> Bool

  /// The bound on distinct paths checked at once.
  public static let defaultMaximumChecksInFlight = 8

  /// The longest a panel waits for its start folder to answer.
  public static let panelBound: Duration = .seconds(2)

  /// What the panel waits on in the app. A cancelled wait ends early.
  public static let twoSeconds: PanelWait = {
    try? await Task.sleep(for: panelBound)
  }

  /// The home folder. It is the last fallback of every order, and it needs no check, so the
  /// "Start in Home Folder" press and the REPL use it with no wait.
  public let home: ResolvedDirectory

  public let maximumChecksInFlight: Int

  /// Names one waiting caller, so its wait can be withdrawn and no other's.
  private final class Waiter: Sendable {}

  private struct Parked {
    var path: String
    var waiter: Waiter
    var continuation: CheckedContinuation<Bool, Never>
  }

  private struct State {
    var running: [String: [CheckedContinuation<Bool, Never>]] = [:]
    var queued: [Parked] = []
  }

  private let exists: Exists
  private let queue: DispatchQueue
  private let state = Mutex(State())

  public init(
    exists: @escaping Exists = DirectoryResolver.isLocalDirectory,
    home: String = NSHomeDirectory(),
    maximumChecksInFlight: Int = DirectoryResolver.defaultMaximumChecksInFlight,
    queue: DispatchQueue = DispatchQueue(
      label: "dev.uniterm.directory-resolver", qos: .userInitiated, attributes: .concurrent)
  ) {
    self.exists = exists
    self.home = ResolvedDirectory(path: home)
    self.maximumChecksInFlight = max(1, maximumChecksInFlight)
    self.queue = queue
  }

  /// True when the path is a directory on this machine. A stat that follows links. It blocks for as
  /// long as the file system takes, so call it only from the resolver's queue.
  public static func isLocalDirectory(_ path: String) -> Bool {
    var info = stat()

    return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
  }

  /// The first path of the hint that is absolute and a directory: the reported one, then the
  /// starting one. Home when neither is.
  public func resolve(_ hint: DirectoryHint) async -> ResolvedDirectory {
    for candidate in [hint.reported, hint.starting] {
      if let found = await check(candidate) { return found }
    }

    return home
  }

  /// Asked of the first byte, since a name that starts with a combining mark makes one character
  /// with the slash before it.
  private static func isAbsolute(_ path: String) -> Bool { path.utf8.first == UInt8(ascii: "/") }

  /// The directory when the path is absolute and a directory, and nil otherwise. A script or a
  /// layout that names a directory uses this, and refuses the call on nil.
  public func check(_ path: String?) async -> ResolvedDirectory? {
    guard let path, Self.isAbsolute(path) else { return nil }

    guard await isDirectory(path, waiter: Waiter()) else { return nil }

    return ResolvedDirectory(path: path)
  }

  /// `check`, for a caller that cancels its task once nothing wants the answer. A cancelled call
  /// that has not started never starts, and returns nil at once. A check already running cannot be
  /// ended, so its caller waits for it as before. Other callers waiting on the same path keep their
  /// places.
  ///
  /// The call takes its place in line on its caller's actor, before it first suspends. A caller that
  /// asks for one folder after another therefore has them checked in that order.
  public func checkUnlessCancelled(
    _ path: String, isolation: isolated (any Actor)? = #isolation
  ) async -> ResolvedDirectory? {
    guard Self.isAbsolute(path) else { return nil }

    let waiter = Waiter()
    // The closure names `isolation` so that it stays on the caller's actor with the call.
    let found = await withTaskCancellationHandler {
      await isDirectory(path, waiter: waiter, unlessCancelled: true, isolation: isolation)
    } onCancel: {
      withdraw(waiter)
    }

    return found ? ResolvedDirectory(path: path) : nil
  }

  /// Where a panel starts. The folder answers within `wait`, or the panel starts in home. A folder
  /// that answers late is dropped, so a panel that already opened in home is neither moved nor
  /// followed by a second one. A path that is not absolute is never checked.
  public func panelStart(
    for path: String?, wait: @escaping PanelWait = DirectoryResolver.twoSeconds
  ) async -> PanelStart {
    guard let path, Self.isAbsolute(path) else { return .home(home, didNotAnswer: nil) }

    let home = self.home

    return await withCheckedContinuation { continuation in
      let race = PanelRace(continuation)

      race.add(
        Task.detached { [self] in
          let found = await check(path)
          race.finish(found.map { .folder($0) } ?? .home(home, didNotAnswer: nil))
        })

      race.add(
        Task.detached {
          await wait()
          race.finish(.home(home, didNotAnswer: path))
        })
    }
  }

  private func isDirectory(
    _ path: String, waiter: Waiter, unlessCancelled: Bool = false,
    isolation: isolated (any Actor)? = #isolation
  ) async -> Bool {
    await withCheckedContinuation(isolation: isolation) { continuation in
      let start = state.withLock { state -> Bool in
        // A cancel that came before this lock found nothing to withdraw, so it is seen here.
        if unlessCancelled, Task.isCancelled {
          continuation.resume(returning: false)
          return false
        }

        if state.running[path] != nil {
          state.running[path]?.append(continuation)
          return false
        }

        if state.running.count >= maximumChecksInFlight {
          state.queued.append(Parked(path: path, waiter: waiter, continuation: continuation))
          return false
        }

        state.running[path] = [continuation]
        return true
      }

      if start { launch(path) }
    }
  }

  private func withdraw(_ waiter: Waiter) {
    let withdrawn = state.withLock { state -> CheckedContinuation<Bool, Never>? in
      guard let index = state.queued.firstIndex(where: { $0.waiter === waiter }) else { return nil }

      return state.queued.remove(at: index).continuation
    }

    withdrawn?.resume(returning: false)
  }

  private func launch(_ path: String) {
    queue.async { [self] in
      finish(path, answer: exists(path))
    }
  }

  private func finish(_ path: String, answer: Bool) {
    var answered: [CheckedContinuation<Bool, Never>] = []
    var started: [String] = []

    state.withLock { state in
      answered = state.running.removeValue(forKey: path) ?? []

      while state.running.count < maximumChecksInFlight, !state.queued.isEmpty {
        let next = state.queued.removeFirst()

        if state.running[next.path] != nil {
          state.running[next.path]?.append(next.continuation)
        } else {
          state.running[next.path] = [next.continuation]
          started.append(next.path)
        }
      }
    }

    for continuation in answered { continuation.resume(returning: answer) }
    for path in started { launch(path) }
  }
}

/// The two sides of a panel's wait. The first to finish resumes the panel and ends the other.
private final class PanelRace: Sendable {
  private struct State {
    var continuation: CheckedContinuation<PanelStart, Never>?
    var tasks: [Task<Void, Never>] = []
    var done = false
  }

  private let state: Mutex<State>

  init(_ continuation: CheckedContinuation<PanelStart, Never>) {
    state = Mutex(State(continuation: continuation))
  }

  func add(_ task: Task<Void, Never>) {
    let cancel = state.withLock { state -> Bool in
      state.tasks.append(task)
      return state.done
    }

    if cancel { task.cancel() }
  }

  func finish(_ answer: PanelStart) {
    let (continuation, tasks) = state.withLock {
      state -> (CheckedContinuation<PanelStart, Never>?, [Task<Void, Never>]) in
      guard !state.done else { return (nil, []) }

      state.done = true
      let continuation = state.continuation
      state.continuation = nil
      return (continuation, state.tasks)
    }

    for task in tasks { task.cancel() }
    continuation?.resume(returning: answer)
  }
}
