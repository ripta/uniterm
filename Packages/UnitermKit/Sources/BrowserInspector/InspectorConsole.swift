import Foundation
import WebKit

/// The caps on one console report. Every string a page chose is cut here, in the module that first
/// decodes it, so a caller never sees a report past them. The numbers are policy values with no
/// setting.
public enum ConsoleLimits {
  public static let textBytes = 1024
  public static let argumentBytes = 256
  public static let arguments = 8
  public static let frames = 4
  public static let frameNameBytes = 128
  public static let addressBytes = 2048
}

/// One console message or uncaught error of a page or one of its dedicated workers.
public struct ConsoleEntry: Equatable, Sendable {
  public struct Frame: Equatable, Sendable {
    public var function: String
    public var url: String
    public var line: Int
    public var column: Int
  }

  public enum Kind: Equatable, Sendable {
    case message
    case exception
  }

  public var kind: Kind
  public var level: String
  public var source: String
  public var type: String?
  public var text: String

  /// The size in bytes of the text before it was cut, or of the whole report when it was past the
  /// forward limit and arrived with no text.
  public var textBytes: Int
  public var textCut: Bool
  public var url: String?
  public var line: Int?
  public var column: Int?
  public var frames: [Frame]
  public var arguments: [String]
  public var argumentsCut: Bool
  public var worker: String?

  /// True when the report was past the forward limit, so the frontend sent its size only.
  public var oversized: Bool

  static let sources: Set<String> = [
    "xml", "javascript", "network", "console-api", "storage", "appcache", "rendering", "css",
    "security", "content-blocker", "media", "media-source", "webrtc", "itp-debug",
    "private-click-measurement", "payment-request", "other",
  ]

  static let levels: Set<String> = ["log", "info", "warning", "error", "debug"]

  static let types: Set<String> = [
    "log", "dir", "dirxml", "table", "trace", "clear", "startGroup", "startGroupCollapsed",
    "endGroup", "assert", "timing", "profile", "profileEnd", "image",
  ]
}

/// Why a console watch stopped without being asked to.
public enum ConsoleEnd: Equatable, Sendable {
  case userInspector
  case frontendGone
  case invalidMessage(String)
  case revalidationFailed(String)
  case connectFailed(String)
  case cleanupFailed

  /// The fixed name a script sees.
  public var name: String {
    switch self {
    case .userInspector: return "user-inspector"
    case .frontendGone: return "frontend-gone"
    case .invalidMessage: return "invalid-message"
    case .revalidationFailed: return "revalidation-failed"
    case .connectFailed: return "connect-failed"
    case .cleanupFailed: return "cleanup-failed"
    }
  }
}

/// Why a watch did not start, once its capability was available.
public struct ConsoleStartFailure: Error, Equatable, Sendable {
  public var end: ConsoleEnd
}

/// A watch on the console of one web view. It opens a hidden inspector on the view, turns on
/// developer extras for it, and reports each console message and uncaught error as a bounded
/// `ConsoleEntry`. The watch reports nothing from before it started.
///
/// The frontend's own JavaScript runs in a content process. Every message passes the connection's
/// gate and schemas before it reaches `onEntry`. A page can end its own watch by logging a value
/// the schemas refuse, and the end is reported, never hidden.
@MainActor
public final class ConsoleWatch {
  private let connection: InspectorConnection
  private let onEntry: @MainActor (ConsoleEntry) -> Void
  private let onLoss: @MainActor (String, Int) -> Void
  private let onEnd: @MainActor (ConsoleEnd) -> Void
  private var stateTask: Task<Void, Never>?
  private var stopped = false
  private var reported = false
  private var closing: Task<Void, Never>?

