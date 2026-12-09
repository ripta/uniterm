import XCTest

@testable import BrowserModel

/// The pure rules of a subscription: which addresses it takes, how long it waits after a failure,
/// what a response means, and how its catalog entry reads. Expected values are written out, never
/// derived from the code under test.
final class ContentBlockingSubscriptionTests: XCTestCase {
  private let id = "0f0f0f0f-0f0f-4f0f-8f0f-0f0f0f0f0f0f"
  private let digest = String(repeating: "ab", count: 32)

  private func entry(overriding changes: [String: Any] = [:]) -> [String: Any] {
    var entry: [String: Any] = [
      "added": 1_700_000_000, "bytes": 100, "hash": digest, "id": id,
      "kind": "webkit-json-subscription", "name": "example.com/rules.json", "rules": 3,
      "url": "https://example.com/rules.json", "etag": "\"v1\"", "modified": NSNull(),
      "updated": 1_700_000_100, "checked": 1_700_000_100, "failures": 0,
      "retry": 1_700_086_500, "error": NSNull(),
    ]

    for (key, value) in changes { entry[key] = value }

    return entry
  }

  // MARK: Addresses

  func testOnlyHttpsAddressesAreAdmittedInProduction() throws {
    XCTAssertEqual(
      try SubscriptionURLPolicy.httpsOnly.admit(" HTTPS://Example.COM/a.json#frag ").absoluteString,
      "https://example.com/a.json")

    for refused in [
      "http://example.com/a.json", "ftp://example.com/a", "file:///etc/passwd", "https://",
      "https://user:pass@example.com/a", "https://user@example.com/a", "example.com/a.json",
      "https://exa mple.com/a", "https://example.com/\u{e9}", "", "http://127.0.0.1/a.json",
    ] {
      XCTAssertThrowsError(try SubscriptionURLPolicy.httpsOnly.admit(refused), refused)
    }

    let long = "https://example.com/" + String(repeating: "a", count: 2048)

    XCTAssertThrowsError(try SubscriptionURLPolicy.httpsOnly.admit(long))
  }

  func testTheLoopbackExceptionTakesPlainHTTPForLoopbackHostsOnly() throws {
    let policy = SubscriptionURLPolicy.httpsOrLoopbackHTTP

    XCTAssertNoThrow(try policy.admit("http://127.0.0.1:8080/a.json"))
    XCTAssertNoThrow(try policy.admit("http://localhost/a.json"))
    XCTAssertNoThrow(try policy.admit("http://[::1]:9/a.json"))
    XCTAssertThrowsError(try policy.admit("http://example.com/a.json"))
    XCTAssertThrowsError(try policy.admit("http://127.0.0.1.example.com/a.json"))
  }

  func testARedirectNeverLowersTheSchemeOrNamesACredential() {
    XCTAssertTrue(
      SubscriptionURLPolicy.httpsOnly.allows(redirectTo: URL(string: "https://a.example/x")!))
    XCTAssertFalse(
      SubscriptionURLPolicy.httpsOnly.allows(redirectTo: URL(string: "http://a.example/x")!))
    XCTAssertFalse(
      SubscriptionURLPolicy.httpsOnly.allows(redirectTo: URL(string: "http://127.0.0.1/x")!))
    XCTAssertFalse(
      SubscriptionURLPolicy.httpsOnly.allows(redirectTo: URL(string: "https://u:p@a.example/x")!))
    XCTAssertTrue(
      SubscriptionURLPolicy.httpsOrLoopbackHTTP.allows(
        redirectTo: URL(string: "http://127.0.0.1:1/x")!))
    XCTAssertFalse(
      SubscriptionURLPolicy.httpsOrLoopbackHTTP.allows(
        redirectTo: URL(string: "ftp://127.0.0.1/x")!))
  }

  // MARK: Retry-After and backoff

