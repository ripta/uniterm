import AppKit
import WebKit

/// What the host's gate accepted and refused from the frontend, summed over every session of one
/// connection.
public struct InspectorIngressStats: Equatable, Sendable {
  public var accepted = 0
  public var rejected = 0
  public var rejectionsByReason: [String: Int] = [:]
  public var largestAcceptedBytes = 0
}

/// How a session's cleanup ended.
public enum InspectorCleanup: Equatable, Sendable {
  /// The bridge was retired and the frontend held no command the host had abandoned.
  case confirmed

  /// Cleanup could not confirm that. The connection stays stopped, never silently shared.
  case failed

  /// The frontend was already gone, so there was nothing to clean.
  case notNeeded
}

/// A hidden Web Inspector frontend connected to one web view. It carries protocol commands to the
/// web view's page target and returns replies and events, with no window.
///
/// The frontend's JavaScript runs in a WebKit content process, never in the app. Every message that
/// comes back passes `InspectorIngress` first. A session has a generation and a token. When the
/// user opens Web Inspector on the view, the session stops admitting commands at once, then cleans
/// up, and no later message from it counts.
@MainActor
public final class InspectorConnection: NSObject, WKScriptMessageHandler {
  public enum State: Equatable, Sendable {
    case idle
    case connecting
    case ready
    case needsValidation
    case handedOff
    case ended(InspectorEnd)
  }

  public struct Timeouts: Sendable {
    public var frontendLoad: Duration = .seconds(20)
    public var ready: Duration = .seconds(20)
    public var command: Duration = .seconds(10)
    public var cleanup: Duration = .seconds(3)

    /// How long the host waits for the frontend to say a body is ready, and for each chunk.
    public var body: Duration = .seconds(15)

    /// How long the frontend keeps a fetched body once it is ready.
    public var bodyRetention: Duration = InspectorLimits.bodyRetention

    /// How long a connect waits after the same view's inspector was closed. WebKit closes a
    /// frontend asynchronously and shows no sign when it is done. A connect that follows at once
    /// sometimes finds the reused frontend shown in a window when its reload finishes.
    public var closeSettle: Duration = InspectorLimits.closeSettle

    /// How often the host calls into a live frontend, so WebKit does not leave it suspended.
    public var keepAwake: Duration = InspectorLimits.keepAwake

    public init() {}
  }

  /// WebKit routes a whole protocol result through the app's own process before the frontend can
  /// slice it, so the host cannot bound that ingress. uniterm bounds what it asks for, keeps, and
  /// forwards. `InspectorAdmission` keeps every method that could return an unbounded result out of
  /// `send`. A capability reads a bulk result only through its own transfer, which checks the
  /// size before it sends, and only where `PrivateIngress.bulkAllowed` lists it.
  public nonisolated static let bulkResultsUnavailableReason = PrivateIngress.reason

  /// Whether `capability` may read a bulk result, under its own explicit size limits.
  public nonisolated static func bulkResultsAvailable(for capability: PrivateCapability) -> Bool {
    PrivateIngress.bulkAllowed.contains(capability)
  }

  nonisolated static let handlerName = InspectorBridgeScript.handlerName

  public private(set) var state = State.idle {
    didSet {
      if state != oldValue { stateSink.yield(state) }
    }
  }

  /// How the latest session's cleanup ended, or nil while it runs or before any session ends.
  public private(set) var lastCleanup: InspectorCleanup?

  /// Why the latest cleanup failed, in words, or nil when it did not. A test prints it beside a
  /// failed cleanup, so a failure on CI names its cause.
  private(set) var lastCleanupFailure: String?

  /// What the inspector looked like the last time a connect refused because it was already
  /// visible, or nil when none did. A test prints it beside a failed connect, so a window that
  /// WebKit showed on its own can be told from the user's.
  private(set) var lastVisibleRefusal: String?

  public private(set) var ingressStats = InspectorIngressStats()
  public let events: AsyncStream<InspectorEvent>

  /// Receives each event on the main actor, in place of `events`. A stream that fills drops its
  /// oldest event without a word, so a consumer that must count its losses takes this instead.
  public var eventHandler: (@MainActor (InspectorEvent) -> Void)?

  /// Receives what the connection discarded, by reason, on the main actor. The frontend reports its
  /// own drops here, and so does the host when it cannot deliver an event.
  public var lossHandler: (@MainActor (_ reason: String, _ count: Int) -> Void)?

  /// The same for what the frontend dropped from the network lane.
  public var networkLossHandler: (@MainActor (_ reason: String, _ count: Int) -> Void)?

  /// The same for the interceptions the frontend continued itself, by reason.
  public var controlLossHandler: (@MainActor (_ reason: String, _ count: Int) -> Void)?

  /// What the frontend reports about held interceptions, apart from the events themselves.
  public var controlHandler: (@MainActor (ControlNotice) -> Void)?

  /// What the frontend reports about the debugger, apart from its events.
  public var debugHandler: (@MainActor (DebugNotice) -> Void)?

  /// Receives each raw event, in place of a stream. Raw events never take the typed handlers' path.
  var rawEventHandler: (@MainActor (InspectorEvent) -> Void)?

  /// Receives what the raw lane discarded, by reason.
  var rawLossHandler: (@MainActor (_ reason: String, _ count: Int) -> Void)?

  /// What the live frontend's registrations lack of the raw table, by item. A frontend that
  /// drifted fails raw readiness only, and every other feature goes on.
  public internal(set) var rawProblems: [String] = []

  /// The signature of each raw command the adapter expects. A test sets a different one to make
  /// the frontend look as if it drifted.
  var rawExpectations = InspectorRawAdmission.signatures

  /// Each state the connection enters, for a pane that shows a stopped session.
  public let stateChanges: AsyncStream<State>

  var expectations: InspectorExpectations
  let admission: InspectorAdmission
  let timeouts: Timeouts

  private weak var inspected: WKWebView?
  let clock: any Clock<Duration>

  /// The time the close bookkeeping reads. A close and the next connect's check of it usually run
  /// on different connections, so the times are dates both can compare. A test hands both
  /// connections one source, so the window after a close does not depend on how fast it runs.
  let now: () -> Date

  /// Where the last body transfer that failed stood when it failed.
  var lastFailedBodyProgress: String?
  private let makeLink: LinkFactory
  private let eventSink: AsyncStream<InspectorEvent>.Continuation
  private let stateSink: AsyncStream<State>.Continuation
  var session: Session?
  private var developerExtrasBaseline: Bool?
  private weak var handlerView: WKWebView?
  private weak var lastFrontend: WKWebView?