  /// Opens the inspector on `view` and subscribes to console events. The capability must be
  /// available in `gate`'s report, or the call throws the capability's error. Any later failure
  /// closes the frontend again and throws a `ConsoleStartFailure`.
  public static func start(
    on view: WKWebView, gate: PrivateCapabilityGate,
    timeouts: InspectorConnection.Timeouts = InspectorConnection.Timeouts(),
    onEntry: @escaping @MainActor (ConsoleEntry) -> Void,
    onLoss: @escaping @MainActor (String, Int) -> Void,
    onEnd: @escaping @MainActor (ConsoleEnd) -> Void
  ) async throws -> ConsoleWatch {
    try gate.run(.consoleEvents) {}

    let connection = InspectorConnection(
      webView: view, expectations: .console, admission: .established, timeouts: timeouts)
    let watch = ConsoleWatch(
      connection: connection, onEntry: onEntry, onLoss: onLoss, onEnd: onEnd)

    connection.eventHandler = { [weak watch] event in watch?.receive(event) }
    connection.lossHandler = { [weak watch] reason, count in watch?.onLoss(reason, count) }

    do {
      _ = try await connection.connect()
      try await connection.subscribe(to: ["Console.messageAdded"])
    } catch {
      await connection.close()

      if let inspectorError = error as? InspectorError,
        inspectorError == .userInspectorOpen || inspectorError == .bridgeEnded(.userInspector)
      {
        throw ConsoleStartFailure(end: .userInspector)
      }

      let reason = (error as? InspectorError)?.description ?? String(describing: error)

      throw ConsoleStartFailure(end: .connectFailed(reason))
    }

    watch.observeState()

    return watch
  }

  private init(
    connection: InspectorConnection, onEntry: @escaping @MainActor (ConsoleEntry) -> Void,
    onLoss: @escaping @MainActor (String, Int) -> Void,
    onEnd: @escaping @MainActor (ConsoleEnd) -> Void
  ) {
    self.connection = connection
    self.onEntry = onEntry
    self.onLoss = onLoss
    self.onEnd = onEnd
  }

  /// Whether the watch still reports. It is false once the frontend ended it or `stop` ran.
  public var isActive: Bool {
    guard !stopped, !reported else { return false }

    switch connection.state {
    case .ready, .needsValidation: return true
    default: return false
    }
  }

  /// What the connection's gate accepted and refused from the frontend since the watch started.
  var ingressStats: InspectorIngressStats { connection.ingressStats }

  /// Stops the watch, closes the hidden frontend unless the user's inspector is open, and restores
  /// the developer extras the page had. It reports no end.
  public func stop() async {
    stopped = true
    stateTask?.cancel()

    await closing?.value
    await connection.close()
  }

  private func receive(_ event: InspectorEvent) {
    guard !stopped, !reported else { return }

    guard let entry = ConsoleDecoder.entry(from: event) else { return }

    onEntry(entry)
  }

  private func observeState() {
    let changes = connection.stateChanges

    stateTask = Task { [weak self] in
      for await state in changes {
        guard let self, !Task.isCancelled else { return }

        await self.handle(state)
      }
    }
  }

  private func handle(_ state: InspectorConnection.State) async {
    guard !stopped, !reported else { return }

    switch state {
    case .needsValidation:
      await revalidate()

    case .handedOff:
      finish(.userInspector)

    case .ended(let reason):
      switch reason {
      case .requested: break
      case .userInspector: finish(.userInspector)
      case .frontendGone: finish(.frontendGone)
      case .cleanupFailed: finish(.cleanupFailed)
      case .ingressViolation(let why): finish(.invalidMessage(why))
      case .revalidationFailed(let why): finish(.revalidationFailed(why))
      case .connectFailed(let why): finish(.connectFailed(why))
      }

    case .idle, .connecting, .ready:
      break
    }
  }

  /// Validates the replacement page target. A target that changes again while this runs asks for
  /// another round, up to a bound, so a page that keeps swapping targets cannot hold the watch in
  /// a loop.
  private func revalidate() async {
    for _ in 0..<5 {
      guard !stopped, !reported, connection.state == .needsValidation else { return }

      do {
        try await connection.revalidateTarget()

        return
      } catch InspectorError.targetNeedsValidation {
        continue
      } catch {
        guard !stopped, !reported else { return }

        finish(.revalidationFailed(String(describing: error)))

        return
      }
    }

    finish(.revalidationFailed("the page target kept changing"))
  }

