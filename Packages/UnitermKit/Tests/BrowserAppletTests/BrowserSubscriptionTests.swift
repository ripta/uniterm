import BrowserModel
import BrowserTestSupport
import Foundation
import Synchronization
import WebKit
import XCTest

@testable import BrowserApplet

/// A fetcher a test scripts. Each call takes the next step. A parked call waits until the test
/// finishes it, and it can ignore cancellation, as a stuck transport would.
final class ScriptedFetcher: ContentBlockingFetching, @unchecked Sendable {
  enum Step {
    case answer(SubscriptionResponse)
    case fail(SubscriptionFetchError)
    case park(honorsCancellation: Bool)
  }

  private typealias Parked = CheckedContinuation<
    Result<SubscriptionResponse, SubscriptionFetchError>, Never
  >

  private struct State {
    var steps: [Step] = []
    var requests: [SubscriptionRequest] = []
    var parked: [Parked] = []
    var arrivals: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  var requests: [SubscriptionRequest] { state.withLock { $0.requests } }

  func script(_ steps: Step...) {
    state.withLock { $0.steps.append(contentsOf: steps) }
  }

  func fetch(
    _ request: SubscriptionRequest
  ) async throws(SubscriptionFetchError) -> SubscriptionResponse {
    let step = state.withLock { state -> Step in
      state.requests.append(request)

      return state.steps.isEmpty
        ? .fail(.failed("nothing was scripted")) : state.steps.removeFirst()
    }

    switch step {
    case .answer(let response):
      return response

    case .fail(let error):
      throw error

    case .park(let honorsCancellation):
      let result = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: Parked) in
          let arrivals = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.parked.append(continuation)
            defer { state.arrivals = [] }

            return state.arrivals
          }

          for arrival in arrivals { arrival.resume() }
        }
      } onCancel: {
        if honorsCancellation { self.resumeParked(.failure(.cancelled)) }
      }

      return try result.get()
    }
  }

  private func resumeParked(_ result: Result<SubscriptionResponse, SubscriptionFetchError>) {
    let parked = state.withLock { state -> [Parked] in
      defer { state.parked = [] }

      return state.parked
    }

    for continuation in parked { continuation.resume(returning: result) }
  }

  func finishParked(with response: SubscriptionResponse) {
    resumeParked(.success(response))
  }

  func untilParked() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = state.withLock { state -> Bool in
        if !state.parked.isEmpty { return true }

        state.arrivals.append(continuation)

        return false
      }

      if ready { continuation.resume() }
    }
  }
}

/// Subscriptions through the catalog: fetch, compile, publish, and every way an update can stop
/// short. Time is a box the test moves. Timers are recorded and fired by hand. A crash is a disk
/// state planted before a fresh catalog opens the folder.
@MainActor
final class BrowserSubscriptionTests: XCTestCase {
  private static let address = "https://lists.example/ads.json"
  private static let first = Data(
    #"[{"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#.utf8)
  private static let second = Data(
    #"[{"trigger":{"url-filter":"/ok/"},"action":{"type":"block"}}]"#.utf8)
  private static let broken = Data(
    #"[{"trigger":{"url-filter":"(?=a)"},"action":{"type":"block"}}]"#.utf8)

  private static let day: TimeInterval = 24 * 3600

  /// A clock the test moves.
  final class Clock: @unchecked Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_700_000_000))

    var now: Date { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
      value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
  }

  /// The timers a catalog schedules, and the wake handler it subscribed. A cancelled timer is
  /// gone from the list.
  @MainActor
  final class Timers {
    struct Timer {
      let serial: Int
      let seconds: Double
      let action: @MainActor () -> Void
    }

    var scheduled: [Timer] = []
    var cancelled = 0
    var wake: (@MainActor () -> Void)?
    private var serial = 0

    var scheduler: BrowserWaitScheduler {
      { seconds, action in
        self.serial += 1

        let mine = self.serial

        self.scheduled.append(Timer(serial: mine, seconds: seconds, action: action))

        return {
          self.cancelled += 1
          self.scheduled.removeAll { $0.serial == mine }
        }
      }
    }

    var subscribeToWake: ContentBlockingCatalog.WakeSubscriber {
      { handler in
        self.wake = handler

        return {}
      }
    }

    /// Fires the newest timer set for `seconds`.
    func fire(seconds: Double) {
      guard let index = scheduled.lastIndex(where: { $0.seconds == seconds }) else { return }

      scheduled.remove(at: index).action()
    }
  }

  private var folders: [URL] = []
  private let clock = Clock()
  private let timers = Timers()
  private let fetcher = ScriptedFetcher()

  override func tearDown() async throws {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }

    folders = []
  }

  private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-subscription-test-\(UUID().uuidString)", directoryHint: .isDirectory)

    folders.append(url)