  /// Set when `close()` starts, so a session's release of the frontend skips a reload that the
  /// close would make pointless.
  private var closing = false
  private static var lastGeneration: UInt64 = 0

  /// The frontend view each inspected view last had, across connections. A watch that ends and
  /// starts again builds a new connection, and WebKit hands that connection the old view back,
  /// still showing the old document, before it loads a new one.
  private static let knownFrontends = NSMapTable<WKWebView, WKWebView>.weakToWeakObjects()

  /// When each inspected view's inspector was last closed, so the next connect can let WebKit
  /// finish closing it.
  private static let lastClosed = NSMapTable<WKWebView, NSDate>.weakToStrongObjects()

  /// The view an earlier connection left, when it still shows a finished document. A view that is
  /// still loading will finish by itself, so the new connection has no old document to wait out.
  private static func finishedFrontend(of inspected: WKWebView) -> WKWebView? {
    guard let view = knownFrontends.object(forKey: inspected), !view.isLoading,
      view.url?.scheme == "inspector-resource"
    else { return nil }

    return view
  }

  /// Opens a hidden inspector on `webView`. The support token comes from the startup probe, which
  /// mints it only when the connection is available on this build.
  public convenience init(
    webView: WKWebView, support: InspectorSupport, timeouts: Timeouts = Timeouts(),
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.init(
      webView: webView, expectations: .connectionProof, admission: .established,
      timeouts: timeouts, clock: clock)
  }

  typealias LinkFactory = @MainActor (WKWebView, String, UInt64) -> any InspectorBridgeLink

  init(
    webView: WKWebView, expectations: InspectorExpectations = .connectionProof,
    admission: InspectorAdmission = .established, timeouts: Timeouts = Timeouts(),
    clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = Date.init,
    makeLink: @escaping LinkFactory = {
      InspectorBridgeClient(frontend: $0, token: $1, generation: $2)
    }
  ) {
    let (stream, sink) = AsyncStream.makeStream(
      of: InspectorEvent.self, bufferingPolicy: .bufferingNewest(1024))
    let (states, stateSink) = AsyncStream.makeStream(
      of: State.self, bufferingPolicy: .bufferingNewest(64))

    self.inspected = webView
    self.expectations = expectations
    self.admission = admission
    self.timeouts = timeouts
    self.clock = clock
    self.now = now
    self.makeLink = makeLink
    self.events = stream
    self.eventSink = sink
    self.stateChanges = states
    self.stateSink = stateSink

    super.init()
  }

  public var generation: UInt64? { session?.generation }

  /// The page target commands go to, or nil while the target needs validation.
  public var targetID: String? { session?.validatedTarget }

  /// Commands sent and not yet answered.
  public var inFlightCommands: Int { session?.pending.count ?? 0 }

  // MARK: Connecting

  /// Connects a hidden frontend and proves the route. A failed connect closes the frontend, ends
  /// with the reason it failed, and leaves nothing running. It fails when the private surface is
  /// missing, the frontend never comes up, its process is the app's own, or its registrations fall
  /// short of what the adapter uses.
  public func connect() async throws -> InspectorProof {
    guard let inspected else { throw InspectorError.notInspectedView }

    lastVisibleRefusal = nil

    if let previous = session?.cleanup { await previous.value }

    switch state {
    case .connecting, .ready, .needsValidation: throw InspectorError.notReady
    case .idle, .handedOff, .ended: break
    }

    // The connect claims its state before it waits, so a second connect in the wait finds the
    // connection busy rather than reaching the frontend beside it.
    let before = state

    state = .connecting

    let inspector: PrivateInspector

    do {
      try await letPreviousCloseFinish(of: inspected)

      let (attached, previousExtras) = try PrivateInspector.attach(to: inspected)

      inspector = attached
      developerExtrasBaseline = developerExtrasBaseline ?? previousExtras

      try await closeReshownFrontend(of: inspector, inspected: inspected)

      // Any window WebKit showed again after this host's close is closed by now, so a window
      // visible now is the user's.
      if try inspector.isVisible() {
        lastVisibleRefusal = visibleSnapshot(of: inspector, inspected: inspected)

        throw InspectorError.userInspectorOpen
      }
    } catch {
      state = before

      throw error
    }

    session = nil
    lastCleanup = nil
    state = .connecting

    let attempt = Attempt()

    do {
      return try await establish(inspector: inspector, inspected: inspected, attempt: attempt)
    } catch {
      abandonFailedConnect(inspector: inspector, attempt: attempt, error: error)

      throw error
    }
  }

  /// The session one connect built, so a failed connect ends its own session and never one that
  /// replaced it.
  private final class Attempt {
    var session: Session?
  }

  private func establish(
    inspector: PrivateInspector, inspected: WKWebView, attempt: Attempt
  ) async throws -> InspectorProof {
    let wasConnected = try inspector.isConnected()
    let left = lastFrontend ?? Self.finishedFrontend(of: inspected)
    let watch = !wasConnected ? left.map(LoadWatch.init) : nil

    try inspector.connect()

    guard var frontend = try inspector.frontendView() else {
      throw InspectorError.frontendNotReady("the inspector has no frontend view")
    }

    lastFrontend = frontend
    Self.knownFrontends.setObject(frontend, forKey: inspected)

    InspectorStorageIsolation.install(on: frontend)
    InspectorEarlyHold.install(on: frontend)

    try await awaitFrontendLoaded(frontend, freshLoad: watch?.view === frontend ? watch : nil)

    if !(await InspectorStorageIsolation.isActive(in: frontend)) {
      let reopened = LoadWatch(frontend)

      try inspector.close()

      Self.lastClosed.setObject(now() as NSDate, forKey: inspected)

      try await letPreviousCloseFinish(of: inspected)
      try inspector.connect()

      guard let again = try inspector.frontendView() else {
        throw InspectorError.frontendNotReady("the inspector has no frontend view")
      }

      frontend = again
      lastFrontend = again
      Self.knownFrontends.setObject(again, forKey: inspected)

      InspectorStorageIsolation.install(on: again)
      InspectorEarlyHold.install(on: again)

      try await awaitFrontendLoaded(again, freshLoad: reopened.view === again ? reopened : nil)

      guard await InspectorStorageIsolation.isActive(in: again) else {
        throw InspectorError.frontendNotReady(
          "the frontend would not take storage of its own, so it would share the user's inspector")
      }
    }

    let hostPID = getpid()
    let frontendPID = try PrivateWebKit.processIdentifier(of: frontend)

    if frontendPID == hostPID { throw InspectorError.frontendInHostProcess }

    let inspectedPID = try? PrivateWebKit.processIdentifier(of: inspected)

    Self.lastGeneration += 1

    let generation = Self.lastGeneration
    let token = UUID().uuidString

    let session = Session(
      client: makeLink(frontend, token, generation),
      inspector: inspector,
      ingress: InspectorIngress(
        handlerName: Self.handlerName, view: ObjectIdentifier(frontend), generation: generation,
        token: token))

    self.session = session
    attempt.session = session

    let epoch = session.epoch

    installHandler(on: frontend)
    observeWindow(of: session)
    observeReload(of: session)

    let ready = try await startBridge(session)
    let problems = ready.registrations.mismatches(against: expectations)

    if !problems.isEmpty { throw InspectorError.metadataMismatch(problems) }

    rawProblems = InspectorRawAdmission.mismatches(
      live: ready.registrations.raw, expected: rawExpectations)

    guard try inspector.inspectedView() === inspected else { throw InspectorError.notInspectedView }

    let visible = try inspector.isVisible()
    let withoutWindow = frontend.window?.isVisible != true && !visible

    try await validate(session, target: ready.target, epoch: epoch)

    state = .ready
    keepAwake(session)

    return InspectorProof(
      build: .current(), generation: generation, connectedWithoutWindow: withoutWindow,
      targetID: ready.target, hostProcessID: hostPID, frontendProcessID: frontendPID,
      inspectedProcessID: inspectedPID,
      frontendRunsOutsideHost: frontendPID != hostPID && frontendPID != inspectedPID,
      registeredCommands: ready.registrations.commands.values.compactMap { $0 }.count,
      registeredEvents: ready.registrations.events.values.compactMap { $0 }.count)
  }

