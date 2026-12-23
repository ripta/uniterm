import AppletKit
import XCTest

@testable import BrowserApplet

/// The buffer's arithmetic with no page: bounds, cursors, dropped counts, hidden kinds, the reply
/// cap, and the cut of a page-chosen address. The owner of each contract is here because none of
/// it needs a web view. What a page makes of them is proved in `BrowserEventsTests`.
final class BrowserEventLogTests: XCTestCase {
  private let all = Set(BrowserEventKind.allCases)

  private func fill(
    _ log: inout BrowserEventLog, _ count: Int, limits: BrowserEventLimits = BrowserEventLimits(),
    kind: BrowserEventKind = .navigationFinished, runBytes: Int = 0
  ) {
    for index in 0..<count {
      log.append(
        kind, ["url": .string("https://example.com/\(index)")], limits: limits, runBytes: runBytes)
    }
  }

  /// Catches a buffer that grows past its count bound, or drops events without saying how many. A
  /// reader at the start learns exactly how many fell off.
  func testAFullBufferDropsItsOldestAndTheNextReadCountsThem() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.eventsPerTab = 10
    fill(&log, 25, limits: limits)

    XCTAssertEqual(log.events.count, 10)
    XCTAssertEqual(log.newest, 25)
    XCTAssertEqual(log.dropped(after: 0, kinds: all), 15)
    XCTAssertEqual(log.dropped(after: 20, kinds: all), 0)

    let read = log.read(after: 0, kinds: all, limits: limits)

