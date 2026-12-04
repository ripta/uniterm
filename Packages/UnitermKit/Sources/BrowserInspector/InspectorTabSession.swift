import Foundation
import WebKit

/// Why a watch stopped without being asked to.
public enum InspectorWatchEnd: Equatable, Sendable {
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

public typealias ConsoleEnd = InspectorWatchEnd

/// Why a watch did not start, once its capability was available.
public struct InspectorStartFailure: Error, Equatable, Sendable {
  public var end: InspectorWatchEnd
}

public typealias ConsoleStartFailure = InspectorStartFailure

/// What a feature of a tab's inspector listens to.
public enum InspectorFeature: Hashable, Sendable, CaseIterable {
  case console
  case network
  case networkControl
  case debugger
  case raw

  /// The protocol events the feature needs the frontend to forward. The frontend counts and drops
  /// the rest. Raw subscriptions are separate, so the raw feature needs none of the typed ones.
  var events: [String] {
    switch self {
    case .raw:
      return []

    case .console:
      return ["Console.messageAdded"]

    case .network:
      return NetworkEvents.all

    case .networkControl:
      return ControlProtocol.events

    case .debugger:
      return DebugProtocol.events
    }
  }

  var capability: PrivateCapability {
    switch self {
    case .console: return .consoleEvents
    case .network: return .networkRead
    case .networkControl: return .networkControl
    case .debugger: return .debugging
    case .raw: return .rawProtocol
    }
  }
}

/// The one hidden inspector of one web view, shared by every feature that watches it.
///
/// A second connection on the same view would install a second bridge into the same frontend,
/// which retires the first. So console and network watching attach to one session. It connects when
/// the first feature attaches, widens its subscription as each joins, narrows it as each leaves, and
/// closes the frontend when the last one detaches. The session expects the registrations of every
/// feature at connect, so a frontend that lacks one feature's metadata fails them all.
///
/// Calls must not overlap. The browser tab serializes them.
@MainActor
public final class InspectorTabSession {
  struct Listener {
    var onEvent: @MainActor (InspectorEvent) -> Void
    var onLoss: @MainActor (String, Int) -> Void
    var onEnd: @MainActor (InspectorWatchEnd) -> Void
    var onControl: (@MainActor (ControlNotice) -> Void)?
    var onDebug: (@MainActor (DebugNotice) -> Void)?
  }

  private weak var view: WKWebView?
  private let timeouts: InspectorConnection.Timeouts
  private var connection: InspectorConnection?
  private var listeners: [InspectorFeature: Listener] = [:]
  private var tokens: [InspectorFeature: Int] = [:]
  private var tokenSerial = 0
  private var stateTask: Task<Void, Never>?
  private var reported = false
  private var closing: Task<Void, Never>?
  private let makeLink: InspectorConnection.LinkFactory?
  private let rawExpectations: [String: String]

  public convenience init(view: WKWebView, timeouts: InspectorConnection.Timeouts = .init()) {
    self.init(view: view, timeouts: timeouts, makeLink: nil)
  }

  init(
    view: WKWebView, timeouts: InspectorConnection.Timeouts,
    makeLink: InspectorConnection.LinkFactory?,
    rawExpectations: [String: String] = InspectorRawAdmission.signatures
  ) {
    self.makeLink = makeLink
    self.rawExpectations = rawExpectations
    self.view = view
    self.timeouts = timeouts
  }

  /// The connection while one is open, for the body transfer of the network feature.
  var live: InspectorConnection? { connection }

  /// Whether `feature` is attached and the frontend still delivers.
  public func isActive(_ feature: InspectorFeature) -> Bool {
    guard listeners[feature] != nil, !reported, let connection else { return false }

    switch connection.state {
    case .ready, .needsValidation: return true
    default: return false
    }
  }

  /// What the connection's gate accepted and refused from the frontend since it opened.
  var ingressStats: InspectorIngressStats { connection?.ingressStats ?? InspectorIngressStats() }

  public var attachedFeatures: Set<InspectorFeature> { Set(listeners.keys) }

  /// Attaches `feature`. The first attach opens the hidden inspector. A later one only widens what
  /// the frontend forwards. A failure leaves the features that were attached before untouched.
  @discardableResult
  func attach(_ feature: InspectorFeature, listener: Listener) async throws -> Int {
    await closing?.value
    closing = nil

    guard let view else {
      throw InspectorStartFailure(end: .connectFailed("the web view is gone"))
    }

    let opened: Bool

    if connection == nil || reported {
      try await open(view)

      opened = true
    } else {
      opened = false
    }

    guard let connection else {
      throw InspectorStartFailure(end: .connectFailed("the inspector closed while starting"))
    }

    listeners[feature] = listener
    tokenSerial += 1
    tokens[feature] = tokenSerial

    let mine = tokenSerial

    if feature == .raw, !connection.rawProblems.isEmpty {
      listeners[feature] = nil
      tokens[feature] = nil

      if opened || listeners.isEmpty { await shutDown() }

      throw InspectorStartFailure(
        end: .connectFailed(
          "raw-drift: " + connection.rawProblems.prefix(3).joined(separator: "; ")))
    }

    do {
      try await connection.subscribe(to: subscription())
    } catch {
      listeners[feature] = nil

      if opened || listeners.isEmpty {
        await shutDown()
      } else {
        try? await connection.subscribe(to: subscription())
      }

      throw Self.failure(of: error)
    }

    if opened { observeState() }

    return mine
  }

