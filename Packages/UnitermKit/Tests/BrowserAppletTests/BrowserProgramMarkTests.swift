import AppKit
import AppletKit
import BrowserInspector
import BrowserTestSupport
import StatusKit
import WebKit
import XCTest

@testable import BrowserApplet

/// The tab's record of the program whose call last gave its page a user's activation, so a later
/// fullscreen entry or window can be charged to that program. Each test names the call it pins.
@MainActor
final class BrowserProgramMarkTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/popup":
      return Pages.page("Popup")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private static let program = ProgramBudgetSource(
    key: "session:1:2:3", name: "Terminal session in Pane 1", window: 1, pane: 1)

  private let powers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript, .browserInput,
  ]

  private func make(
    available: Set<PrivateCapability> = [.userGestureScript]
  ) async throws -> BrowserHarness {
    let services = BrowserServices.testing(
      privateCapabilities: PrivateCapabilityReport(available: available))

    let harness = try await BrowserHarness.make(
      services: services, hosting: .window, handler: Self.pages)

    addTeardownBlock { @MainActor in harness.stop() }

    return harness
  }

  private func controller(_ harness: BrowserHarness) -> ControllerDriver {
    let driver = ControllerDriver(harness, grant: AppletCaller(grant: "connection 1"))

    driver.powers = powers
    driver.budget = Self.program

    return driver
  }

  private func opened(_ driver: ControllerDriver, _ path: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page loads") { !tab.isLoading && tab.currentURL != nil }

    return (reference, tab)
  }

  private func finish(
    _ driver: ControllerDriver, _ command: String, _ source: String, on tab: String,
    holding held: Set<AppletCommandPermission>? = nil
  ) async throws {
    let reply = try driver.fields(
      driver.send(
        command, ["source": .string(source), "world": .string("page")], on: tab, holding: held))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("no handle") }

    _ = try await driver.outcome(of: handle, on: tab)
  }

  private func view(of tab: BrowserTab) throws -> BrowserWebView {
    try XCTUnwrap(tab.webView as? BrowserWebView)
  }

  private func keyDown(_ code: UInt16, in harness: BrowserHarness) throws -> NSEvent {
    let character = code == 53 ? "\u{1b}" : "q"

    return try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: harness.window?.windowNumber ?? 0, context: nil, characters: character,
        charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
  }

  // MARK: Script paths

  /// Catches a gesture script that gives the page activation and leaves the tab unmarked. The
  /// script's window then opens as no program's, and fullscreen would be free.
  func testAGestureScriptMarksTheTabForItsProgram() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank")

    XCTAssertNil(owned.programInput)

    try await finish(driver, "run-gesture-script", "return 1", on: tab)

    XCTAssertEqual(owned.programInput?.source, Self.program)
  }

  /// Catches a gesture script whose window costs nothing. Six windows from the program's scripts
  /// open, and the seventh is refused for want of an Opening turn and opens no tab.
  func testAGestureScriptsWindowSpendsAnOpeningTurn() async throws {
    let harness = try await make()
    var now: TimeInterval = 1_000

    // Opening the page spends one of the program's opening turns. The clock is pinned before that
    // open and moved on by one refill after it, so the six windows find a full bucket on a machine
    // of any uptime.
    harness.host.recording.budgets.clock = { now }

    let driver = controller(harness)
    let (tab, _) = try await opened(driver, "/blank")

    now += ProgramBudgetKind.opening.size.refill

    for number in 1...6 {
      try await finish(driver, "run-gesture-script", "window.open('/popup'); return 1", on: tab)

      await harness.host.until("window \(number) opens") {
        harness.applet.tabCount == 2 + number
      }
    }

    XCTAssertTrue(harness.host.recording.refusedSources.isEmpty)

    try await finish(driver, "run-gesture-script", "window.open('/popup'); return 1", on: tab)

    await harness.host.until("the seventh window is decided") {
      !harness.host.recording.refusedSources.isEmpty || harness.applet.tabCount == 9
    }

    XCTAssertEqual(harness.applet.tabCount, 8)
    XCTAssertEqual(harness.host.recording.refusedSources, [Self.program])
  }

  /// Catches a script that marks the tab when the command arrives, not when the script is sent. The
  /// run's first script waits for the service worker record, and the tab stays unmarked until then.
  func testAScriptThatWaitsMarksTheTabOnlyWhenItRuns() async throws {
    let harness = try await make()
    var release: CheckedContinuation<Void, Never>?

    harness.applet.serviceWorkerData = ServiceWorkerData(
      fetch: {
        await withCheckedContinuation { release = $0 }

        return []
      },
      remove: { _ in })

    let driver = controller(harness)
    let (tab, owned) = try await opened(driver, "/blank")
    let reply = try driver.fields(
      driver.send("run-gesture-script", ["source": .string("return 1")], on: tab))

    guard case .string(let handle)? = reply["handle"] else { return XCTFail("no handle") }

    await harness.eventually("the record starts") { release != nil }

    XCTAssertNil(owned.programInput, "the tab was marked before the script was sent")

    release?.resume()

    _ = try await driver.outcome(of: handle, on: tab)

    XCTAssertEqual(owned.programInput?.source, Self.program)
  }

  /// Catches the public script call giving the page activation for a program with no mark. A build
  /// without the private call runs run-script through WebKit's public one, which carries activation.
  /// The private route gives none, so it marks nothing.
  func testRunScriptThroughThePublicCallMarksTheTabAndThePrivateOneDoesNot() async throws {
    let publicHarness = try await make(available: [])
    let publicDriver = controller(publicHarness)
    let (publicTab, publicOwned) = try await opened(publicDriver, "/blank")

    try await finish(publicDriver, "run-script", "return 1", on: publicTab)

    XCTAssertEqual(publicOwned.programInput?.source, Self.program)

    let privateHarness = try await make()
    let privateDriver = controller(privateHarness)
    let (privateTab, privateOwned) = try await opened(privateDriver, "/blank")

    try await finish(privateDriver, "run-script", "return 1", on: privateTab)

    XCTAssertNil(privateOwned.programInput)
  }

  // MARK: The user's input

  /// Catches Esc clearing the mark, which would let a program click inside a fullscreen it paid for
  /// and take the screen back after each Esc for free. Esc gives a page no activation. Any other key
  /// the user presses clears the mark.
  func testEscKeepsTheMarkAndAnotherKeyClearsIt() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (_, owned) = try await opened(driver, "/blank")

    owned.deliver([], to: try view(of: owned), for: Self.program)
    owned.webView.keyDown(with: try keyDown(53, in: harness))

    XCTAssertEqual(owned.programInput?.source, Self.program, "Esc cleared the mark")

    owned.webView.keyDown(with: try keyDown(12, in: harness))

    XCTAssertNil(owned.programInput)
  }

  /// Catches a button press of the user's that leaves the mark. The middle button gives the page
  /// activation, so it clears the mark as the left one does. A scroll gives none, so it keeps it.
  func testTheMiddleButtonClearsTheMarkAndAScrollKeepsIt() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (_, owned) = try await opened(driver, "/blank")

    let scroll = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0,
        wheel3: 0
      ).flatMap { NSEvent(cgEvent: $0) })

    owned.deliver([], to: try view(of: owned), for: Self.program)
    owned.webView.scrollWheel(with: scroll)

    XCTAssertEqual(owned.programInput?.source, Self.program, "a scroll cleared the mark")

    let press = try XCTUnwrap(
      CGEvent(
        mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero,
        mouseButton: .center
      ).flatMap { NSEvent(cgEvent: $0) })

    owned.webView.otherMouseDown(with: press)

    XCTAssertNil(owned.programInput)
  }

  /// Catches a rebuilt web view that keeps the old view's mark. The rebuilt page's first fullscreen
  /// entry would be charged to a program whose input went with the old page.
  func testARebuiltWebViewStartsWithNoMark() async throws {
    let harness = try await make()
    let driver = controller(harness)
    let (_, owned) = try await opened(driver, "/blank")

    owned.deliver([], to: try view(of: owned), for: Self.program)

    XCTAssertNotNil(owned.programInput)

    owned.rebuildAfterRun()

    XCTAssertNil(owned.programInput)
  }
}
