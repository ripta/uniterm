import Darwin
import Dispatch
import Foundation
import LookupWire

/// How the server ended, as the helper's exit status.
public enum LookupServerEnd {
  /// uniterm closed the connection.
  public static let closed: Int32 = 0
  public static let writeFailed: Int32 = 1
  public static let readFailed: Int32 = 2
  public static let malformed: Int32 = 3
  public static let versionMismatch: Int32 = 4
  public static let unsandboxed: Int32 = 5
}

/// Serves lookups on a socket until uniterm closes it.
///
/// The thread that calls `run` reads messages and makes no lookup of its own, so it always reads the
/// next one. Each lookup runs on one of a bounded number of workers. A lookup stuck in the kernel
/// keeps its worker until it returns, and the others go on.
public final class LookupServer: @unchecked Sendable {
  private let socket: FramedSocket
  private let operations: any LookupOperations
  private let version: UInt16
  private let workers = OperationQueue()

  /// Ends watches, which can block on a mount that no longer answers. A blocked end holds its
  /// thread, so at most 8 run at once, and the rest wait. Without the bound they could take every
  /// thread the lookups run on.
  private let ending = OperationQueue()

  private let lock = NSLock()
  private var watches: [UInt64: Watch] = [:]

  public init(
    socket: FramedSocket, operations: any LookupOperations = SystemLookups(),
    version: UInt16 = LookupProtocol.version
  ) {
    self.socket = socket
    self.operations = operations
    self.version = version
    workers.name = "uniterm.lookup.work"
    workers.maxConcurrentOperationCount = LookupProtocol.maxConcurrentLookups
    ending.name = "uniterm.lookup.ending"
    ending.maxConcurrentOperationCount = 8
  }

  /// Reads until the socket closes. Returns the process exit status.
  public func run() -> Int32 {
    defer { socket.shutdownAndClose() }

    guard (try? socket.send(LookupHelperMessage.hello(version: version).frame())) != nil else {
      return LookupServerEnd.writeFailed
    }

    var greeted = false

    while true {
      let frame: (type: UInt8, body: Data)

      do {
        frame = try socket.readFrame { LookupAppMessage.bodyLimit(type: $0) }
      } catch WireError.closed {
        return LookupServerEnd.closed
      } catch {
        return LookupServerEnd.readFailed
      }

      // uniterm passes the helper no file.
      let files = socket.drainDescriptors()

      for file in files {
        Darwin.close(file)
      }

      guard files.isEmpty,
        let message = try? LookupAppMessage.decode(type: frame.type, body: frame.body)
      else { return LookupServerEnd.malformed }

      if case .hello(let found) = message {
        guard !greeted else { return LookupServerEnd.malformed }

        guard found == version else {
          reply(.refused(text: LookupProtocol.mismatchText))
          return LookupServerEnd.versionMismatch
        }

        greeted = true
        continue
      }

      guard greeted, handle(message) else { return LookupServerEnd.malformed }
    }
  }

  /// Starts what a request asks. False for a request that breaks the protocol.
  private func handle(_ message: LookupAppMessage) -> Bool {
    switch message {
    case .hello:
      return false

    case .info(let request, let path):
      workers.addOperation { [self] in
        switch operations.info(path) {
        case .success(let info): reply(.info(request: request, info: info))
        case .failure(let failure): reply(.failed(request: request, failure: failure))
        }
      }

    case .list(let request, let path):
      workers.addOperation { [self] in
        let failure = operations.list(path) { reply(.entries(request: request, entries: $0)) }

        if let failure {
          reply(.failed(request: request, failure: failure))
        } else {
          reply(.listed(request: request))
        }
      }

    case .watch(let request, let target, let path):
      return watch(request: request, target: target, path: path)

    case .stop(let request):
      stop(request: request)

    case .makeBookmark(let request, let path):
      workers.addOperation { [self] in
        switch operations.makeBookmark(path) {
        case .success(let data): reply(.bookmark(request: request, bookmark: data))
        case .failure(let failure): reply(.failed(request: request, failure: failure))
        }
      }

    case .resolveBookmark(let request, let bookmark):
      workers.addOperation { [self] in
        switch operations.resolveBookmark(bookmark) {
        case .success(let found):
          reply(.resolved(request: request, path: found.path, isStale: found.isStale))

        case .failure(let failure):
          reply(.failed(request: request, failure: failure))
        }
      }

    case .open(let request, let path):
      workers.addOperation { [self] in
        switch operations.open(path) {
        case .success(let descriptor):
          _ = try? socket.send(
            LookupHelperMessage.opened(request: request).frame(), descriptor: descriptor)
          Darwin.close(descriptor)

        case .failure(let failure):
          reply(.failed(request: request, failure: failure))
        }
      }
    }

    return true
  }

  private func watch(request: UInt64, target: LookupWatchTarget, path: LookupPath) -> Bool {
    let watch = Watch()

    lock.lock()

    let isNew = watches[request] == nil

    if isNew { watches[request] = watch }

    lock.unlock()

    guard isNew else { return false }

    workers.addOperation { [self] in
      // A stop may have arrived while this waited for a worker.
      guard holds(watch, request: request) else { return }

      let started = operations.watch(target, path) { [weak self] in
        watch.changed { self?.reply(.changed(request: request)) }
      }

      switch started {
      case .success(let running):
        lock.lock()

        let wanted = watches[request] === watch

        if wanted { watch.running = running }

        lock.unlock()

        if wanted {
          watch.announce {
            reply(.watching(request: request))
          } changed: {
            reply(.changed(request: request))
          }
        } else {
          end(running)
        }

      case .failure(let failure):
        lock.lock()

        let wanted = watches[request] === watch

        if wanted { watches[request] = nil }

        lock.unlock()

        if wanted { reply(.failed(request: request, failure: failure)) }
      }
    }

    return true
  }

  private func stop(request: UInt64) {
    lock.lock()

    let running = watches.removeValue(forKey: request)?.running

    lock.unlock()

    if let running { end(running) }
  }

  private func holds(_ watch: Watch, request: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return watches[request] === watch
  }

  private func end(_ watch: LookupWatch) {
    ending.addOperation { watch.end() }
  }

  private func reply(_ message: LookupHelperMessage) {
    _ = try? socket.send(message.frame())
  }

  /// One watch request. A change can be reported before the call that started the watch returns, so
  /// it is held until `watching` has gone.
  private final class Watch: @unchecked Sendable {
    /// Guarded by the server's lock.
    var running: LookupWatch?

    private let order = NSLock()
    private var announced = false
    private var held = false

    func announce(_ watching: () -> Void, changed: () -> Void) {
      order.lock()
      defer { order.unlock() }

      watching()
      announced = true

      if held { changed() }
    }

    func changed(_ send: () -> Void) {
      order.lock()
      defer { order.unlock() }

      if announced {
        send()
      } else {
        held = true
      }
    }
  }
}
