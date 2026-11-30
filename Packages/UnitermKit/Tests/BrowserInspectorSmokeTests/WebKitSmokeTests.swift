import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// The behavioral drivers behind the compatibility record. A name probe cannot catch a method whose
/// signature or meaning changed, so each capability the record may pass needs a driver that runs it
/// against a real web view.
///
/// `make test-package` skips this target, and `make test-webkit-smoke` runs it. It runs in the
/// test host, never in the app, and only on a build a maintainer chose. When
/// `UNITERM_WEBKIT_RECORD` names a file, the run writes the entry for this build there. A capability
/// whose driver has not been written records `unproven`, which the probe treats as off.
@MainActor
final class WebKitSmokeTests: XCTestCase {
  typealias Record = WebKitCompatibilityRecord

  /// Collects each capability's outcome, so one run writes one entry.
  final class Recorder {
    var results: [PrivateCapability: Record.CapabilityResult] = [:]

    func record(
      _ capability: PrivateCapability, _ outcome: Record.Outcome, _ detail: String
    ) {
      results[capability] = Record.CapabilityResult(
        outcome: outcome, prerequisites: capability.prerequisites, detail: detail)
    }
  }

  func testEveryCapabilityIsDrivenAndTheBuildIsRecorded() async throws {
    let recorder = Recorder()

    namesOfEveryDirectCapability(recorder)
    await inspectorConnection(recorder)

    for capability in PrivateCapability.allCases where recorder.results[capability] == nil {
      recorder.record(capability, .unproven, "no smoke driver exercises it yet")
    }

    print("WEBKIT-SMOKE \(AdapterRevision.current) \(Record.Tuple.current())")

    for capability in PrivateCapability.allCases {
      let result = try XCTUnwrap(recorder.results[capability])

      print(
        "WEBKIT-SMOKE \(capability.capabilityName) \(result.outcome.rawValue): \(result.detail)")
    }

    guard let path = ProcessInfo.processInfo.environment["UNITERM_WEBKIT_RECORD"], !path.isEmpty
    else { return }

    try write(recorder, to: URL(fileURLWithPath: path))
  }

  // MARK: Drivers

  /// Every direct capability's classes and selectors exist with the tested encodings. This proves
  /// the names only. The behavior driver for each arrives with the command that uses it, so the
  /// result stays `unproven` and the probe keeps the capability off.
  private func namesOfEveryDirectCapability(_ recorder: Recorder) {
    _ = WKWebView.self

    let probe = PrivateCapabilityProbe(
      build: .current(), revision: AdapterRevision.current,
      record: .success(Record(entries: [])), ingressBounded: true,
      classNamed: { NSClassFromString($0) })

    for capability in PrivateCapability.allCases where capability.route == .direct {
      let report = probe.report().availability(of: capability)

      switch report {
      case .unavailable(.unknownBuild), .unavailable(.staleRevision):
        recorder.record(
          capability, .unproven, "names are present and encodings match. No behavior driver yet")

      default:
        XCTFail("\(capability.capabilityName) failed its name probe: \(report)")
        recorder.record(capability, .fail, "\(report)")
      }
    }
  }

  /// A hidden frontend connects, carries one command and its reply, and delivers one event, with
  /// its page in a process of its own. The route is recorded as working. The probe still keeps it
  /// off, since the ingress it brings into the app is not bounded.
  private func inspectorConnection(_ recorder: Recorder) async {
    let configuration = WKWebViewConfiguration()

    configuration.websiteDataStore = .nonPersistent()

    let view = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
    let loader = Loader()

    view.navigationDelegate = loader

    await loader.load(view)

    let connection = InspectorConnection(webView: view)

    do {
      let proof = try await connection.connect()
      let reply = try await connection.send("Console.getLoggingChannels")

      try await connection.subscribe(to: ["Console.messageAdded"])

      _ = try await view.evaluateJavaScript("console.log('smoke'); 0")

      var sawEvent = false
      let stream = connection.events

      await withTaskGroup(of: Bool.self) { group in
        group.addTask {
          for await event in stream where event.method == "Console.messageAdded" { return true }

          return false
        }

        group.addTask {
          try? await Task.sleep(for: .seconds(20))

          return false
        }

        sawEvent = await group.next() ?? false

        group.cancelAll()
      }

      XCTAssertTrue(proof.frontendRunsOutsideHost)
      XCTAssertTrue(reply.resultJSON.contains("channels"))
      XCTAssertTrue(sawEvent)

      let worked =
        proof.frontendRunsOutsideHost && reply.resultJSON.contains("channels") && sawEvent

      recorder.record(
        .inspectorConnection, worked ? .pass : .fail,
        "connected, one command and one event, frontend outside the app. "
          + "Off while the host cannot bound ingress")
    } catch {
      XCTFail("the inspector connection failed: \(error)")
      recorder.record(.inspectorConnection, .fail, "\(error)")
    }

    await connection.close()
  }

  // MARK: Writing

  private func write(_ recorder: Recorder, to file: URL) throws {
    var record = Record(entries: [])

    if let existing = try? Data(contentsOf: file), let parsed = try? Record.parse(existing) {
      record = parsed
    }

    let build = Record.Tuple.current()
    let entry = Record.Entry(
      macOSBuild: build.macOSBuild, webKitVersion: build.webKitVersion,
      architecture: build.architecture, adapterRevision: AdapterRevision.current,
      recorded: Self.today(),
      capabilities: Dictionary(
        uniqueKeysWithValues: recorder.results.map { ($0.key.capabilityName, $0.value) }))
    let dropped = record.record(entry, current: AdapterRevision.current)

    for line in dropped { print("WEBKIT-SMOKE dropped a stale entry: \(line)") }

    try record.encoded().write(to: file, options: .atomic)

    print("WEBKIT-SMOKE wrote \(file.path)")
  }

  private static func today() -> String {
    var calendar = Calendar(identifier: .gregorian)

    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current

    let parts = calendar.dateComponents([.year, .month, .day], from: Date())

    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  /// Loads one page and returns when it finishes.
  @MainActor
  final class Loader: NSObject, WKNavigationDelegate {
    private var waiter: CheckedContinuation<Void, Never>?

    func load(_ view: WKWebView) async {
      await withCheckedContinuation { continuation in
        waiter = continuation
        view.loadHTMLString(
          "<html><body>smoke</body></html>", baseURL: URL(string: "https://example.com/"))
      }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      MainActor.assumeIsolated {
        waiter?.resume()
        waiter = nil
      }
    }
  }
}
