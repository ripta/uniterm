import Darwin
import FileWatching
import Foundation

/// A looking whose answers a test writes, for what a real disk cannot be made to do: a drive that
/// stops answering, a helper that crashes, and one that uniterm ends.
///
/// Every name is watched and holds a file unless the test says otherwise. An answer that is held
/// comes once the test releases it, or as unchecked when its asker is cancelled.
public final class ScriptedFileLooking: FileLooking, @unchecked Sendable {
  public struct Call: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
      case watch
      case look
    }

    public var kind: Kind
    public var path: String
    public var ask: FileAsk
  }

  private let lock = NSLock()
  private var recorded: [Call] = []
  private var watches: [String: FileWatchAnswer] = [:]
  private var looks: [String: FileLookAnswer] = [:]
  private var holding: Set<String> = []
  private var held: [Int: (path: String, resume: () -> Void)] = [:]
  private var numbers = 0
  private var handles: [Handle] = []
  private var holdNotice: (@Sendable () -> Void)?

  /// Called each time an answer is held, so a test awaits the hold.
  public var onHold: (@Sendable () -> Void)? {
    get { lock.withLock { holdNotice } }
    set { lock.withLock { holdNotice = newValue } }
  }

  public init() {}

  /// A file of its own for each path, the same on every look.
  public static func file(_ path: String, mode: UInt32 = 0o100644, size: UInt64 = 1)
    -> FileSignature
  {
    FileSignature(
      device: 1, inode: path.utf8.reduce(5381) { $0 &* 33 &+ UInt64($1) }, size: size, seconds: 0,
      nanoseconds: 0, mode: mode, owner: 501, group: 20)
  }

  public var calls: [Call] { lock.withLock { recorded } }

  public func watched(_ path: String) -> Int {
    calls.filter { $0.kind == .watch && $0.path == path }.count
  }

  /// How many handles run: made and not stopped.
  public var runningHandles: Int { lock.withLock { handles.filter { !$0.isStopped }.count } }

  /// How many times a handle was renewed.
  public var renewals: Int { lock.withLock { handles.reduce(0) { $0 + $1.renewals } } }

  public var heldCount: Int { lock.withLock { held.count } }

  public func answerWatch(of path: String, with answer: FileWatchAnswer?) {
    lock.withLock { watches[path] = answer }
  }

  public func answerLook(of path: String, with answer: FileLookAnswer?) {
    lock.withLock { looks[path] = answer }
  }

  /// Holds the answers about `path` until `release`, as a drive that stopped answering does.
  public func hold(_ path: String) {
    lock.withLock { _ = holding.insert(path) }
  }

  public func release(_ path: String) {
    let waiting = lock.withLock {
      holding.remove(path)

      let waiting = held.filter { $0.value.path == path }

      for number in waiting.keys { held[number] = nil }

      return waiting.values.map(\.resume)
    }

    for resume in waiting { resume() }
  }

  /// Tells the running watches of `path` of an event.
  public func send(_ event: FileNameEvent, from path: String) {
    let watching = lock.withLock { handles.filter { $0.path == path && !$0.isStopped } }

    for handle in watching { handle.report(event) }
  }

  public func makeWatch(
    report: @escaping @Sendable (FileNameEvent) -> Void
  ) -> any FileWatchHandle {
    let handle = Handle(lock: lock, report: report)

    lock.withLock { handles.append(handle) }

    return handle
  }

  public func watch(_ path: String, on handle: any FileWatchHandle, ask: FileAsk) async
    -> FileWatchAnswer
  {
    lock.withLock {
      (handle as? Handle)?.path = path
      recorded.append(Call(kind: .watch, path: path, ask: ask))
    }

    guard await waitIfHeld(path) else { return .unchecked }

    return lock.withLock { watches[path] ?? .watching }
  }

  public func look(_ path: String, ask: FileAsk) async -> FileLookAnswer {
    lock.withLock { recorded.append(Call(kind: .look, path: path, ask: ask)) }

    guard await waitIfHeld(path) else { return .unchecked }

    return lock.withLock { looks[path] ?? .found(Self.file(path)) }
  }

  /// False when the asker was cancelled while it waited.
  private func waitIfHeld(_ path: String) async -> Bool {
    let number = lock.withLock {
      numbers += 1

      return numbers
    }

    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let isHeld = lock.withLock {
          guard holding.contains(path), !Task.isCancelled else { return false }

          held[number] = (path, { continuation.resume() })

          return true
        }

        if isHeld { onHold?() } else { continuation.resume() }
      }
    } onCancel: {
      lock.withLock { held.removeValue(forKey: number) }?.resume()
    }

    return !Task.isCancelled
  }

  private final class Handle: FileWatchHandle, @unchecked Sendable {
    private let lock: NSLock
    let report: @Sendable (FileNameEvent) -> Void

    // Guarded by the looking's lock.
    var path = ""
    var isStopped = false
    var renewals = 0

    init(lock: NSLock, report: @escaping @Sendable (FileNameEvent) -> Void) {
      self.lock = lock
      self.report = report
    }

    func stop() {
      lock.withLock { isStopped = true }
    }

    func renew() {
      lock.withLock { renewals += 1 }
    }
  }
}
