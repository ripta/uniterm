import BrowserModel
import Darwin
import Foundation
import HelperHost
import ListWire

extension HelperLocation {
  /// The list converter in the app bundle. A debug build honors `UNITERM_LIST_HELPER`.
  static var bundledListConverter: HelperLocation {
    bundled(named: "ListConverter", debugOverride: "UNITERM_LIST_HELPER")
  }
}

/// Tuning for one conversion. Tests shorten the times and the cap to reach each limit.
///
/// The bounds come from measurement in a debug helper. The starter list's inputs, 2.1 MiB of text,
/// convert in 4.3 to 5.5 seconds at a peak footprint of 61 to 66 MiB. 7 MiB of hiding filters
/// convert in 3.3 seconds at 142 MiB. Text of dense network filters grows to the 8 MiB bound in
/// proportion, so the slowest conversion the bound admits takes about 20 seconds. The time bound
/// leaves three times that room. The footprint cap leaves three and a half times the largest
/// footprint measured. Only a conversion gone wrong reaches either one. The runs are in the
/// proposal's decision log.
struct ListConverterSettings: Sendable {
  var location: HelperLocation
  var reaping = HelperReaping.system
  var timeBound: Duration = .seconds(60)
  var pongGrace: Duration = .seconds(5)
  var footprintCap: Int = 512 << 20
  var probeInterval: Double = 0.25

  static var bundled: ListConverterSettings {
    ListConverterSettings(location: .bundledListConverter)
  }
}

/// How one conversion ended, short of rules.
enum ListConvertEnd: Error, Equatable, Sendable {
  /// The helper declined and kept running. The text is the helper's.
  case declined(ListFailureKind, String, ConversionSummary?)

  /// The helper stopped, was stopped, or sent bytes the app refused.
  case helper(HelperEnd)

  case cancelled
}

/// One conversion in one helper process.
///
/// The helper starts when `run` is called and is gone when it returns. The text goes over the
/// socket from a task of its own. A helper that never reads would block that send, and the pings
/// and the kill never wait on it. The app ends the helper when its footprint passes the cap, when
/// it stops answering, or when the conversion runs past the time bound.
@MainActor
final class ListConverterJob {
  private let settings: ListConverterSettings
  private let scheduler: BrowserWaitScheduler
  private let clock: @MainActor () -> ContinuousClock.Instant
  private let readFootprint: @MainActor (HelperProcess) -> Int?

  private var process: HelperProcess?
  private var cancelled = false
  private var ended: HelperEnd?
  private var liveness: HelperLiveness
  private var cancelTimer: (@MainActor () -> Void)?
  private var sendTask: Task<Void, Never>?
  private var sendFinished = false
  private var started: ContinuousClock.Instant?

  private(set) var lastFootprint: Int?

  /// The most the helper's footprint reached, read as the job ends. A measurement reports it.
  private(set) var peakFootprint: Int?

  init(
    settings: ListConverterSettings, scheduler: @escaping BrowserWaitScheduler,
    clock: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
    footprint: @escaping @MainActor (HelperProcess) -> Int? = { $0.footprint() }
  ) {
    self.settings = settings
    self.scheduler = scheduler
    self.clock = clock
    self.readFootprint = footprint

    liveness = HelperLiveness(
      timeBound: settings.timeBound, pongGrace: settings.pongGrace,
      footprintCap: settings.footprintCap)
  }

  var processID: pid_t? { process?.pid }

  /// Called each time the helper's reader delivers an event, before the job acts on it. A test
  /// holds its ticks until the first call, since a helper that has sent nothing yet is only slow to
  /// start, and a watchdog clock that runs ahead of it would end it as unresponsive.
  var onHelperEvent: (@MainActor () -> Void)?

  /// Ends the helper at once. A `run` in progress returns `cancelled`.
  func cancel() {
    cancelled = true
    cancelTimer?()
    process?.kill()
  }