  /// Waits out what is left of `Timeouts.closeSettle` since this view's inspector was closed. The
  /// wait is the pause WebKit needs, measured: a connect that began at once failed about one
  /// restart in four, and a pause of 60 ms did not.
  private func letPreviousCloseFinish(of inspected: WKWebView) async throws {
    guard let closed = Self.lastClosed.object(forKey: inspected) else { return }

    let remaining = timeouts.closeSettle.seconds - now().timeIntervalSince(closed as Date)

    guard remaining > 0 else { return }

    try await clock.sleep(for: .seconds(remaining))
  }

  /// Records this host's close of `inspected`'s inspector, and watches whether the inspector
  /// connects again right after it.
  ///
  /// After some closes, most often of a frontend still loading, WebKit connects the inspector
  /// again by itself within a few milliseconds, reloads the reused frontend, and shows its window
  /// when that reload finishes. The reconnect is prompt, but the reload can take any time on a
  /// busy machine. So the guard holds only the reconnect to two settles after the close, and
  /// leaves the reload unbounded.
  ///
  /// The guard only watches. It never closes a window, so a user who opens Inspect Element right
  /// after a watch ends keeps it. Only the host's next connect acts on what the guard saw. See
  /// `closeReshownFrontend`.
  private func noteHostClose(of inspector: PrivateInspector, inspected: WKWebView) {
    let closed = now()

    Self.lastClosed.setObject(closed as NSDate, forKey: inspected)

    let now = now
    let window = 2 * timeouts.closeSettle.seconds

    let task = Task { @MainActor [weak inspected] () -> Bool in
      while now().timeIntervalSince(closed) < window {
        guard inspected != nil else { return false }

        if (try? inspector.isConnected()) == true { return true }

        try? await Task.sleep(for: .milliseconds(5))
      }

      return false
    }

    Self.reshowGuards.setObject(ReshowGuard(task: task), forKey: inspected)
  }

  /// Waits for what the last host close's guard saw, and closes a frontend WebKit is showing
  /// again because of that close. A connect calls this before it judges a visible window.
  ///
  /// When the inspector connected again inside the guard's window, the reload it started is the
  /// host's, however long it runs. The connect waits for that reload to finish and closes the
  /// window it shows. Closing a frontend mid-load is what makes WebKit show it again, so the close
  /// waits for the load. A user who opened their own inspector inside that window has it closed
  /// once, by this connect.
  private func closeReshownFrontend(of inspector: PrivateInspector, inspected: WKWebView)
    async throws
  {
    guard let guarded = Self.reshowGuards.object(forKey: inspected) else { return }

    let reconnected = await guarded.task.value

    if Self.reshowGuards.object(forKey: inspected) === guarded {
      Self.reshowGuards.removeObject(forKey: inspected)
    }

    guard reconnected, try inspector.isConnected() else { return }

    func reloaded() throws -> Bool {
      if try inspector.isVisible() { return true }

      guard let frontend = try inspector.frontendView() else { return false }

      return !frontend.isLoading && frontend.url?.scheme == "inspector-resource"
    }

    // A failing connect may run with no load limit at all, and this reload is not that connect's.
    // It gets the default limit.
    let limit = Timeouts().frontendLoad
    let started = ContinuousClock.now

    while ContinuousClock.now - started < limit, try inspector.isConnected(), !(try reloaded()) {
      try await Task.sleep(for: .milliseconds(10))
    }

    try inspector.close()

    Self.lastClosed.setObject(now() as NSDate, forKey: inspected)

    try await letPreviousCloseFinish(of: inspected)
  }

  /// The watch that one host close started, kept per inspected view across connections. Its task
  /// tells whether the inspector connected again inside the window after the close.
  final class ReshowGuard {
    let task: Task<Bool, Never>

    init(task: Task<Bool, Never>) { self.task = task }
  }

  private static let reshowGuards = NSMapTable<WKWebView, ReshowGuard>.weakToStrongObjects()

  /// The state of a visible inspector at the moment a connect refused it. The time since this
  /// view's last close tells a window that WebKit showed late from one the user opened.
  private func visibleSnapshot(of inspector: PrivateInspector, inspected: WKWebView) -> String {
    let frontend = (try? inspector.frontendView()) ?? nil
    let connected = (try? inspector.isConnected()).map(String.init) ?? "unknown"
    let sinceClose =
      Self.lastClosed.object(forKey: inspected)
      .map { String(format: "%.3f s", now().timeIntervalSince($0 as Date)) } ?? "never closed"

    var parts = ["connected \(connected)", "closed \(sinceClose) ago", "state \(state)"]

    if let frontend {
      parts.append("frontend is the last one: \(frontend === lastFrontend)")
      parts.append("frontend loading: \(frontend.isLoading)")
      parts.append("frontend url: \(frontend.url?.scheme ?? "none")")
      parts.append("frontend window visible: \(frontend.window?.isVisible ?? false)")
    } else {
      parts.append("no frontend view")
    }

    return parts.joined(separator: ", ")
  }

