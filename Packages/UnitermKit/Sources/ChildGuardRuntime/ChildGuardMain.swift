import ChildGuardWire
import Darwin
import Foundation
import HelperWire
import OSLog
import ProcessInspection

/// The guard's entry point. The shipped helper and the package's test helper both call it from a
/// thin `main`.
///
/// The guard runs in a session of its own, so a crash or a force quit of the app leaves it alive.
/// It keeps the registry of children the app asked it to watch. It ends in one of two ways. The app
/// stands down, and the guard exits having signalled nothing. Or the app is gone without standing
/// down, and the guard sweeps every registered child, then exits.
///
/// The guard sweeps only when it has confirmed that the app is gone. It never signals for a closed
/// socket alone. A socket that closes while the app still runs means the app dropped its guard on
/// purpose, and the guard exits as for a stand-down. It also never sweeps when it cannot tell: a
/// watch that failed is replaced by polling, a host whose identity cannot be read ends the guard
/// without a sweep, and so does a frame the guard cannot read.
public enum ChildGuardMain {
  /// The longest the guard waits before it decides, after the app's exit or its socket's close. The
  /// kernel closes a dying process's descriptors before it reports the exit, so the two arrive
  /// close together. The wait covers the reader reaching the end of the stream, so a stand-down
  /// sent just before the exit is read and wins.
  static let exitReportWait: Duration = .seconds(5)

  /// How often the guard looks at the app when its watch is lost.
  static let pollInterval: Duration = .milliseconds(100)

  struct Options {
    var host: pid_t
    var hostStarted: Int?
    var grace: Duration

    init?(arguments: [String]) {
      var host: pid_t?
      var hostStarted: Int?
      var grace = Duration.seconds(2)
      var index = 1

      while index < arguments.count {
        switch arguments[index] {
        case "--host":
          index += 1

          guard index < arguments.count, let value = pid_t(arguments[index]), value > 1 else {
            return nil
          }

          host = value

        case "--host-started":
          index += 1

          guard index < arguments.count, let value = Int(arguments[index]), value > 0 else {
            return nil
          }

          hostStarted = value

        case "--grace-milliseconds":
          index += 1

          guard index < arguments.count, let value = Int64(arguments[index]), value >= 0 else {
            return nil
          }

          grace = .milliseconds(value)

        default:
          return nil
        }

        index += 1
      }

      guard let host else { return nil }

      self.host = host
      self.hostStarted = hostStarted
      self.grace = grace
    }
  }

  public static func run(arguments: [String]) -> Int32 {
    guard let options = Options(arguments: arguments) else { return 64 }

    for number in [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGPIPE] {
      signal(number, SIG_IGN)
    }

    let socket = FramedSocket(descriptor: HelperChannel.socketDescriptor)
    let identity: Int?

    if let given = options.hostStarted {
      identity = given
    } else if case .running(let started) = ProcessInspection.liveness(of: options.host) {
      identity = started
    } else {
      identity = nil
    }

    let supervisor = Supervisor(
      host: options.host, hostStarted: identity, socket: socket,
      sweeper: ChildSweeper(grace: options.grace), watch: .kqueue(host: options.host))

    supervisor.run()
  }

  /// How the guard hears that the app exited. `arm` starts the watch and says whether it holds.
  /// `wait` blocks until the app exits, and says false when the watch is lost.
  struct HostWatch: Sendable {
    var arm: @Sendable () -> Bool
    var wait: @Sendable () -> Bool

    static func kqueue(host: pid_t) -> HostWatch {
      let queue = Locked<Int32>(-1)

      return HostWatch(
        arm: {
          let descriptor = Darwin.kqueue()

          guard descriptor >= 0 else { return false }

          var change = kevent(
            ident: UInt(host), filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
            fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)

          // ESRCH means the app is already gone. The guard's polling confirms it.
          guard kevent(descriptor, &change, 1, nil, 0, nil) >= 0 else { return false }

          queue.set(descriptor)

          return true
        },
        wait: {
          var event = kevent()

          while true {
            let count = kevent(queue.get(), nil, 0, &event, 1, nil)

            if count > 0 { return true }

            if count < 0 && errno != EINTR { return false }
          }
        })
    }
  }

  final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
      lock.lock()
      defer { lock.unlock() }

