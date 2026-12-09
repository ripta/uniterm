import AppKit
import BrowserModel
import EasyListConversion
import Foundation
import ListWire
import Synchronization
import WebKit
import XCTest

@testable import BrowserApplet

/// A converter a test drives. It converts with the library, which is what the helper runs, so the
/// rules are the real ones. A test can make the next call fail, or hold it until the test lets it go.
final class LibraryConverter: ContentBlockingConverting, @unchecked Sendable {
  private struct State {
    var calls = 0
    var failure: String?
    var hold = false
    var cancellations = 0
    var replacement: Data?
    var held: [CheckedContinuation<Void, Never>] = []
    var arrivals: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  var calls: Int { state.withLock { $0.calls } }

  func failNext(_ message: String) { state.withLock { $0.failure = message } }

  func holdNext() { state.withLock { $0.hold = true } }

  /// How many held calls were cancelled while they waited.
  var cancellations: Int { state.withLock { $0.cancellations } }

  /// Makes the next call answer with `json` as its rules, whatever the text says.
  func returnNext(_ json: Data) { state.withLock { $0.replacement = json } }

  func untilHeld() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = state.withLock { state -> Bool in
        if !state.held.isEmpty { return true }

        state.arrivals.append(continuation)

        return false
      }

      if ready { continuation.resume() }
    }
  }

  func release() {
    let held = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      defer { state.held = [] }

      return state.held
    }

    for continuation in held { continuation.resume() }
  }

  func convert(_ text: Data) async throws(ContentBlockingConversionFailure)
    -> ContentBlockingConverted
  {
    let (failure, hold, replacement) = state.withLock { state -> (String?, Bool, Data?) in
      state.calls += 1
      defer {
        state.failure = nil
        state.hold = false
        state.replacement = nil
      }

      return (state.failure, state.hold, state.replacement)
    }

    if hold {
      await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          let arrivals = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.held.append(continuation)
            defer { state.arrivals = [] }

            return state.arrivals
          }

          for arrival in arrivals { arrival.resume() }

          if Task.isCancelled { release() }
        }
      } onCancel: {
        state.withLock { $0.cancellations += 1 }
        release()
      }

      if Task.isCancelled { throw ContentBlockingConversionFailure(message: "Cancelled.") }
    }

    if let failure { throw ContentBlockingConversionFailure(message: failure) }

    let result = EasyListConverter.convert(
      text: String(decoding: text, as: UTF8.self), options: ConversionOptions())
    let summary = result.report.summary(converter: EasyListConverter.converterVersion)

    guard result.verdict == .accepted else {
      throw ContentBlockingConversionFailure(
        message:
          "An exception in the list cannot be bounded: \(summary.unbounded.first?.examples.first ?? "")",
        summary: summary)
    }

    return ContentBlockingConverted(json: replacement ?? Data(result.output), summary: summary)
  }
}

/// EasyList-style text through the catalog: import, subscription, update, and every way a
/// conversion can stop short. Time is a box the test moves. The converter and the fetcher are
/// scripted, and no test starts a helper.
@MainActor
final class BrowserCatalogConversionTests: XCTestCase {
  private static let address = "https://lists.example/ads.txt"
  private static let text = Data("[Adblock Plus 2.0]\n! first\n||ads.example^\n##.ad\n".utf8)
  private static let sameRules = Data(
    "[Adblock Plus 2.0]\n! first\n! a comment that changes nothing\n||ads.example^\n##.ad\n".utf8)
  private static let other = Data("[Adblock Plus 2.0]\n! other\n||other.example^\n".utf8)
  private static let rejected = Data(
    "[Adblock Plus 2.0]\n||ads.example^\n@@||ads.example/x^$somethingnew\n".utf8)

  private static let day: TimeInterval = 24 * 3600

  private let clock = BrowserSubscriptionTests.Clock()
  private let timers = BrowserSubscriptionTests.Timers()
  private let fetcher = ScriptedFetcher()
  private let converter = LibraryConverter()

