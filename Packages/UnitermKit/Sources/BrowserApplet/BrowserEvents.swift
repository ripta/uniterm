import AppletKit
import Foundation

/// A kind of page event. The raw value is the name a script sees.
enum BrowserEventKind: String, CaseIterable, Sendable {
  case navigationStarted = "navigation-started"
  case navigationCommitted = "navigation-committed"
  case navigationFinished = "navigation-finished"
  case navigationFailed = "navigation-failed"
  case serverRedirect = "server-redirect"
  case contentProcessTerminated = "content-process-terminated"
  case dialogOpened = "dialog-opened"
  case frameAppeared = "frame-appeared"
  case scriptFinished = "script-finished"
  case captureFinished = "capture-finished"
  case cookiesFinished = "cookies-finished"
  case resourceLoaded = "resource-loaded"
  case consoleMessage = "console-message"
  case uncaughtException = "uncaught-exception"
  case consoleWatch = "console-watch"
  case networkIntercepted = "network-intercepted"
  case networkControl = "network-control"
  case debuggerPaused = "debugger-paused"
  case debuggerResumed = "debugger-resumed"
  case debuggerState = "debugger"
  case networkRequest = "network-request"
  case networkResponse = "network-response"
  case networkFinished = "network-finished"
  case networkWatch = "network-watch"
  case bodyFinished = "body-finished"

  /// The kinds a caller holding `powers` may see.
  ///
  /// Each kind is gated by the permission whose power it reveals. Browser read covers the
  /// navigation and frame events, since they carry addresses and origins.
  ///
  /// A dialog's message is page text, so only browser script covers its event. Browser script
  /// covers frames too, since a script cannot target a frame it cannot name. It covers the event
  /// that a run-script finished, since the event names the script's handle and result size. Pane
  /// capture covers the event that a PDF or a find finished, which names its handle and size the
  /// same way. Browser cookies covers the event that a cookie read or write finished. Browser
  /// network read covers the event that a resource load completed, the network reports, and the end
  /// of a body fetch. Browser console covers a console message, an uncaught error, and the report
  /// that a console watch started, lost events, or stopped. Browser network control covers a held
  /// request and the report that control started, held a rule, lost requests, or stopped.
  static func visible(to powers: Set<AppletCommandPermission>) -> Set<BrowserEventKind> {
    var kinds: Set<BrowserEventKind> = []

    if powers.contains(.browserRead) {
      kinds.formUnion([
        .navigationStarted, .navigationCommitted, .navigationFinished, .navigationFailed,
        .serverRedirect, .contentProcessTerminated, .frameAppeared,
      ])
    }

    if powers.contains(.browserScript) {
      kinds.formUnion([.dialogOpened, .frameAppeared, .scriptFinished])
    }

    if powers.contains(.paneCapture) {
      kinds.insert(.captureFinished)
    }

    if powers.contains(.browserCookies) {
      kinds.insert(.cookiesFinished)
    }

    if powers.contains(.browserNetworkRead) {
      kinds.formUnion([
        .resourceLoaded, .networkRequest, .networkResponse, .networkFinished, .networkWatch,
        .bodyFinished,
      ])
    }

    if powers.contains(.browserConsole) {
      kinds.formUnion([.consoleMessage, .uncaughtException, .consoleWatch])
    }

    if powers.contains(.browserNetworkControl) {
      kinds.formUnion([.networkIntercepted, .networkControl])
    }

    if powers.contains(.browserDebug) {
      kinds.formUnion([.debuggerPaused, .debuggerResumed, .debuggerState])
    }

    return kinds
  }
}

/// The bounds on what one tab, and one run, may keep of its page events, and on one reply.
///
/// Every number is a policy value with no setting. The reply budget sits well under a script
/// reply's 64 KiB body, and every field cap keeps one encoded event far under it.
struct BrowserEventLimits: Sendable, Equatable {
  /// Events a tab keeps. A full buffer drops its oldest and counts them.
  var eventsPerTab = 256

  /// Bytes a tab's events may take, by the size each event counts for.
  var bytesPerTab = 128 * 1024

  /// Bytes all of one run's tabs may take together.
  var bytesPerRun = 512 * 1024

  /// The most events one reply carries.
  var eventsPerReply = 64

  /// The most bytes of events one reply carries, by the same count.
  var bytesPerReply = 40 * 1024

