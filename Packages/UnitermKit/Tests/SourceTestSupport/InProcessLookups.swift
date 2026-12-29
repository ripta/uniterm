import Darwin
import Foundation
import HelperHost
import HelperWire
import LookupPool
import LookupServing
import LookupWire
import SourceAccess
import Synchronization

@testable import WindowKit

/// The app's lookup pool over helpers that run as threads of the test process. The pool, the wire,
/// the helper's server and its calls are the shipped ones, and only the process boundary is left out.
/// So a double needs no helper built beside the tests, and leaves no child process behind. The
/// caller ends the pool, or uses `withInProcessLookups`.
public func inProcessLookupPool(_ operations: any LookupOperations = SystemLookups()) -> LookupPool
{
  LookupPool(starter: InProcessLookupStarter(operations: operations))
}

/// Runs `body` over a pool that is ended with it, so no helper's socket outlives the call. The
/// package's tests share one process, and a pool nobody ends keeps its sockets for the whole run.
public func withInProcessLookups<T: Sendable>(
  _ operations: any LookupOperations = SystemLookups(),
  _ body: @Sendable (LookupPool) async -> T
) async -> T {
  let pool = inProcessLookupPool(operations)
  defer { pool.endAll() }

  return await body(pool)
}

/// The scoped open that a program's command gets, waited for. It is for a test that hands an opened
/// path to code that takes it at once.
public func scopedOpen(_ path: String, in scope: ReadScope) -> Result<OpenedPath, ScopedOpenError> {
  let found = Mutex<Result<OpenedPath, ScopedOpenError>?>(nil)
  let done = DispatchSemaphore(value: 0)

  Task.detached {
    let result = await withInProcessLookups { pool in
      await ScopedLookupOpen.open(path: path, in: scope, over: pool)
    }

    found.withLock { $0 = result }
    done.signal()
  }

  done.wait()

  return found.withLock { $0! }
}

private struct InProcessLookupStarter: LookupHelperStarting {
  let operations: any LookupOperations

  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    let (ours, theirs) = try FramedSocket.pair()
    let server = LookupServer(socket: theirs, operations: operations)
    let channel = LookupChannel(socket: ours)

    Thread.detachNewThread { _ = server.run() }

    Thread.detachNewThread {
      while true {
        do {
          if let incoming = try channel.receive(later: { events(.message($0)) }) {
            events(.message(incoming))
          }
        } catch {
          break
        }
      }

      events(.closed)
      events(.exited(0))
    }

    return Link(socket: ours, channel: channel)
  }

  private struct Link: LookupHelperLink {
    let socket: FramedSocket
    let channel: LookupChannel

    var processID: pid_t { getpid() }

    func send(_ message: LookupAppMessage) throws {
      try channel.send(message)
    }

    func kill() {
      _ = shutdown(socket.rawDescriptor, SHUT_RDWR)
    }
  }
}