    XCTAssertEqual(read.events.first?.sequence, 16, "a read starts at the oldest event kept")
    XCTAssertEqual(read.cursor, 25)
  }

  /// Catches a count bound alone, which does not bound memory. Big events fill the byte bound
  /// first.
  func testTheByteBoundDropsOldEventsBeforeTheCountBoundIsReached() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.bytesPerTab = 1000

    for _ in 0..<50 {
      log.append(
        .navigationFinished, ["url": .string(String(repeating: "x", count: 200))], limits: limits,
        runBytes: 0)
    }

    XCTAssertLessThanOrEqual(log.bytes, 1000)
    XCTAssertLessThan(log.events.count, 10)
  }

  /// Catches a run budget that bounds each tab alone. What the run's other tabs hold counts, so a
  /// tab appending beside a full neighbour keeps almost nothing.
  func testTheRunBudgetCountsWhatTheRunsOtherTabsHold() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.bytesPerRun = 1000
    fill(&log, 20, limits: limits, runBytes: 900)

    XCTAssertEqual(log.events.count, 1, "the newest event is kept alone, never skipped unseen")
    XCTAssertEqual(log.newest, 20)
  }

  /// Catches a reply that carries more than the reply cap, or a cursor that stalls. A read stops at
  /// the cap, the cursor stops at the last event it returned, and the next read goes on from there.
  func testAReplyStopsAtItsCapAndTheCursorAlwaysMovesForward() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.eventsPerReply = 4
    fill(&log, 10, limits: limits)

    var cursor: UInt64 = 0
    var total = 0

    while true {
      let read = log.read(after: cursor, kinds: all, limits: limits)

      XCTAssertLessThanOrEqual(read.events.count, 4)

      if read.events.isEmpty { break }

      XCTAssertGreaterThan(read.cursor, cursor)

      cursor = read.cursor
      total += read.events.count
    }

    XCTAssertEqual(total, 10)
  }

  /// Catches an event too big for one reply that stops the cursor for good. A single event over
  /// the reply's byte budget is still returned alone.
  func testAnEventOverTheReplyByteBudgetIsStillReturnedAlone() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.bytesPerReply = 10
    fill(&log, 3, limits: limits)

    let read = log.read(after: 0, kinds: all, limits: limits)

    XCTAssertEqual(read.events.count, 1)
    XCTAssertEqual(read.cursor, 1)
  }

  /// Catches hidden events counted as dropped or ending a wait. Events of a kind the caller may not
  /// see are skipped, and a log with only those has no news.
  func testHiddenKindsNeitherCountAsDroppedNorCountAsNews() {
    var log = BrowserEventLog()

    fill(&log, 3, kind: .dialogOpened)

    let visible = all.subtracting([.dialogOpened])

    XCTAssertFalse(log.hasNews(after: 0, kinds: visible))
    XCTAssertEqual(log.dropped(after: 0, kinds: all), 0)
    XCTAssertEqual(log.read(after: 0, kinds: visible, limits: BrowserEventLimits()).events.count, 0)
    XCTAssertTrue(log.hasNews(after: 0, kinds: all))

    fill(&log, 1)

    XCTAssertTrue(log.hasNews(after: 0, kinds: visible))
  }

  /// Catches an address cut mid-character or cut under the script string's cap with no flag. A long
  /// address arrives as a prefix that ends on a character boundary, with the flag set, and it fits
  /// the wire string cap the applet sits under.
  func testALongAddressIsCutOnACharacterBoundaryWithTheFlagSet() {
    let long = "https://example.com/" + String(repeating: "é", count: 3000)
    let fields = BrowserEventFields.address(long)

    guard case .string(let text)? = fields["url"] else { return XCTFail("no url") }

    XCTAssertEqual(fields["truncated"], .bool(true))
    XCTAssertLessThanOrEqual(text.utf8.count, BrowserEventLimits.addressBytes)
    XCTAssertLessThan(BrowserEventLimits.addressBytes, 4096, "the wire would cut it first")
    XCTAssertTrue(long.hasPrefix(text))
    XCTAssertEqual(BrowserEventFields.address("https://a/")["truncated"], .bool(false))
  }

  /// Catches a kind gated by the wrong power. Browser read sees the navigation and frame kinds and
  /// never a dialog's text. Browser script sees dialogs and frames. Pane capture sees only that a
  /// PDF or a find finished, and browser cookies only that a cookie call finished. Browser
  /// navigation sees none.
  func testEachKindIsGatedByThePowerWhoseDataItReveals() {
    XCTAssertEqual(BrowserEventKind.visible(to: [.browserNavigation]), [])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [.browserScript]),
      [.dialogOpened, .frameAppeared, .scriptFinished])
    XCTAssertFalse(BrowserEventKind.visible(to: [.browserRead]).contains(.dialogOpened))
    XCTAssertTrue(BrowserEventKind.visible(to: [.browserRead]).contains(.frameAppeared))
    XCTAssertEqual(BrowserEventKind.visible(to: [.paneCapture]), [.captureFinished])
    XCTAssertEqual(BrowserEventKind.visible(to: [.browserCookies]), [.cookiesFinished])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [.browserNetworkRead]),
      [
        .resourceLoaded, .networkRequest, .networkResponse, .networkFinished, .networkWatch,
        .bodyFinished,
      ])
    XCTAssertEqual(BrowserEventKind.visible(to: [.browserEmulation]), [])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [.browserConsole]),
      [.consoleMessage, .uncaughtException, .consoleWatch])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [.browserNetworkControl]),
      [.networkIntercepted, .networkControl])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [.browserDebug]),
      [.debuggerPaused, .debuggerResumed, .debuggerState])
    XCTAssertEqual(
      BrowserEventKind.visible(to: [
        .browserRead, .browserScript, .paneCapture, .browserCookies, .browserNetworkRead,
        .browserConsole, .browserNetworkControl, .browserDebug,
      ]), all)
  }

  /// Catches a worst-case reply that passes the script reply cap. Sixty-four events whose messages
  /// are all control characters escape to six bytes each, so the reply's budget counts the escaped
  /// size. The encoded reply stays under 63 KiB.
  func testAReplyOfControlCharacterMessagesStaysUnderTheScriptReplyCap() throws {
    let limits = BrowserEventLimits()
    var log = BrowserEventLog()
    let message = String(repeating: "\u{01}", count: BrowserEventLimits.messageBytes)

    for _ in 0..<64 {
      log.append(
        .dialogOpened,
        [
          "dialog": .string("d1"), "type": .string("alert"), "message": .string(message),
          "message-truncated": .bool(false),
        ], limits: limits, runBytes: 0)
    }

    let read = log.read(after: 0, kinds: all, limits: limits)
    let reply = BrowserEventHub.reply(
      events: read.events.map(\.value), cursor: read.cursor, dropped: 0, kinds: all)
    let encoded = try JSONEncoder().encode(reply)

    XCTAssertFalse(read.events.isEmpty)
    XCTAssertLessThanOrEqual(encoded.count, 63 * 1024)
  }

  /// Catches an event whose nested text escapes the bound. Console events carry arguments and stack
  /// frames in arrays and objects. A worst-case console event counts for its nested strings too, so
  /// a reply of 64 of them stays under the script reply cap.
  func testNestedTextCountsAgainstTheBoundsAndAReplyOfConsoleEventsStaysUnderTheCap() throws {
    let limits = BrowserEventLimits()
    var log = BrowserEventLog()
    let control = String(repeating: "\u{01}", count: 256)
    let frame: JSONValue = .object([
      "function": .string(String(repeating: "\u{01}", count: 128)),
      "url": .string(String(repeating: "\u{01}", count: 512)), "line": .number(1),
      "column": .number(1),
    ])

    var fields: [String: JSONValue] = [
      "text": .string(String(repeating: "\u{01}", count: 1024)),
      "args": .array(Array(repeating: .string(control), count: 8)),
      "frames": .array(Array(repeating: frame, count: 4)),
    ]

    let flat = BrowserEvent.size(of: ["text": fields["text"]!])

    XCTAssertGreaterThan(BrowserEvent.size(of: fields), flat + 8 * 256 * 6)

    for _ in 0..<64 { log.append(.uncaughtException, fields, limits: limits, runBytes: 0) }

    fields = [:]

    let read = log.read(after: 0, kinds: all, limits: limits)
    let reply = BrowserEventHub.reply(
      events: read.events.map(\.value), cursor: read.cursor, dropped: 0, kinds: all)
    let encoded = try JSONEncoder().encode(reply)

    XCTAssertFalse(read.events.isEmpty)
    XCTAssertLessThanOrEqual(encoded.count, 63 * 1024)
  }

  /// Catches a stale cursor that makes every wake and read walk each sequence number the tab ever
  /// used. Sequence numbers rise for the tab's whole life, so the walk must stay inside the kinds
  /// the log still keeps. A drop older than that window counts for every reader. The bound is on
  /// kinds examined, not on time.
  func testAStaleCursorLooksOnlyAtTheRetainedWindowOfDroppedKinds() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.eventsPerTab = 2

    let total = 30_000

    for index in 0..<total {
      let kind: BrowserEventKind = index < total - 9000 ? .navigationStarted : .navigationFinished

      log.append(kind, ["url": .string("u")], limits: limits, runBytes: 0)
    }

    let dropped = total - 2

    let everyone = log.scanDropped(after: 0, kinds: all)

    XCTAssertEqual(everyone.count, dropped)
    XCTAssertLessThanOrEqual(everyone.examined, 2 * 4096)

    let finished = log.scanDropped(after: 0, kinds: [.navigationFinished])

    XCTAssertEqual(finished.count, dropped)
    XCTAssertLessThanOrEqual(finished.examined, 2 * 4096)

    let started = log.scanDropped(after: 0, kinds: [.navigationStarted])

    XCTAssertGreaterThanOrEqual(started.count, dropped - 2 * 4096)
    XCTAssertLessThanOrEqual(started.count, dropped - 4096)
    XCTAssertLessThanOrEqual(started.examined, 2 * 4096)
  }

  /// Catches a reader that sees fewer kinds counting the drops it could not have seen. Events of a
  /// kind the reader may not see fall off, and only the visible ones are its loss.
  func testOnlyDropsOfKindsTheReaderMaySeeCountAsDropped() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog()

    limits.eventsPerTab = 2

    for index in 0..<10 {
      log.append(
        index % 2 == 0 ? .dialogOpened : .navigationFinished, ["url": .string("u")],
        limits: limits, runBytes: 0)
    }

    XCTAssertEqual(log.dropped(after: 0, kinds: all), 8)
    XCTAssertEqual(log.dropped(after: 0, kinds: [.navigationFinished]), 4)
    XCTAssertEqual(log.dropped(after: 0, kinds: [.serverRedirect]), 0)
    XCTAssertFalse(log.hasNews(after: 0, kinds: [.serverRedirect]))
  }

  /// Catches a cut that splits a letter from its combining mark. The cluster that would pass the
  /// cap is dropped whole, and the cut stays inside the byte cap.
  func testACutNeverSplitsACombiningSequence() {
    let text = String(repeating: "x", count: 2046) + "e\u{301}" + "yy"
    let cut = BrowserEventFields.cut(text, to: BrowserEventLimits.addressBytes)

    XCTAssertTrue(cut.wasCut)
    XCTAssertEqual(cut.text.utf8.count, 2046, "the combining mark was left behind")
    XCTAssertEqual(BrowserEventFields.cut("e\u{301}", to: 3).text, "e\u{301}")
  }

  /// Catches a buffer that starts after a number and traps or miscounts when it overflows. The
  /// dropped kinds are indexed from the first sequence the buffer ever stored, so a base other than
  /// zero needs its own start.
  func testOverflowAfterANonZeroStartCountsDropsRight() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog(startingAfter: 100)

    limits.eventsPerTab = 10
    fill(&log, 25, limits: limits)

    XCTAssertEqual(log.newest, 125)
    XCTAssertEqual(log.events.first?.sequence, 116)
    XCTAssertEqual(log.dropped(after: 100, kinds: all), 15)
    XCTAssertEqual(log.dropped(after: 110, kinds: all), 5)
    XCTAssertEqual(log.dropped(after: 115, kinds: all), 0)
  }

  /// Catches the same overflow past the window of retained kinds, where older drops count for every
  /// reader without a walk, and a base that leaves the window's index out of range.
  func testOverflowPastTheDropWindowAfterANonZeroStartCountsDropsRight() {
    var limits = BrowserEventLimits()
    var log = BrowserEventLog(startingAfter: 7)

    limits.eventsPerTab = 10
    fill(&log, 9000, limits: limits)

    XCTAssertEqual(log.newest, 9007)
    XCTAssertEqual(log.dropped(after: 7, kinds: all), 8990)

    let scan = log.scanDropped(after: 7, kinds: all)

    XCTAssertLessThanOrEqual(scan.examined, 8192)
    XCTAssertEqual(log.dropped(after: 9000, kinds: [.dialogOpened]), 0)
  }

  /// Catches a start that counts events it never stored. A buffer that starts after a number and
  /// holds nothing has nothing to report to a reader at that number.
  func testAnEmptyBufferAfterANumberReportsNothingAtThatNumber() {
    let log = BrowserEventLog(startingAfter: 40)

    XCTAssertEqual(log.newest, 40)
    XCTAssertEqual(log.oldest, 41)
    XCTAssertEqual(log.dropped(after: 40, kinds: all), 0)
    XCTAssertFalse(log.hasNews(after: 40, kinds: all))
  }
}