  func testRetryAfterReadsSecondsAndDatesAndCapsAtSevenDays() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    XCTAssertEqual(RetryAfter.parse("120", now: now), 120)
    XCTAssertEqual(RetryAfter.parse("0", now: now), 0)
    XCTAssertEqual(RetryAfter.parse("99999999999", now: now), 7 * 24 * 3600)
    XCTAssertEqual(RetryAfter.parse("1000000", now: now), 7 * 24 * 3600)

    // 2023-11-14 22:15:00 GMT is 1_700_000_100.
    XCTAssertEqual(RetryAfter.parse("Tue, 14 Nov 2023 22:15:00 GMT", now: now), 100)
    XCTAssertEqual(RetryAfter.parse("Tue, 14 Nov 2023 22:13:00 GMT", now: now), 0)

    for bad in ["", "soon", "-5", "1.5", "12s", "Tuesday"] {
      XCTAssertNil(RetryAfter.parse(bad, now: now), bad)
    }
  }

  func testBackoffGrowsFromOneHourToADayAndAServerDelayOnlyLengthensIt() {
    let hour: TimeInterval = 3600

    XCTAssertEqual(
      [1, 2, 3, 4, 5, 6, 7, 50].map { SubscriptionBackoff.delay(afterFailures: $0) },
      [1, 2, 4, 8, 16, 24, 24, 24].map { $0 * hour })

    let now = Date(timeIntervalSince1970: 1_700_000_000)

    XCTAssertEqual(
      SubscriptionBackoff.notBefore(now: now, failures: 1, retryAfter: nil).timeIntervalSince1970,
      1_700_000_000 + hour)
    XCTAssertEqual(
      SubscriptionBackoff.notBefore(now: now, failures: 1, retryAfter: 60).timeIntervalSince1970,
      1_700_000_000 + hour)
    XCTAssertEqual(
      SubscriptionBackoff.notBefore(now: now, failures: 1, retryAfter: 5 * hour)
        .timeIntervalSince1970,
      1_700_000_000 + 5 * hour)
  }

  func testAPersistedRetryTimeIsClampedToSevenDaysOnRead() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let limit = 1_700_000_000 + 7 * 24 * 3600

    XCTAssertEqual(SubscriptionBackoff.clamp(persisted: 1_700_000_500, now: now), 1_700_000_500)
    XCTAssertEqual(SubscriptionBackoff.clamp(persisted: 4_000_000_000, now: now), limit)
    XCTAssertEqual(SubscriptionBackoff.clamp(persisted: 0, now: now), 0)
    XCTAssertNil(SubscriptionBackoff.clamp(persisted: nil, now: now))
  }

  // MARK: Responses

  private func request(etag: String? = nil, modified: String? = nil) -> SubscriptionRequest {
    SubscriptionRequest(
      url: URL(string: "https://example.com/a.json")!, etag: etag, modified: modified, maxBytes: 100
    )
  }

  func testOnly200BringsContentAnd304NeedsAValidatorThatMatches() {
    let now = Date(timeIntervalSince1970: 0)
    let body = Data("[]".utf8)

    XCTAssertEqual(
      SubscriptionOutcome.classify(
        SubscriptionResponse(status: 200, body: body, etag: "\"v2\""), to: request(), now: now),
      .content(body, SubscriptionValidators(etag: "\"v2\"", modified: nil)))

    XCTAssertEqual(
      SubscriptionOutcome.classify(
        SubscriptionResponse(status: 304), to: request(etag: "\"v1\""), now: now), .unchanged)
    XCTAssertEqual(
      SubscriptionOutcome.classify(
        SubscriptionResponse(status: 304, etag: "W/\"v1\""), to: request(etag: "\"v1\""), now: now),
      .unchanged)
    XCTAssertEqual(
      SubscriptionOutcome.classify(
        SubscriptionResponse(status: 304), to: request(modified: "x"), now: now), .unchanged)

    guard
      case .failed = SubscriptionOutcome.classify(
        SubscriptionResponse(status: 304), to: request(), now: now)
    else { return XCTFail("a 304 to an unconditional request was taken") }

    guard
      case .failed = SubscriptionOutcome.classify(
        SubscriptionResponse(status: 304, etag: "\"other\""), to: request(etag: "\"v1\""),
        now: now)
    else { return XCTFail("a 304 for another version was taken") }

    for status in [204, 301, 404, 500] {
      guard
        case .failed(_, let delay) = SubscriptionOutcome.classify(
          SubscriptionResponse(status: status, retryAfter: "30"), to: request(), now: now)
      else { return XCTFail("status \(status) was taken") }

      XCTAssertEqual(delay, 30)
    }
  }

  func testAServersRetryDelayIsReadOnlyForAnAnswerThatAsksToWait() {
    let now = Date(timeIntervalSince1970: 0)

    guard
      case .failed(_, let delay) = SubscriptionOutcome.classify(
        SubscriptionResponse(status: 503, retryAfter: "nonsense"), to: request(), now: now)
    else { return XCTFail("a 503 was taken") }

    XCTAssertNil(delay)
  }

  func testValidatorsAreKeptOnlyWhenWellFormed() {
    XCTAssertEqual(SubscriptionValidators(etag: "\"v1\"", modified: "Mon").etag, "\"v1\"")
    XCTAssertNil(SubscriptionValidators(etag: "bad\r\nX: y", modified: nil).etag)
    XCTAssertNil(
      SubscriptionValidators(etag: String(repeating: "a", count: 513), modified: nil).etag)
    XCTAssertNil(
      SubscriptionValidators(etag: nil, modified: String(repeating: "a", count: 65)).modified)
    XCTAssertNil(SubscriptionValidators(etag: "", modified: "\u{e9}").modified)
  }

  // MARK: Entries

  func testASubscriptionEntryRoundTripsThroughTheCatalogFile() throws {
    let source = try XCTUnwrap(ContentBlockingSource(entry: entry()))

    XCTAssertEqual(source.subscription?.url, "https://example.com/rules.json")
    XCTAssertEqual(source.subscription?.etag, "\"v1\"")
    XCTAssertNil(source.subscription?.modified)
    XCTAssertEqual(source.sourceFileName, "\(id)-\(digest.prefix(16)).json")

    let document = ContentBlockingCatalogDocument(items: [.source(source)])

    guard case .document(let again) = ContentBlockingCatalogDocument.parse(document.encoded())
    else { return XCTFail("the file did not read back") }

    XCTAssertEqual(again, document)
  }

  /// A build from before subscriptions reads an entry only when its keys are exactly the keys it
  /// wrote and its kind is `webkit-json`.
  /// A subscription entry has neither, so an older build keeps it as bytes.
  func testAnOlderReaderKeepsASubscriptionEntryUnread() {
    let older: Set<String> = ["added", "bytes", "hash", "id", "kind", "name", "rules"]
    let written = entry()

    XCTAssertNotEqual(Set(written.keys), older)
    XCTAssertNotEqual(written["kind"] as? String, "webkit-json")
    XCTAssertEqual(ContentBlockingSource.keys, older)
  }

  func testAnEntryWithAFieldOutsideItsBoundIsNotRead() {
    let bad: [[String: Any]] = [
      ["url": "http://example.com/a.json#x"], ["url": "https://u:p@example.com/a"],
      ["url": "ftp://example.com/a"], ["url": "https://" + String(repeating: "a", count: 2048)],
      ["etag": String(repeating: "a", count: 513)], ["etag": "a\nb"], ["modified": 5],
      ["modified": String(repeating: "a", count: 65)], ["failures": -1], ["failures": 1001],
      ["failures": "no"], ["retry": -3], ["updated": "yesterday"], ["checked": 1.5],
      ["error": String(repeating: "e", count: 201)], ["error": 7],
    ]

    for changes in bad {
      XCTAssertNil(ContentBlockingSource(entry: entry(overriding: changes)), "\(changes)")
    }

    var extra = entry()

    extra["surprise"] = 1

    XCTAssertNil(ContentBlockingSource(entry: extra))

    var missing = entry()

    missing["retry"] = nil

    XCTAssertNil(ContentBlockingSource(entry: missing))
  }

  func testAnUnreadableEntryStaysAsItsBytesBesideASubscription() throws {
    let unknown = #"{"kind":"future","id":"x","other":[1,2]}"#
    let known = try JSONSerialization.data(withJSONObject: entry())

    let file =
      Data(
        #"{"version":1,"entries":["#.utf8) + Data(unknown.utf8) + Data(",".utf8) + known
      + Data("]}".utf8)

    guard case .document(let document) = ContentBlockingCatalogDocument.parse(file) else {
      return XCTFail("the file did not read")
    }

    XCTAssertEqual(document.sources.count, 1)
    XCTAssertEqual(document.items.first, .unreadable(Data(unknown.utf8)))
    XCTAssertTrue(String(decoding: document.encoded(), as: UTF8.self).contains(unknown))
  }

  // MARK: Room

  func testStagedAndOrphanedBytesCountTowardTheTotal() throws {
    let mebibyte = 1024 * 1024
    let source = try XCTUnwrap(
      ContentBlockingSource(entry: entry(overriding: ["bytes": 8 * mebibyte])))
    let document = ContentBlockingCatalogDocument(items: [.source(source)])

    XCTAssertNoThrow(try document.checkRoom(adding: 8 * mebibyte, orphanBytes: 8 * mebibyte))
    XCTAssertThrowsError(try document.checkRoom(adding: 8 * mebibyte, orphanBytes: 17 * mebibyte))
    XCTAssertNoThrow(try document.checkRoom(adding: 8 * mebibyte, orphanBytes: 16 * mebibyte))
  }

  func testAReplacementTakesNoNewEntry() throws {
    let source = try XCTUnwrap(ContentBlockingSource(entry: entry()))

    let full = ContentBlockingCatalogDocument(
      items: Array(repeating: .source(source), count: ContentBlockingBounds.maxSources))

    XCTAssertThrowsError(try full.checkRoom(adding: 1))
    XCTAssertNoThrow(try full.checkRoom(adding: 1, replacing: true))
  }

  func testStaleCompiledCopiesAreTheOnesNoEntryNames() throws {
    let source = try XCTUnwrap(ContentBlockingSource(entry: entry()))
    let other = UUID().uuidString.lowercased()
    let builtIn = UUID()
    let document = ContentBlockingCatalogDocument(items: [.source(source)])

    let current = source.compiledIdentifier
    let old = "\(id)-\(String(repeating: "c", count: 16))-f1"
    let removed = "\(other)-\(String(repeating: "d", count: 16))-f1"
    let starter = "\(builtIn.uuidString.lowercased())-\(String(repeating: "e", count: 16))-f1"

    let stale = document.staleCompiled(
      among: [current, old, removed, starter, "not-ours"], builtIn: builtIn)

    XCTAssertEqual(Set(stale), [old, removed])

    var withUnread = document

    withUnread.items.append(.unreadable(Data("{}".utf8)))

    XCTAssertEqual(
      withUnread.staleCompiled(among: [current, old, removed], builtIn: builtIn), [old])
  }

  func testTheDetailLinesShowAbsoluteDatesAndTheCurrentError() {
    let subscription = ContentBlockingSubscription(
      url: "https://example.com/a.json", updated: 1_700_000_100, checked: 1_700_000_100,
      failures: 2, retry: 1_700_086_500, error: "The server answered 500.")

    let zone = TimeZone(identifier: "GMT")!

    XCTAssertEqual(
      SubscriptionDetail.lines(for: subscription, isChecking: false, timeZone: zone),
      [
        "Address: https://example.com/a.json",
        "Last successful update: 2023-11-14 22:15",
        "Current error: The server answered 500.",
        "Next check: 2023-11-15 22:15",
      ])

    XCTAssertEqual(
      SubscriptionDetail.lines(
        for: ContentBlockingSubscription(url: "https://example.com/a.json"), isChecking: true,
        timeZone: zone),
      [
        "Address: https://example.com/a.json", "Last successful update: never", "Checking now.",
      ])
  }
}
