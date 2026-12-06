import Foundation
import WebKit

enum NetworkEvents {
  static let requestWillBeSent = "Network.requestWillBeSent"
  static let responseReceived = "Network.responseReceived"
  static let dataReceived = "Network.dataReceived"
  static let loadingFinished = "Network.loadingFinished"
  static let loadingFailed = "Network.loadingFailed"
  static let servedFromMemoryCache = "Network.requestServedFromMemoryCache"

  /// What the frontend forwards or reads for a network watch. The data event never reaches the
  /// host. The frontend reads its length into its request table and drops it.
  static let all = [
    requestWillBeSent, responseReceived, dataReceived, loadingFinished, loadingFailed,
    servedFromMemoryCache,
  ]

  /// What the host sees. Each is a fixed projection the frontend built, never WebKit's message.
  static let forwarded = all.filter { $0 != dataReceived }
}

/// The caps on one network report and on a fetched body. Every string a page chose is cut in the
/// frontend and again where the host first decodes it. The numbers are policy values with no
/// setting, except where a comment says they were measured.
public enum NetworkLimits {
  public static let urlBytes = 2048
  public static let methodBytes = 16
  public static let typeBytes = 24
  public static let frameBytes = 64
  public static let statusTextBytes = 128
  public static let mimeBytes = 128
  public static let errorBytes = 256
  public static let locationBytes = 2048
  public static let sourceBytes = 24
  public static let idBytes = 64

  public static let headers = 32
  public static let headerNameBytes = 64
  public static let headerValueBytes = 512
  public static let headersBytes = 4096

  public static let requestsTracked = InspectorLimits.maxTrackedRequests

  /// The largest decoded body of a type that is not text, such as an image or a download.
  public static let bodyBytes = 8 * 1024 * 1024

  /// The largest decoded text body. WebKit relays a text body through the app's process whole, and
  /// a body of control characters escapes to six bytes for each one. At 8 MiB that measured 185 MB
  /// of peak footprint, against 48 MB for 8 MiB of binary. At 2 MiB the worst case is about the
  /// same as a binary body at its limit.
  public static let textBodyBytes = 2 * 1024 * 1024

  public static let chunkBytes = InspectorLimits.bodyChunkBytes

  /// The limit for a response of `mime`. A type is binary only when it is known to be, so a type
  /// the list does not know gets the text limit.
  public static func bodyLimit(mime: String, type: String) -> Int {
    binaryKinds.contains(type) && isBinary(mime: mime) ? bodyBytes : textBodyBytes
  }

  /// The request types whose bodies WebKit encodes by their content type. It returns a script, a
  /// stylesheet, a document, or an image as text whatever the page declared, so a mislabeled one
  /// would relay as text. Only these types may take the binary limit.
  static let binaryKinds = ["Fetch", "XHR"]

  static let binaryPrefixes = ["image/", "audio/", "video/", "font/"]

  static let binaryTypes: Set<String> = [
    "application/octet-stream", "application/pdf", "application/zip", "application/gzip",
    "application/wasm", "application/x-gzip", "application/vnd.ms-fontobject",
  ]

  static func isBinary(mime: String) -> Bool {
    let type =
      mime.lowercased().split(separator: ";").first.map {
        $0.trimmingCharacters(in: .whitespaces)
      } ?? ""

    if type == "image/svg+xml" { return false }

    if binaryPrefixes.contains(where: { type.hasPrefix($0) }) { return true }

    return binaryTypes.contains(type)
  }
}

/// One request, response, or load end of a page or one of its dedicated workers, as a fixed and
/// bounded report.
public struct NetworkRecord: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case request
    case response
    case finished
    case failed
    case cached
  }

  public var kind: Kind
  public var id: String
  public var worker: String?
  public var url: String?
  public var method: String?
  public var type: String?
  public var frame: String?
  public var status: Int?
  public var statusText: String?
  public var mime: String?
  public var source: String?
  public var headers: [[String]]
  public var headerCount: Int
  public var headersCut: Bool
  public var postBytes: Int?
  public var redirectStatus: Int?
  public var redirectLocation: String?

  /// The decoded size the frontend counted, and whether it trusts it.
  public var size: Int?
  public var sizeKnown: Bool
  public var encodedSize: Int?
  public var error: String?
  public var canceled: Bool
}

/// What a body fetch can answer other than the body. Each case has a fixed name a script sees.
public enum NetworkBodyError: Error, Equatable, Sendable, CustomStringConvertible {
  case tooLarge(size: Int, limit: Int)
  case sizeUnknown
  case notFinished
  case failedLoad
  case expired
  case busy
  case unsupported
  case notWatching
  case bridgeEnded
  case timedOut
  case invalid(String)

  public var description: String {
    switch self {
    case .tooLarge(let size, let limit): return "too-large (\(size) bytes, limit \(limit))"
    case .invalid(let why): return "invalid (\(why))"
    default: return name
    }
  }