  /// The longest a next-events call holds, however long the caller asks. A Ctrl-C reaches a script
  /// when its call returns, so this is also the longest an interrupt waits.
  static let maximumWaitMilliseconds = 30_000

  /// How long a next-events call holds when the caller names no time.
  static let defaultWaitMilliseconds = 10_000

  /// The most bytes of an address one event carries. A longer one is cut, and the flag is set.
  /// It sits under a script string's 4096 bytes, so the applet cuts it, never the wire.
  static let addressBytes = 2048

  static let messageBytes = 1024
  static let originBytes = 256
  static let mimeBytes = 128
  static let failureBytes = 256

  /// The most tabs one run holds a hidden inspector on at once, for the console, the network, or
  /// both. Each is a hidden inspector frontend in a content process.
  static let inspectorTabsPerRun = 4
}

/// One buffered event. `bytes` is what the event counts for against the buffer's bounds.
struct BrowserEvent: Sendable, Equatable {
  let sequence: UInt64
  let kind: BrowserEventKind
  let fields: [String: JSONValue]
  let bytes: Int

  /// The event as a reply carries it.
  var value: JSONValue {
    var all = fields

    all["seq"] = .number(Double(sequence))
    all["kind"] = .string(kind.rawValue)

    return .object(all)
  }

  /// What an event counts for. Text counts at its worst encoded size, since a control character
  /// escapes to six bytes and a quote or backslash to two, and a reply's budget is in encoded
  /// bytes.
  static func size(of fields: [String: JSONValue]) -> Int {
    var total = 64

    for (key, value) in fields { total += key.utf8.count + 8 + size(of: value) }

    return total
  }

  private static func size(of value: JSONValue) -> Int {
    switch value {
    case .string(let text):
      var total = 0

      for byte in text.utf8 { total += byte < 0x20 ? 6 : (byte == 0x22 || byte == 0x5C ? 2 : 1) }

      return total

    case .array(let items):
      return items.reduce(8) { $0 + 4 + size(of: $1) }

    case .object(let members):
      return members.reduce(8) { $0 + $1.key.utf8.count + 8 + size(of: $1.value) }

    default:
      return 0
    }
  }
}

/// The kind of a resource load, from its response's content type. The list is fixed, so a page
/// cannot invent a name that a script then trusts.
enum ResourceKind: String, CaseIterable, Sendable {
  case document
  case script
  case stylesheet
  case image
  case font
  case media
  case data
  case other

  init(mimeType: String?) {
    let mime = (mimeType ?? "").lowercased()

    switch true {
    case mime == "text/html" || mime == "application/xhtml+xml": self = .document
    case mime.contains("javascript") || mime.contains("ecmascript"): self = .script
    case mime == "text/css": self = .stylesheet
    case mime.hasPrefix("image/"): self = .image
    case mime.contains("font"): self = .font
    case mime.hasPrefix("audio/") || mime.hasPrefix("video/"): self = .media
    case mime.contains("json") || mime.contains("xml") || mime == "text/plain": self = .data
    default: self = .other
    }
  }
}

/// What a tab holds from the direct private calls.
struct DirectSettings: Equatable, Sendable {
  var watchesResourceLoads = false
  var watchesConsole = false
  var watchesNetwork = false
  var controlsNetwork = false
  var debugs = false
  var watchesRaw = false
  var deviceScale: Double?

  var isDefault: Bool { self == DirectSettings() }
}

/// Fields for the events that carry text a page chose, cut to their caps.
enum BrowserEventFields {
  /// An address, cut to its cap with a flag that says so.
  static func address(_ text: String) -> [String: JSONValue] {
    let cut = cut(text, to: BrowserEventLimits.addressBytes)

    return ["url": .string(cut.text), "truncated": .bool(cut.wasCut)]
  }

  /// `text` cut to at most `limit` UTF-8 bytes, on a character boundary, so a base letter never
  /// loses its combining mark.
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

/// One tab's buffer of events, as a cursor reads it.
///
/// Sequence numbers start at 1 and rise by one for each event stored, so the gap between a reader's
/// cursor and the oldest event kept is exactly what was dropped. An append is constant time apart
/// from the drop of old events, which the bounds keep to a few.
struct BrowserEventLog {
  private(set) var events: [BrowserEvent] = []
  private(set) var newest: UInt64 = 0
  private(set) var bytes = 0

