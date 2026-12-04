import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// A bridge link that wraps the real one and holds one kind of operation. A test uses it to change
/// a session while a validation or a send is still in flight, with no timer in the way.
@MainActor
final class HeldLink: InspectorBridgeLink {
  enum Moment { case before, after }

  let inner: InspectorBridgeClient
  var holds: [String: Moment] = [:]

  /// Rewrites the answer to an `inspect` operation, so a test can hand the host a bad one.
  var inspectAnswer: (([String: Any]) -> [String: Any])?

  /// Answers an operation with a fixed reply and never forwards it, so the frontend never acts on
  /// it and never sends what it would have sent.
  var cannedAnswers: [String: [String: Any]] = [:]

  private(set) var heldOperation: String?
  private(set) var heldRequestId: Int?
  private var gate: CheckedContinuation<Void, Never>?
  private var forgedSequence = 1_000_000
  private weak var lastForged: InspectorConnection?

  init(_ inner: InspectorBridgeClient) { self.inner = inner }

  var frontend: WKWebView { inner.frontend }
  var token: String { inner.token }
  var generation: UInt64 { inner.generation }

  func install(
    handlerName: String, expectations: InspectorExpectations, admission: InspectorAdmission
  ) async throws {
    try await inner.install(
      handlerName: handlerName, expectations: expectations, admission: admission)
  }

  func deliver(_ operation: [String: Any]) async throws -> [String: Any] {
    let name = operation["op"] as? String ?? ""
    let moment = holds[name]

    if let canned = cannedAnswers[name] { return canned }

    // After a forge the real bridge's sequence is behind the gate's, so its report of a reset would
    // be dropped. The link reports the reset itself, as the bridge would have.
    if name == "ctl-reset", let forged = lastForged {
      let answer = try await inner.deliver(operation)

      forge("ctlReset", ["failures": 0, "continued": 0], on: forged)

      return answer
    }

    if moment == .before { await hold(name, operation) }

    var answer = try await inner.deliver(operation)

    if name == "inspect", let inspectAnswer { answer = inspectAnswer(answer) }

    if moment == .after { await hold(name, operation) }

    return answer
  }

  private func hold(_ name: String, _ operation: [String: Any]) async {
    heldRequestId = operation["requestId"] as? Int
    heldOperation = name

    await withCheckedContinuation { gate = $0 }

    heldOperation = nil
  }

  func release() {
    gate?.resume()
    gate = nil
  }

  /// Returns once an operation is held. The wait ends the test with a failure instead of hanging.
  func waitUntilHeld(file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(30)

    while heldOperation == nil, Date() < deadline { await Task.yield() }

    XCTAssertNotNil(heldOperation, "no operation was held", file: file, line: line)
  }

  /// Hands `connection` a message as if the frontend had posted it. The envelope carries the live
  /// session's token and generation, and a sequence past anything the real bridge has sent.
  func forge(
    _ kind: String, _ fields: [String: Any] = [:], on connection: InspectorConnection
  ) {
    forgedSequence += 1
    lastForged = connection

    var body = fields

    body["session"] = token
    body["gen"] = generation
    body["seq"] = forgedSequence
    body["kind"] = kind

    let data = try! JSONSerialization.data(withJSONObject: body)
    let origin = MessageOrigin(
      view: ObjectIdentifier(frontend), isMainFrame: true,
      handlerName: InspectorConnection.handlerName)

    connection.receive(origin: origin, body: String(decoding: data, as: UTF8.self))
  }
}

/// Collects the links a connection builds, in order.
@MainActor
final class LinkLog {
  private(set) var links: [HeldLink] = []

  /// Returns once `count` links exist, or fails the test when they do not within 30 seconds.
  func waitForLinks(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(30)

    while links.count < count, Date() < deadline { await Task.yield() }

    XCTAssertGreaterThanOrEqual(links.count, count, "no link was built", file: file, line: line)
  }

  var factory: InspectorConnection.LinkFactory {
    { [self] frontend, token, generation in
      let link = HeldLink(
        InspectorBridgeClient(frontend: frontend, token: token, generation: generation))

      links.append(link)

      return link
    }
  }
}
