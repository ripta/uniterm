import AppKit
import AppletKit
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// The waiting next-events call, against the real applet and shared dispatch with a timer the test
/// fires by hand. Each trigger that ends a wait gets its own test, and each asserts one reply and
/// nothing left waiting in the hub or the dispatcher.
///
/// The pane is the harness's real browser, since the waiter is the applet's own and ownership
/// follows its tabs. No page loads. The first tab is adopted by a grant, so no WebKit callback is
/// needed.
@MainActor
final class BrowserEventHubTests: XCTestCase {
  private let grant = AppletCaller(grant: "connection 1")
  private var turns: [@MainActor () -> Void] = []
  private var timers: [(seconds: Double, fire: @MainActor () -> Void, cancelled: Bool)] = []
  private var authority: AppletCommandError?

  /// What the caller holds now, read each time the dispatcher asks. A test lowers it while a call
  /// waits.
  private var liveHeld: Set<AppletCommandPermission>?

  private lazy var dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }

  private func make(limits: BrowserEventLimits = BrowserEventLimits()) async throws
    -> BrowserHarness
  {
    var services = BrowserServices.testing()

    services.eventLimits = limits

    services.waitScheduler = { [weak self] seconds, action in
      self?.timers.append((seconds, action, false))

      let index = (self?.timers.count ?? 1) - 1

      return { self?.timers[index].cancelled = true }
    }

    let harness = try await BrowserHarness.make(services: services)

    harness.applet.adoptFirstTab(for: grant)

    return harness
  }

  private final class Outcome {
    var replies: [Result<JSONValue, AppletCommandError>] = []
  }

  @discardableResult
  private func wait(
    _ harness: BrowserHarness, cursor: Double = 0, timeout: Double = 5000,
    on tab: AppletTabID? = nil, holding: Set<AppletCommandPermission> = [.browserRead],
    dispatcher: ControlDispatcher? = nil
  ) -> Outcome {
    let outcome = Outcome()
    let target = tab ?? harness.applet.tab.id
    let caller = grant

    (dispatcher ?? self.dispatcher).submit(
      AppletCommandSubmission(
        appletType: BrowserApplet.descriptionTypeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "next-events",
        arguments: .object(["cursor": .number(cursor), "timeout-ms": .number(timeout)])),
      to: harness.applet, authority: { [weak self] in self?.authority },
      caller: { [weak self] in
        CommandCaller(identity: caller, permissions: self?.liveHeld ?? holding)
      }, tab: target,
      reply: { outcome.replies.append($0) })

    step()

    return outcome
  }

  private func step() {
    let bodies = turns
    turns = []
    for body in bodies { body() }
  }

  private func assertEnded(
    _ outcome: Outcome, _ harness: BrowserHarness, code: AppletCommandError.Code,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(outcome.replies.count, 1, "exactly one reply", file: file, line: line)

    if case .failure(let error)? = outcome.replies.first {
      XCTAssertEqual(error.code, code, file: file, line: line)
    } else {
      XCTFail("the wait did not fail: \(outcome.replies)", file: file, line: line)
    }

    XCTAssertEqual(harness.applet.eventHub.waitCount, 0, file: file, line: line)
    XCTAssertEqual(dispatcher.pendingCount, 0, file: file, line: line)
  }

  /// Catches a wait that never completes on its event, and one that completes twice. A wait holds
  /// with no reply, an event wakes it with that event, and the timer's later firing does nothing.
  func testAnEventCompletesTheWaitOnceWithTheEvent() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    XCTAssertTrue(outcome.replies.isEmpty)
    XCTAssertEqual(harness.applet.eventHub.waitCount, 1)
    XCTAssertEqual(timers.map(\.seconds), [5.0])

    harness.applet.eventHub.record(
      .navigationFinished, BrowserEventFields.address("https://a/"), on: harness.applet.tab.id)
    timers[0].fire()

    XCTAssertEqual(outcome.replies.count, 1)
    XCTAssertTrue(timers[0].cancelled, "the timer stayed armed")
    XCTAssertEqual(harness.applet.eventHub.waitCount, 0)

    guard case .success(.object(let reply))? = outcome.replies.first,
      case .array(let events)? = reply["events"]
    else { return XCTFail("answered \(outcome.replies)") }

    XCTAssertEqual(events.count, 1)
  }

  /// Catches a wait that outlives its timeout. The timer answers with no events and the buffer's
  /// newest position, so a script's loop goes on from there.
  func testTheTimeoutAnswersWithNoEvents() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness, timeout: 1500)

    XCTAssertEqual(timers.map(\.seconds), [1.5])
    timers[0].fire()

    guard case .success(.object(let reply))? = outcome.replies.first,
      case .array(let events)? = reply["events"]
    else { return XCTFail("answered \(outcome.replies)") }

    XCTAssertEqual(events.count, 0)
    XCTAssertEqual(reply["cursor"], .number(0))
    XCTAssertEqual(outcome.replies.count, 1)
  }

  /// Catches an event of a hidden kind that ends a wait. A caller whose power covers only some kinds
  /// keeps waiting past an event of another kind.
  func testAnEventTheCallerCannotSeeDoesNotEndTheWait() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.eventHub.note(grant, standing: [.browserRead, .browserScript])

    let outcome = wait(harness, holding: [.browserRead])

    harness.applet.eventHub.record(
      .dialogOpened, ["dialog": .string("d1")], on: harness.applet.tab.id)

    XCTAssertTrue(outcome.replies.isEmpty, "a hidden event ended the wait")
    XCTAssertEqual(harness.applet.eventHub.log(for: harness.applet.tab.id)?.newest, 1)

    harness.applet.eventHub.record(
      .navigationFinished, BrowserEventFields.address("https://a/"), on: harness.applet.tab.id)

    XCTAssertEqual(outcome.replies.count, 1)
  }

  /// Catches a wait that hands retained console events to a caller that lost browser console while
  /// it waited. The call asked with browser read and browser console. After the caller drops the
  /// console power, a console event that arrives does not wake the wait and is never in its
  /// answer, though navigation still is.
  func testAWaitAnswersOnlyWithTheKindsTheCallerHoldsWhenItAnswers() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.eventHub.note(grant, standing: [.browserRead, .browserConsole])

    let held: Set<AppletCommandPermission> = [.browserRead, .browserConsole]
    let outcome = wait(harness, holding: held)

    liveHeld = [.browserRead]

    harness.applet.eventHub.record(
      .consoleMessage, ["text": .string("a secret")], on: harness.applet.tab.id)

    XCTAssertTrue(outcome.replies.isEmpty, "a kind the caller lost woke the wait")

    harness.applet.eventHub.record(
      .navigationFinished, BrowserEventFields.address("https://a/"), on: harness.applet.tab.id)

    guard case .success(.object(let reply))? = outcome.replies.first,
      case .array(let events)? = reply["events"], case .array(let kinds)? = reply["kinds"]
    else { return XCTFail("answered \(outcome.replies)") }

    XCTAssertEqual(events.count, 1)
    XCTAssertFalse(kinds.contains(.string("console-message")))
    XCTAssertFalse("\(reply)".contains("a secret"))
  }

  /// Catches a wait that answers when its caller holds no permission for any kind it asked for. It
  /// fails with a permission error and holds nothing back.
  func testAWaitFailsWhenTheCallerLostEveryKindItAskedFor() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.eventHub.note(grant, standing: [.browserConsole])

    let outcome = wait(harness, holding: [.browserConsole])

    liveHeld = []

    harness.applet.eventHub.record(
      .consoleMessage, ["text": .string("a secret")], on: harness.applet.tab.id)
    timers[0].fire()

    assertEnded(outcome, harness, code: .permissionMissing)
  }

  /// Catches a wait that gains a kind it never asked for when its caller's permissions grow while
  /// it waits. The answer is cut to what the call asked for, so a later approval never reaches back
  /// into a call already waiting. A power the user allowed once for the call stays held for its
  /// length, since the call carried it when it began.
  func testAWaitNeverGainsAKindItDidNotAskFor() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.eventHub.note(grant, standing: [.browserRead, .browserScript, .browserConsole])

    let outcome = wait(harness, holding: [.browserRead])

    liveHeld = [.browserRead, .browserScript, .browserConsole]

    harness.applet.eventHub.record(
      .dialogOpened, ["dialog": .string("d1")], on: harness.applet.tab.id)
    harness.applet.eventHub.record(
      .consoleMessage, ["text": .string("a secret")], on: harness.applet.tab.id)

    XCTAssertTrue(outcome.replies.isEmpty, "a kind the call never asked for woke it")

    harness.applet.eventHub.record(
      .navigationFinished, BrowserEventFields.address("https://a/"), on: harness.applet.tab.id)

    guard case .success(.object(let reply))? = outcome.replies.first,
      case .array(let events)? = reply["events"]
    else { return XCTFail("answered \(outcome.replies)") }

    XCTAssertEqual(events.count, 1)
    XCTAssertFalse("\(reply)".contains("a secret"))
  }

  // MARK: Every way a wait ends

  /// Catches a revocation that leaves the wait to its timeout. The window's revalidation fails it.
  func testRevocationFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    authority = AppletCommandError(.refused, "You revoked this controller")
    dispatcher.revalidatePending()

    assertEnded(outcome, harness, code: .refused)
  }

  /// Catches a run end or a disconnect that leaves the wait. The grant's end drops its tabs, which
  /// fails the wait.
  func testTheGrantEndingFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    harness.applet.grantDidEnd(grant)

    assertEnded(outcome, harness, code: .notOwned)
  }

  /// Catches a new generation of control that leaves a wait on a tab nobody owns now.
  func testANewControlGenerationFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    harness.applet.tabOwners.removeAll()

    assertEnded(outcome, harness, code: .notOwned)
  }

  /// Catches a pane close that leaves a wait for a closed applet.
  func testClosingThePaneFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    harness.applet.close()

    assertEnded(outcome, harness, code: .notFound)
  }

  /// Catches a tab close that leaves the wait on a tab that is gone.
  func testClosingTheTabFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.openTab()

    let second = harness.applet.tab

    harness.applet.tabOwners[second.id] = grant

    let outcome = wait(harness, on: second.id)

    XCTAssertEqual(harness.applet.eventHub.waitCount, 1)

    _ = await harness.applet.closeTab(at: 1)

    assertEnded(outcome, harness, code: .notOwned)
  }

  /// Catches a tab handed to another controller that keeps the first one's wait.
  func testATabLeavingTheControllerFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    harness.applet.tabOwners[harness.applet.tab.id] = AppletCaller(grant: "connection 2")

    assertEnded(outcome, harness, code: .notOwned)
  }

  /// Catches a content process loss that fails a wait instead of waking it. The loss is an event
  /// the caller may see, so the wait completes with it, once.
  func testALostContentProcessCompletesTheWaitWithThatEvent() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    harness.tab.webViewWebContentProcessDidTerminate(harness.tab.webView)

    guard case .success(.object(let reply))? = outcome.replies.first,
      case .array(let events)? = reply["events"], case .object(let first)? = events.first
    else { return XCTFail("answered \(outcome.replies)") }

    XCTAssertEqual(first["kind"], .string("content-process-terminated"))
    XCTAssertEqual(outcome.replies.count, 1)
    XCTAssertEqual(dispatcher.pendingCount, 0)
  }

  /// Catches a window close that leaves its pending replies hanging.
  func testTheWindowClosingFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let outcome = wait(harness)

    dispatcher.failAllPending(AppletCommandError(.notFound, "the window closed"))

    assertEnded(outcome, harness, code: .notFound)
    XCTAssertEqual(harness.applet.eventHub.waitCount, 0, "the applet kept a cancelled waiter")
  }

  /// Catches an app quit that leaves a caller waiting. Releasing the dispatcher answers the wait.
  func testTheAppQuittingFailsTheWaitOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    var quitting: ControlDispatcher? = ControlDispatcher { [weak self] body in
      self?.turns.append(body)
    }
    let outcome = wait(harness, dispatcher: quitting)

    XCTAssertEqual(harness.applet.eventHub.waitCount, 1)

    quitting = nil

    XCTAssertEqual(outcome.replies.count, 1)

    if case .failure(let error)? = outcome.replies.first {
      XCTAssertEqual(error.code, .notFound)
    } else {
      XCTFail("the wait did not fail")
    }
  }

  /// Catches one caller filling the window's room and starving another. A caller's waits stop at the
  /// per-caller cap with a structured error, and a second caller's wait still holds.
  func testOneCallerCannotFillTheWindowsPendingRoom() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let limit = dispatcher.maximumPendingPerCaller
    var waits: [Outcome] = []

    for _ in 0..<limit { waits.append(wait(harness)) }

    let refused = wait(harness)

    XCTAssertEqual(refused.replies.count, 1)

    if case .failure(let error)? = refused.replies.first {
      XCTAssertEqual(error.code, .busy)
    } else {
      XCTFail("the extra wait was not refused")
    }

    XCTAssertEqual(dispatcher.pendingCount, limit)
    XCTAssertTrue(waits.allSatisfy { $0.replies.isEmpty })
  }

  /// Catches a run budget that bounds each tab alone. A run with two tabs and a small budget keeps
  /// no more than the budget across both, however the events fall.
  func testTheRunBudgetHoldsAcrossAllOfARunsTabs() async throws {
    var limits = BrowserEventLimits()

    limits.bytesPerRun = 3000
    limits.bytesPerTab = 10_000

    let harness = try await make(limits: limits)
    defer { harness.stop() }

    harness.applet.openTab()

    let second = harness.applet.tab

    harness.applet.tabOwners[second.id] = grant
    harness.applet.eventHub.note(grant, standing: [.browserRead])

    let first = harness.applet.tabs[0].id

    for index in 0..<60 {
      let tab = index % 2 == 0 ? first : second.id

      harness.applet.eventHub.record(
        .navigationFinished, BrowserEventFields.address("https://example.com/\(index)"), on: tab)
    }

    let held = harness.applet.eventHub.bytes(ownedBy: grant)

    XCTAssertLessThanOrEqual(held, limits.bytesPerRun)
    XCTAssertGreaterThan(held, 0)
    XCTAssertGreaterThan(
      harness.applet.eventHub.log(for: first)?.dropped(after: 0, kinds: [.navigationFinished]) ?? 0,
      0)
  }
}