  /// Closes the frontend a failed connect opened and ends with the reason it failed. When the user
  /// opened their own inspector meanwhile, the handoff already owns the state and the frontend
  /// stays. A connect that a newer one replaced ends only its own session.
  private func abandonFailedConnect(
    inspector: PrivateInspector, attempt: Attempt, error: Error
  ) {
    let reason = InspectorEnd.connectFailed(String(describing: error))

    if let built = attempt.session {
      quiesce(built, reason: reason)

      guard session === built else { return }
    }

    if case .handedOff = state { return }

    if !inspectorIsVisible(inspector) {
      try? inspector.close()

      if let inspected { noteHostClose(of: inspector, inspected: inspected) }

      restoreDeveloperExtras()
    }

    lastCleanup = .notNeeded
    state = .ended(reason)
  }

  private func inspectorIsVisible(_ inspector: PrivateInspector) -> Bool {
    lastFrontend?.window?.isVisible == true || ((try? inspector.isVisible()) ?? false)
  }

  private func restoreDeveloperExtras() {
    guard let inspected, let baseline = developerExtrasBaseline else { return }

    PrivateInspector.restoreDeveloperExtras(baseline, on: inspected)
  }

  private func installHandler(on frontend: WKWebView) {
    guard handlerView !== frontend else { return }

    let controller = frontend.configuration.userContentController

    controller.add(self, contentWorld: .page, name: Self.handlerName)
    handlerView = frontend
  }

  /// Opening Web Inspector on the view puts the frontend in a window. Showing a window the frontend
  /// kept from before makes that window visible. Either one stops admission, in the callback
  /// itself.
  ///
  /// A window the frontend keeps after the user hides it does not count as open.
  private func observeWindow(of session: Session) {
    session.windowObservation = session.frontend.observe(\.window) {
      [weak self, weak session] view, _ in
      MainActor.assumeIsolated {
        guard let self, let session, let window = view.window else { return }

        self.stopAdmission(session, reason: .userInspector)
        self.watchVisibility(of: window, session: session)
      }
    }

    if let window = session.frontend.window { watchVisibility(of: window, session: session) }
  }

  /// A frontend that starts loading again has lost the bridge with its old document.
  private func observeReload(of session: Session) {
    session.loadObservation = session.frontend.observe(\.isLoading) {
      [weak self, weak session] view, _ in
      MainActor.assumeIsolated {
        guard let self, let session, view.isLoading else { return }

        session.resumeReady(.failure(InspectorError.frontendNotReady("the frontend reloaded")))
        self.stopAdmission(session, reason: .frontendGone)
      }
    }
  }

  private func watchVisibility(of window: NSWindow, session: Session) {
    session.visibilityObservation = window.observe(\.isVisible) {
      [weak self, weak session] window, _ in
      MainActor.assumeIsolated {
        guard let self, let session, window.isVisible else { return }

        self.stopAdmission(session, reason: .userInspector)
      }
    }
  }

  /// Watches a frontend view that a closed inspector left behind. WebKit hands the same view back
  /// on the next connect, still showing the old document, and then loads a new one. A bridge
  /// installed into the old document would be lost, so the connection waits for that load to start.
  @MainActor
  final class LoadWatch {
    let view: WKWebView
    private(set) var started = false
    private var observation: NSKeyValueObservation?

    init(_ view: WKWebView) {
      self.view = view
      observation = view.observe(\.isLoading) { [weak self] view, _ in
        MainActor.assumeIsolated {
          if view.isLoading { self?.started = true }
        }
      }
    }
  }

  private func awaitFrontendLoaded(_ view: WKWebView, freshLoad: LoadWatch?) async throws {
    func loaded() -> Bool {
      !view.isLoading && view.url?.scheme == "inspector-resource" && (freshLoad?.started ?? true)
    }

    if loaded() { return }

    let (stream, sink) = AsyncStream.makeStream(of: Void.self)
    let loading = view.observe(\.isLoading) { _, _ in sink.yield() }
    let address = view.observe(\.url) { _, _ in sink.yield() }
    let clock = clock
    let limit = timeouts.frontendLoad

    let timer = Task {
      try? await clock.sleep(for: limit)

      sink.finish()
    }

    defer {
      timer.cancel()
      loading.invalidate()
      address.invalidate()
    }

    for await _ in stream where loaded() { return }

    throw InspectorError.frontendNotReady("the frontend did not finish loading")
  }

  struct Ready {
    var target: String
    var registrations: InspectorRegistrations
  }

  private func startBridge(_ session: Session) async throws -> Ready {
    try await session.client.install(
      handlerName: Self.handlerName, expectations: expectations, admission: admission)

    let clock = clock
    let limit = timeouts.ready

    let timer = Task { [weak session] in
      try? await clock.sleep(for: limit)

      session?.resumeReady(.failure(InspectorError.timedOut))
    }

    defer { timer.cancel() }

    return try await withCheckedThrowingContinuation { continuation in
      session.awaitReady(continuation)
    }
  }

  /// Asks the frontend to validate `target`, and records it only when the session is still the
  /// live one and nothing changed its target meanwhile. `epoch` is the session's count when the
  /// caller began, so a change anywhere in the caller's awaits counts.
  private func validate(_ session: Session, target: String, epoch: Int) async throws {
    let answer = try await session.client.deliver(["op": "validate", "target": target])

    try ensureCurrent(session, epoch: epoch)

    guard (answer["ok"] as? Bool) == true else {
      throw InspectorError.targetRefused(target)
    }

    session.validatedTarget = target
  }

  /// Throws unless `session` is still the connection's live session and its target has not changed
  /// since `epoch`. Every await that ends in a commit to the session's state checks this first.
  private func ensureCurrent(_ session: Session, epoch: Int) throws {
    guard self.session === session, session.admitting else {
      throw InspectorError.bridgeEnded(session.endedBecause ?? .requested)
    }

    guard session.epoch == epoch else { throw InspectorError.targetNeedsValidation }
  }

