import Darwin
import Foundation
import HelperWire

/// Where a helper executable is. The app finds it inside its own bundle.
public struct HelperLocation: Sendable, Equatable {
  public var url: URL?

  public init(url: URL?) {
    self.url = url
  }

  /// The helper named `name` in the app bundle, at `Contents/Helpers/<name>`. A debug build also
  /// honors the environment variable `debugOverride`, so a test can name another build of the
  /// helper. A release build never reads it, so the environment cannot swap a decoder.
  public static func bundled(named name: String, debugOverride: String) -> HelperLocation {
    #if DEBUG
      if let path = getenv(debugOverride).flatMap({ String(validatingCString: $0) }), !path.isEmpty
      {
        return HelperLocation(url: URL(fileURLWithPath: path))
      }
    #endif

    return HelperLocation(
      url: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)"))
  }
}

/// What a helper's reader thread reports, in order.
public enum HelperRead<Message: Sendable>: Sendable {
  case message(Message)
  case violation(String)

  /// The connection is over: the helper closed it, or something here did. The helper has been sent
  /// SIGKILL, and may not have exited yet.
  case closed

  /// The helper has not exited for a while after `closed`. A process stuck in a call to a drive
  /// that does not answer can stay until the call returns, and nothing ends it sooner.
  case exitDelayed

  /// The helper is gone. The status is the raw `waitpid` status.
  case exited(Int32)
}

/// How a helper that has ended is reaped. A test supplies its own, to hold back an exit.
public struct HelperReaping: Sendable {
  /// Reaps a child that has exited and returns its raw `waitpid` status, without waiting. Nil
  /// while it has not exited.
  public var reap: @Sendable (pid_t) -> Int32?

  /// How long after `closed` a helper that has not exited is reported as `exitDelayed`.
  public var exitDelay: Duration

  public init(reap: @escaping @Sendable (pid_t) -> Int32?, exitDelay: Duration = .seconds(2)) {
    self.reap = reap
    self.exitDelay = exitDelay
  }

  public static let system = HelperReaping(reap: { pid in
    var status: Int32 = 0

    while true {
      let result = waitpid(pid, &status, WNOHANG)

      if result == pid { return status }
      if result == 0 { return nil }

      // Something else reaped it, so there is no status left to wait for.
      if errno != EINTR { return 0 }
    }
  })
}

/// A running helper: its process, its end of the socket, and the thread that reads it. Every helper
/// shares this spawn, reap, and footprint code.
///
/// The helper gets only the socketpair, on a fixed descriptor, and a minimal environment. Every
/// other descriptor of the app, ptys and sockets included, is closed in the child. The helper
/// exits when the socket closes. One stuck in a call to a drive that does not answer can outlive
/// the app until that call returns.
///
/// Once the connection is over, no thread waits for the exit. A process event source reaps the
/// helper whenever it does exit.
public final class HelperProcess: @unchecked Sendable {
  public let pid: pid_t
  public let socket: FramedSocket

  private let reaping: HelperReaping
  private let lock = NSLock()
  private var reaped = false

  private init(pid: pid_t, socket: FramedSocket, reaping: HelperReaping) {
    self.pid = pid
    self.socket = socket
    self.reaping = reaping
  }

  public static func spawn(
    executable: URL, reaping: HelperReaping = .system
  ) throws -> HelperProcess {
    let (parent, child) = try FramedSocket.pair()

    // The child end moves above the fixed descriptor first, so the dup2 below never names the
    // descriptor it already has.
    let spare = fcntl(child.rawDescriptor, F_DUPFD_CLOEXEC, 10)

    guard spare >= 0 else { throw WireError.io(errno) }

    defer { Darwin.close(spare) }

    var attributes: posix_spawnattr_t?
    var actions: posix_spawn_file_actions_t?

    posix_spawnattr_init(&attributes)
    posix_spawn_file_actions_init(&actions)

    defer {
      posix_spawnattr_destroy(&attributes)
      posix_spawn_file_actions_destroy(&actions)
    }

    var allSignals = sigset_t()
    var noSignals = sigset_t()
    sigfillset(&allSignals)
    sigemptyset(&noSignals)

    posix_spawnattr_setsigdefault(&attributes, &allSignals)
    posix_spawnattr_setsigmask(&attributes, &noSignals)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

    for standard in Int32(0)...2 {
      posix_spawn_file_actions_addopen(&actions, standard, "/dev/null", O_RDWR, 0)
    }

    posix_spawn_file_actions_adddup2(&actions, spare, HelperChannel.socketDescriptor)

    let path = executable.path
    let arguments = [strdup(path), nil]
    let environment = [strdup("PATH=/usr/bin:/bin"), nil]

    defer {
      for pointer in arguments + environment { free(pointer) }
    }

    var pid: pid_t = 0
    let status = posix_spawn(&pid, path, &actions, &attributes, arguments, environment)

    guard status == 0 else { throw WireError.io(status) }

    return HelperProcess(pid: pid, socket: parent, reaping: reaping)
  }

  /// Starts the reader thread. `bodyLimit` gives the most bytes a frame of a type may declare right
  /// now. `decode` turns a frame into a message and throws for one the app refuses. `deliver` is
  /// called in order: each message from the reader thread, then `closed`, then `exitDelayed` if the
  /// exit is slow, and last `exited`, which never comes for a helper that never exits.
  public func startReading<Message: Sendable>(
    threadName: String,
    bodyLimit: @escaping @Sendable (UInt8) -> Int,
    decode: @escaping @Sendable (UInt8, Data) throws -> Message,
    deliver: @escaping @Sendable (HelperRead<Message>) -> Void
  ) {
    startReading(
      threadName: threadName,
      read: { [socket] in
        let frame = try socket.readFrame(limit: bodyLimit)

        return try decode(frame.type, frame.body)
      }, deliver: deliver)
  }