  private func open(
    _ directory: URL, converter: (any ContentBlockingConverting)? = nil, withConverter: Bool = true
  ) async -> ContentBlockingCatalog {
    let clock = self.clock

    let catalog = ContentBlockingCatalog(
      directory: directory, now: { clock.now }, fetcher: fetcher,
      converter: withConverter ? (converter ?? self.converter) : nil,
      scheduler: timers.scheduler, subscribeToWake: timers.subscribeToWake, fetchDeadline: 120)

    catalog.start()

    await withCheckedContinuation { continuation in
      catalog.whenSettled { _ in continuation.resume() }
    }

    await catalog.whenChecksIdle()
    await catalog.whenReconverted()

    return catalog
  }

  private func answer(_ body: Data, etag: String? = "\"e1\"") -> ScriptedFetcher.Step {
    .answer(SubscriptionResponse(status: 200, body: body, etag: etag))
  }

  private func subscribed(
    _ directory: URL, body: Data = BrowserCatalogConversionTests.text
  ) async throws -> (catalog: ContentBlockingCatalog, source: ContentBlockingSource) {
    fetcher.script(answer(body))

    let catalog = await open(directory)
    let source = try await catalog.subscribe(Self.address)

    return (catalog, source)
  }

  private func runDailyCheck(_ catalog: ContentBlockingCatalog) async {
    clock.advance(by: Self.day + 1)

    timers.fire(seconds: Self.day)

    await catalog.whenChecksIdle()
  }

