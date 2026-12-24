import Foundation

enum InspectorLimits {
  /// The largest protocol message the frontend forwards whole. A bigger one reaches the host only
  /// as a notice with its size.
  static let maxForwardedMessageBytes = 16 * 1024

  /// The largest envelope the host accepts from the frontend. It holds a forwarded message and its
  /// framing.
  static let maxEnvelopeBytes = 64 * 1024

  /// The largest command the frontend accepts from the host.
  static let maxCommandBytes = 32 * 1024

  /// The most commands that may wait for a reply at once.
  static let maxPending = 256

  /// Protocol ids the bridge issues start here, so they never collide with the frontend's own.
  static let idBase = 2_000_000_000

  /// The most events the bridge forwards in a burst, and the steady rate after it. The frontend
  /// receives everything a page logs, so these bound only what reaches the app. The rest is counted.
  static let eventBurst = 256
  static let eventsPerSecond = 200

  /// What the bridge keeps while the rate limit holds events back. A full queue drops its oldest
  /// entry and counts it, so what a flood leaves is its newest lines.
  static let queuedEvents = 64
  static let queuedBytes = 64 * 1024

  /// How often the bridge sends queued events as tokens come back.
  static let drainMilliseconds = 25

  /// How often the bridge reports what it dropped. One report carries every reason's count.
  static let dropReportMilliseconds = 250

  /// What the bridge holds from a replacement page target until the host validates it. Past either
  /// bound a held event is counted as dropped.
  static let heldEvents = 64
  static let heldBytes = 64 * 1024

  /// The most dedicated workers the bridge tracks at once. A worker past it reports nothing.
  static let maxWorkers = 32

  /// The longest worker id the host accepts.
  static let maxWorkerIDBytes = 128

  /// The network lane has its own bucket, so a page load cannot starve console lines. A page
  /// load sends three to five events for each request.
  static let networkBurst = 512
  static let networkPerSecond = 400
  static let networkQueuedEvents = 128
  static let networkQueuedBytes = 128 * 1024

  /// The largest network protocol message the frontend parses. A request that carries a large
  /// body in its post data, or a response with enormous headers, passes this and is counted as
  /// dropped. The frontend's own content process holds the copy, not the app.
  static let networkParseBytes = 4 * 1024 * 1024

  /// The most requests the frontend tracks for body reads. The oldest is evicted, and a reference
  /// to it expires.
  static let maxTrackedRequests = 1024

  /// What a controller may hold in the frontend at once. The numbers are policy values with no
  /// setting. A rule past the cap is refused, a held request past the cap continues at once and is
  /// counted, and a pattern, a mock body, an edited header set, and replacement post data are cut
  /// at the sizes below.
  static let maxInterceptRules = 32
  static let maxInterceptPatternBytes = 2048
  static let maxHeldIntercepts = 64

  /// The longest address the bridge matches against its rules. A longer one is not matched and
  /// continues, so a regular expression never runs on an address the page made enormous.
  static let maxMatchedAddressChars = 2048
  static let maxMockBodyBytes = 16 * 1024
  static let maxPostDataBytes = 16 * 1024
  static let maxEditedHeaders = 16

  /// The most interception reports the frontend sends in a burst, and the steady rate after it. A
  /// report is never queued. One the lane cannot take continues at once and is counted.
  static let interceptBurst = 128
  static let interceptsPerSecond = 100

  /// How long the frontend holds an interception before it continues the request on its own, in
  /// case the host's timer never fires. The host's own deadline is shorter.
  ///
  /// A test shortens it before it connects, since the frontend's timer is real time and not the
  /// injected clock. Nothing else writes it.
  nonisolated(unsafe) static var interceptFallback = Duration.seconds(40)

  /// How long the frontend waits for WebKit to answer the commands of one reset, in milliseconds.
  static let resetWaitMilliseconds = 2500

  /// What a controller may hold in the debugger at once. Every number is a policy value with no
  /// setting. A pause projects at most `maxPausedFrames` frames, each with a cut name and address.
  static let maxBreakpoints = 32
  static let maxBreakpointPatternBytes = 2048
  static let maxPausedFrames = 16
  static let pausedFunctionBytes = 256
  static let maxExpressionBytes = 16 * 1024

  /// A pause, a page's evaluation reply, and the matched CSS rules are parsed in the frontend up to
  /// this many characters. A reply past it fails with its size. The frontend's own content process
  /// holds the copy, and WebKit's relay has already carried it through the app.
  static let debugParseChars = 4 * 1024 * 1024

  /// The longest string an evaluation hands back, in characters. A longer string reports its length.
  static let evalStringChars = 4096

  /// The longest profile, in milliseconds. A profile ends at its duration whether or not anyone
  /// stops it.
  static let profileMaxMilliseconds = 5_000

  /// The longest `ScriptProfiler.trackingComplete` message the frontend parses, in characters. A
  /// profile past it is refused with its size. WebKit's relay carries the message through the app
  /// before the frontend can look at its length, so this bounds the frontend's copy and nothing
  /// upstream of it.
  nonisolated(unsafe) static var profileParseChars = 32 * 1024 * 1024

  /// The matched-rules projection. It is cut to these counts and to a byte budget that fits the
  /// envelope the host accepts.
  static let cssRules = 32
  static let cssProperties = 24
  static let cssTextBytes = 1024
  static let cssReplyBytes = 40 * 1024
  static let cssSelectorBytes = 1024

