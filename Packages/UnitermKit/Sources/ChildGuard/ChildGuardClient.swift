import ChildGuardWire
import Darwin
import Foundation
import HelperHost
import HelperWire
import OSLog
import ProcessInspection

/// The app's side of the guard: one helper process, in a session of its own, that ends the app's
/// children when the app dies without cleaning up.
///
/// The client keeps its own registry too. A helper that dies while the app runs is started again
/// and told every child again, so the children stay guarded. When no helper can start, the client
/// runs unguarded: it logs once, and `register` hands back nil.
///
/// No caller waits on the guard's socket. The helper's spawn and every write to it run in order on
/// one serial queue, and a callers' `register` and `unregister` only enqueue. The one wait is
/// `standDown`, which the app calls as it quits. It waits at most `standDownWait`. A write that the
/// guard does not take within `sendTimeout` fails, and the client treats that guard as dead and
/// starts another. So an unread socket delays the queue by that bound each time, and never the
/// caller.
public final class ChildGuardClient: ChildRegistrar, @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.uniterm.app", category: "child-guard")

  /// How many times a helper that died is started again.
  static let respawnLimit = 3

  /// How long a write to the guard may block the queue.
  static let sendTimeout: TimeInterval = 2

  /// How long the app's quit waits for the stand-down to reach the guard. When it runs out, the app
  /// exits with the stand-down unsent. The guard then sees the socket close and the app gone, and
  /// sweeps as for a crash. A child that an orderly quit would have spared, such as a `nohup` job
  /// that ignores the hangup, is then ended too.
  static let standDownWait: TimeInterval = 1

  private let location: HelperLocation
  private let grace: Duration?
  private let host = getpid()
  private let hostStarted = ProcessInspection.startTimeMicroseconds(of: getpid())

  /// Every spawn and every write happens here, in the order the calls were made.
  private let io = DispatchQueue(label: "uniterm.child-guard.io")

  private let state = NSCondition()
  private var connection: Connection?
  private var registry: [UInt32: ChildRegistration] = [:]
  private var acknowledged: Set<UInt32> = []
  private var lastID: UInt32 = 0
  private var respawns = 0
  private var stoodDown = false
  private var unguarded = false
  private var warned = false

  /// - Parameters:
  ///   - location: Where the guard's executable is.
  ///   - grace: How long the guard lets a child end before it kills it. Nil leaves the guard's own
  ///     default, which is two seconds.
  public init(location: HelperLocation, grace: Duration? = nil) {
    self.location = location
    self.grace = grace

    guard let url = location.url, FileManager.default.isExecutableFile(atPath: url.path) else {
      unguarded = true
      warnOnce("the child guard is missing, so children run unguarded")

      return
    }

    io.async { [self] in connect() }
  }

  /// The guard bundled in the app, at `Contents/Helpers/ChildGuard`. A debug build honors
  /// `UNITERM_CHILD_GUARD_HELPER`.
  public static func bundled() -> ChildGuardClient {
    ChildGuardClient(
      location: .bundled(named: "ChildGuard", debugOverride: "UNITERM_CHILD_GUARD_HELPER"))
  }

  /// True while the client has a helper, or is starting one.
  public var isGuarding: Bool {
    state.lock()
    defer { state.unlock() }

    return !unguarded
  }

  public func register(leader: pid_t, startedMicroseconds: Int, kind: ChildKind) -> UInt32? {
    guard Self.mayGuard(leader: leader, kind: kind) else { return nil }

    state.lock()

    guard !stoodDown, !unguarded else {
      state.unlock()

      return nil
    }

    lastID += 1

    let registration = ChildRegistration(
      id: lastID, pid: leader, startedMicroseconds: startedMicroseconds, kind: kind)

    registry[registration.id] = registration
    state.unlock()

    io.async { [self] in send(GuardMessage.register(registration).frame) }

    return registration.id
  }

  public func unregister(_ id: UInt32) {
    state.lock()

    let known = registry.removeValue(forKey: id) != nil

    acknowledged.remove(id)
    state.unlock()

    guard known else { return }

    io.async { [self] in send(GuardMessage.unregister(id: id).frame) }
  }

  /// Tells the guard the app is quitting in order, so it ends without signalling anything. The
  /// children then end the way they would without a guard: by the hangup, by their own exit, or by
  /// the app's own quit path.
  ///
  /// Waits at most `standDownWait` for the frame to leave. See that constant for a timeout.
  public func standDown() {
    state.lock()
    stoodDown = true
    state.unlock()

    let sent = DispatchSemaphore(value: 0)

    io.async { [self] in
      send(GuardMessage.standDown.frame)
      sent.signal()
    }

    if sent.wait(timeout: .now() + Self.standDownWait) == .timedOut {
      Self.log.warning("the stand-down did not reach the child guard in time")
    }
  }

  /// Whether the guard confirmed this registration. A test waits on it, so it kills the app only
  /// once the guard holds the child.
  package func waitUntilRegistered(_ id: UInt32, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)

    state.lock()
    defer { state.unlock() }

    while !acknowledged.contains(id) {
      guard state.wait(until: deadline) else { return acknowledged.contains(id) }
    }

    return true
  }

  package var helperPID: pid_t? {
    state.lock()
    defer { state.unlock() }

    return connection?.pid
  }

  /// A leader the guard must never signal: the app's own group or session, init, or a pid no process
  /// can have.
  static func mayGuard(leader: pid_t, kind: ChildKind) -> Bool {
    guard leader > 1 else { return false }

    switch kind {
    case .exec: return leader != getpgrp()
    case .terminal: return leader != getsid(0)
    }
  }

  // MARK: Helper

  private final class Connection: @unchecked Sendable {
    let pid: pid_t
    let socket: FramedSocket

    init(pid: pid_t, socket: FramedSocket) {
      self.pid = pid
      self.socket = socket
    }
  }

  /// Writes to the current helper. Runs on `io` only. A write that fails ends that helper's
  /// connection, and its reader then starts another.
  private func send(_ frame: Data) {
    state.lock()
    let current = connection
    state.unlock()

    guard let current else { return }

    if (try? current.socket.send(frame)) == nil {
      current.socket.shutdownAndClose()
    }
  }

  /// Starts the helper and its reader, and tells it every child the client holds. Runs on `io`
  /// only.
  private func connect() {
    state.lock()
    let give = stoodDown
    state.unlock()

    guard !give, let url = location.url else { return }

    do {
      let spawned = try Self.spawn(
        executable: url, host: host, hostStarted: hostStarted, grace: grace)
      let connection = Connection(pid: spawned.pid, socket: spawned.socket)

      var timeout = timeval(
        tv_sec: Int(Self.sendTimeout), tv_usec: 0)

      setsockopt(
        spawned.socket.rawDescriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout,
        socklen_t(MemoryLayout<timeval>.size))

      state.lock()
      self.connection = connection
      let held = registry.values.sorted { $0.id < $1.id }
      state.unlock()

      let thread = Thread { [self] in read(connection) }

      thread.name = "uniterm.child-guard.reader"
      thread.stackSize = 1 << 20
      thread.start()

      for registration in held {
        send(GuardMessage.register(registration).frame)
      }
    } catch {
      state.lock()
      unguarded = true
      state.unlock()

      warnOnce("the child guard did not start, so children run unguarded: \(error)")
    }
  }

  private func warnOnce(_ text: String) {
    guard !warned else { return }

    warned = true
    Self.log.warning("\(text, privacy: .public)")
  }

  private func read(_ connection: Connection) {
    while true {
      do {
        let frame = try connection.socket.readFrame(limit: GuardMessage.bodyLimit)

        if case .registered(let id) = try GuardMessage.decode(type: frame.type, body: frame.body) {
          state.lock()

          if registry[id] != nil { acknowledged.insert(id) }

          state.broadcast()
          state.unlock()
        }
      } catch {
        break
      }
    }

    connection.socket.shutdownAndClose()

    var status: Int32 = 0
    var result: pid_t

    repeat {
      result = waitpid(connection.pid, &status, 0)
    } while result < 0 && errno == EINTR

    state.lock()

    guard self.connection === connection else {
      state.unlock()

      return
    }

    self.connection = nil
    acknowledged = []
    state.broadcast()

    guard !stoodDown else {
      state.unlock()

      return
    }

    guard respawns < Self.respawnLimit else {
      unguarded = true
      state.unlock()
      Self.log.warning(
        "the child guard ended \(Self.respawnLimit + 1) times, so children run unguarded")

      return
    }

    respawns += 1
    state.unlock()

    Self.log.warning("the child guard ended, and starts again")
    io.async { [self] in connect() }
  }

  private static func spawn(
    executable: URL, host: pid_t, hostStarted: Int?, grace: Duration?
  ) throws -> (
    pid: pid_t, socket: FramedSocket
  ) {
    let (parent, child) = try FramedSocket.pair()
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

    // A session of its own keeps the guard out of the app's group and session. A crash that takes
    // the app's terminal or a hangup to its session does not reach the guard.
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_SETSID))

    for standard in Int32(0)...2 {
      posix_spawn_file_actions_addopen(&actions, standard, "/dev/null", O_RDWR, 0)
    }

    posix_spawn_file_actions_adddup2(&actions, spare, HelperChannel.socketDescriptor)

    var words = [executable.path, "--host", String(host)]

    if let hostStarted { words += ["--host-started", String(hostStarted)] }

    if let grace {
      let parts = grace.components

      words += [
        "--grace-milliseconds",
        String(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000),
      ]
    }

    let arguments = words.map { strdup($0) } + [nil]
    let environment = [strdup("PATH=/usr/bin:/bin"), nil]

    defer {
      for pointer in arguments + environment { free(pointer) }
    }

    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable.path, &actions, &attributes, arguments, environment)

    guard status == 0 else { throw WireError.io(status) }

    return (pid, parent)
  }
}