  private func files(_ directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(
      atPath: directory.appending(path: "Sources").path)) ?? []).sorted()
  }

  private func identifiers(_ catalog: ContentBlockingCatalog) async -> [String] {
    ((await catalog.store.availableIdentifiers()) ?? []).sorted()
  }

  private func entry(_ catalog: ContentBlockingCatalog) throws -> ContentBlockingSource {
    try XCTUnwrap(catalog.rows.first?.source)
  }

  // MARK: Importing

  /// Catches an import that skips the converter, one that keeps only the rules, and one whose
  /// relaunch needs the converter again.
  func testAnImportConvertsKeepsTheTextAndTheReportAndSurvivesARelaunchWithNoConverter()
    async throws
  {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")

    XCTAssertEqual(catalog.rows.map(\.status), [.ready])
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(source.conversion?.textHash, ContentBlockingRules.hexDigest(of: Self.text))
    XCTAssertEqual(source.conversion?.converter, Int(ListProtocol.converterVersion))
    XCTAssertEqual(converter.calls, 1)
    XCTAssertEqual(files(directory).filter { $0.hasSuffix(".txt") }.count, 1)
    XCTAssertEqual(files(directory).filter { $0.hasSuffix(".report") }.count, 1)

    let again = await open(directory, withConverter: false)
    let reread = try entry(again)

    XCTAssertEqual(again.rows.map(\.status), [.ready])
    XCTAssertEqual(again.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(converter.calls, 1, "a relaunch converts nothing")

    let summary = await again.report(for: reread)

    XCTAssertEqual(summary?.filtersRead, 2)
    XCTAssertEqual(summary?.converter, EasyListConverter.converterVersion)
  }

  /// Catches a compiled copy that is lost and cannot come back from the stored rules.
  func testALostCompiledCopyIsRebuiltFromTheStoredRulesWithNoConverter() async throws {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")

    try? await catalog.store.removeContentRuleList(forIdentifier: source.compiledIdentifier)

    let again = await open(directory, withConverter: false)

    XCTAssertEqual(again.rows.map(\.status), [.ready])
    XCTAssertEqual(converter.calls, 1)
    let found = await identifiers(again)
    XCTAssertEqual(found, [source.compiledIdentifier])
  }

  /// Catches a server's error page, or a binary file, that reaches the converter.
  func testAWebPageAndABinaryFileAreRefusedBeforeTheConverterSeesThem() async throws {
    let catalog = await open(folder())

    for body in [
      Data("<!DOCTYPE html><html><body>Not Found</body></html>".utf8),
      Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0x0D]),
    ] {
      do {
        try await catalog.importList(body, name: "bad")
        XCTFail("a web page or a binary file was admitted")
      } catch {
        guard case .notAFilterList = error else { return XCTFail("\(error)") }
      }
    }

    XCTAssertEqual(converter.calls, 0)
    XCTAssertTrue(catalog.rows.isEmpty)
  }

  /// Catches a failed import that leaves a row, a file, or a compiled copy, and one that does not
  /// name the filter that stopped it.
  func testAFailedFirstImportAddsNothingAndNamesTheFilter() async throws {
    let directory = folder()
    let catalog = await open(directory)

    do {
      try await catalog.importList(Self.rejected, name: "bad")
      XCTFail("a list with an unbounded exception was admitted")
    } catch {
      XCTAssertTrue(
        error.errorDescription?.contains("@@||ads.example/x^$somethingnew") == true,
        "\(error.errorDescription ?? "")")
    }

    converter.failNext("The converter stopped.")

    do {
      try await catalog.importList(Self.text, name: "bad")
      XCTFail("a failed conversion was admitted")
    } catch {
      XCTAssertEqual(error, .conversionFailed("The converter stopped."))
    }

    XCTAssertTrue(catalog.rows.isEmpty)
    XCTAssertTrue(files(directory).isEmpty)
    let found = await identifiers(catalog)
    XCTAssertEqual(found, [])
  }

  func testACatalogWithNoConverterRefusesFilterText() async throws {
    let catalog = await open(folder(), withConverter: false)

    do {
      try await catalog.importList(Self.text, name: "mine")
      XCTFail("filter text was admitted with no converter")
    } catch {
      XCTAssertEqual(error, .convertersUnavailable)
    }
  }

  /// Catches one source's text that changes another source's rules, or two sources that share a
  /// file.
  func testSourcesStayIndependent() async throws {
    let directory = folder()
    let catalog = await open(directory)
    let first = try await catalog.importList(Self.text, name: "one")
    let second = try await catalog.importList(Self.other, name: "two")

    XCTAssertNotEqual(first.compiledIdentifier, second.compiledIdentifier)
    XCTAssertEqual(files(directory).count, 6)

    try await catalog.remove(first.id)

    XCTAssertEqual(files(directory).count, 3)
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [second.compiledIdentifier])
  }

  // MARK: Subscribing

  func testATextSubscriptionConvertsPublishesAndSurvivesARelaunchWithNoConverterOrFetch()
    async throws
  {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    XCTAssertEqual(catalog.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertNotNil(source.conversion)

    let again = await open(directory, withConverter: false)

    XCTAssertEqual(again.rows.map(\.status), [.ready])
    XCTAssertEqual(again.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(fetcher.requests.count, 1)
    XCTAssertEqual(converter.calls, 1)
  }

  func testAFailedFirstSubscriptionAddsNothing() async throws {
    let directory = folder()
    let catalog = await open(directory)

    fetcher.script(answer(Self.rejected))

    do {
      try await catalog.subscribe(Self.address)
      XCTFail("a rejected list was subscribed")
    } catch {
      XCTAssertTrue(error.errorDescription?.contains("somethingnew") == true)
    }

    fetcher.script(answer(Data("<html>Not Found</html>".utf8)))

    do {
      try await catalog.subscribe(Self.address)
      XCTFail("a web page was subscribed")
    } catch {
      guard case .notAFilterList = error else { return XCTFail("\(error)") }
    }

    fetcher.script(answer(Data("just some text\nwith no header\n".utf8)))

    do {
      try await catalog.subscribe(Self.address)
      XCTFail("text with no sign of a filter list was subscribed")
    } catch {
      guard case .notAFilterList = error else { return XCTFail("\(error)") }
    }

    XCTAssertTrue(catalog.rows.isEmpty)
    XCTAssertTrue(files(directory).isEmpty)
    let found = await identifiers(catalog)
    XCTAssertEqual(found, [])
  }

  /// Catches an update that a failed conversion lets replace the accepted rules, or one that loses
  /// the validators, the report, or the backoff.
  func testARejectedUpdateKeepsTheRulesTheValidatorsAndTheReportAndBacksOff() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)
    let before = files(directory)

    fetcher.script(answer(Self.rejected, etag: "\"e2\""))

    await runDailyCheck(catalog)

    let after = try entry(catalog)

    XCTAssertEqual(after.hash, source.hash)
    XCTAssertEqual(after.subscription?.etag, "\"e1\"")
    XCTAssertEqual(after.subscription?.failures, 1)
    XCTAssertEqual(after.conversion?.textHash, source.conversion?.textHash)
    XCTAssertNotNil(after.conversion?.problem)
    XCTAssertEqual(catalog.rows.first?.status, .ready)
    XCTAssertEqual(catalog.rows.first?.conversionProblem, after.conversion?.problem)
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(files(directory), before)
    let kept = await catalog.report(for: after)

    XCTAssertNotNil(kept)

    let again = await open(directory, withConverter: false)

    XCTAssertNotNil(try entry(again).conversion?.problem, "the problem survives a relaunch")
  }

  /// Catches an update whose rules did not change but that compiles again, or one that keeps the
  /// old text.
  func testTheSameRulesFromNewTextCompileNothingAndReplaceTheTextAndTheReport() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)
    let list = catalog.published.lists.first
    let generation = catalog.published.generation

    fetcher.script(answer(Self.sameRules, etag: "\"e2\""))

    await runDailyCheck(catalog)

    let after = try entry(catalog)

    XCTAssertEqual(after.hash, source.hash)
    XCTAssertEqual(after.conversion?.textHash, ContentBlockingRules.hexDigest(of: Self.sameRules))
    XCTAssertEqual(after.subscription?.etag, "\"e2\"")
    XCTAssertTrue(catalog.published.lists.first === list)
    XCTAssertEqual(catalog.published.generation, generation)
    let found = await identifiers(catalog)
    XCTAssertEqual(found, [source.compiledIdentifier])
    XCTAssertEqual(files(directory).filter { $0.hasSuffix(".txt") }, [after.textFileName])
  }

  func testNewRulesFromNewTextReplaceTheAcceptedOnesAndTheOldFilesGo() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(answer(Self.other, etag: "\"e2\""))

    await runDailyCheck(catalog)

    let after = try entry(catalog)

    XCTAssertNotEqual(after.hash, source.hash)
    XCTAssertEqual(catalog.published.lists.map(\.identifier), [after.compiledIdentifier])
    XCTAssertEqual(Set(files(directory)), Set(after.fileNames))
    XCTAssertNil(after.conversion?.problem)
  }

  func testTheSameTextConfirmsTheAcceptedVersionAndClearsAProblem() async throws {
    let directory = folder()
    let (catalog, _) = try await subscribed(directory)

    fetcher.script(answer(Self.rejected, etag: "\"e2\""))

    await runDailyCheck(catalog)

    XCTAssertNotNil(try entry(catalog).conversion?.problem)

    let calls = converter.calls

    fetcher.script(answer(Self.text))

    clock.advance(by: 3 * 3600)

    let retry = try XCTUnwrap(timers.scheduled.popLast())

    retry.action()

    await catalog.whenChecksIdle()

    XCTAssertNil(try entry(catalog).conversion?.problem)
    XCTAssertEqual(converter.calls, calls, "the accepted text is not converted again")
  }

  /// Catches an update that arrives for a source the user removed meanwhile.
  func testARemovedSourceIgnoresItsInFlightConversion() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(answer(Self.other, etag: "\"e2\""))
    converter.holdNext()

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await converter.untilHeld()

    try await catalog.remove(source.id)

    converter.release()

    await catalog.whenChecksIdle()

    XCTAssertTrue(catalog.rows.isEmpty)
    XCTAssertTrue(files(directory).isEmpty)
    let found = await identifiers(catalog)
    XCTAssertEqual(found, [])
  }

  /// Catches a removal that leaves a conversion running. Only the fetch was cancelled, so the
  /// converter went on with text nobody wants.
  func testRemovingASourceCancelsItsInFlightUpdateConversion() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(answer(Self.other, etag: "\"e2\""))
    converter.holdNext()

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await converter.untilHeld()

    try await catalog.remove(source.id)

    XCTAssertEqual(converter.cancellations, 1)

    converter.release()

    await catalog.whenChecksIdle()
  }

  /// Catches a second check of a source that overwrites the handle of the first. It returned at
  /// the guard and cleared the entry, so the first ran untracked and a removal cancelled nothing.
  func testASecondCheckOfASourceLeavesTheFirstTrackedForARemoval() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(answer(Self.other, etag: "\"e2\""))
    converter.holdNext()

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await converter.untilHeld()
    await catalog.check(source.id)

    try await catalog.remove(source.id)

    XCTAssertEqual(converter.cancellations, 1)

    converter.release()

    await catalog.whenChecksIdle()
  }

  /// Catches a reconversion that starts while a check of the same source runs. It has to wait, so
  /// one operation holds the source at a time and a removal reaches whichever runs.
  func testAReconversionWaitsForTheCheckOfItsSource() async throws {
    let directory = folder()
    let (catalog, source) = try await subscribed(directory)

    fetcher.script(answer(Self.other, etag: "\"e2\""))
    converter.holdNext()

    clock.advance(by: Self.day + 1)
    timers.fire(seconds: Self.day)

    await converter.untilHeld()

    let calls = converter.calls
    let waiting = Task { @MainActor in await catalog.reconvert(source.id) }

    await Task.yield()

    XCTAssertEqual(converter.calls, calls, "the reconversion ran beside the check")

    try await catalog.remove(source.id)

    XCTAssertEqual(converter.cancellations, 1)

    converter.release()

    await waiting.value
    await catalog.whenChecksIdle()

    XCTAssertEqual(converter.calls, calls, "the reconversion ran after the removal")
  }

  /// Catches the same for the pass that converts again after a converter revision.
  func testRemovingASourceCancelsItsInFlightReconversion() async throws {
    let directory = folder()
    let first = await open(directory)
    let source = try await first.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)

    converter.holdNext()

    let catalog = ContentBlockingCatalog(
      directory: directory, now: { [clock] in clock.now }, fetcher: fetcher, converter: converter,
      scheduler: timers.scheduler, subscribeToWake: timers.subscribeToWake, fetchDeadline: 120)

    catalog.start()

    await converter.untilHeld()

    try await catalog.remove(source.id)

    XCTAssertEqual(converter.cancellations, 1)

    converter.release()

    await catalog.whenReconverted()

    XCTAssertTrue(catalog.rows.isEmpty)
    XCTAssertTrue(files(directory).isEmpty)
  }

  // MARK: Manager

  /// Catches a status that cuts the longest word it shows, and a detail that hides what the
  /// conversion left out or why an update did not take.
  func testTheManagerSaysWhatWasLeftOutAndWhyAnUpdateDidNotTake() async throws {
    let directory = folder()
    let (catalog, _) = try await subscribed(directory)

    let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    for text in ContentBlockingWindowController.statusTexts {
      XCTAssertGreaterThanOrEqual(
        ContentBlockingWindowController.statusColumnWidth,
        NSAttributedString(string: text, attributes: [.font: font]).size().width, text)
    }

    fetcher.script(answer(Self.rejected, etag: "\"e2\""))

    await runDailyCheck(catalog)

    let row = try XCTUnwrap(catalog.rows.first)
    let summary = await catalog.report(for: row.source)

    XCTAssertEqual(
      ContentBlockingWindowController.statusText(for: row), "Ready, conversion failed")

    let detail = ContentBlockingWindowController.detailText(for: row, summary: summary)

    XCTAssertTrue(detail.contains("The last text was not taken."), detail)
    XCTAssertTrue(detail.contains("The earlier rules stay in force."), detail)
    XCTAssertTrue(detail.contains("Address: \(Self.address)"), detail)
    XCTAssertTrue(detail.contains("Converted by converter"), detail)
  }

  func testTheImportNoteCountsWhatTheConversionLeftOut() async throws {
    let catalog = await open(folder())
    let text = Data("[Adblock Plus 2.0]\n||ads.example^\n/re+/\nexample.com#?#.a:has(b)\n".utf8)
    let source = try await catalog.importList(text, name: "mine")
    let summary = await catalog.report(for: source)

    XCTAssertEqual(
      ContentBlockingWindowController.importedNote(for: source, summary: summary),
      "Imported mine with 1 rule. 2 filters were left out.")
  }

  // MARK: Converter revisions

  private func plantOlderConverter(_ directory: URL) throws {
    let file = directory.appending(path: "catalog.json")
    let text = try String(contentsOf: file, encoding: .utf8)

    XCTAssertTrue(text.contains("\"converter\":\(ListProtocol.converterVersion)"))

    try text.replacingOccurrences(
      of: "\"converter\":\(ListProtocol.converterVersion)", with: "\"converter\":1"
    ).write(to: file, atomically: true, encoding: .utf8)
  }

  /// Catches a converter revision that never reaches a saved list, or one that converts at every
  /// launch.
  func testAConverterRevisionConvertsASavedListOnceAndKeepsItsRulesWhenNothingChanged()
    async throws
  {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)

    let again = await open(directory)
    let after = try entry(again)

    XCTAssertEqual(converter.calls, 2)
    XCTAssertEqual(after.conversion?.converter, Int(ListProtocol.converterVersion))
    XCTAssertEqual(after.hash, source.hash)
    XCTAssertEqual(again.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(Set(files(directory)), Set(after.fileNames))

    let third = await open(directory)

    XCTAssertEqual(converter.calls, 2, "a list at the current revision is not converted again")
    XCTAssertEqual(third.rows.map(\.status), [.ready])
  }

  func testAFailedReconversionKeepsTheRulesAndRetriesOnlyAfterADay() async throws {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)

    converter.failNext("The converter stopped.")

    let again = await open(directory)
    let after = try entry(again)

    XCTAssertEqual(after.hash, source.hash)
    XCTAssertEqual(after.conversion?.converter, 1)
    XCTAssertEqual(
      after.conversion?.problem, "The list could not be converted: The converter stopped.")
    XCTAssertEqual(again.published.lists.map(\.identifier), [source.compiledIdentifier])
    XCTAssertEqual(converter.calls, 2)

    _ = await open(directory)

    XCTAssertEqual(converter.calls, 2, "the next launch within a day does not try again")

    clock.advance(by: Self.day + 1)

    let later = await open(directory)

    XCTAssertEqual(converter.calls, 3)
    XCTAssertNil(try entry(later).conversion?.problem)
    XCTAssertEqual(try entry(later).conversion?.converter, Int(ListProtocol.converterVersion))
  }

  /// Catches a 304 that wipes the problem of a failed reconversion. The rules still come from the
  /// older converter, so the row has to keep saying so and the next launch has to try again.
  func testAnUnchangedAnswerKeepsTheProblemOfAFailedReconversion() async throws {
    let directory = folder()
    let (first, _) = try await subscribed(directory)

    XCTAssertNil(try entry(first).conversion?.problem)

    try plantOlderConverter(directory)

    converter.failNext("The converter stopped.")

    let again = await open(directory)
    let failed = try XCTUnwrap(try entry(again).conversion)

    XCTAssertEqual(failed.converter, 1)
    XCTAssertNotNil(failed.problem)

    fetcher.script(.answer(SubscriptionResponse(status: 304)))

    await runDailyCheck(again)

    let held = try XCTUnwrap(try entry(again).conversion)

    XCTAssertEqual(held.converter, 1)
    XCTAssertEqual(held.problem, failed.problem)
    XCTAssertEqual(held.attempted, failed.attempted)
    XCTAssertEqual(
      ContentBlockingWindowController.statusText(for: try XCTUnwrap(again.rows.first)),
      "Ready, conversion failed")
  }

  /// Catches a converter revision that is reconverted again and again. The attempt has to reach
  /// the disk before the converter runs, since a helper that kills the app leaves nothing else.
  func testTheAttemptIsOnDiskBeforeTheConverterReturns() async throws {
    let directory = folder()
    let first = await open(directory)

    _ = try await first.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)
    clock.advance(by: 100)
    converter.holdNext()

    let catalog = ContentBlockingCatalog(
      directory: directory, now: { [clock] in clock.now }, fetcher: fetcher, converter: converter,
      scheduler: timers.scheduler, subscribeToWake: timers.subscribeToWake, fetchDeadline: 120)

    catalog.start()

    await converter.untilHeld()

    let held = try String(contentsOf: directory.appending(path: "catalog.json"), encoding: .utf8)

    XCTAssertTrue(held.contains("\"attempted\":\(Int(clock.now.timeIntervalSince1970))"), held)
    XCTAssertFalse(held.contains("\"problem\":null"), "the attempt left no mark")

    converter.release()

    await catalog.whenReconverted()

    XCTAssertNil(try entry(catalog).conversion?.problem)
  }

  /// Catches a state a crash leaves behind: an older converter, an attempt made now, and no other
  /// word. The next launch must wait out the day.
  func testALaunchAfterACrashedAttemptWaitsOutTheDay() async throws {
    let directory = folder()
    let first = await open(directory)

    _ = try await first.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)

    let file = directory.appending(path: "catalog.json")

    try String(contentsOf: file, encoding: .utf8).replacingOccurrences(
      of: "\"problem\":null", with: "\"problem\":\"The conversion did not finish.\""
    ).write(to: file, atomically: true, encoding: .utf8)

    _ = await open(directory)

    XCTAssertEqual(converter.calls, 1, "the crashed attempt was tried again at once")

    clock.advance(by: Self.day + 1)

    _ = await open(directory)

    XCTAssertEqual(converter.calls, 2)
  }

  /// Catches a reconversion whose rules WebKit refuses to compile. The import has no subscription,
  /// so the problem was lost and the helper ran at every launch.
  func testAReconversionThatFailsToCompileIsNotTriedAgainWithinTheDay() async throws {
    let directory = folder()
    let first = await open(directory)
    let source = try await first.importList(Self.text, name: "mine")

    try plantOlderConverter(directory)

    converter.returnNext(
      Data(##"[{"trigger":{"url-filter":"(a|b)"},"action":{"type":"block"}}]"##.utf8))

    let again = await open(directory)
    let after = try entry(again)

    XCTAssertNotNil(after.conversion?.problem)
    XCTAssertEqual(after.hash, source.hash)
    XCTAssertEqual(converter.calls, 2)

    _ = await open(directory)

    XCTAssertEqual(converter.calls, 2, "the next launch within a day ran the converter again")
  }

  /// Catches a converter that is replaced by an older one. A newer revision's output stays.
  func testAListMadeByANewerConverterIsKeptAsItIs() async throws {
    let directory = folder()
    let first = await open(directory)

    _ = try await first.importList(Self.text, name: "mine")

    let file = directory.appending(path: "catalog.json")

    try String(contentsOf: file, encoding: .utf8).replacingOccurrences(
      of: "\"converter\":\(ListProtocol.converterVersion)",
      with: "\"converter\":\(Int(ListProtocol.converterVersion) + 1)"
    ).write(to: file, atomically: true, encoding: .utf8)

    _ = await open(directory)

    XCTAssertEqual(converter.calls, 1, "a newer converter's list was converted again")
  }

  // MARK: Storage

  /// Catches an entry with a field outside its bound that the build reads anyway.
  func testAnEntryWithAnOutOfBoundConversionFieldIsKeptUnreadAndUnchanged() async throws {
    let directory = folder()
    let catalog = await open(directory)

    try await catalog.importList(Self.text, name: "mine")

    let file = directory.appending(path: "catalog.json")
    let text = try String(contentsOf: file, encoding: .utf8)

    let planted = text.replacingOccurrences(
      of: "\"textBytes\":\(Self.text.count)", with: "\"textBytes\":0")

    XCTAssertNotEqual(planted, text)

    try planted.write(to: file, atomically: true, encoding: .utf8)

    let again = await open(directory)

    XCTAssertTrue(again.rows.isEmpty)
    XCTAssertEqual(again.unreadableCount, 1)
    XCTAssertEqual(
      try ContentBlockingCatalogDocumentCheck.entryCount(of: file), 1, "the entry stays in the file"
    )
  }

  /// Catches a source whose saved text or report takes no room in the bound on the total. The
  /// report counts at its largest size, since the record does not hold its length.
  func testAnEasyListSourceCountsItsTextItsReportAndItsRulesTowardTheTotal() throws {
    let source = ContentBlockingSource(
      id: UUID(), name: "x", hash: String(repeating: "a", count: 64), byteCount: 1000,
      ruleCount: 3, added: 0,
      conversion: ContentBlockingConversion(
        textHash: String(repeating: "b", count: 64), textBytes: 2000, converter: 3, attempted: 0))

    let document = ContentBlockingCatalogDocument(items: [.source(source)])
    let left = ContentBlockingBounds.maxTotalBytes - 3000 - ListProtocol.maxReportBytes

    XCTAssertNoThrow(try document.checkRoom(adding: left))
    XCTAssertThrowsError(try document.checkRoom(adding: left + 1))
  }

  /// Catches a room check that holds less than the folder does. Every file of an import is named
  /// by its entry, so the folder holds no orphan, and the entry's count has to cover the files.
  func testTheRoomAnEntryHoldsCoversEveryFileItNames() async throws {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")

    let sizes = source.fileNames.reduce(0) { total, name in
      let url = directory.appending(path: "Sources").appending(path: name)

      return total
        + ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }

    XCTAssertGreaterThan(sizes, source.byteCount + (source.conversion?.textBytes ?? 0))
    XCTAssertGreaterThanOrEqual(source.storedBytes, sizes)
  }

  /// Catches text and report files that no entry names and nothing removes.
  func testALaunchSweepsTextAndReportFilesNoEntryNames() async throws {
    let directory = folder()
    let catalog = await open(directory)
    let source = try await catalog.importList(Self.text, name: "mine")
    let stray = directory.appending(path: "Sources")

    try Data("x".utf8).write(
      to: stray.appending(path: "\(source.id.uuidString.lowercased())-ffffffffffffffff.txt"))
    try Data("x".utf8).write(
      to: stray.appending(path: "\(source.id.uuidString.lowercased())-ffffffffffffffff-c1.report"))

    _ = await open(directory)

    XCTAssertEqual(Set(files(directory)), Set(source.fileNames))
  }
}

private enum ContentBlockingCatalogDocumentCheck {
  static func entryCount(of file: URL) throws -> Int {
    guard
      case .document(let document) = ContentBlockingCatalogDocument.parse(
        try Data(contentsOf: file))
    else { return -1 }

    return document.items.count
  }
}