  /// How long the frontend leaves a paused page paused before it resumes it on its own, in case the
  /// host's 30-second timer never fires. A test shortens it before it connects.
  nonisolated(unsafe) static var debugFallback = Duration.seconds(40)

  /// How long the frontend waits after a step for the pause that ends it. WebKit sends no resumed
  /// event for a step, and a step that leaves the outermost frame pauses at the next statement the
  /// page runs, which may be never. A step with no pause in this time counts as settled, and the
  /// page counts as running. A test shortens it before it connects.
  nonisolated(unsafe) static var stepSettle = Duration.seconds(2)

  /// The raw lane has its own bucket and queue, so raw events never take the typed lanes' tokens.
  /// The numbers are policy values with no setting.
  static let rawBurst = 128
  static let rawPerSecond = 64
  static let rawQueuedEvents = 64
  static let rawQueuedBytes = 128 * 1024

  /// The bridge's own control ids take this many numbers from `controlIDOffset`, and then they
  /// wrap. Raw ids start at `rawIDOffset`, so a control id never reaches them.
  static let controlIDOffset = 120_000_000
  static let controlIDSpan = 10_000_000

  /// Raw protocol ids sit between the body transfers and the bridge's own control ids, so no id
  /// space overlaps. The span is the most raw commands one bridge issues before it refuses more.
  static let rawIDOffset = 130_000_000
  static let rawIDSpan = 16_000_000

  /// The pause between closing a view's inspector and connecting to it again.
  static let closeSettle = Duration.milliseconds(250)

  /// How often the host calls into a live frontend. WebKit suspends a frontend that has no window
  /// a few seconds after the host's last call, and what the page's target sends it then waits
  /// until the next one. So this is also the longest an event waits there.
  static let keepAwake = Duration.seconds(1)

  /// The longest a fetched body stays in the frontend, from the moment it is ready.
  static let bodyRetention = Duration.seconds(30)

  /// The most decoded bytes one chunk carries, and the largest chunk's base64 form.
  static let bodyChunkBytes = 16 * 1024
}

/// Where a script message came from, reduced to what the gate checks.
struct MessageOrigin: Equatable, Sendable {
  var view: ObjectIdentifier?
  var isMainFrame: Bool
  var handlerName: String
}

enum IngressRejection: Error, Hashable, Sendable {
  case wrongView
  case notMainFrame
  case wrongHandler
  case notText
  case oversized(Int)
  case malformed
  case wrongSession
  case staleGeneration
  case replayed
  case inactive
}

/// One frontend-to-host message that passed the gate.
struct IngressEnvelope {
  var kind: String
  var body: [String: Any]
}

/// The host's gate for everything the hidden frontend sends. It accepts a message only from the
/// frontend view of the live session, at the right generation and token, in order. A message from
/// the inspected page, another view, an old session, or a session that stopped admitting is
/// refused and counted. Nothing it refuses reaches the session.
struct InspectorIngress {
  let handlerName: String
  let view: ObjectIdentifier
  let generation: UInt64
  let token: String
  private(set) var lastSequence = 0
  var isLive = true
  private(set) var rejections: [IngressRejection: Int] = [:]
  private(set) var accepted = 0
  private(set) var largestAcceptedBytes = 0

  init(handlerName: String, view: ObjectIdentifier, generation: UInt64, token: String) {
    self.handlerName = handlerName
    self.view = view
    self.generation = generation
    self.token = token
  }

  var totalRejected: Int { rejections.values.reduce(0, +) }

  mutating func accept(origin: MessageOrigin, body: Any) -> Result<
    IngressEnvelope, IngressRejection
  > {
    if let rejection = check(origin: origin, body: body) {
      rejections[rejection, default: 0] += 1

      return .failure(rejection)
    }

    let text = body as! String

    guard let parsed = Self.parse(text) else { return reject(.malformed) }

    guard parsed.session == token else { return reject(.wrongSession) }
    guard parsed.generation == generation else { return reject(.staleGeneration) }
    guard parsed.sequence > lastSequence else { return reject(.replayed) }

    lastSequence = parsed.sequence
    accepted += 1
    largestAcceptedBytes = max(largestAcceptedBytes, text.utf8.count)

    return .success(IngressEnvelope(kind: parsed.kind, body: parsed.body))
  }

  private mutating func reject(_ rejection: IngressRejection) -> Result<
    IngressEnvelope, IngressRejection
  > {
    rejections[rejection, default: 0] += 1

    return .failure(rejection)
  }

  private func check(origin: MessageOrigin, body: Any) -> IngressRejection? {
    guard origin.view == view else { return .wrongView }
    guard origin.isMainFrame else { return .notMainFrame }
    guard origin.handlerName == handlerName else { return .wrongHandler }
    guard isLive else { return .inactive }
    guard let text = body as? String else { return .notText }

    let bytes = text.utf8.count

    if bytes > InspectorLimits.maxEnvelopeBytes { return .oversized(bytes) }

    return nil
  }

  private struct Parsed {
    var session: String
    var generation: UInt64
    var sequence: Int
    var kind: String
    var body: [String: Any]
  }

  private static func parse(_ text: String) -> Parsed? {
    guard let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let session = object["session"] as? String,
      let generation = (object["gen"] as? NSNumber)?.uint64Value,
      let sequence = (object["seq"] as? NSNumber)?.intValue,
      let kind = object["kind"] as? String
    else { return nil }

    return Parsed(
      session: session, generation: generation, sequence: sequence, kind: kind, body: object)
  }
}
