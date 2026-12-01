import WebKit

/// What a session needs from the bridge in its frontend. The real one is `InspectorBridgeClient`.
/// A test supplies a wrapper that holds an answer back, so it can change the session while a
/// validation is still in flight.
@MainActor
protocol InspectorBridgeLink: AnyObject {
  var frontend: WKWebView { get }
  var token: String { get }
  var generation: UInt64 { get }

  func install(
    handlerName: String, expectations: InspectorExpectations, admission: InspectorAdmission
  ) async throws

  func deliver(_ operation: [String: Any]) async throws -> [String: Any]
}

/// The host's end of the bridge script in one frontend page. It owns the session token and the
/// host sequence, and it carries each operation into the frontend and reads the answer back.
@MainActor
final class InspectorBridgeClient: InspectorBridgeLink {
  let frontend: WKWebView
  let token: String
  let generation: UInt64
  private var sequence = 0
  private let controlIDSpan: Int

  init(
    frontend: WKWebView, token: String, generation: UInt64,
    controlIDSpan: Int = InspectorLimits.controlIDSpan
  ) {
    self.frontend = frontend
    self.token = token
    self.generation = generation
    self.controlIDSpan = controlIDSpan
  }

  /// Installs the script into the frontend's current document and starts it. A script from an
  /// earlier session in the same document retires itself first.
  func install(
    handlerName: String, expectations: InspectorExpectations, admission: InspectorAdmission
  ) async throws {
    let source = InspectorBridgeScript.source(
      handlerName: handlerName, expectations: expectations, admission: admission,
      controlIDSpan: controlIDSpan)

    do {
      _ = try await frontend.evaluateJavaScript(source)
      _ = try await frontend.callAsyncJavaScript(
        "return window.\(InspectorBridgeScript.globalName).start(token, generation)",
        arguments: ["token": token, "generation": generation], in: nil, contentWorld: .page)
    } catch {
      throw InspectorError.frontendNotReady("the bridge would not start: \(error)")
    }
  }

  /// Sends one operation and reads the bridge's answer. Every call carries the token and a
  /// strictly increasing sequence.
  func deliver(_ operation: [String: Any]) async throws -> [String: Any] {
    sequence += 1

    var command = operation

    command["n"] = sequence

    guard JSONSerialization.isValidJSONObject(command),
      let data = try? JSONSerialization.data(withJSONObject: command, options: [.sortedKeys])
    else { throw InspectorError.malformed("the command is not JSON") }

    guard data.count <= InspectorLimits.maxCommandBytes else {
      throw InspectorError.commandTooLarge(data.count)
    }

    let text = String(decoding: data, as: UTF8.self)
    let raw: Any?

    do {
      raw = try await frontend.callAsyncJavaScript(
        "return window.\(InspectorBridgeScript.globalName).deliver(token, text)",
        arguments: ["token": token, "text": text], in: nil, contentWorld: .page)
    } catch {
      throw InspectorError.bridgeEnded(.frontendGone)
    }

    guard let answer = raw as? String, let bytes = answer.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
    else { throw InspectorError.malformed("the bridge's answer") }

    return object
  }
}
