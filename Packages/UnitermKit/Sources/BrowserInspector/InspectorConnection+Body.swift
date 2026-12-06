import Foundation

/// The host's end of one body transfer. The frontend reads WebKit's reply, decodes it, and keeps
/// the bytes. The host pulls them one chunk at a time. Every message passes the ingress gate like
/// any other, so a chunk is as bounded as an event.
@MainActor
final class BodyTransfer {
  enum Message {
    case ready(transfer: Int, size: Int, isText: Bool)
    case chunk(transfer: Int, offset: Int, data: Data)
    case failed(transfer: Int, error: NetworkBodyError)
  }

  let id: Int

  /// A raw result waiting to be pulled. A typed transfer may take its slot.
  var isRaw = false
  private var inbox: [Message] = []
  private var waiter: CheckedContinuation<Message, Never>?
  private var ended: Message?

  /// What the transfer waits on now, when that wait began, and how many chunks have arrived. A
  /// transfer that stalls names the one message that never came, which a timeout alone does not.
  ///
  /// The times come from the wall clock, not the connection's clock, since only a report reads them.
  private var awaited = "its start"
  private var awaitedSince = ContinuousClock.now
  private var chunks = 0
  private var slowest: (step: String, took: Duration)?

  init(id: Int) { self.id = id }

  /// Notes that the transfer now waits on `step`, and how long the step before it took.
  func waits(on step: String, chunkArrived: Bool = false) {
    let now = ContinuousClock.now
    let took = awaitedSince.duration(to: now)

    if took > (slowest?.took ?? .zero) { slowest = (awaited, took) }

    if chunkArrived { chunks += 1 }

    awaited = step
    awaitedSince = now
  }

  var progress: String {
    var text =
      "transfer \(id) has waited \(Self.milliseconds(awaitedSince.duration(to: .now))) ms on "
      + "\(awaited), after \(chunks) chunks"

    if let slowest {
      text +=
        ". Its slowest step before that was \(slowest.step), at "
        + "\(Self.milliseconds(slowest.took)) ms"
    }

    return text
  }

  private static func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components

    return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
  }

  func accept(_ message: Message) {
    let transfer: Int

    switch message {
    case .ready(let value, _, _): transfer = value
    case .chunk(let value, _, _): transfer = value
    case .failed(let value, _): transfer = value
    }

    guard transfer == id, ended == nil else { return }

    if case .failed = message { ended = message }

    if let waiter {
      self.waiter = nil
      waiter.resume(returning: message)
    } else {
      inbox.append(message)
    }
  }

  func next() async -> Message {
    if !inbox.isEmpty { return inbox.removeFirst() }

    if let ended { return ended }

    return await withCheckedContinuation { waiter = $0 }
  }
}

extension InspectorConnection {
  static func bodyError(_ reason: String?, size: Int?) -> NetworkBodyError {
    switch reason {
    case "too-large": return .tooLarge(size: size ?? 0, limit: 0)
    case "size-unknown": return .sizeUnknown
    case "not-finished": return .notFinished
    case "load-failed": return .failedLoad
    case "expired": return .expired
    case "busy": return .busy
    case "timed-out": return .timedOut
    case "unsupported": return .unsupported
    case "not-watching": return .notWatching
    case "bridge-ended", "target": return .bridgeEnded
    default: return .invalid(reason ?? "refused")
    }
  }

  /// Reads the body of one request WebKit still holds. The frontend decides whether it may read it
  /// before it sends anything, and never repeats the request. One transfer runs at a time. The
  /// host holds the body only as it pulls the chunks, and never more than its declared size.
  func fetchBody(requestID: String) async throws -> NetworkBody {
    let session: Session

    do { session = try admittedSession() } catch { throw NetworkBodyError.bridgeEnded }

    preemptRaw(session)

    guard session.body == nil else { throw NetworkBodyError.busy }

    guard !requestID.isEmpty, requestID.utf8.count <= NetworkLimits.idBytes else {
      throw NetworkBodyError.expired
    }

    let transfer = BodyTransfer(id: session.nextTransfer)

    session.nextTransfer += 1
    session.body = transfer

    do {
      let result = try await pull(session, transfer, requestID: requestID)

      await release(session, transfer)

      return result
    } catch {
      lastFailedBodyProgress = "\(transfer.progress), and then failed: \(error)"

      await release(session, transfer)

      throw error
    }
  }