    return url
  }

  private func open(
    _ directory: URL, fetcher: (any ContentBlockingFetching)? = nil,
    policy: SubscriptionURLPolicy = .httpsOnly
  ) async -> ContentBlockingCatalog {
    let clock = self.clock

    let catalog = ContentBlockingCatalog(
      directory: directory, now: { clock.now }, fetcher: fetcher ?? self.fetcher,
      urlPolicy: policy, scheduler: timers.scheduler, subscribeToWake: timers.subscribeToWake,
      fetchDeadline: 120)

    catalog.start()

    await withCheckedContinuation { continuation in
      catalog.whenSettled { _ in continuation.resume() }
    }

    await catalog.whenChecksIdle()

    return catalog
  }

  private func answer(
    _ body: Data, etag: String? = nil, modified: String? = nil
  ) -> ScriptedFetcher.Step {
    .answer(SubscriptionResponse(status: 200, body: body, etag: etag, modified: modified))
  }

  private func subscribed(
    _ directory: URL, body: Data = BrowserSubscriptionTests.first, etag: String? = "\"e1\"",
    modified: String? = "Mon, 01 Jan 2024 00:00:00 GMT"
  ) async throws -> (catalog: ContentBlockingCatalog, source: ContentBlockingSource) {
    fetcher.script(answer(body, etag: etag, modified: modified))

    let catalog = await open(directory)
    let source = try await catalog.subscribe(Self.address)

    return (catalog, source)
  }

  /// Moves the clock past the next check, fires the daily timer, and waits for the check to end.
  private func runDailyCheck(_ catalog: ContentBlockingCatalog) async {
    clock.advance(by: Self.day + 1)

    timers.fire(seconds: Self.day)

    await catalog.whenChecksIdle()
  }

  private func entry(_ catalog: ContentBlockingCatalog) throws -> ContentBlockingSource {
    try XCTUnwrap(catalog.rows.first?.source)
  }

  private func sourceFiles(_ directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(
      atPath: directory.appending(path: "Sources").path))
      ?? []).sorted()
  }

  private func assertIdentifiers(
    _ catalog: ContentBlockingCatalog, _ expected: [String], _ message: String = "",
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    let found = ((await catalog.store.availableIdentifiers()) ?? []).sorted()

    XCTAssertEqual(found, expected.sorted(), message, file: file, line: line)
  }

  // MARK: Adding

  /// Catches a subscription that is not fetched, compiled, saved, and published together, one that
  /// needs the network again after a relaunch, and one whose daily check is never armed.
  func testASubscriptionFetchesCompilesPublishesAndSurvivesARelaunchWithNoFetch() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(source.subscription?.etag, "\"e1\"")
    XCTAssertEqual(source.name, "lists.example/ads.json")
    XCTAssertEqual(timers.scheduled.last?.seconds, Self.day, "the daily check is armed")

    let again = await open(directory)

    XCTAssertEqual(again.rows.map(\.status), [.ready])
    XCTAssertEqual(again.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(fetcher.requests.count, 1, "a relaunch that is not due fetches nothing")
  }

  /// Catches a failed add that leaves a row, a file, or a compiled copy behind.
  func testAFailedAddLeavesNoRowNoFileAndNoCompiledCopy() async throws {
    let directory = folder()
    let catalog = await open(directory)

    fetcher.script(
      .answer(SubscriptionResponse(status: 404)), answer(Data("not json".utf8)),
      answer(Self.broken), .fail(.failed("offline")), .answer(SubscriptionResponse(status: 304)))

    for _ in 0..<5 {
      do {
        try await catalog.subscribe(Self.address)
        XCTFail("the add should fail")
      } catch {}
    }

    do {
      try await catalog.subscribe("http://lists.example/ads.json")
      XCTFail("plain http is refused")
    } catch {
      XCTAssertEqual(fetcher.requests.count, 5, "an address the policy refuses is never fetched")
    }

    XCTAssertEqual(catalog.rows.count, 0)
    XCTAssertEqual(sourceFiles(directory), [])
    await assertIdentifiers(catalog, [])
    XCTAssertTrue(timers.scheduled.allSatisfy { $0.seconds != Self.day })
  }

  func testTheSameAddressIsNotSubscribedTwice() async throws {
    let (catalog, _) = try await subscribed(folder())

    do {
      try await catalog.subscribe(Self.address + "#other")
      XCTFail("a second subscription for one address")
    } catch {
      XCTAssertEqual(error, .duplicateSubscription)
    }

    XCTAssertEqual(fetcher.requests.count, 1)
  }

  func testACatalogWithNoFetcherRefusesToSubscribe() async throws {
    let catalog = ContentBlockingCatalog()

    do {
      try await catalog.subscribe(Self.address)
      XCTFail("no fetcher")
    } catch {
      XCTAssertEqual(error, .subscriptionsUnavailable)
    }
  }

  // MARK: Updating

  /// Catches a replacement that does not apply, one published under the old name, and a request
  /// that does not carry the accepted version's validators.
  func testAReplacementPublishesUnderANewNameAndTheRequestCarriesTheAcceptedValidators()
    async throws
  {
    let directory = folder()
    let (catalog, first) = try await subscribed(directory)
    let before = catalog.published.generation

    fetcher.script(answer(Self.second, etag: "\"e2\"", modified: "Tue, 02 Jan 2024 00:00:00 GMT"))

    await runDailyCheck(catalog)

    let requests = fetcher.requests

    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[1].etag, "\"e1\"")
    XCTAssertEqual(requests[1].modified, "Mon, 01 Jan 2024 00:00:00 GMT")

    let second = try entry(catalog)

    XCTAssertNotEqual(second.compiledIdentifier, first.compiledIdentifier)
    XCTAssertEqual(second.id, first.id)
    XCTAssertEqual(second.subscription?.etag, "\"e2\"")
    XCTAssertEqual(second.subscription?.modified, "Tue, 02 Jan 2024 00:00:00 GMT")
    XCTAssertEqual(second.subscription?.failures, 0)
    XCTAssertNil(second.subscription?.error)
    XCTAssertEqual(catalog.published.generation, before + 1, "one publication")
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [second.compiledIdentifier])
    XCTAssertEqual(sourceFiles(directory), [second.sourceFileName])
    await assertIdentifiers(catalog, [second.compiledIdentifier])

    let reopened = await open(directory)

    XCTAssertEqual(try entry(reopened), second, "the accepted version is the one on disk")
  }

  /// Catches an update that reaches a page on screen, or one a tab does not take on its next
  /// navigation. The first page loads under the first rules. After the update the same page is
  /// untouched, and the next navigation uses the replacement.
  func testAReplacementAppliesOnTheNextNavigationAndNeverToThePageOnScreen() async throws {
    let (catalog, _) = try await subscribed(folder())

    let server: @Sendable (FixtureServer.Request) -> FixtureServer.Response = { request in
      let parts = request.path.split(separator: "/").map(String.init)

      switch parts.first {
      case "page":
        let tag = parts.dropFirst().first ?? "x"

        return Pages.page("page-\(tag)", "<img src=/blocked/\(tag)><img src=/ok/\(tag)>")

      case "blocked", "ok":
        return FixtureServer.Response(
          status: 200, headers: [("Content-Type", "image/png"), ("Cache-Control", "no-store")],
          body: Data(repeating: 0, count: 8))

      default:
        return Pages.page("Other")
      }
    }

    let services = BrowserServices.testing(
      contentBlocking: catalog, waitScheduler: { _, _ in { @MainActor in } })

    let harness = try await BrowserHarness.make(
      services: services, hosting: .window, handler: server)

    defer { harness.stop() }

    await harness.load("/page/a", expecting: "page-a")

    XCTAssertEqual(harness.count("GET", "/blocked/a"), 0)
    XCTAssertEqual(harness.count("GET", "/ok/a"), 1)

    fetcher.script(answer(Self.second, etag: "\"e2\""))

    await runDailyCheck(catalog)

    XCTAssertEqual(harness.count("GET", "/ok/a"), 1, "the page on screen is untouched")

    await harness.load("/page/b", expecting: "page-b")

    XCTAssertEqual(harness.count("GET", "/blocked/b"), 1, "the first rules no longer apply")
    XCTAssertEqual(harness.count("GET", "/ok/b"), 0, "the replacement blocks")
  }

  /// Catches a failed fetch that drops the rules, and a failure that does not back off, across a
  /// relaunch too.
  func testAFailedFetchKeepsTheLastRulesAndBacksOffAcrossARelaunch() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(.fail(.failed("The server did not answer in time.")))

    await runDailyCheck(catalog)

    let failed = try entry(catalog)
    let hour = Int(clock.now.timeIntervalSince1970) + 3600

    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(failed.subscription?.failures, 1)
    XCTAssertEqual(failed.subscription?.error, "The server did not answer in time.")
    XCTAssertEqual(failed.subscription?.retry, hour)
    XCTAssertEqual(failed.subscription?.etag, "\"e1\"")

    let reopened = await open(directory)

    XCTAssertEqual(try entry(reopened), failed, "the failure and the backoff are on disk")
    XCTAssertEqual(reopened.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(fetcher.requests.count, 2, "a relaunch inside the backoff fetches nothing")
    XCTAssertEqual(timers.scheduled.last?.seconds, 3600)

    fetcher.script(.fail(.failed("again")))

    clock.advance(by: 3601)
    timers.fire(seconds: 3600)
    await reopened.whenChecksIdle()

    XCTAssertEqual(try entry(reopened).subscription?.failures, 2)
    XCTAssertEqual(
      try entry(reopened).subscription?.retry, Int(clock.now.timeIntervalSince1970) + 7200)
  }

  func testAServersRetryDelayLengthensTheWaitAndNeverShortensIt() async throws {
    let (catalog, _) = try await subscribed(folder())
    let hour = 3600

    fetcher.script(.answer(SubscriptionResponse(status: 503, retryAfter: "36000")))

    await runDailyCheck(catalog)

    XCTAssertEqual(
      try entry(catalog).subscription?.retry, Int(clock.now.timeIntervalSince1970) + 10 * hour)

    fetcher.script(.answer(SubscriptionResponse(status: 503, retryAfter: "5")))

    clock.advance(by: 10 * Double(hour) + 1)
    timers.fire(seconds: Double(10 * hour))
    await catalog.whenChecksIdle()

    XCTAssertEqual(
      try entry(catalog).subscription?.retry, Int(clock.now.timeIntervalSince1970) + 2 * hour)
  }

  /// Catches a response that fails compilation and still replaces the accepted version's
  /// validators, so the next request would claim a version the browser never took.
  func testAResponseThatFailsCompilationNeverSupersedesTheAcceptedValidators() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)
    let generation = catalog.published.generation

    fetcher.script(answer(Self.broken, etag: "\"e2\"", modified: "Tue, 02 Jan 2024 00:00:00 GMT"))

    await runDailyCheck(catalog)

    let held = try entry(catalog)

    XCTAssertEqual(held.hash, source.hash)
    XCTAssertEqual(held.subscription?.etag, "\"e1\"")
    XCTAssertEqual(held.subscription?.modified, "Mon, 01 Jan 2024 00:00:00 GMT")
    XCTAssertTrue(
      held.subscription?.error?.contains("WebKit") == true,
      "\(String(describing: held.subscription?.error))")
    XCTAssertEqual(catalog.published.generation, generation)
    XCTAssertEqual(sourceFiles(directory), [source.sourceFileName])
    await assertIdentifiers(catalog, [source.compiledIdentifier])

    fetcher.script(.answer(SubscriptionResponse(status: 304)))

    clock.advance(by: 3601)
    timers.fire(seconds: 3600)
    await catalog.whenChecksIdle()

    XCTAssertEqual(
      fetcher.requests.last?.etag, "\"e1\"", "the next request still sends the accepted tag")
  }

  func testAResponseThatIsNotARuleListLeavesTheAcceptedVersionAndSaysWhy() async throws {
    let (catalog, source) = try await subscribed(folder())

    fetcher.script(answer(Data("<html>login</html>".utf8), etag: "\"e2\""))

    await runDailyCheck(catalog)

    let held = try entry(catalog)

    XCTAssertEqual(held.hash, source.hash)
    XCTAssertEqual(held.subscription?.etag, "\"e1\"")
    XCTAssertNotNil(held.subscription?.error)
    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
  }

  /// Catches a 304 that is taken without a validator, or for another version, and a 304 that
  /// changes the stored validators.
  func testANotModifiedAnswerValidatesOnlyAMatchingAcceptedVersion() async throws {
    let (catalog, _) = try await subscribed(folder())

    fetcher.script(.answer(SubscriptionResponse(status: 304, etag: "\"e1\"")))

    await runDailyCheck(catalog)

    let validated = try entry(catalog)
    let now = Int(clock.now.timeIntervalSince1970)

    XCTAssertEqual(validated.subscription?.etag, "\"e1\"")
    XCTAssertEqual(validated.subscription?.modified, "Mon, 01 Jan 2024 00:00:00 GMT")
    XCTAssertEqual(validated.subscription?.updated, now)
    XCTAssertEqual(validated.subscription?.failures, 0)
    XCTAssertEqual(validated.subscription?.retry, now + 86400)
    XCTAssertNil(validated.subscription?.error)

    fetcher.script(.answer(SubscriptionResponse(status: 304, etag: "\"other\"")))

    await runDailyCheck(catalog)

    XCTAssertEqual(try entry(catalog).subscription?.failures, 1, "a 304 for another version fails")
    XCTAssertEqual(try entry(catalog).subscription?.etag, "\"e1\"")
  }

  func testANotModifiedAnswerToARequestWithNoValidatorIsAFailure() async throws {
    let (catalog, _) = try await subscribed(folder(), etag: nil, modified: nil)

    fetcher.script(.answer(SubscriptionResponse(status: 304)))

    await runDailyCheck(catalog)

    XCTAssertNil(fetcher.requests[1].etag)
    XCTAssertEqual(try entry(catalog).subscription?.failures, 1)
    XCTAssertNotNil(try entry(catalog).subscription?.error)
  }

  /// Catches a same-bytes answer that compiles again, or one that ignores its new validators.
  func testTheSameBytesWithNewValidatorsUpdateTheValidatorsAndCompileNothing() async throws {
    let (catalog, source) = try await subscribed(folder())
    let generation = catalog.published.generation
    let list = catalog.published.lists.first

    fetcher.script(answer(Self.first, etag: "\"e9\""))

    await runDailyCheck(catalog)

    let held = try entry(catalog)

    XCTAssertEqual(held.subscription?.etag, "\"e9\"")
    XCTAssertNil(held.subscription?.modified, "the server named no date, so none is kept")
    XCTAssertEqual(held.compiledIdentifier, source.compiledIdentifier)
    XCTAssertEqual(catalog.published.generation, generation)
    XCTAssertTrue(catalog.published.lists.first === list)
  }

  // MARK: Removal

  /// Catches an in-flight response that brings a removed subscription back. The fetch ignores
  /// cancellation, as the worst transport would.
  func testARemovedSubscriptionIgnoresItsInFlightResponse() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(.park(honorsCancellation: false))

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await fetcher.untilParked()

    XCTAssertTrue(catalog.rows.first?.isChecking == true)

    try await catalog.remove(source.id)

    fetcher.finishParked(with: SubscriptionResponse(status: 200, body: Self.second, etag: "\"e2\""))

    await catalog.whenChecksIdle()

    XCTAssertEqual(catalog.rows.count, 0)
    XCTAssertEqual(catalog.published.lists.count, 0)
    XCTAssertEqual(sourceFiles(directory), [])
    await assertIdentifiers(catalog, [])

    let reopened = await open(directory)

    XCTAssertEqual(reopened.rows.count, 0, "nothing on disk names it")
  }

  func testRemovingTheLastSubscriptionStopsTheTimer() async throws {
    let (catalog, source) = try await subscribed(folder())
    let cancelled = timers.cancelled

    try await catalog.remove(source.id)

    XCTAssertGreaterThan(timers.cancelled, cancelled)
    XCTAssertEqual(timers.scheduled.filter { $0.seconds == Self.day }.count, 0)
  }

  func testAStorageReplacementNeverAddsARemovedSubscriptionBack() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    try await catalog.remove(source.id)

    let storage = ContentBlockingStorage(directory: directory)
    let validated = try ContentBlockingRules.validate(Self.second)
    let replacement = source.accepting(validated, subscription: try XCTUnwrap(source.subscription))

    let applied = try await storage.apply(
      .replace(replacement, data: Self.second, expecting: source.hash))

    XCTAssertEqual(applied, .gone)
    XCTAssertEqual(sourceFiles(directory), [])

    let noted = try await storage.apply(
      .note(source.id, expecting: source.hash, ContentBlockingStorage.Note(checked: 1, failures: 1))
    )

    XCTAssertEqual(noted, .gone)
  }

  func testAStorageReplacementForAnotherVersionWritesNothing() async throws {
    let directory = folder()
    let (_, source) = try await subscribed(directory)
    let before = sourceFiles(directory)

    let validated = try ContentBlockingRules.validate(Self.second)
    let replacement = source.accepting(validated, subscription: try XCTUnwrap(source.subscription))

    let applied = try await ContentBlockingStorage(directory: directory).apply(
      .replace(replacement, data: Self.second, expecting: String(repeating: "0", count: 64)))

    XCTAssertEqual(applied, .superseded)
    XCTAssertEqual(sourceFiles(directory), before)
  }

  // MARK: Interruptions

  private func plantCompiled(_ directory: URL, source: ContentBlockingSource, data: Data)
    async throws
  {
    let store = try XCTUnwrap(
      WKContentRuleListStore(
        url: directory.appending(path: "Compiled", directoryHint: .isDirectory)))

    let validated = try ContentBlockingRules.validate(data)

    _ = try await store.compileContentRuleList(
      forIdentifier: source.compiledIdentifier, encodedContentRuleList: validated.text)
  }

  /// Catches a crash between compile and publication that costs the accepted version, and leaves
  /// the staged file and the compiled copy behind for good.
  func testACrashBetweenCompileAndPublicationLeavesTheAcceptedVersionAndSweepsTheRest() async throws
  {
    let directory = folder()
    let (_, first) = try await subscribed(directory)

    let validated = try ContentBlockingRules.validate(Self.second)
    let staged = first.accepting(validated, subscription: try XCTUnwrap(first.subscription))

    try await plantCompiled(directory, source: staged, data: Self.second)
    try Self.second.write(
      to: directory.appending(path: "Sources").appending(path: staged.sourceFileName))

    XCTAssertEqual(sourceFiles(directory).count, 2)

    let reopened = await open(directory)

    XCTAssertEqual(reopened.rows.map(\.status), [.ready])
    XCTAssertEqual(try entry(reopened).hash, first.hash)
    XCTAssertEqual(try entry(reopened).subscription?.etag, "\"e1\"")
    XCTAssertEqual(reopened.published.lists.map(\.identifier), [first.compiledIdentifier])
    XCTAssertEqual(sourceFiles(directory), [first.sourceFileName])
    await assertIdentifiers(reopened, [first.compiledIdentifier])
  }

  /// Catches a restart after publication and before cleanup that loses the new version, rebuilds
  /// nothing, or leaves the old files and the old compiled copy.
  func testARestartAfterPublicationBeforeCleanupKeepsTheNewVersionAndSweeps() async throws {
    let directory = folder()
    let (_, first) = try await subscribed(directory)

    var next = try XCTUnwrap(first.subscription)

    next.etag = "\"e2\""

    let validated = try ContentBlockingRules.validate(Self.second)
    let second = first.accepting(validated, subscription: next)

    let applied = try await ContentBlockingStorage(directory: directory).apply(
      .replace(second, data: Self.second, expecting: first.hash))

    XCTAssertEqual(applied, .applied)
    XCTAssertEqual(sourceFiles(directory).count, 2, "both versions are on disk before cleanup")

    let reopened = await open(directory)

    XCTAssertEqual(reopened.rows.map(\.status), [.ready])
    XCTAssertEqual(try entry(reopened).hash, second.hash)
    XCTAssertEqual(reopened.published.lists.map(\.identifier), [second.compiledIdentifier])
    XCTAssertEqual(sourceFiles(directory), [second.sourceFileName])
    await assertIdentifiers(reopened, [second.compiledIdentifier], "the missing copy was rebuilt")
  }

  /// Catches a missing or incompatible compiled copy that fails the subscription instead of
  /// rebuilding it from the accepted source.
  func testAMissingOrIncompatibleCompiledCopyIsRebuiltFromTheAcceptedSource() async throws {
    let directory = folder()
    let (_, source) = try await subscribed(directory)

    try FileManager.default.removeItem(at: directory.appending(path: "Compiled"))

    let old = ContentBlockingSource(
      id: source.id, name: source.name, hash: String(repeating: "f", count: 64), byteCount: 10,
      ruleCount: 1, added: 0)

    var oldFormat = old.compiledIdentifier

    oldFormat.removeLast()
    oldFormat.append("0")

    let store = try XCTUnwrap(
      WKContentRuleListStore(
        url: directory.appending(path: "Compiled", directoryHint: .isDirectory)))

    _ = try await store.compileContentRuleList(
      forIdentifier: oldFormat,
      encodedContentRuleList: try ContentBlockingRules.validate(Self.first).text)

    let reopened = await open(directory)

    XCTAssertEqual(reopened.rows.map(\.status), [.ready])
    await assertIdentifiers(reopened, [source.compiledIdentifier])
  }

  /// Catches a launch that deletes a file or compiled copy an entry this build cannot read may
  /// own.
  func testAnEntryThisBuildCannotReadKeepsItsFilesAndSurvivesAnUpdate() async throws {
    let directory = folder()
    let (_, source) = try await subscribed(directory)

    let unknown = #"{"kind":"future","id":"abc","detail":[1,2,3]}"#
    let file = directory.appending(path: "catalog.json")
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)

    try Data(text.replacingOccurrences(of: #""entries":["#, with: #""entries":[\#(unknown),"#).utf8)
      .write(to: file)

    let stray = directory.appending(path: "Sources").appending(path: "future-file.json")

    try Data("{}".utf8).write(to: stray)

    let reopened = await open(directory)

    XCTAssertEqual(reopened.unreadableCount, 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path), "the unread entry may own it")

    fetcher.script(answer(Self.second, etag: "\"e2\""))

    await runDailyCheck(reopened)

    XCTAssertEqual(try entry(reopened).subscription?.etag, "\"e2\"")
    XCTAssertTrue(
      String(decoding: try Data(contentsOf: file), as: UTF8.self).contains(unknown),
      "the unread entry is written back as it was")
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: directory.appending(path: "Sources").appending(path: source.sourceFileName).path),
      "the replaced version of a known subscription is swept")
  }

  // MARK: Bounds and cleanup

  /// Catches a folder that grows past the total through staged or orphaned versions. A stray file
  /// counts. An update that does not fit fails and keeps the accepted version. The next launch
  /// sweeps the stray file, and the update then fits.
  func testOrphanedBytesCountTowardTheTotalAndALaunchSweepsThem() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    let stray = directory.appending(path: "Sources").appending(path: "stray.json")
    let room = ContentBlockingBounds.maxTotalBytes - source.byteCount - 20

    try Data(repeating: 0x20, count: room).write(to: stray)

    fetcher.script(answer(Self.second, etag: "\"e2\""))

    await runDailyCheck(catalog)

    let held = try entry(catalog)

    XCTAssertEqual(held.hash, source.hash, "the update did not fit")
    XCTAssertNotNil(held.subscription?.error)
    await assertIdentifiers(catalog, [source.compiledIdentifier])

    let reopened = await open(directory)

    XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))

    fetcher.script(answer(Self.second, etag: "\"e2\""))

    clock.advance(by: 3601)
    timers.fire(seconds: 3600)
    await reopened.whenChecksIdle()

    XCTAssertNotEqual(try entry(reopened).hash, source.hash, "with the room back, it fits")
  }

  /// Catches a temp file a killed write left behind that eats the room for good. It sits in the
  /// source folder, counts toward the total, and nothing reaps it. A launch removes it, so a
  /// subscription then fits. With an entry this build cannot read, a temp file of an unknown name
  /// stays.
  func testATempFileAKilledWriteLeftIsSweptAndNeverEatsTheRoom() async throws {
    let directory = folder()
    let sources = directory.appending(path: "Sources", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)

    let stray = sources.appending(path: "\(UUID().uuidString.lowercased()).json.tmp-4242")

    try Data(repeating: 0x20, count: ContentBlockingBounds.maxTotalBytes - 10).write(to: stray)

    let catalog = await open(directory)

    XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path), "the launch swept it")

    fetcher.script(answer(Self.first, etag: "\"e1\""))

    let source = try await catalog.subscribe(Self.address)

    XCTAssertEqual(catalog.rows.map(\.id), [source.id], "the room was not eaten")

    let foreign = sources.appending(path: "future-file.json.tmp-1")

    try Data("{}".utf8).write(to: foreign)

    let unknown = #"{"kind":"future","id":"abc"}"#
    let file = directory.appending(path: "catalog.json")
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)

    try Data(text.replacingOccurrences(of: #""entries":["#, with: #""entries":[\#(unknown),"#).utf8)
      .write(to: file)

    _ = await open(directory)

    XCTAssertTrue(
      FileManager.default.fileExists(atPath: foreign.path), "the unread entry may own it")
  }

  /// Catches cleanup that removes the compiled list of a generation a page still holds, and one
  /// that never removes it once the page lets go.
  func testCleanupKeepsAGenerationAPageStillUsesAndRemovesItAfter() async throws {
    let (catalog, first) = try await subscribed(folder())

    var held: WKContentRuleList? = catalog.published.lists.first

    fetcher.script(answer(Self.second, etag: "\"e2\""))

    await runDailyCheck(catalog)
    await catalog.cleanUp()

    let current = try entry(catalog).compiledIdentifier

    await assertIdentifiers(
      catalog, [first.compiledIdentifier, current].sorted(),
      "the page's generation stays")
    XCTAssertEqual(held?.identifier, first.compiledIdentifier)

    held = nil

    await catalog.cleanUp()

    await assertIdentifiers(catalog, [current])
  }

  // MARK: Schedule

  /// Catches a launch that skips a check that is due, and one that checks before it is due.
  func testALaunchChecksADueSubscriptionOnceAndArmsATimerForAnUndueOne() async throws {
    let directory = folder()
    let (_, source) = try await subscribed(directory)

    let early = await open(directory)

    XCTAssertEqual(fetcher.requests.count, 1)
    XCTAssertEqual(timers.scheduled.last?.seconds, Self.day)
    XCTAssertEqual(early.rows.map(\.status), [.ready])

    clock.advance(by: Self.day + 10)
    fetcher.script(answer(Self.second, etag: "\"e2\""))

    let late = await open(directory)

    XCTAssertEqual(fetcher.requests.count, 2, "due after launch, checked once")
    XCTAssertNotEqual(try entry(late).hash, source.hash)
  }

  func testAWakeChecksOnlyWhenTheCheckIsDue() async throws {
    let (catalog, _) = try await subscribed(folder())
    let wake = try XCTUnwrap(timers.wake)

    wake()
    await catalog.whenChecksIdle()

    XCTAssertEqual(fetcher.requests.count, 1, "not due, so nothing is fetched")

    clock.advance(by: Self.day + 1)
    fetcher.script(answer(Self.first, etag: "\"e1\""))

    wake()
    await catalog.whenChecksIdle()

    XCTAssertEqual(fetcher.requests.count, 2)
  }

  /// Catches checks that overlap. Two subscriptions are due. The second waits for the first.
  func testChecksRunOneAtATime() async throws {
    let directory = folder()

    fetcher.script(answer(Self.first, etag: "\"a\""), answer(Self.second, etag: "\"b\""))

    let catalog = await open(directory)

    try await catalog.subscribe("https://one.example/a.json")
    try await catalog.subscribe("https://two.example/b.json")

    clock.advance(by: Self.day + 1)
    fetcher.script(.park(honorsCancellation: true), answer(Self.first, etag: "\"a\""))

    timers.fire(seconds: Self.day)

    await fetcher.untilParked()

    XCTAssertEqual(fetcher.requests.count, 3, "the second subscription waits")
    XCTAssertEqual(catalog.rows.map(\.isChecking), [true, false])

    fetcher.finishParked(with: SubscriptionResponse(status: 304, etag: "\"a\""))

    await catalog.whenChecksIdle()

    XCTAssertEqual(fetcher.requests.count, 4)
  }

  func testNoSubscriptionArmsNoTimerAndASavedFarFutureTimeIsClamped() async throws {
    let directory = folder()
    let empty = await open(directory)

    XCTAssertEqual(empty.rows.count, 0)
    XCTAssertTrue(timers.scheduled.isEmpty)

    let (_, source) = try await subscribed(directory)
    var far = try XCTUnwrap(source.subscription)

    far.retry = 4_000_000_000

    let stored = ContentBlockingCatalogDocument(
      items: [
        .source(
          ContentBlockingSource(
            id: source.id, name: source.name, hash: source.hash, byteCount: source.byteCount,
            ruleCount: source.ruleCount, added: source.added, subscription: far))
      ])

    try stored.encoded().write(to: directory.appending(path: "catalog.json"))

    timers.scheduled.removeAll()

    _ = await open(directory)

    XCTAssertEqual(timers.scheduled.last?.seconds, 7 * Self.day)
  }

  /// Catches a clock that was far ahead when a check recorded its time. After the clock is set
  /// right, a wake must not leave the subscription waiting for a time that is a year away.
  func testAClockMovedBackNeverParksASubscriptionPastSevenDays() async throws {
    let (catalog, _) = try await subscribed(folder())

    fetcher.script(answer(Self.first, etag: "\"e1\""))

    clock.advance(by: 400 * Self.day)
    timers.fire(seconds: Self.day)
    await catalog.whenChecksIdle()

    clock.advance(by: -399 * Self.day)

    let wake = try XCTUnwrap(timers.wake)

    wake()
    await catalog.whenChecksIdle()

    XCTAssertEqual(timers.scheduled.last?.seconds, 7 * Self.day)
    XCTAssertEqual(
      try entry(catalog).subscription?.retry, Int(clock.now.timeIntervalSince1970) + 7 * 86400,
      "the manager shows the clamped time")
  }

  // MARK: Deadline

  /// Catches a fetch that waits on a stalled transport with no end. The injected deadline fires,
  /// the fetch ends, and the rules stay.
  func testAStalledFetchEndsAtTheInjectedDeadlineAndKeepsTheRules() async throws {
    let (catalog, source) = try await subscribed(folder())

    fetcher.script(.park(honorsCancellation: true))

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await fetcher.untilParked()

    XCTAssertTrue(timers.scheduled.contains { $0.seconds == 120 }, "the deadline is scheduled")

    timers.fire(seconds: 120)

    await catalog.whenChecksIdle()

    let held = try entry(catalog)

    XCTAssertEqual(held.subscription?.error, "The server did not finish in time.")
    XCTAssertEqual(held.hash, source.hash)
    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
  }

  /// Catches the same stall through the live fetcher, so the deadline reaches a real connection.
  func testAStalledServerEndsAtTheInjectedDeadlineThroughTheLiveFetcher() async throws {
    let stall = FixtureServer.Hold()
    let arrived = expectation(description: "the server holds the request")

    let body = Self.first

    let server = try await FixtureServer.start { _ in
      arrived.fulfill()

      return FixtureServer.Response(status: 200, body: body, stall: stall)
    }

    defer {
      stall.abort()
      server.stop()
    }

    let catalog = await open(
      folder(), fetcher: URLSessionContentFetcher(policy: .httpsOrLoopbackHTTP),
      policy: .httpsOrLoopbackHTTP)

    let adding = Task { @MainActor () -> String in
      do {
        try await catalog.subscribe(server.url("/list.json").absoluteString)

        return "added"
      } catch {
        return ContentBlockingError(error).errorDescription ?? ""
      }
    }

    await fulfillment(of: [arrived], timeout: 10)

    timers.fire(seconds: 120)

    let outcome = await adding.value

    XCTAssertEqual(outcome, "The list could not be fetched: The server did not finish in time.")
    XCTAssertEqual(catalog.rows.count, 0)
  }

  // MARK: Manager text

  func testTheManagerNamesAReadySubscriptionByWhatItIsDoing() async throws {
    let (catalog, _) = try await subscribed(folder())

    XCTAssertEqual(ContentBlockingWindowController.statusText(for: catalog.rows[0]), "Ready")

    fetcher.script(.fail(.failed("offline")))

    await runDailyCheck(catalog)

    XCTAssertEqual(
      ContentBlockingWindowController.statusText(for: catalog.rows[0]), "Ready, update failed")

    let detail = ContentBlockingWindowController.detailText(for: catalog.rows[0])

    XCTAssertTrue(detail.contains("Address: \(Self.address)"))
    XCTAssertTrue(detail.contains("Current error: offline"))
    XCTAssertTrue(detail.contains("Next check:"))

    let checking = ContentBlockingCatalog.Row(
      source: catalog.rows[0].source, status: .ready, isBuiltIn: false, isChecking: true)

    XCTAssertEqual(ContentBlockingWindowController.statusText(for: checking), "Ready, checking")
  }
}