  private func finish(_ reason: ConsoleEnd) {
    guard !reported, !stopped else { return }

    reported = true

    onEnd(reason)

    closing = Task { [connection] in await connection.close() }
  }
}

/// Turns a forwarded `Console.messageAdded` event into a bounded entry.
enum ConsoleDecoder {
  static func entry(from event: InspectorEvent) -> ConsoleEntry? {
    if let bytes = event.oversizedBytes {
      return ConsoleEntry(
        kind: .message, level: "", source: "other", type: nil, text: "", textBytes: bytes,
        textCut: true, url: nil, line: nil, column: nil, frames: [], arguments: [],
        argumentsCut: false, worker: event.worker, oversized: true)
    }

    guard let json = event.paramsJSON, let data = json.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let message = params["message"] as? [String: Any]
    else { return nil }

    let rawSource = message["source"] as? String ?? "other"
    let source = ConsoleEntry.sources.contains(rawSource) ? rawSource : "other"

    guard source != "network" else { return nil }

    let rawLevel = message["level"] as? String ?? "log"
    let level = ConsoleEntry.levels.contains(rawLevel) ? rawLevel : "log"
    let rawType = message["type"] as? String
    let type = rawType.flatMap { ConsoleEntry.types.contains($0) ? $0 : nil }
    let text = message["text"] as? String ?? ""
    let cutText = cut(text, to: ConsoleLimits.textBytes)

    var frames: [ConsoleEntry.Frame] = []

    if let trace = message["stackTrace"] as? [String: Any],
      let calls = trace["callFrames"] as? [[String: Any]]
    {
      for call in calls.prefix(ConsoleLimits.frames) {
        frames.append(
          ConsoleEntry.Frame(
            function: cut(call["functionName"] as? String ?? "", to: ConsoleLimits.frameNameBytes)
              .text,
            url: cut(call["url"] as? String ?? "", to: ConsoleLimits.addressBytes).text,
            line: clamp(call["lineNumber"]), column: clamp(call["columnNumber"])))
      }
    }

    var arguments: [String] = []
    let parameters = message["parameters"] as? [[String: Any]] ?? []

    for object in parameters.prefix(ConsoleLimits.arguments) {
      arguments.append(cut(describe(object), to: ConsoleLimits.argumentBytes).text)
    }

    return ConsoleEntry(
      kind: source == "javascript" && level == "error" ? .exception : .message, level: level,
      source: source, type: type, text: cutText.text, textBytes: text.utf8.count,
      textCut: cutText.wasCut,
      url: (message["url"] as? String).map { cut($0, to: ConsoleLimits.addressBytes).text },
      line: message["line"].map(clamp), column: message["column"].map(clamp), frames: frames,
      arguments: arguments, argumentsCut: parameters.count > ConsoleLimits.arguments,
      worker: event.worker, oversized: false)
  }

  /// A primitive value as its text, otherwise the object's description or its type. It never
  /// reads an object id.
  private static func describe(_ object: [String: Any]) -> String {
    let type = object["type"] as? String ?? "undefined"

    if let value = object["value"] {
      if let text = value as? String { return text }

      if let text = InspectorJSON.string(value) { return text }
    }

    if let description = object["description"] as? String { return description }

    if let subtype = object["subtype"] as? String { return "\(type) \(subtype)" }

    return type
  }

  private static func clamp(_ value: Any?) -> Int {
    guard let number = (value as? NSNumber)?.intValue else { return 0 }

    return min(max(number, 0), 10_000_000)
  }

  static func cut(_ text: String, to limit: Int) -> (text: String, wasCut: Bool) {
    var used = 0
    var kept = text.startIndex

    for index in text.indices {
      let next = text.index(after: index)

      used += text[index..<next].utf8.count

      guard used <= limit else { return (String(text[..<kept]), true) }

      kept = next
    }

    return (text, false)
  }
}