      return value
    }

    func set(_ new: Value) {
      lock.lock()
      value = new
      lock.unlock()
    }
  }

  static let log = Logger(subsystem: "dev.uniterm.app", category: "child-guard-helper")

  /// One guard's state. The reader thread feeds the registry. The main thread watches the app.
  /// Whichever sees the end first finishes the guard, once.
  ///
  /// Every outside effect is injected, so a test sees the guard's decision without a real exit.
  final class Supervisor: @unchecked Sendable {
    private let host: pid_t
    private let hostStarted: Int?
    private let socket: FramedSocket
    private let sweeper: ChildSweeper
    private let watch: HostWatch
    private let liveness: @Sendable (pid_t) -> ProcessInspection.Liveness
    private let report: @Sendable (String) -> Void
    private let leave: @Sendable (Bool) -> Void
    private let exitWait: Duration
    private let poll: Duration

    private let state = NSCondition()
    private var registry: [UInt32: ChildRegistration] = [:]
    private var streamEnded = false
    private var finished = false

    /// `leave` ends the process. It gets whether the guard swept. A test replaces it, since the
    /// guard parks after calling it.
    init(
      host: pid_t, hostStarted: Int?, socket: FramedSocket, sweeper: ChildSweeper,
      watch: HostWatch,
      liveness: @escaping @Sendable (pid_t) -> ProcessInspection.Liveness = {
        ProcessInspection.liveness(of: $0)
      },
      report: @escaping @Sendable (String) -> Void = {
        ChildGuardMain.log.error("\($0, privacy: .public)")
      },
      exitWait: Duration = ChildGuardMain.exitReportWait,
      poll: Duration = ChildGuardMain.pollInterval,
      leave: @escaping @Sendable (Bool) -> Void = { _ in exit(0) }
    ) {
      self.host = host
      self.hostStarted = hostStarted
      self.socket = socket
      self.sweeper = sweeper
      self.watch = watch
      self.liveness = liveness
      self.report = report
      self.exitWait = exitWait
      self.poll = poll
      self.leave = leave
    }

    private enum HostState {
      case running
      case gone
      case unreadable
    }

    private var hostState: HostState {
      guard let hostStarted else { return .unreadable }

      switch liveness(host) {
      case .running(let started): return started == hostStarted ? .running : .gone
      case .gone: return .gone
      case .unreadable: return .unreadable
      }
    }

    func run() -> Never {
      startReader()

      guard hostStarted != nil else {
        report("the app's identity could not be read, so the guard ends without a sweep")
        finish(sweep: false)
      }

      if watch.arm() {
        if watch.wait() { decide() }

        report("the watch on the app was lost, so the guard polls")
      } else {
        report("the watch on the app could not start, so the guard polls")
      }

      while true {
        switch hostState {
        case .gone, .unreadable: decide()
        case .running: sleepFor(poll)
        }
      }
    }

    /// The app's exit was reported, or its socket closed, or polling found it gone. The guard
    /// waits for the stream's end so a stand-down already sent is read. It then sweeps only if the
    /// app is confirmed gone.
    private func decide() -> Never {
      let deadline = ContinuousClock.now.advanced(by: exitWait)
      let parts = exitWait.components
      let limit = Date().addingTimeInterval(
        Double(parts.seconds) + Double(parts.attoseconds) / 1e18)

      state.lock()

      while !streamEnded, state.wait(until: limit) {}

      state.unlock()

      while ContinuousClock.now < deadline {
        switch hostState {
        case .gone:
          finish(sweep: true)

        case .unreadable:
          report("the app could not be read, so the guard ends without a sweep")
          finish(sweep: false)

        case .running:
          sleepFor(.milliseconds(20))
        }
      }

      finish(sweep: false)
    }

    private func sleepFor(_ duration: Duration) {
      let parts = duration.components
      var request = timespec(
        tv_sec: Int(parts.seconds), tv_nsec: Int(parts.attoseconds / 1_000_000_000))

      nanosleep(&request, nil)
    }

    private func finish(sweep: Bool) -> Never {
      state.lock()

      if finished {
        state.unlock()

        // The other path is finishing. It ends the process when it is done.
        while true { pause() }
      }

      finished = true

      let children = Array(registry.values)

      state.unlock()

      if sweep { sweeper.sweep(children) }

      leave(sweep)

      while true { pause() }
    }

    private func startReader() {
      let thread = Thread { [self] in readLoop() }

      thread.name = "uniterm.child-guard.reader"
      thread.stackSize = 1 << 20
      thread.start()
    }

    private func readLoop() {
      while true {
        let message: GuardMessage

        do {
          let frame = try socket.readFrame(limit: GuardMessage.bodyLimit)

          message = try GuardMessage.decode(type: frame.type, body: frame.body)
        } catch WireError.closed {
          endStream()
          decide()
        } catch {
          // After a frame the guard cannot read, it cannot tell a crash from a quit, since a
          // stand-down may sit behind it. It ends without a sweep.
          report(
            "the app sent a frame the guard cannot read (\(error)), so it ends without a sweep")
          endStream()
          finish(sweep: false)
        }

        switch message {
        case .register(let registration):
          state.lock()
          registry[registration.id] = registration
          state.unlock()

          try? socket.send(GuardMessage.registered(id: registration.id).frame)

        case .unregister(let id):
          state.lock()
          registry[id] = nil
          state.unlock()

        case .standDown:
          finish(sweep: false)

        case .registered:
          break
        }
      }
    }

    private func endStream() {
      state.lock()
      streamEnded = true
      state.broadcast()
      state.unlock()
    }
  }
}
