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

/// Who asks about a folder. A terminal's own check is told apart, since places are kept for it on
/// each drive, so that other lookups that are stuck do not hold back a new terminal.
public enum FolderAsker: Sendable, Hashable {
  case terminal

  /// A script, a layout, or a panel.
  case other
}

/// One question the resolver puts to whatever looks folders up.
public struct FolderQuestion: Sendable, Hashable {
  public var path: String
  public var asker: FolderAsker

  /// True only for a user's own Try Again or Reload, which does not wait for a helper that is
  /// started again after crashes.
  public var skipsRestartWait: Bool

  public init(path: String, asker: FolderAsker = .other, skipsRestartWait: Bool = false) {
    self.path = path
    self.asker = asker
    self.skipsRestartWait = skipsRestartWait
  }
}

/// What a lookup of one folder found. It holds no `ResolvedDirectory`, so whatever looks folders up
/// cannot make one.
public enum FolderVerdict: Sendable, Equatable {
  case folder

  /// Not there, or not a folder.
  case notFolder

  /// Nothing may be concluded about the path. The text says why, and names no path.
  case unchecked(String)
}

/// What a check of a named folder found.
public enum DirectoryCheck: Sendable, Equatable {
  case folder(ResolvedDirectory)
  case notFolder
  case unchecked(String)
}

/// Where a terminal starts, by the order of its hint.
public enum DirectoryStart: Sendable, Equatable {
  case start(ResolvedDirectory)

  /// A folder of the hint could not be checked. Nothing after it was tried, and home was not taken,
  /// since a shell must not start somewhere else on a guess.
  case unchecked(path: String, reason: String)
}

/// What an open or save panel starts in.
public enum PanelStart: Sendable, Equatable {
  /// The folder answered in time and is a directory.
  case folder(ResolvedDirectory)

  /// The panel starts in home.
  case home(ResolvedDirectory, because: PanelFallback)
}

/// Why a panel does not start in the folder it was given.
public enum PanelFallback: Sendable, Equatable {
  /// The folder is not there, or none was named.
  case noFolder

  /// The folder did not answer in time.
  case didNotAnswer(String)

  case unchecked(path: String, reason: String)
}

/// Waits for the bound a panel gives its start folder. Tests replace it, so no test sleeps.
public typealias PanelWait = @Sendable () async -> Void

/// The one place the app turns a path into a checked directory. Every directory a terminal starts
/// in, every start folder of an open or save panel, and every directory a script or layout names
/// comes through it. File Explorer panes check their folders through the lookup helpers, and take
/// only its `home`.
///
/// The resolver looks at no file itself. It asks the `Look` it was given, which in the app asks the
/// lookup helpers, so a drive that stops answering holds no thread of the app's.
///
/// Callers that ask the same question while it is out share one lookup. A caller whose task is
/// cancelled stops waiting at once, and the lookup is cancelled when its last caller leaves.
public final class DirectoryResolver: Sendable {
  /// Looks one folder up. Its task is cancelled once nothing wants the answer.
  public typealias Look = @Sendable (FolderQuestion) async -> FolderVerdict

  /// The longest a panel waits for its start folder to answer.
  public static let panelBound: Duration = .seconds(2)

  /// What the panel waits on in the app. A cancelled wait ends early.
  public static let twoSeconds: PanelWait = {
    try? await Task.sleep(for: panelBound)
  }

  /// What a caller that stopped waiting is told.
  public static let cancelledReason = "The lookup was cancelled."

  /// The home folder. It is the last fallback of every order, and it needs no check, so the
  /// "Start in Home Folder" press and the REPL use it with no wait.
  public let home: ResolvedDirectory

  private struct Shared {
    var number: UInt64
    var waiters: [UInt64: CheckedContinuation<FolderVerdict, Never>]
    var lookup: Task<Void, Never>?
  }

  private struct State {
    var out: [FolderQuestion: Shared] = [:]
    var numbers: UInt64 = 0
  }

  private let look: Look
  private let state = Mutex(State())

  public init(look: @escaping Look, home: String = NSHomeDirectory()) {
    self.look = look
    self.home = ResolvedDirectory(path: home)
  }

  /// The first path of the hint that is absolute and a directory: the reported one, then the
  /// starting one. Home when neither is. A path that could not be checked ends the walk.
  public func resolve(
    _ hint: DirectoryHint, as asker: FolderAsker = .other, again: Bool = false
  ) async -> DirectoryStart {
    await folder(of: hint, as: asker, again: again) ?? .start(home)
  }

  /// The walk of `resolve` with no fall to home: nil when no path of the hint is a directory. It is
  /// for what uniterm does by itself, which never starts anything in home.
  public func folder(
    of hint: DirectoryHint, as asker: FolderAsker = .other, again: Bool = false
  ) async -> DirectoryStart? {
    for candidate in [hint.reported, hint.starting] {
      switch await check(candidate, as: asker, again: again) {
      case .folder(let found): return .start(found)
      case .notFolder: continue
      case .unchecked(let reason): return .unchecked(path: candidate ?? "", reason: reason)
      }
    }

    return nil
  }

  /// Asked of the first byte, since a name that starts with a combining mark makes one character
  /// with the slash before it.
  private static func isAbsolute(_ path: String) -> Bool { path.utf8.first == UInt8(ascii: "/") }

