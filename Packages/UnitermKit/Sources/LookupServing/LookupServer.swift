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

  /// Closes what the watches of names held, and a close can block on a mount that no longer
  /// answers. A blocked close holds its thread, so at most 8 run at once, and the rest wait. Without
  /// the bound they could take every thread the lookups run on.
  private let ending = OperationQueue()

  /// Guards the requests and the watches.
  private let lock = NSLock()

  /// The requests not yet answered.
  private var requests: [UInt64: Request] = [:]

  /// The folder watches and the watches of names, by the number uniterm gave each.
  private var folderWatches: [UInt64: LookupFolderWatch] = [:]
  private var nameWatches: [UInt64: (identity: UUID, watch: LookupNameWatch)] = [:]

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
      return answer(request) { [self] _ in
        switch operations.info(path) {
        case .success(let info): return Reply(.info(request: request, info: info))
        case .failure(let failure): return failed(request, failure, at: path)
        }
      }

    case .list(let request, let watch, let path, let folder):
      // Made on the reading thread, so a `stop` that follows always finds it.
      let watching = watch == 0 ? nil : folderWatch(watch)

      return answer(request) { [self] entry in
        let wanted = { !self.isWithdrawn(entry) }
        let failure = operations.list(
          path, of: folder,
          opened: { realPath in
            guard wanted() else { return false }

            // Armed before a name is read, so no change falls between the two.
            var isWatched = false

            if let watching, let realPath { isWatched = watching.arm(realPath) }

            reply(.folder(request: request, realPath: realPath, isWatched: isWatched))

            return true
          }, wanted: wanted
        ) {
          if wanted() { reply(.entries(request: request, entries: $0)) }
        }

        if let failure { return failed(request, failure, at: path) }

        return Reply(.listed(request: request))
      }

    case .watch(let request, let watch, let path):
      // Made on the reading thread, so a `stop` that follows always finds it.
      let watching = nameWatch(watch, path)

      return answer(request) { [self] _ in
        if let failure = watching.arm() { return failed(request, failure, at: path) }

        return Reply(.watching(request: request))
      }

    case .stop(let watch):
      stop(watch: watch)

    case .withdraw(let request):
      withdraw(request: request)

    case .makeBookmark(let request, let path):
      return answer(request) { [self] _ in
        switch operations.makeBookmark(path) {
        case .success(let data): return Reply(.bookmark(request: request, bookmark: data))
        case .failure(let failure): return failed(request, failure, at: path)
        }
      }

    case .resolveBookmark(let request, let bookmark):
      return answer(request) { [self] _ in
        switch operations.resolveBookmark(bookmark) {
        case .success(let found):
          return Reply(
            .resolved(
              request: request, path: found.path, isStale: found.isStale,
              isInTrash: found.isInTrash))

        case .failure(let failure):
          return Reply(.failed(request: request, failure: failure))
        }
      }

    case .open(let request, let path):
      return answer(request) { [self] _ in
        switch operations.open(path) {
        case .success(let opened):
          return Reply(
            .opened(request: request, facts: opened.facts), descriptor: opened.descriptor)

        case .failure(let failure):
          return failed(request, failure, at: path)
        }
      }

    case .openHeld(let request, let path):
      return answer(request) { [self] _ in
        switch operations.openHeld(path) {
        case .success(let opened):
          return Reply(
            .opened(request: request, facts: opened.facts), descriptor: opened.descriptor)

        case .failure(let failure):
          return failed(request, failure, at: path)
        }
      }

    case .openMember(let request, let path, let folder):
      return answer(request) { [self] _ in
        switch operations.openMember(path, of: folder) {
        case .success(let opened):
          return Reply(
            .opened(request: request, facts: opened.facts), descriptor: opened.descriptor)

        case .failure(let failure):
          return failed(request, failure, at: path)
        }
      }

    case .reach(let request, let folder, let names):
      return answer(request) { [self] entry in
        switch operations.reach(folder, names: names, wanted: { !isWithdrawn(entry) }) {
        case .success(let elsewhere):
          let indexes = elsewhere.map { UInt16(truncatingIfNeeded: $0) }

          return Reply(.reached(request: request, elsewhere: indexes))

        case .failure(let unreached):
          guard let row = unreached.row else {
            return failed(request, unreached.failure, at: folder)
          }

          return Reply(
            .unreached(
              request: request, row: UInt16(truncatingIfNeeded: row), failure: unreached.failure))
        }
      }
    }

    return true
  }

  /// What a request that failed is answered with. One refused for a link says where the link is, so
  /// uniterm goes straight there and not a name at a time.
  private func failed(_ request: UInt64, _ failure: LookupFailure, at path: LookupPath) -> Reply {
    if failure == .posix(ELOOP), let link = operations.link(on: path) {
      return Reply(.linked(request: request, link: link))
    }

    return Reply(.failed(request: request, failure: failure))
  }

  /// Runs one lookup on a worker and sends its one reply. A request withdrawn while its call ran is
  /// answered `withdrawn` instead. False for a number that another request still holds.
  private func answer(
    _ request: UInt64, _ call: @escaping @Sendable (Request) -> Reply
  ) -> Bool {
    guard let entry = claim(request) else { return false }

    workers.addOperation { [self] in
      guard begin(entry, request: request) else { return }

      let found = call(entry)

      lock.lock()
      requests[request] = nil

      let withdrawn = entry.withdrawn

      lock.unlock()

      if withdrawn {
        reply(.withdrawn(request: request))
      } else {
        _ = try? socket.send(found.message.frame(), descriptor: found.descriptor)
      }

      if let descriptor = found.descriptor { Darwin.close(descriptor) }
    }

    return true
  }

  private func claim(_ request: UInt64) -> Request? {
    lock.lock()
    defer { lock.unlock() }

    guard requests[request] == nil else { return nil }

    let entry = Request()
    requests[request] = entry

    return entry
  }

  /// False for a request withdrawn while it waited for a worker, which was answered then.
  private func begin(_ entry: Request, request: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    guard !entry.withdrawn else { return false }

    entry.started = true

    return true
  }

  private func isWithdrawn(_ entry: Request) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return entry.withdrawn
  }

  private func folderWatch(_ number: UInt64) -> LookupFolderWatch {
    lock.lock()
    defer { lock.unlock() }

    if let watch = folderWatches[number] { return watch }

    let watch = operations.folderWatch { [weak self] in
      self?.reply(.changed(watch: number))
    }
    folderWatches[number] = watch

    return watch
  }

  private func withdraw(request: UInt64) {
    lock.lock()

    guard let entry = requests[request] else {
      lock.unlock()
      return
    }

    entry.withdrawn = true

    let waiting = !entry.started

    if waiting { requests[request] = nil }

    lock.unlock()

    if waiting { reply(.withdrawn(request: request)) }
  }

  /// A new watch of the name under `number`, in place of the one that number had.
  private func nameWatch(_ number: UInt64, _ path: LookupPath) -> LookupNameWatch {
    let ending = ending
    let identity = UUID()
    let watch = operations.nameWatch(path) { close in
      ending.addOperation(close)
    } report: { [weak self] event in
      self?.report(event, of: number, identity)
    }

    lock.lock()

    let old = nameWatches.updateValue((identity, watch), forKey: number)

    lock.unlock()

    old?.watch.stop()

    return watch
  }

  /// What a watch that was stopped or replaced tells is dropped.
  private func report(_ event: LookupNameEvent, of number: UInt64, _ identity: UUID) {
    lock.lock()

    let isCurrent = nameWatches[number]?.identity == identity

    if isCurrent, event == .lost { nameWatches[number] = nil }

    lock.unlock()

    guard isCurrent else { return }

    reply(event == .lost ? .unwatched(watch: number) : .changed(watch: number))
  }

  private func stop(watch number: UInt64) {
    lock.lock()

    let folder = folderWatches.removeValue(forKey: number)
    let name = nameWatches.removeValue(forKey: number)

    lock.unlock()

    folder?.stop()
    name?.watch.stop()
  }

  private func reply(_ message: LookupHelperMessage) {
    _ = try? socket.send(message.frame())
  }

  private struct Reply {
    let message: LookupHelperMessage
    var descriptor: Int32?

    init(_ message: LookupHelperMessage, descriptor: Int32? = nil) {
      self.message = message
      self.descriptor = descriptor
    }
  }

  /// One request, guarded by the server's lock.
  private final class Request: @unchecked Sendable {
    var started = false
    var withdrawn = false
  }
}