  /// Collects one reply. It trusts no field, and it refuses a message that comes in the wrong
  /// order.
  private struct Reply {
    let request: UInt32
    var summary: ConversionSummary?
    var converted: (count: Int, json: Data)?

    enum Step {
      case pending
      case complete(ContentBlockingConverted)
      case declined(ListFailureKind, String)
    }

    struct Violation: Error { let text: String }

    mutating func accept(_ message: ListHelperMessage) throws -> Step {
      switch message {
      case .report(let id, let found):
        guard id == request, summary == nil else { throw Violation(text: "an unexpected report") }

        summary = found

        return .pending

      case .converted(let id, let count, let json):
        guard id == request, summary != nil, converted == nil else {
          throw Violation(text: "rules came out of order")
        }

        guard json.count <= ListProtocol.maxJSONBytes, Int(count) == summary?.ruleCount else {
          throw Violation(text: "the rule count and the report disagree")
        }

        converted = (Int(count), json)

        return .pending

      case .done(let id):
        guard id == request, let converted, let summary else {
          throw Violation(text: "the reply ended before it held the rules")
        }

        return .complete(ContentBlockingConverted(json: converted.json, summary: summary))

      case .failure(let id, let kind, let text):
        guard id == request else { throw Violation(text: "a failure for another request") }

        return .declined(kind, text)

      case .hello, .pong:
        throw Violation(text: "an unexpected message")
      }
    }

    var report: ConversionSummary? { summary }
  }

  func run(text: Data) async -> Result<ContentBlockingConverted, ListConvertEnd> {
    guard !cancelled else { return .failure(.cancelled) }

    guard let url = settings.location.url else {
      return .failure(
        .helper(.unavailable("The list converter is missing from this copy of uniterm.")))
    }

    let spawned: HelperProcess

    do {
      spawned = try HelperProcess.spawn(executable: url, reaping: settings.reaping)
    } catch {
      return .failure(.helper(.unavailable("The list converter could not start (\(error)).")))
    }

    process = spawned
    defer { finish() }

    let stream = AsyncStream<HelperRead<ListHelperMessage>>.makeStream()

    spawned.startReading(
      threadName: "uniterm.list-converter.reader",
      bodyLimit: { ListHelperMessage.bodyLimit(type: $0) },
      decode: ListHelperMessage.decode(type:body:),
      deliver: { event in
        stream.continuation.yield(event)

        switch event {
        case .exitDelayed, .exited: stream.continuation.finish()
        case .message, .violation, .closed: break
        }
      })

    let request: UInt32 = 1
    let frames = [
      ListAppMessage.hello(
        version: ListProtocol.version, converter: ListProtocol.converterVersion
      ).frame(),
      ListAppMessage.convert(request: request, text: text).frame(),
    ]

    started = clock()
    liveness.markBusy(now: started ?? clock())

    sendTask = Task.detached { [weak self] in
      do {
        for frame in frames { try spawned.socket.send(frame) }

        await self?.sendDone()
      } catch {
        spawned.kill()
      }
    }

    armTimer()

    var reply = Reply(request: request)
    var sawHello = false

    for await event in stream.stream {
      onHelperEvent?()

      if cancelled { return .failure(.cancelled) }

      if let ended { return .failure(.helper(ended)) }

      switch event {
      case .violation(let text):
        return .failure(.helper(.misbehaved(text)))

      // A helper that was cancelled or timed out has returned above, with no wait for its exit.
      // Otherwise the exit says how it ended.
      case .closed:
        cancelTimer?()
        continue

      case .exitDelayed:
        return .failure(.helper(.crashed("The list converter stopped.")))

      case .exited(let status):
        let text = "The list converter \(HelperProcess.describe(status: status))."

        return .failure(.helper(.crashed(text)))

      case .message(let message):
        if !sawHello {
          do {
            try ListHelperMessage.validateHello(message)
          } catch {
            return .failure(.helper(.versionMismatch))
          }

          sawHello = true
          continue
        }

        if case .pong(let value) = message {
          liveness.pong(value, now: clock())
          continue
        }

        do {
          switch try reply.accept(message) {
          case .pending: continue
          case .complete(let converted): return .success(converted)
          case .declined(let kind, let text):
            return .failure(.declined(kind, text, reply.report))
          }
        } catch {
          return .failure(.helper(.misbehaved("\(error)")))
        }
      }
    }

    if cancelled { return .failure(.cancelled) }

    return .failure(.helper(ended ?? .crashed("The list converter stopped.")))
  }

