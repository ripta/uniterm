import AppletKit
import BrowserInspector
import Foundation
import OSLog
import WebKit

/// The opaque names a controller reads a request by. A reference binds the controller's run, the
/// web view, the page, and the watch that reported the request. A request of an earlier page, an
/// earlier view, an earlier watch, or another run is stale and cannot be read. The table holds at
/// most `NetworkLimits.requestsTracked` references, and the oldest expires first.
struct NetworkReferences {
  struct Binding: Equatable {
    var request: String
    var navigation: Int
    var view: Int
    var epoch: Int
    var owner: AppletCaller?
  }

  private var byName: [String: Binding] = [:]
  private var byRequest: [String: String] = [:]
  private var order: [String] = []
  private var serial = 0

  /// The reference for `request`. Every event of one request carries the reference its first event
  /// got, so a controller can correlate them across a commit. A new request that reuses an id, which
  /// WebKit does across documents, passes `fresh` and gets a new one. A redirect hop keeps the
  /// reference of its request.
  mutating func name(
    for request: String, binding: Binding, prefix: String, fresh: Bool
  ) -> String {
    if !fresh, let known = byRequest[request], byName[known] != nil { return known }

    serial += 1

    let name = "\(prefix)/r\(serial)"

    byName[name] = binding
    byRequest[request] = name
    order.append(name)

    while order.count > NetworkLimits.requestsTracked {
      let oldest = order.removeFirst()

      if let gone = byName.removeValue(forKey: oldest), byRequest[gone.request] == oldest {
        byRequest[gone.request] = nil
      }
    }

    return name
  }

  func binding(of name: String) -> Binding? { byName[name] }

  mutating func removeAll() {
    byName = [:]
    byRequest = [:]
    order = []
  }
}

/// A controller's network watch on one tab. Like the console watch, it belongs to the web view on
/// screen. A view the tab replaces takes the watch again. The run's end, a revoked grant, the tab
/// leaving the controller, and the tab closing end it, and so does the user's own inspector.
///
/// A watch and a console watch on one view share one hidden inspector. Nothing in a watch is saved.
extension BrowserTab {
  /// The inspector the console and network watches of `view` share.
  func sharedInspectorSession(for view: WKWebView) -> InspectorTabSession {
    if let inspectorSession, inspectorSessionView === view { return inspectorSession }

    let session = InspectorTabSession(view: view)

    inspectorSession = session
    inspectorSessionView = view

    return session
  }

  /// Starts or stops the watch. The capability check is synchronous, so a build without it refuses
  /// the command. The connection finishes later and reports through page events.
  func watchNetwork(_ watch: Bool, owner: AppletCaller?, gate: PrivateCapabilityGate) throws {
    directGate = gate

    try gate.run(.networkRead) {}

    guard watch != directSettings.watchesNetwork else { return }

    directSettings.watchesNetwork = watch

    if watch {
      networkLostTotal = 0
      networkOwner = owner

      if let current { beginNetwork(on: current) }
    } else {
      cutNetwork()
    }
  }

  func beginNetwork(on view: WKWebView) {
    let previous = networkHandle

    networkHandle = nil
    networkEpoch += 1
    networkReferences.removeAll()

    let epoch = networkEpoch
    let built = generation
    let gate = directGate

    enqueueInspector { [weak self, weak view] in
      if let previous { await previous.stop() }

      guard let self, let view, epoch == networkEpoch, !isClosed, generation == built else {
        return
      }

      do {
        let handle = try await NetworkWatch.start(
          on: view, gate: gate, session: sharedInspectorSession(for: view),
          onRecord: { [weak self] record in
            guard let self, epoch == networkEpoch else { return }

            recordNetwork(record)
          },
          onLoss: { [weak self] reason, count in
            guard let self, epoch == networkEpoch else { return }

            recordNetworkLoss(reason: reason, count: count)
          },
          onEnd: { [weak self] end in
            guard let self, epoch == networkEpoch else { return }

            let ended = networkHandle

            networkHandle = nil
            networkEpoch += 1
            directSettings.watchesNetwork = false
            bodyTransfer?.cancel()
            networkReferences.removeAll()

            if let ended { enqueueInspector { await ended.stop() } }

            recordNetworkStop(end.name, detail: Self.detail(of: end))
          })

        guard epoch == networkEpoch, !isClosed else {
          await handle.stop()

          return
        }

        networkHandle = handle

        record(.networkWatch, ["state": .string("ready")])
      } catch {
        guard epoch == networkEpoch else { return }

        directSettings.watchesNetwork = false

        if let failure = error as? InspectorStartFailure {
          recordNetworkStop(failure.end.name, detail: Self.detail(of: failure.end))
        } else {
          recordNetworkStop("connect-failed", detail: String(describing: error))
        }
      }
    }
  }

  /// Ends what the watch reports at once. A transfer that runs is cancelled, and every reference
  /// expires. The frontend closes a moment later, off this call.
  func cutNetwork() {
    networkEpoch += 1
    networkReferences.removeAll()
    bodyTransfer?.cancel()
    bodyTransfer = nil

    guard let handle = networkHandle else { return }

    networkHandle = nil

    enqueueInspector { await handle.stop() }
  }

  private func reference(for id: String, fresh: Bool) -> String {
    networkReferences.name(
      for: id,
      binding: NetworkReferences.Binding(
        request: id, navigation: navigationGeneration, view: generation, epoch: networkEpoch,
        owner: networkOwner),
      prefix: "\(id)", fresh: fresh)
  }