  /// The kinds of the events dropped most recently, oldest first. The first is the kind of the event
  /// with sequence `droppedBase`. A reader that sees fewer kinds than the buffer holds counts only
  /// the drops it could have seen. A drop older than this window counts for every reader.
  private var droppedKinds: [BrowserEventKind] = []
  private var droppedBase: UInt64 = 1
  private static let droppedWindow = 4096

  /// An empty buffer whose next event takes the number after `base`. A tab that kept its numbers
  /// across a change of control starts its next buffer here. `droppedBase` follows, since the first
  /// event dropped from this buffer has the sequence `base + 1`, and the dropped kinds are indexed
  /// from it.
  init(startingAfter base: UInt64 = 0) {
    newest = base
    droppedBase = base + 1
  }

  /// The sequence of the oldest event kept, or one past the newest when none is kept.
  var oldest: UInt64 { events.first?.sequence ?? newest + 1 }

  /// Stores an event, dropping the oldest while a bound is over. `runBytes` is what the run's other
  /// tabs hold, so the run's budget bounds this tab's too. An event that cannot fit even in an
  /// empty buffer is stored anyway, alone, since a cursor must never skip it unseen.
  mutating func append(
    _ kind: BrowserEventKind, _ fields: [String: JSONValue], limits: BrowserEventLimits,
    runBytes: Int
  ) {
    newest += 1

    let event = BrowserEvent(
      sequence: newest, kind: kind, fields: fields, bytes: BrowserEvent.size(of: fields))

    events.append(event)
    bytes += event.bytes

    var drop = 0

    while events.count - drop > 1,
      events.count - drop > limits.eventsPerTab || bytes > limits.bytesPerTab
        || bytes + runBytes > limits.bytesPerRun
    {
      bytes -= events[drop].bytes
      drop += 1
    }

    if drop > 0 {
      droppedKinds.append(contentsOf: events[..<drop].map(\.kind))
      events.removeFirst(drop)

      if droppedKinds.count > 2 * Self.droppedWindow {
        let extra = droppedKinds.count - Self.droppedWindow

        droppedKinds.removeFirst(extra)
        droppedBase += UInt64(extra)
      }
    }
  }

  /// How many events after `cursor` were dropped before the caller read them. Only a kind in
  /// `kinds` counts, since an event the caller may not see is not its loss.
  func dropped(after cursor: UInt64, kinds: Set<BrowserEventKind>) -> Int {
    scanDropped(after: cursor, kinds: kinds).count
  }

  /// The count behind `dropped`, and how many kinds it looked at to get it.
  func scanDropped(after cursor: UInt64, kinds: Set<BrowserEventKind>) -> (
    count: Int, examined: Int
  ) {
    guard oldest > cursor + 1 else { return (0, 0) }

    let first = cursor + 1

    var count = 0
    var examined = 0

    // Drops older than the retained kinds count for every reader, so they need no walk.
    if first < droppedBase {
      count += Int(min(droppedBase, oldest) - first)
    }

    let start = max(first, droppedBase)

    if start < oldest {
      for sequence in start..<oldest {
        examined += 1

        if kinds.contains(droppedKinds[Int(sequence - droppedBase)]) { count += 1 }
      }
    }

    return (count, examined)
  }

  /// The events after `cursor` that `kinds` allows, as many as `limits` lets one reply carry. The
  /// returned cursor is the newest event the reply covers, or the newest of all when the reply
  /// reaches the end, so events of a hidden kind are skipped and never end a wait.
  func read(after cursor: UInt64, kinds: Set<BrowserEventKind>, limits: BrowserEventLimits)
    -> (events: [BrowserEvent], cursor: UInt64)
  {
    var taken: [BrowserEvent] = []
    var size = 0

    for event in events where event.sequence > max(cursor, oldest - 1) {
      guard kinds.contains(event.kind) else { continue }

      guard taken.count < limits.eventsPerReply,
        taken.isEmpty || size + event.bytes <= limits.bytesPerReply
      else { return (taken, taken[taken.count - 1].sequence) }

      taken.append(event)
      size += event.bytes
    }

    return (taken, newest)
  }

  /// Whether a read after `cursor` has something to report: a visible event or a drop.
  func hasNews(after cursor: UInt64, kinds: Set<BrowserEventKind>) -> Bool {
    dropped(after: cursor, kinds: kinds) > 0
      || events.contains { $0.sequence > cursor && kinds.contains($0.kind) }
  }
}