  /// Validates the page target again after a process swap or a replacement. The registrations are
  /// checked again for the new target before commands flow. A frontend that no longer registers
  /// what the adapter uses, or answers with something unreadable, ends the session. A target that
  /// changes during the call leaves the connection waiting for a fresh validation.
  public func revalidateTarget() async throws {
    guard let session, session.admitting else { throw InspectorError.notReady }
    guard let inspected, try session.inspector.inspectedView() === inspected else {
      throw InspectorError.notInspectedView
    }

    let epoch = session.epoch
    let answer = try await session.client.deliver(["op": "inspect"])

    try ensureCurrent(session, epoch: epoch)

    guard let target = answer["target"] as? String else {
      throw endRevalidation(
        session, InspectorError.frontendNotReady("the frontend has no page target"))
    }

    let message = FrontendMessage.decode(
      IngressEnvelope(
        kind: "ready", body: ["target": target, "registrations": answer["registrations"] as Any]))

    guard case .ready(_, let registrations)? = message else {
      throw endRevalidation(session, InspectorError.malformed("the inspect answer"))
    }

    let problems = registrations.mismatches(against: expectations)

    if !problems.isEmpty {
      throw endRevalidation(session, InspectorError.metadataMismatch(problems))
    }

    rawProblems = InspectorRawAdmission.mismatches(
      live: registrations.raw, expected: rawExpectations)

    try await validate(session, target: target, epoch: epoch)

    state = .ready
  }

  private func endRevalidation(_ session: Session, _ error: InspectorError) -> InspectorError {
    stopAdmission(session, reason: .revalidationFailed(String(describing: error)))

    return error
  }

  // MARK: Commands

  /// Sends one protocol command to the tab's page target and waits for its reply. Only methods in
  /// the connection's `InspectorAdmission` go through. The rest fail before anything is sent.
  public func send(_ method: String, paramsJSON: String = "{}") async throws -> InspectorReply {
    let session = try admittedSession()

    return try await sendCommand(session, method: method, paramsJSON: paramsJSON)
  }

  /// Chooses which events the frontend forwards. Events not named are counted and dropped inside
  /// the frontend.
  public func subscribe(to methods: [String]) async throws {
    let session = try admittedSession()

    for method in methods where !admission.admits(event: method) {
      throw InspectorError.methodRefused(method)
    }

    let answer = try await session.client.deliver(["op": "subscribe", "events": methods])

    guard (answer["ok"] as? Bool) == true else { throw InspectorError.malformed("subscribe") }
  }

  func admittedSession() throws -> Session {
    guard let session else { throw InspectorError.notReady }

    if session.admitting, userInspectorIsOpen(session) {
      stopAdmission(session, reason: .userInspector)
    }

    guard session.admitting else {
      if case .handedOff = state { throw InspectorError.bridgeEnded(.userInspector) }

      throw InspectorError.bridgeEnded(endReason ?? .requested)
    }

    switch state {
    case .ready: return session
    case .needsValidation: throw InspectorError.targetNeedsValidation
    default: throw InspectorError.notReady
    }
  }

  private var endReason: InspectorEnd? {
    if case .ended(let reason) = state { return reason }

    return nil
  }

  private func userInspectorIsOpen(_ session: Session) -> Bool {
    session.frontend.window?.isVisible == true || ((try? session.inspector.isVisible()) ?? false)
  }

  private func sendCommand(_ session: Session, method: String, paramsJSON: String) async throws
    -> InspectorReply
  {
    guard admission.admits(method: method) else { throw InspectorError.methodRefused(method) }

    let bytes = paramsJSON.utf8.count

    guard bytes <= InspectorLimits.maxCommandBytes - 1024 else {
      throw InspectorError.commandTooLarge(bytes)
    }

    guard let data = paramsJSON.data(using: .utf8),
      let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw InspectorError.malformed("the parameters are not a JSON object") }