  /// Whether the path is absolute and a directory. A path that is not absolute is never looked up.
  public func check(
    _ path: String?, as asker: FolderAsker = .other, again: Bool = false
  ) async -> DirectoryCheck {
    guard let path, Self.isAbsolute(path) else { return .notFolder }

    let question = FolderQuestion(path: path, asker: asker, skipsRestartWait: again)

    switch await verdict(on: question) {
    case .folder: return .folder(ResolvedDirectory(path: path))
    case .notFolder: return .notFolder
    case .unchecked(let reason): return .unchecked(reason)
    }
  }

  /// Where a panel starts. The folder answers within `wait`, or the panel starts in home and the
  /// lookup is cancelled. So a panel that already opened in home is neither moved nor followed by a
  /// second one.
  public func panelStart(
    for path: String?, wait: @escaping PanelWait = DirectoryResolver.twoSeconds
  ) async -> PanelStart {
    guard let path, Self.isAbsolute(path) else { return .home(home, because: .noFolder) }

    let home = self.home

    let race = PanelRace()

    // A caller that no longer wants a panel withdraws the lookup at once.
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        race.begin(continuation)
        race.add(
          Task.detached { [self] in
            switch await check(path) {
            case .folder(let found):
              race.finish(.folder(found))
            case .notFolder:
              race.finish(.home(home, because: .noFolder))
            case .unchecked(let reason):
              race.finish(.home(home, because: .unchecked(path: path, reason: reason)))
            }
          })

        race.add(
          Task.detached {
            await wait()
            race.finish(.home(home, because: .didNotAnswer(path)))
          })
      }
    } onCancel: {
      race.finish(.home(home, because: .noFolder))
    }
  }

  private func verdict(
    on question: FolderQuestion, isolation: isolated (any Actor)? = #isolation
  ) async -> FolderVerdict {
    let waiter = state.withLock { state in
      state.numbers += 1

      return state.numbers
    }

    return await withTaskCancellationHandler {
      await withCheckedContinuation(isolation: isolation) { continuation in
        join(question, as: waiter, continuation)
      }
    } onCancel: {
      leave(question, waiter)
    }
  }

  /// How many callers wait on lookups that are out. A test reads it.
  package var waiterCount: Int {
    state.withLock { $0.out.values.reduce(0) { $0 + $1.waiters.count } }
  }

  private func join(
    _ question: FolderQuestion, as waiter: UInt64,
    _ continuation: CheckedContinuation<FolderVerdict, Never>
  ) {
    state.withLock { state in
      // A cancel that came before this lock found no one to take out, so it is seen here.
      if Task.isCancelled {
        continuation.resume(returning: .unchecked(Self.cancelledReason))
        return
      }

      if state.out[question] != nil {
        state.out[question]?.waiters[waiter] = continuation
        return
      }

      // The lookup is told apart by the number of its first caller. A later one of the same
      // question is then never answered by a lookup that was given up.
      var shared = Shared(number: waiter, waiters: [waiter: continuation], lookup: nil)

      shared.lookup = Task.detached(priority: .userInitiated) { [self, look] in
        finish(question, waiter, await look(question))
      }

      state.out[question] = shared
    }
  }

  private func leave(_ question: FolderQuestion, _ waiter: UInt64) {
    let (left, given) = state.withLock {
      state -> (CheckedContinuation<FolderVerdict, Never>?, Task<Void, Never>?) in
      guard let left = state.out[question]?.waiters.removeValue(forKey: waiter) else {
        return (nil, nil)
      }

      guard state.out[question]?.waiters.isEmpty == true else { return (left, nil) }

      return (left, state.out.removeValue(forKey: question)?.lookup)
    }

    given?.cancel()
    left?.resume(returning: .unchecked(Self.cancelledReason))
  }

  private func finish(_ question: FolderQuestion, _ number: UInt64, _ verdict: FolderVerdict) {
    let waiters = state.withLock { state -> [CheckedContinuation<FolderVerdict, Never>] in
      guard state.out[question]?.number == number else { return [] }

      return Array(state.out.removeValue(forKey: question)?.waiters.values ?? [:].values)
    }

    for waiter in waiters { waiter.resume(returning: verdict) }
  }
}

/// The two sides of a panel's wait. The first to finish resumes the panel and ends the other.
private final class PanelRace: Sendable {
  private struct State {
    var continuation: CheckedContinuation<PanelStart, Never>?
    var tasks: [Task<Void, Never>] = []
    var answer: PanelStart?
  }

  private let state = Mutex(State())

  /// Takes the panel's wait, and answers it at once when the race has ended already.
  func begin(_ continuation: CheckedContinuation<PanelStart, Never>) {
    let answer = state.withLock { state -> PanelStart? in
      if state.answer == nil { state.continuation = continuation }

      return state.answer
    }

    if let answer { continuation.resume(returning: answer) }
  }

  func add(_ task: Task<Void, Never>) {
    let cancel = state.withLock { state -> Bool in
      state.tasks.append(task)
      return state.answer != nil
    }

    if cancel { task.cancel() }
  }

  func finish(_ answer: PanelStart) {
    let (continuation, tasks) = state.withLock {
      state -> (CheckedContinuation<PanelStart, Never>?, [Task<Void, Never>]) in
      guard state.answer == nil else { return (nil, []) }

      state.answer = answer
      let continuation = state.continuation
      state.continuation = nil
      return (continuation, state.tasks)
    }

    for task in tasks { task.cancel() }
    continuation?.resume(returning: answer)
  }
}