  private func sendDone() {
    sendFinished = true
  }

  private func armTimer() {
    cancelTimer = scheduler(settings.probeInterval) { [weak self] in self?.tick() }
  }

  /// One look at the helper. A send that has not finished cannot carry a ping, so until it does the
  /// helper is held to the time bound alone. A helper that never reads is ended at it.
  ///
  /// Once a tick has ended the helper, later ticks do nothing. A killed helper that is not yet
  /// reaped can read as zero, and that read would replace the footprint that ended it.
  func tick() {
    guard let process, !cancelled, ended == nil else { return }

    let moment = clock()

    if let footprint = readFootprint(process) {
      lastFootprint = footprint

      if footprint > settings.footprintCap {
        ended = .overFootprint
        process.kill()

        return
      }
    }

    if !sendFinished {
      if let started, moment - started > settings.timeBound {
        ended = .unresponsive
        process.kill()

        return
      }

      armTimer()

      return
    }

    switch liveness.probe(footprint: nil, now: moment) {
    case .healthy:
      break

    case .end(let reason):
      ended = reason
      process.kill()

      return

    case .sendPing(let value):
      let socket = process.socket

      Task.detached { try? socket.send(ListAppMessage.ping(nonce: value).frame()) }
    }

    armTimer()
  }

  private func finish() {
    cancelTimer?()
    cancelTimer = nil
    liveness.markIdle()
    peakFootprint = process?.peakFootprint()
    process?.kill()
    process = nil
    sendTask?.cancel()
  }
}

/// Converts filter text in the sandboxed list converter. Each conversion starts its own helper.
struct LiveListConverter: ContentBlockingConverting {
  let settings: ListConverterSettings
  let scheduler: BrowserWaitScheduler

  @MainActor
  init(
    settings: ListConverterSettings = .bundled,
    scheduler: @escaping BrowserWaitScheduler = BrowserServices.realWaitScheduler
  ) {
    self.settings = settings
    self.scheduler = scheduler
  }

  func convert(_ text: Data) async throws(ContentBlockingConversionFailure)
    -> ContentBlockingConverted
  {
    let job = await MainActor.run { ListConverterJob(settings: settings, scheduler: scheduler) }

    let result = await withTaskCancellationHandler {
      await job.run(text: text)
    } onCancel: {
      Task { @MainActor in job.cancel() }
    }

    switch result {
    case .success(let converted):
      return converted

    case .failure(let end):
      throw Self.failure(for: end)
    }
  }

  static func failure(for end: ListConvertEnd) -> ContentBlockingConversionFailure {
    switch end {
    case .declined(_, let text, let summary):
      return ContentBlockingConversionFailure(message: text, summary: summary)

    case .cancelled:
      return ContentBlockingConversionFailure(message: "The conversion was cancelled.")

    case .helper(let reason):
      let message: String

      switch reason {
      case .crashed(let text), .unavailable(let text):
        message = text

      case .unresponsive:
        message = "The list converter stopped answering."

      case .overranTimeBound:
        message = "The list took too long to convert."

      case .overFootprint:
        message = "The list needed too much memory to convert."

      case .misbehaved:
        message = "The list converter sent a reply the browser refused."

      case .versionMismatch:
        message = ListProtocol.mismatchText
      }

      return ContentBlockingConversionFailure(message: message)
    }
  }
}