  private func recordNetwork(_ report: NetworkRecord) {
    var fields: [String: JSONValue] = [:]

    if let worker = report.worker {
      fields["worker"] = .string(worker)
    } else {
      fields["request"] = .string(
        reference(for: report.id, fresh: report.kind == .request && report.redirectStatus == nil))
    }

    if report.worker != nil { fields["request-id"] = .string(report.id) }

    func put(_ key: String, _ value: String?) {
      if let value { fields[key] = .string(value) }
    }

    func put(_ key: String, _ value: Int?) {
      if let value { fields[key] = .number(Double(value)) }
    }

    func putHeaders() {
      fields["headers"] = .array(report.headers.map { .array($0.map { .string($0) }) })
      fields["header-count"] = .number(Double(report.headerCount))

      if report.headersCut { fields["headers-truncated"] = .bool(true) }
    }

    switch report.kind {
    case .request:
      put("url", report.url)
      put("method", report.method)
      put("type", report.type)
      put("frame", report.frame)
      put("post-bytes", report.postBytes)
      put("redirect-status", report.redirectStatus)
      put("redirect-location", report.redirectLocation)
      putHeaders()

      record(.networkRequest, fields)

    case .response:
      put("url", report.url)
      put("status", report.status)
      put("status-text", report.statusText)
      put("mime", report.mime)
      put("source", report.source)
      put("type", report.type)
      putHeaders()

      record(.networkResponse, fields)

    case .finished:
      fields["failed"] = .bool(false)
      put("size", report.size)
      fields["size-known"] = .bool(report.sizeKnown)
      put("encoded-size", report.encodedSize)

      record(.networkFinished, fields)

    case .failed:
      fields["failed"] = .bool(true)
      put("error", report.error)
      fields["canceled"] = .bool(report.canceled)

      record(.networkFinished, fields)

    case .cached:
      fields["failed"] = .bool(false)
      fields["cached"] = .bool(true)
      put("url", report.url)
      put("type", report.type)
      put("frame", report.frame)
      put("mime", report.mime)
      put("status", report.status)
      put("size", report.size)
      fields["size-known"] = .bool(report.sizeKnown)

      record(.networkFinished, fields)
    }
  }

  func recordNetworkLoss(reason: String, count: Int) {
    networkLostTotal += count

    record(
      .networkWatch,
      [
        "state": .string("lost"), "reason": .string(reason), "count": .number(Double(count)),
        "total": .number(Double(networkLostTotal)),
      ])
  }

  func recordNetworkStop(_ reason: String, detail: String?) {
    var fields: [String: JSONValue] = ["state": .string("stopped"), "reason": .string(reason)]

    if let detail {
      fields["detail"] = .string(
        BrowserEventFields.cut(detail, to: BrowserEventLimits.failureBytes).text)
    }

    record(.networkWatch, fields)
  }

  // MARK: Bodies

  /// What a body request names, once its reference is checked against the run, the view, the page,
  /// and the watch that handed it out.
  struct NetworkTarget {
    var watch: NetworkWatch
    var request: String
    var state: NetworkRequestState
  }

  /// Checks `name`. A reference that is not this run's, this view's, this page's, or this watch's
  /// is stale, and a stale one never reaches the frontend.
  func networkTarget(for name: String, caller: AppletCaller) -> Result<
    NetworkTarget, NetworkBodyError
  > {
    guard let watch = networkHandle, watch.isActive else { return .failure(.notWatching) }

    guard let binding = networkReferences.binding(of: name), binding.owner == caller,
      binding.epoch == networkEpoch, binding.view == generation,
      binding.navigation == navigationGeneration
    else { return .failure(.expired) }

    guard let state = watch.state(of: binding.request) else { return .failure(.expired) }

    return .success(NetworkTarget(watch: watch, request: binding.request, state: state))
  }

  /// Runs one body transfer to its end and hands the result to `finish`. The tab runs one at a
  /// time, and a cut cancels it.
  func startBodyTransfer(
    _ target: NetworkTarget,
    finish: @escaping @MainActor (Result<NetworkBody, NetworkBodyError>) -> Void
  ) {
    let epoch = networkEpoch
    let started = ContinuousClock.now

    bodyTransferStarted = started

    bodyTransfer = Task { @MainActor [weak self] in
      let outcome: Result<NetworkBody, NetworkBodyError>

      do {
        outcome = .success(try await target.watch.body(of: target.request))
      } catch let error as NetworkBodyError {
        outcome = .failure(error)
      } catch {
        outcome = .failure(.bridgeEnded)
      }

      if let self {
        let elapsed = started.duration(to: .now).components
        let milliseconds =
          Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)

        switch outcome {
        case .success(let body):
          bodyTransferTrace.append(
            "\(target.request) took \(milliseconds) ms, \(body.data.count) bytes")

        case .failure(let failure):
          bodyTransferTrace.append(
            "\(target.request) took \(milliseconds) ms, failed: \(failure). "
              + (target.watch.bodyProgress ?? "The inspector kept no progress"))
        }

        if bodyTransferTrace.count > 16 { bodyTransferTrace.removeFirst() }

        if epoch == networkEpoch {
          bodyTransfer = nil
          bodyTransferStarted = nil
        }
      }

      finish(outcome)
    }
  }
}