  private func open(_ view: WKWebView) async throws {
    let connection =
      if let makeLink {
        InspectorConnection(
          webView: view, expectations: .inspector, admission: .established, timeouts: timeouts,
          makeLink: makeLink)
      } else {
        InspectorConnection(
          webView: view, expectations: .inspector, admission: .established, timeouts: timeouts)
      }

    connection.eventHandler = { [weak self] event in self?.route(event) }
    connection.lossHandler = { [weak self] reason, count in
      self?.listeners[.console]?.onLoss(reason, count)
    }
    connection.networkLossHandler = { [weak self] reason, count in
      self?.listeners[.network]?.onLoss(reason, count)
    }
    connection.controlLossHandler = { [weak self] reason, count in
      if reason == "foreign-pause" {
        self?.listeners[.debugger]?.onDebug?(.foreignPauses(count: count))
      } else {
        self?.listeners[.networkControl]?.onLoss(reason, count)
      }
    }
    connection.controlHandler = { [weak self] notice in
      self?.listeners[.networkControl]?.onControl?(notice)
    }
    connection.debugHandler = { [weak self] notice in
      self?.listeners[.debugger]?.onDebug?(notice)
    }
    connection.rawEventHandler = { [weak self] event in
      guard let self, !reported else { return }

      listeners[.raw]?.onEvent(event)
    }
    connection.rawLossHandler = { [weak self] reason, count in
      self?.listeners[.raw]?.onLoss(reason, count)
    }
    connection.rawExpectations = rawExpectations

    self.connection = connection
    reported = false

    do {
      _ = try await connection.connect()
    } catch {
      self.connection = nil

      await connection.close()

      throw Self.failure(of: error)
    }
  }

  private static func failure(of error: Error) -> InspectorStartFailure {
    if let failure = error as? InspectorStartFailure { return failure }

    if let inspectorError = error as? InspectorError,
      inspectorError == .userInspectorOpen || inspectorError == .bridgeEnded(.userInspector)
    {
      return InspectorStartFailure(end: .userInspector)
    }

    let reason = (error as? InspectorError)?.description ?? String(describing: error)

    return InspectorStartFailure(end: .connectFailed(reason))
  }

  private func subscription() -> [String] {
    var names: [String] = []

    for feature in InspectorFeature.allCases where listeners[feature] != nil {
      names += feature.events
    }

    return names
  }

  /// Detaches `feature`. The last one closes the frontend and restores the page's developer extras.
  func detach(_ feature: InspectorFeature, token: Int) async {
    await closing?.value
    closing = nil

    guard listeners[feature] != nil, tokens[feature] == token else { return }

    listeners[feature] = nil

    if listeners.isEmpty {
      await shutDown()
    } else if let connection, !reported {
      if feature == .raw { _ = await connection.resetControl(scope: .raw) }

      try? await connection.subscribe(to: subscription())
    }
  }

  private func shutDown() async {
    stateTask?.cancel()
    stateTask = nil

    let ending = connection

    connection = nil

    await ending?.close()
  }

  private func route(_ event: InspectorEvent) {
    guard !reported else { return }

    if DebugProtocol.events.contains(event.method) {
      listeners[.debugger]?.onEvent(event)
    } else if ControlProtocol.events.contains(event.method) {
      listeners[.networkControl]?.onEvent(event)
    } else if event.method.hasPrefix("Network.") {
      listeners[.network]?.onEvent(event)
    } else {
      listeners[.console]?.onEvent(event)
    }
  }

  private func observeState() {
    guard let connection else { return }

    let changes = connection.stateChanges

    stateTask = Task { [weak self] in
      for await state in changes {
        guard let self, !Task.isCancelled else { return }

        await self.handle(state)
      }
    }
  }

  private func handle(_ state: InspectorConnection.State) async {
    guard !reported else { return }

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
  /// another round, up to a bound, so a page that keeps swapping targets cannot hold the session
  /// in a loop.
  private func revalidate() async {
    for _ in 0..<5 {
      guard !reported, let connection, connection.state == .needsValidation else { return }

      do {
        try await connection.revalidateTarget()

        return
      } catch InspectorError.targetNeedsValidation {
        continue
      } catch {
        guard !reported else { return }

        finish(.revalidationFailed(String(describing: error)))

        return
      }
    }

    finish(.revalidationFailed("the page target kept changing"))
  }

  /// Tells every attached feature the session ended, then closes the frontend. The features stay
  /// registered until each one detaches, so a late detach finds nothing to undo.
  private func finish(_ reason: InspectorWatchEnd) {
    guard !reported else { return }

    reported = true

    let attached = listeners

    tokens = [:]

    listeners = [:]

    for feature in InspectorFeature.allCases { attached[feature]?.onEnd(reason) }

    let ending = connection

    connection = nil
    stateTask?.cancel()
    stateTask = nil

    closing = Task { await ending?.close() }
  }
}