  public var name: String {
    switch self {
    case .tooLarge: return "too-large"
    case .sizeUnknown: return "size-unknown"
    case .notFinished: return "not-finished"
    case .failedLoad: return "load-failed"
    case .expired: return "expired"
    case .busy: return "busy"
    case .unsupported: return "unsupported"
    case .notWatching: return "not-watching"
    case .bridgeEnded: return "bridge-ended"
    case .timedOut: return "timed-out"
    case .invalid: return "invalid"
    }
  }
}

public struct NetworkBody: Equatable, Sendable {
  public var data: Data
  public var isText: Bool
}

/// What the host knows of one request from the reports it has seen, for answering a body request
/// before anything is sent. The frontend checks again, and it is the one that decides.
public struct NetworkRequestState: Equatable, Sendable {
  public var mime: String
  public var type: String
  public var finished: Bool
  public var failed: Bool
  public var size: Int?
  public var sizeKnown: Bool

  /// Why a body of this request cannot be fetched, or nil when it can. A nil here is a guess the
  /// frontend can still refuse.
  public var refusal: NetworkBodyError? {
    if failed { return .failedLoad }

    if !finished { return .notFinished }

    guard sizeKnown, let size else { return .sizeUnknown }

    let limit = NetworkLimits.bodyLimit(mime: mime, type: type)

    if size > limit { return .tooLarge(size: size, limit: limit) }

    return nil
  }
}

/// A watch on the network of one web view. It attaches to the view's shared inspector session and
/// reports each request, response, and load end of the page as a bounded `NetworkRecord`. A fetched
/// body arrives through `body(of:)`. The watch reports nothing from before it started.
@MainActor
public final class NetworkWatch {
  private let session: InspectorTabSession
  private var token = 0
  private let onRecord: @MainActor (NetworkRecord) -> Void
  private var stopped = false
  private var table: [String: NetworkRequestState] = [:]
  private var order: [String] = []

  public static func start(
    on view: WKWebView, gate: PrivateCapabilityGate,
    timeouts: InspectorConnection.Timeouts = InspectorConnection.Timeouts(),
    session: InspectorTabSession? = nil,
    onRecord: @escaping @MainActor (NetworkRecord) -> Void,
    onLoss: @escaping @MainActor (String, Int) -> Void,
    onEnd: @escaping @MainActor (InspectorWatchEnd) -> Void
  ) async throws -> NetworkWatch {
    try gate.run(.networkRead) {}

    let session = session ?? InspectorTabSession(view: view, timeouts: timeouts)
    let watch = NetworkWatch(session: session, onRecord: onRecord)

    watch.token = try await session.attach(
      .network,
      listener: InspectorTabSession.Listener(
        onEvent: { [weak watch] event in watch?.receive(event) }, onLoss: onLoss, onEnd: onEnd))

    return watch
  }

  private init(
    session: InspectorTabSession, onRecord: @escaping @MainActor (NetworkRecord) -> Void
  ) {
    self.session = session
    self.onRecord = onRecord
  }

  public var isActive: Bool { !stopped && session.isActive(.network) }

  var ingressStats: InspectorIngressStats { session.ingressStats }

  public func stop() async {
    guard !stopped else { return }

    stopped = true
    table = [:]
    order = []

    await session.detach(.network, token: token)
  }

  /// What the host knows of the request, or nil when it has not seen it or it was evicted.
  public func state(of id: String) -> NetworkRequestState? { table[id] }

  private func receive(_ event: InspectorEvent) {
    guard !stopped, let record = NetworkDecoder.record(from: event) else { return }

    if record.worker == nil { note(record) }

    onRecord(record)
  }

  private func note(_ record: NetworkRecord) {
    var state =
      table[record.id]
      ?? NetworkRequestState(
        mime: "", type: "", finished: false, failed: false, size: nil, sizeKnown: false)

    if table[record.id] == nil {
      order.append(record.id)

      if order.count > NetworkLimits.requestsTracked {
        table[order.removeFirst()] = nil
      }
    }

    switch record.kind {
    case .request:
      state.finished = false
      state.failed = false
      state.size = nil
      state.type = record.type ?? ""
      state.sizeKnown = false

    case .response:
      state.mime = record.mime ?? ""
      if let type = record.type { state.type = type }

    case .finished:
      state.finished = true
      state.size = record.size
      state.sizeKnown = record.sizeKnown && (record.size ?? 0) > 0

    case .failed:
      state.failed = true

    case .cached:
      state.mime = record.mime ?? ""
      state.type = record.type ?? ""
      state.finished = true
      state.size = record.size
      state.sizeKnown = record.sizeKnown && (record.size ?? 0) > 0
    }

    table[record.id] = state
  }

  /// Where the running body transfer stands, or where the last one that failed stood: the message
  /// it waits on, for how long, and after how many chunks. Nil when no transfer ran or failed.
  public var bodyProgress: String? { session.live?.bodyProgress }