  /// Where the running body transfer stands, or where the last one that failed stood. A test's
  /// report of a read that never finishes prints it.
  var bodyProgress: String? {
    if let running = session?.body, !running.isRaw { return running.progress }

    return lastFailedBodyProgress
  }

  /// A raw result that waits for its chunks gives way to a typed body or profile, which has no
  /// other way to run. The raw call fails as preempted.
  func preemptRaw(_ session: Session) {
    guard let held = session.body, held.isRaw else { return }

    held.accept(.failed(transfer: held.id, error: .busy))
    session.body = nil
  }

  /// Frees the frontend's copy before the next transfer may start, so a transfer that follows
  /// another never finds the first one still held.
  func release(_ session: Session, _ transfer: BodyTransfer) async {
    if session.admitting {
      transfer.waits(on: "the answer to body-release")

      _ = try? await session.client.deliver(["op": "body-release", "transfer": transfer.id])
    }

    if session.body === transfer { session.body = nil }
  }

  private func pull(_ session: Session, _ transfer: BodyTransfer, requestID: String)
    async throws -> NetworkBody
  {
    let retention = timeouts.bodyRetention.components
    let milliseconds =
      Int(retention.seconds) * 1000 + Int(retention.attoseconds / 1_000_000_000_000_000)
    let answer: [String: Any]

    transfer.waits(on: "the answer to body-open")

    do {
      answer = try await session.client.deliver([
        "op": "body-open", "transfer": transfer.id, "ref": requestID,
        "retentionMs": milliseconds,
      ])
    } catch { throw NetworkBodyError.bridgeEnded }

    guard (answer["ok"] as? Bool) == true else {
      throw Self.bodyError(
        answer["error"] as? String, size: (answer["size"] as? NSNumber)?.intValue)
    }

    transfer.waits(on: "the ready message")

    let first = await wait(transfer)

    guard case .ready(_, let size, let isText) = first else { throw Self.error(from: first) }

    return try await drain(
      session, transfer, size: size, isText: isText,
      limit: isText ? NetworkLimits.textBodyBytes : NetworkLimits.bodyBytes)
  }

  /// Pulls the chunks of a transfer the frontend holds ready, one at a time. The size is checked
  /// against `limit` first, and every chunk against its offset and the declared size.
  func drain(_ session: Session, _ transfer: BodyTransfer, size: Int, isText: Bool, limit: Int)
    async throws -> NetworkBody
  {
    guard size <= limit else { throw NetworkBodyError.tooLarge(size: size, limit: limit) }

    var data = Data()

    data.reserveCapacity(size)

    while data.count < size {
      let offset = data.count

      transfer.waits(on: "the answer to body-chunk at offset \(offset) of \(size)")

      do {
        let answer = try await session.client.deliver([
          "op": "body-chunk", "transfer": transfer.id, "offset": offset,
        ])

        guard (answer["ok"] as? Bool) == true else {
          throw Self.bodyError(answer["error"] as? String, size: nil)
        }
      } catch let error as NetworkBodyError {
        throw error
      } catch { throw NetworkBodyError.bridgeEnded }

      transfer.waits(on: "the chunk at offset \(offset) of \(size)")

      let message = await wait(transfer)

      guard case .chunk(_, let at, let chunk) = message else { throw Self.error(from: message) }

      guard at == offset, !chunk.isEmpty, chunk.count <= NetworkLimits.chunkBytes,
        offset + chunk.count <= size
      else {
        invalidate(session, "a body chunk out of order or past its size")

        throw NetworkBodyError.bridgeEnded
      }

      data.append(chunk)
      transfer.waits(on: "nothing, between chunks", chunkArrived: true)
    }

    return NetworkBody(data: data, isText: isText)
  }

  /// The next message of a transfer, or a timeout failure when none comes in time.
  func wait(_ transfer: BodyTransfer, extra: Duration = .zero) async -> BodyTransfer.Message {
    let limit = timeouts.body + extra
    let clock = clock

    let timer = Task { @MainActor [weak transfer] in
      try? await clock.sleep(for: limit)

      guard !Task.isCancelled, let transfer else { return }

      transfer.accept(.failed(transfer: transfer.id, error: .timedOut))
    }

    defer { timer.cancel() }

    return await withTaskCancellationHandler {
      await transfer.next()
    } onCancel: {
      Task { @MainActor in
        transfer.accept(.failed(transfer: transfer.id, error: .bridgeEnded))
      }
    }
  }

  static func error(from message: BodyTransfer.Message) -> NetworkBodyError {
    if case .failed(_, let error) = message { return error }

    return .invalid("a body message out of order")
  }
}