  /// The same, for a connection that reads its own messages. `read` throws `WireError.closed` at
  /// the end of the stream, and anything else for what it refuses.
  public func startReading<Message: Sendable>(
    threadName: String,
    read: @escaping @Sendable () throws -> Message,
    deliver: @escaping @Sendable (HelperRead<Message>) -> Void
  ) {
    let thread = Thread { [self] in
      readLoop(read: read, deliver: deliver)
    }

    thread.name = threadName
    thread.stackSize = 1 << 20
    thread.start()
  }

  private func readLoop<Message: Sendable>(
    read: @Sendable () throws -> Message,
    deliver: @escaping @Sendable (HelperRead<Message>) -> Void
  ) {
    while true {
      do {
        deliver(.message(try read()))
      } catch WireError.closed {
        break
      } catch {
        deliver(.violation("\(error)"))
        break
      }
    }

    kill()
    deliver(.closed)

    ExitWatch(
      delay: reaping.exitDelay,
      reap: { [self] in reapIfExited() },
      delayed: { deliver(.exitDelayed) },
      exited: { deliver(.exited($0)) }
    ).start(pid: pid)
  }

  /// The flag is set under the lock that `kill` signals under, in the same hold as the reap, so a
  /// signal can never reach a pid that the system has handed to another process.
  private func reapIfExited() -> Int32? {
    lock.lock()
    defer { lock.unlock() }

    let status = reaping.reap(pid)

    if status != nil { reaped = true }

    return status
  }

  /// Ends the process and wakes the reader. Safe to call more than once and after exit. Returns
  /// whether it sent a signal.
  @discardableResult
  public func kill() -> Bool {
    lock.lock()

    let signalled = !reaped && Darwin.kill(pid, SIGKILL) == 0

    lock.unlock()
    socket.shutdownAndClose()

    return signalled
  }

  /// The helper's physical footprint in bytes, or nil when it cannot be read.
  public func footprint() -> Int? {
    usage()?.ri_phys_footprint.asInt
  }

  /// The most the helper's footprint has been since it started.
  public func peakFootprint() -> Int? {
    usage()?.ri_lifetime_max_phys_footprint.asInt
  }

  private func usage() -> rusage_info_current? {
    lock.lock()
    let gone = reaped
    lock.unlock()

    guard !gone else { return nil }

    return Self.usage(ofPID: pid)
  }

  /// The physical footprint in bytes of any process this user may inspect, or nil when it cannot
  /// be read. A helper that something else started, such as a terminal, is read through its pid.
  /// The caller makes sure the pid still names the process it means.
  public static func footprint(ofPID pid: pid_t) -> Int? {
    usage(ofPID: pid)?.ri_phys_footprint.asInt
  }

  private static func usage(ofPID pid: pid_t) -> rusage_info_current? {
    var info = rusage_info_current()

    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
      }
    }

    return result == 0 ? info : nil
  }
}

/// Waits for one helper to exit, with no thread held. Everything it does runs on its queue.
private final class ExitWatch: @unchecked Sendable {
  private let queue = DispatchQueue(label: "uniterm.helper.exit")
  private let delay: Duration
  private let reap: @Sendable () -> Int32?
  private let delayed: @Sendable () -> Void
  private let exited: @Sendable (Int32) -> Void
  private var source: (any DispatchSourceProcess)?
  private var delayTimer: (any DispatchSourceTimer)?
  private var retry: (any DispatchSourceTimer)?

  init(
    delay: Duration, reap: @escaping @Sendable () -> Int32?,
    delayed: @escaping @Sendable () -> Void, exited: @escaping @Sendable (Int32) -> Void
  ) {
    self.delay = delay
    self.reap = reap
    self.delayed = delayed
    self.exited = exited
  }

  /// The sources hold this object until the exit, so nothing else needs to.
  func start(pid: pid_t) {
    queue.async { [self] in
      let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)

      source.setEventHandler { self.look(again: .milliseconds(1)) }
      self.source = source
      source.activate()

      // It may have exited before the source was armed.
      if finishIfExited() { return }

      let timer = DispatchSource.makeTimerSource(queue: queue)

      timer.schedule(deadline: .now() + delay.seconds)
      timer.setEventHandler {
        self.delayTimer?.cancel()
        self.delayTimer = nil

        if !self.finishIfExited() { self.delayed() }
      }
      delayTimer = timer
      timer.activate()
    }
  }

  /// The exit notice can come a moment before the process can be reaped, so this looks again,
  /// at longer and longer intervals.
  private func look(again interval: Duration) {
    retry?.cancel()
    retry = nil

    guard source != nil, !finishIfExited() else { return }

    let timer = DispatchSource.makeTimerSource(queue: queue)

    timer.schedule(deadline: .now() + interval.seconds)
    timer.setEventHandler { self.look(again: min(interval * 2, .seconds(1))) }
    retry = timer
    timer.activate()
  }

  private func finishIfExited() -> Bool {
    guard source != nil else { return true }
    guard let status = reap() else { return false }

    source?.cancel()
    delayTimer?.cancel()
    retry?.cancel()
    source = nil
    delayTimer = nil
    retry = nil
    exited(status)

    return true
  }
}

extension Duration {
  fileprivate var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}

extension HelperProcess {
  /// Says how a `waitpid` status ended, for the pane's message.
  public static func describe(status: Int32) -> String {
    let signal = status & 0x7F

    if signal == 0 {
      return "exited with status \((status >> 8) & 0xFF)"
    }

    return "was ended by signal \(signal)"
  }
}

extension UInt64 {
  fileprivate var asInt: Int { Int(clamping: self) }
}