  /// Fetches the body of a finished request. Nothing is sent when the host already knows the body
  /// is past its limit or its size is unknown. The frontend decides again before it sends, and
  /// WebKit's own copy is never fetched twice.
  public func body(of id: String) async throws -> NetworkBody {
    guard !stopped, let connection = session.live, session.isActive(.network) else {
      throw NetworkBodyError.notWatching
    }

    guard let state = table[id] else { throw NetworkBodyError.expired }

    if let refusal = state.refusal { throw refusal }

    do {
      return try await connection.fetchBody(requestID: id)
    } catch NetworkBodyError.tooLarge(let size, 0) {
      throw NetworkBodyError.tooLarge(
        size: size, limit: NetworkLimits.bodyLimit(mime: state.mime, type: state.type))
    }
  }
}

enum NetworkDecoder {
  static func record(from event: InspectorEvent) -> NetworkRecord? {
    guard let json = event.paramsJSON, let data = json.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rawID = params["id"] as? String
    else { return nil }

    let id = cut(rawID, NetworkLimits.idBytes)
    var record = NetworkRecord(
      kind: .request, id: id, worker: event.worker, url: nil, method: nil, type: nil, frame: nil,
      status: nil, statusText: nil, mime: nil, source: nil, headers: [], headerCount: 0,
      headersCut: false, postBytes: nil, redirectStatus: nil, redirectLocation: nil, size: nil,
      sizeKnown: false, encodedSize: nil, error: nil, canceled: false)

    switch event.method {
    case NetworkEvents.requestWillBeSent:
      record.kind = .request
      record.url = text(params["url"], NetworkLimits.urlBytes)
      record.method = text(params["method"], NetworkLimits.methodBytes)
      record.type = text(params["type"], NetworkLimits.typeBytes)
      record.frame = text(params["frame"], NetworkLimits.frameBytes)
      record.postBytes = int(params["postBytes"])
      record.redirectStatus = int(params["redirectStatus"])
      record.redirectLocation = text(params["redirectLocation"], NetworkLimits.locationBytes)

      applyHeaders(params, to: &record)

    case NetworkEvents.responseReceived:
      record.kind = .response
      record.url = text(params["url"], NetworkLimits.urlBytes)
      record.status = int(params["status"])
      record.statusText = text(params["statusText"], NetworkLimits.statusTextBytes)
      record.mime = text(params["mime"], NetworkLimits.mimeBytes)
      record.source = text(params["source"], NetworkLimits.sourceBytes)
      record.type = text(params["type"], NetworkLimits.typeBytes)

      applyHeaders(params, to: &record)

    case NetworkEvents.loadingFinished:
      record.kind = .finished
      record.size = int(params["decoded"])
      record.encodedSize = int(params["encoded"])
      record.sizeKnown = (params["known"] as? Bool) ?? false

    case NetworkEvents.loadingFailed:
      record.kind = .failed
      record.error = text(params["error"], NetworkLimits.errorBytes)
      record.canceled = (params["canceled"] as? Bool) ?? false

    case NetworkEvents.servedFromMemoryCache:
      record.kind = .cached
      record.url = text(params["url"], NetworkLimits.urlBytes)
      record.type = text(params["type"], NetworkLimits.typeBytes)
      record.frame = text(params["frame"], NetworkLimits.frameBytes)
      record.mime = text(params["mime"], NetworkLimits.mimeBytes)
      record.status = int(params["status"])
      record.size = int(params["decoded"])
      record.sizeKnown = (params["known"] as? Bool) ?? false

    default:
      return nil
    }

    return record
  }

  private static func applyHeaders(_ params: [String: Any], to record: inout NetworkRecord) {
    var pairs: [[String]] = []
    var bytes = 0

    for item in (params["headers"] as? [[String]] ?? []).prefix(NetworkLimits.headers) {
      guard item.count == 2 else { continue }

      let name = cut(item[0], NetworkLimits.headerNameBytes)
      let value = cut(item[1], NetworkLimits.headerValueBytes)
      let size = name.utf8.count + value.utf8.count

      guard bytes + size <= NetworkLimits.headersBytes else { break }

      bytes += size
      pairs.append([name, value])
    }

    record.headers = pairs
    record.headerCount = max(int(params["headerCount"]) ?? pairs.count, pairs.count)
    record.headersCut =
      (params["headersCut"] as? Bool ?? false) || record.headerCount > pairs.count
  }

  private static func text(_ value: Any?, _ limit: Int) -> String? {
    guard let text = value as? String else { return nil }

    return cut(text, limit)
  }

  private static func int(_ value: Any?) -> Int? {
    guard let number = (value as? NSNumber)?.intValue else { return nil }

    return min(max(number, 0), 1 << 53)
  }

  private static func cut(_ text: String, _ limit: Int) -> String {
    ConsoleDecoder.cut(text, to: limit).text
  }
}