    return try await transmit(
      session, method: method, operation: ["op": "send", "method": method, "params": params],
      activation: .none)
  }

  /// Sends one operation to the bridge and waits for the reply of the protocol command it makes.
  /// `method` names that command, and the reply is checked against its schema.
  ///
  /// An operation that asks for a user gesture must come with a program's `activation`, so the page
  /// is never given activation that the host cannot charge. The activation's mark runs just before
  /// the operation goes to the bridge.
  func transmit(
    _ session: Session, method: String, operation: [String: Any], raw: Bool = false,
    activation: PageActivation
  ) async throws -> InspectorReply {
    guard session.pending.count < InspectorLimits.maxPending else {
      throw InspectorError.tooManyPending
    }

    if (operation["gesture"] as? Bool) == true, !activation.isForProgram {
      throw InspectorError.malformed("a gesture with no program to charge it to")
    }

    let requestId = session.nextRequest

    session.nextRequest += 1

    let wait = timeouts.command
    let clock = clock

    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())

          return
        }

        let timer = Task { [weak self] in
          try? await clock.sleep(for: wait)

          self?.failPending(session, requestId, InspectorError.timedOut, releasing: true)
        }

        session.pending[requestId] = PendingCommand(
          method: method, continuation: continuation, timer: timer, raw: raw)

        Task { [weak self] in
          guard let self else { return }

          do {
            var command = operation

            command["requestId"] = requestId

            activation.noteSent()

            let answer = try await session.client.deliver(command)

            if (answer["ok"] as? Bool) != true {
              failPending(session, requestId, Self.error(forRefusal: answer["error"] as? String))
            }
          } catch {
            failPending(session, requestId, error)
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.failPending(session, requestId, CancellationError(), releasing: true)
      }
    }
  }

  private static func error(forRefusal reason: String?) -> InspectorError {
    if let reason, reason.hasPrefix("raw:") { return .rawRefused(String(reason.dropFirst(4))) }

    switch reason {
    case "target-not-validated": return .targetNotValidated
    case "target-needs-validation": return .targetNeedsValidation
    case "target-refused": return .targetRefused("unknown")
    case "method-refused": return .methodRefused("unknown")
    case "too-many-pending": return .tooManyPending
    case "oversized-command": return .commandTooLarge(InspectorLimits.maxCommandBytes)
    case "stale-session", "replayed": return .bridgeEnded(.ingressViolation(reason ?? ""))
    case "expired", "wrong-stage", "invalid", "headers-unavailable", "too-many-rules",
      "bad-pattern", "control-active", "not-debugging", "recovered", "not-paused", "stale-frame",
      "no-frame", "too-many-breakpoints", "not-ready", "busy", "not-running":
      return .controlRefused(reason ?? "refused")
    default: return .malformed(reason ?? "refused")
    }
  }

  /// Fails one waiting command. A command that timed out or was cancelled is also released in the
  /// frontend, which would otherwise count it against its pending limit until the session ends.
  private func failPending(
    _ session: Session, _ requestId: Int, _ error: Error, releasing: Bool = false
  ) {
    guard let pending = session.pending.removeValue(forKey: requestId) else { return }

    pending.timer.cancel()
    pending.continuation.resume(throwing: error)

    guard releasing, session.admitting else { return }

    Task { _ = try? await session.client.deliver(["op": "release", "requestId": requestId]) }
  }

  // MARK: Receiving

  public func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    let origin = MessageOrigin(
      view: message.webView.map(ObjectIdentifier.init), isMainFrame: message.frameInfo.isMainFrame,
      handlerName: message.name)

    receive(origin: origin, body: message.body)
  }

  func receive(origin: MessageOrigin, body: Any) {
    guard let session else {
      note(Result<Void, IngressRejection>.failure(.inactive))

      return
    }

    let result = session.ingress.accept(origin: origin, body: body)

    note(result.map { _ in () }, bytes: session.ingress.largestAcceptedBytes)

    guard case .success(let envelope) = result else { return }

    if session.admitting, let (requestId, problem) = rawReplyProblem(in: envelope, for: session) {
      failPending(session, requestId, InspectorError.invalidReply(problem), releasing: true)

      return
    }

    if session.admitting, let violation = violation(in: envelope, for: session) {
      invalidate(session, violation)

      return
    }

    guard let message = FrontendMessage.decode(envelope) else {
      if session.admitting { invalidate(session, "an undecodable \(envelope.kind) message") }

      return
    }

    switch message {
    case .ready(let target, let registrations):
      session.resumeReady(.success(Ready(target: target, registrations: registrations)))

    case .failed(let reason):
      session.resumeReady(.failure(InspectorError.frontendNotReady(reason)))

    case .reply(let requestId, let outcome):
      complete(session, requestId, outcome)

    case .event(let event):
      guard session.admitting else { return }

      if let worker = event.worker, !session.liveWorkers.contains(worker) {
        lossHandler?("worker-unknown", 1)

        return
      }

      deliver(event)

    case .rawEvent(let event):
      guard session.admitting else { return }

      if let worker = event.worker, !session.liveWorkers.contains(worker) {
        rawLossHandler?("worker-unknown", 1)

        return
      }

      if let json = event.paramsJSON, let data = json.data(using: .utf8),
        let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
      {
        do { try InspectorSchemas.validateBounded(value) } catch {
          rawLossHandler?("invalid", 1)

          return
        }
      }

      rawEventHandler?(event)

    case .rawReady(let requestId, let transfer, let size):
      guard session.admitting, let pending = session.pending[requestId], pending.raw else { return }

      session.pending[requestId] = nil
      pending.timer.cancel()

      guard size <= InspectorRawAdmission.maxResultBytes else {
        pending.continuation.resume(throwing: InspectorError.rawFailed("too-large", size: size))

        return
      }

      pending.continuation.resume(
        returning: InspectorReply(resultJSON: "{}", transfer: transfer, transferSize: size))

    case .rawFailed(let requestId, let reason, let size):
      guard session.admitting, let pending = session.pending[requestId], pending.raw else { return }

      session.pending[requestId] = nil
      pending.timer.cancel()
      pending.continuation.resume(throwing: InspectorError.rawFailed(reason, size: size))

    case .worker(let id, let live):
      guard session.admitting else { return }

      if live {
        if session.liveWorkers.count < InspectorLimits.maxWorkers { session.liveWorkers.insert(id) }
      } else {
        session.liveWorkers.remove(id)
      }

    case .targetChanged:
      guard session.admitting else { return }

      session.epoch += 1
      session.validatedTarget = nil
      session.liveWorkers = []
      state = .needsValidation

    case .dropped(let counts, let feature):
      guard session.admitting else { return }

      for reason in counts.keys.sorted() {
        switch feature {
        case "network": networkLossHandler?(reason, counts[reason] ?? 0)
        case "control": controlLossHandler?(reason, counts[reason] ?? 0)
        case "raw": rawLossHandler?(reason, counts[reason] ?? 0)
        default: lossHandler?(reason, counts[reason] ?? 0)
        }
      }

    case .controlReset(let failures, let continued):
      session.finishReset(failures: failures, continued: continued)

    case .controlApplied(let failures):
      guard session.admitting else { return }

      controlHandler?(.applied(failures: failures))

    case .controlExpired(let id):
      guard session.admitting else { return }

      controlHandler?(.expired(id: id))

    case .controlLost(let count):
      guard session.admitting else { return }

      controlHandler?(.lost(count: count))

    case .debugNotice(let notice):
      guard session.admitting else { return }

      debugHandler?(notice)

    case .bodyReady(let transfer, let size, let isText):
      session.body?.accept(.ready(transfer: transfer, size: size, isText: isText))

    case .bodyFailed(let transfer, let reason, let size):
      session.body?.accept(.failed(transfer: transfer, error: Self.bodyError(reason, size: size)))

    case .bodyChunk(let transfer, let offset, let text):
      guard let data = Data(base64Encoded: text), data.count <= InspectorLimits.bodyChunkBytes
      else {
        invalidate(session, "a body chunk that is not base64 within its limit")

        return
      }

      session.body?.accept(.chunk(transfer: transfer, offset: offset, data: data))
    }
  }

  private func deliver(_ event: InspectorEvent) {
    if let eventHandler {
      eventHandler(event)

      return
    }

    if case .dropped = eventSink.yield(event) { lossHandler?("stream", 1) }
  }

  /// Why an accepted message cannot be delivered, or nil when it can. The envelope already came
  /// from the live frontend, so a message that fails here means the frontend or the protocol
  /// changed under the adapter. A message the gate refused never gets here, so the inspected page
  /// cannot end a session by posting.
  private func violation(in envelope: IngressEnvelope, for session: Session) -> String? {
    let body = envelope.body

    switch envelope.kind {
    case "reply":
      guard let requestId = (body["requestId"] as? NSNumber)?.intValue else {
        return "a reply with no request id"
      }

      guard let pending = session.pending[requestId], !pending.raw, body["oversized"] == nil else {
        return nil
      }

      if (body["ok"] as? Bool) == true {
        guard let result = body["result"] else { return "a reply with no result" }

        return check(
          result, against: InspectorSchemas.results[pending.method],
          what: "\(pending.method) result")
      }

      return body["error"].flatMap {
        check($0, against: InspectorSchemas.errorValue, what: "\(pending.method) error")
      }

    case "event":
      guard let method = body["method"] as? String else { return "an event with no method" }

      guard admission.admits(event: method) else { return "the event \(method) is not admitted" }

      if let worker = body["worker"] {
        guard let id = worker as? String, Self.isWorkerID(id),
          method == "Console.messageAdded" || NetworkEvents.forwarded.contains(method)
        else { return "an event with a bad worker" }
      }

      guard body["oversized"] == nil else { return nil }

      return check(
        body["params"] ?? NSNull(), against: InspectorSchemas.events[method],
        what: "\(method) params")

    case "rawEvent":
      guard let method = body["method"] as? String, InspectorRawAdmission.admits(event: method)
      else {
        return "a raw event that is not admitted"
      }

      if let worker = body["worker"], !((worker as? String).map(Self.isWorkerID) ?? false) {
        return "a raw event with a bad worker"
      }

      return nil

    case "worker":
      guard let id = body["id"] as? String, Self.isWorkerID(id) else { return "a bad worker id" }

      return nil

    case "ready", "failed", "targetChanged", "dropped", "bodyReady", "bodyFailed", "bodyChunk",
      "ctlReset", "ctlApplied", "ctlExpired", "ctlLost", "dbgNotice", "rawReady", "rawFailed":
      return nil

    default:
      return "an unknown \(envelope.kind) message"
    }
  }

  private static func isWorkerID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count <= InspectorLimits.maxWorkerIDBytes
  }

  /// Checks `value` against `schema`. A value with no schema passes only for an admission that
  /// names no methods, which is the measurement setup. Every admitted method and event has one.
  private func check(_ value: Any, against schema: InspectorSchema?, what: String) -> String? {
    do {
      if let schema {
        try InspectorSchemas.validate(value, against: schema)
      } else if admission.methods != nil {
        return "no schema for \(what)"
      } else {
        try InspectorSchemas.validateBounded(value)
      }

      return nil
    } catch let violation as InspectorValueViolation {
      return "\(what) at \(violation)"
    } catch {
      return "\(what): \(error)"
    }
  }

  /// Ends the session before a message that broke its contract reaches anyone.
  func invalidate(_ session: Session, _ why: String) {
    stopAdmission(session, reason: .ingressViolation(why))
  }

  private func note(_ result: Result<Void, IngressRejection>, bytes: Int = 0) {
    switch result {
    case .success:
      ingressStats.accepted += 1
      ingressStats.largestAcceptedBytes = max(ingressStats.largestAcceptedBytes, bytes)

    case .failure(let reason):
      ingressStats.rejected += 1
      ingressStats.rejectionsByReason[Self.label(reason), default: 0] += 1
    }
  }

  private static func label(_ reason: IngressRejection) -> String {
    switch reason {
    case .oversized: return "oversized"
    default: return String(describing: reason)
    }
  }

  private func complete(_ session: Session, _ requestId: Int, _ outcome: ReplyOutcome) {
    guard let pending = session.pending.removeValue(forKey: requestId) else { return }

    pending.timer.cancel()

    switch outcome {
    case .result(let json):
      pending.continuation.resume(returning: InspectorReply(resultJSON: json))

    case .failure(let error):
      pending.continuation.resume(throwing: InspectorError.protocolError(error))

    case .oversized(let bytes):
      pending.continuation.resume(
        throwing: InspectorError.protocolError(
          "the reply is \(bytes) bytes, past the forward limit"))
    }
  }

  // MARK: Ending

  func stopAdmission(_ session: Session, reason: InspectorEnd) {
    guard session.admitting else { return }

    session.admitting = false
    session.endedBecause = session.endedBecause ?? reason
    session.validatedTarget = nil
    session.liveWorkers = []
    session.keepAwake?.cancel()
    session.keepAwake = nil

    if reason == .userInspector { state = .handedOff }

    session.body?.accept(.failed(transfer: session.body?.id ?? 0, error: .bridgeEnded))

    for requestId in Array(session.pending.keys) {
      session.abandoned.append(requestId)
      failPending(session, requestId, InspectorError.bridgeEnded(reason))
    }

    session.cleanup = Task { [weak self] in
      await self?.cleanUp(session, reason: reason)
      await self?.releaseStorageIsolation(of: session)
    }
  }

  /// Gives the frontend back to the user's inspector. The scripts come off, so a document WebKit
  /// loads later runs on the shared stores, with no hold on its backend connection. A document that still runs on the replacement is not
  /// left for the user to open. A visible one is reloaded in place. A hidden one is closed, and
  /// WebKit loads a fresh document when the user opens Inspect Element. A close that is about to
  /// close the inspector leaves that to itself.
  private func releaseStorageIsolation(of session: Session) async {
    let frontend = session.frontend

    InspectorStorageIsolation.remove(from: frontend)
    InspectorEarlyHold.remove(from: frontend)

    try? await awaitFrontendLoaded(frontend, freshLoad: nil)

    guard await InspectorStorageIsolation.isActive(in: frontend) else { return }

    if userInspectorIsOpen(session) {
      try? session.inspector.close()

      try? await clock.sleep(for: timeouts.closeSettle)
      try? session.inspector.show()

      for _ in 0..<100 where !((try? session.inspector.isVisible()) ?? true) {
        try? await clock.sleep(for: .milliseconds(50))
      }

      return
    }

    guard !closing else { return }

    try? session.inspector.close()

    if let inspected { noteHostClose(of: session.inspector, inspected: inspected) }
  }

  /// Ends a session's host side: nothing more is admitted, nothing waits, no later message counts.
  private func quiesce(_ session: Session, reason: InspectorEnd) {
    session.admitting = false
    session.endedBecause = session.endedBecause ?? reason
    session.ingress.isLive = false
    session.resumeReady(.failure(InspectorError.bridgeEnded(reason)))
    session.body?.accept(.failed(transfer: session.body?.id ?? 0, error: .bridgeEnded))

    for requestId in Array(session.pending.keys) {
      failPending(session, requestId, InspectorError.bridgeEnded(reason))
    }

    session.windowObservation?.invalidate()
    session.windowObservation = nil
    session.visibilityObservation?.invalidate()
    session.visibilityObservation = nil
    session.loadObservation?.invalidate()
    session.loadObservation = nil
    session.keepAwake?.cancel()
    session.keepAwake = nil
  }

  /// Calls into the session's frontend at `Timeouts.keepAwake` until the session stops admitting
  /// commands. The cleanup after that makes calls of its own.
  ///
  /// The frontend has no window, and WebKit suspends such a page a few seconds after the host's
  /// last call into it. The page's target goes on sending it events, and they wait there with no
  /// sign to the host, so a watch would go quiet while its page still logs. A call from the host
  /// lets the frontend run again, and it then forwards what waited. No preference of the frontend
  /// keeps it running: App Nap, process suppression, and hidden-page timer throttling were each
  /// turned off, and it was suspended all the same.
  private func keepAwake(_ session: Session) {
    session.keepAwake?.cancel()

    session.keepAwake = Task { [weak session, clock, interval = timeouts.keepAwake] in
      while !Task.isCancelled {
        do {
          try await clock.sleep(for: interval)
        } catch {
          return
        }

        guard let session, session.admitting else { return }

        _ = try? await session.frontend.evaluateJavaScript("0")
      }
    }
  }

  /// Releases the commands the host gave up on, retires the bridge, and closes the ingress gate.
  /// The bridge must report that it holds nothing. A reload leaves no bridge to ask. A session a
  /// later connect has replaced changes no state.
  private func cleanUp(_ session: Session, reason: InspectorEnd) async {
    var outcome = InspectorCleanup.notNeeded

    var failure: String?

    if reason != .frontendGone {
      failure = await retirementFailure(of: session)
      outcome = failure == nil ? .confirmed : .failed
    }

    quiesce(session, reason: reason)

    guard self.session === session else { return }

    lastCleanup = outcome
    lastCleanupFailure = failure

    if outcome == .failed {
      state = .ended(.cleanupFailed)
    } else if reason == .userInspector {
      state = .handedOff
    } else {
      state = .ended(reason)
    }
  }

  /// Retires the bridge, and returns nil when the bridge confirms it holds nothing. Otherwise it
  /// returns what went wrong: the control reset, the time limit, a delivery that threw, or the
  /// bridge's own answer.
  private func retirementFailure(of session: Session) async -> String? {
    if session.controlUsed, !(await controlResetConfirmed(session)) {
      return "the control reset was not confirmed"
    }

    let finished = Finish<String?>()
    let clock = clock
    let limit = timeouts.cleanup

    return await withCheckedContinuation { continuation in
      finished.wait(continuation)

      Task {
        try? await clock.sleep(for: limit)

        finished.finish("no answer within \(limit)")
      }

      Task {
        for requestId in session.abandoned {
          do {
            _ = try await session.client.deliver(["op": "release", "requestId": requestId])
          } catch {
            finished.finish("releasing request \(requestId) threw \(error)")
          }
        }

        do {
          let retired = try await session.client.deliver(["op": "dispose"])
          let clean = (retired["ok"] as? Bool) == true && (retired["pending"] as? Int) == 0

          finished.finish(clean ? nil : "the bridge answered dispose with \(retired)")
        } catch {
          finished.finish("dispose threw \(error)")
        }
      }
    }
  }

  /// Ends the session and waits for its cleanup. The hidden frontend stays connected, so the next
  /// connect reuses a settled page. WebKit hands a closed frontend's view back still showing its
  /// old document, which a bridge installed too early would not survive.
  public func end() async {
    guard let session else { return }

    stopAdmission(session, reason: .requested)
    await session.cleanup?.value
  }

  /// Ends the session, closes the hidden frontend unless the user's inspector is open, restores
  /// the developer-extras preference, and detaches the connection's handler.
  public func close() async {
    closing = true

    await end()

    if let session, !userInspectorIsOpen(session) {
      try? session.inspector.close()

      if let inspected { noteHostClose(of: session.inspector, inspected: inspected) }

      restoreDeveloperExtras()
    }

    if let handlerView {
      handlerView.configuration.userContentController.removeScriptMessageHandler(
        forName: Self.handlerName, contentWorld: .page)
    }

    handlerView = nil
    eventSink.finish()
    stateSink.finish()
  }

  // MARK: Session

  @MainActor
  final class Session {
    let client: any InspectorBridgeLink
    let inspector: PrivateInspector
    var ingress: InspectorIngress
    var admitting = true
    var nextRequest = 1
    var pending: [Int: PendingCommand] = [:]
    var abandoned: [Int] = []
    var validatedTarget: String?

    /// The dedicated workers the bridge reported live for the validated target.
    var liveWorkers: Set<String> = []

    /// Counts target changes. A validation that began under an older count is stale.
    var epoch = 0
    var endedBecause: InspectorEnd?
    var windowObservation: NSKeyValueObservation?
    var visibilityObservation: NSKeyValueObservation?
    var loadObservation: NSKeyValueObservation?
    var cleanup: Task<Void, Never>?
    var keepAwake: Task<Void, Never>?

    /// The one body transfer of the session, and the number the next one takes.
    var body: BodyTransfer?
    var nextTransfer = 1

    /// The raw calls in flight. A raw call never counts against the typed pending limit alone, and
    /// at most four wait at once.
    var rawInFlight = 0

    /// Whether the frontend holds control state, so a retirement resets it first, and the waiter for
    /// the reset's report. The bridge keeps breakpoints inactive from the first validation, so it
    /// is true from the start and a reset that finds nothing else to undo is quick.
    var controlUsed = true
    var resetWaiter: CheckedContinuation<ControlReset?, Never>?
    var resetTimer: Task<Void, Never>?
    private var readyResult: Result<Ready, Error>?
    private var readyWaiter: CheckedContinuation<Ready, Error>?

    var generation: UInt64 { client.generation }
    var frontend: WKWebView { client.frontend }

    init(client: any InspectorBridgeLink, inspector: PrivateInspector, ingress: InspectorIngress) {
      self.client = client
      self.inspector = inspector
      self.ingress = ingress
    }

    func awaitReady(_ continuation: CheckedContinuation<Ready, Error>) {
      if let readyResult {
        continuation.resume(with: readyResult)
      } else {
        readyWaiter = continuation
      }
    }

    func resumeReady(_ result: Result<Ready, Error>) {
      guard readyResult == nil else { return }

      readyResult = result

      if let readyWaiter {
        self.readyWaiter = nil
        readyWaiter.resume(with: result)
      }
    }
  }

  struct PendingCommand {
    var method: String
    var continuation: CheckedContinuation<InspectorReply, Error>
    var timer: Task<Void, Never>

    /// A raw call. Its reply is page data, so a reply that fails the check fails this call only.
    var raw = false
  }

  /// Resumes a continuation once, with whichever of two racing tasks finishes first.
  @MainActor
  final class Finish<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var done = false

    func wait(_ continuation: CheckedContinuation<Value, Never>) {
      self.continuation = continuation
    }

    func finish(_ value: Value) {
      guard !done else { return }

      done = true
      continuation?.resume(returning: value)
      continuation = nil
    }
  }
}

extension Duration {
  fileprivate var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}
