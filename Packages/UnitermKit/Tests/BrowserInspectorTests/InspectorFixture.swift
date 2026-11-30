import Darwin
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

/// A web view that stands in for a controller's tab. It uses a store of its own, so a test never
/// reads or writes the browser's profile.
@MainActor
final class InspectorFixture: NSObject, WKNavigationDelegate {
  let webView: WKWebView
  private var waiter: CheckedContinuation<Void, Never>?

  override init() {
    let configuration = WKWebViewConfiguration()

    configuration.websiteDataStore = .nonPersistent()
    webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)

    super.init()

    webView.navigationDelegate = self
  }

  func load(_ html: String = "<html><body>hello</body></html>") async {
    await withCheckedContinuation { continuation in
      waiter = continuation
      webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
    }
  }

  func load(url: URL) async {
    await withCheckedContinuation { continuation in
      waiter = continuation
      webView.load(URLRequest(url: url))
    }
  }

  nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    MainActor.assumeIsolated {
      waiter?.resume()
      waiter = nil
    }
  }
}

/// The footprint of a process, read from the kernel. The interval peak catches a transient that
/// came and went, which the current value misses.
enum Footprint {
  struct Reading {
    var current: UInt64
    var intervalPeak: UInt64
  }

  /// Starts a fresh interval for `pid`. libproc declares the call but the Swift import omits it, so
  /// the symbol is looked up by name. It returns false when this macOS lacks it.
  @discardableResult
  static func resetPeak(of pid: pid_t) -> Bool {
    typealias Reset = @convention(c) (pid_t) -> Int32

    guard
      let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_reset_footprint_interval")
    else { return false }

    return unsafeBitCast(symbol, to: Reset.self)(pid) == 0
  }

  static func read(of pid: pid_t) -> Reading? {
    var info = rusage_info_v4()

    let status = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
      }
    }

    guard status == 0 else { return nil }

    return Reading(
      current: info.ri_phys_footprint, intervalPeak: info.ri_interval_max_phys_footprint)
  }
}

/// The hidden frontend view of `webView`, the way a user of the inspector would reach it.
@MainActor
func frontendView(of webView: WKWebView) throws -> WKWebView {
  let inspector = try PrivateInspector.attach(to: webView).inspector

  return try XCTUnwrap(try inspector.frontendView())
}

/// Takes the messages a bridge posts, so a test that drives the bridge on its own has a handler to
/// post to.
final class DiscardingHandler: NSObject, WKScriptMessageHandler {
  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {}
}

func jsonObject(_ text: String) throws -> [String: Any] {
  let data = Data(text.utf8)

  return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// The first event named `method`, or nil when none arrives before the limit.
@MainActor
func firstEvent(
  of connection: InspectorConnection, method: String, seconds: Double = 20
) async -> InspectorEvent? {
  let stream = connection.events

  return await withTaskGroup(of: InspectorEvent?.self) { group in
    group.addTask {
      for await event in stream where event.method == method { return event }

      return nil
    }

    group.addTask {
      try? await Task.sleep(for: .seconds(seconds))

      return nil
    }

    let first = await group.next() ?? nil

    group.cancelAll()

    return first
  }
}

/// Returns once `connection` reaches `target`. It checks first, then waits for the connection's
/// own report of a change. The timer runs only when the state never arrives, so a hung session
/// fails the test instead of hanging the run.
@MainActor
func waitForState(
  _ target: InspectorConnection.State, on connection: InspectorConnection, seconds: Double = 20
) async -> Bool {
  if connection.state == target { return true }

  let stream = connection.stateChanges

  return await withTaskGroup(of: Bool.self) { group in
    group.addTask {
      for await state in stream where state == target { return true }

      return false
    }

    group.addTask {
      try? await Task.sleep(for: .seconds(seconds))

      return false
    }

    let reached = await group.next() ?? false

    group.cancelAll()

    return reached
  }
}
