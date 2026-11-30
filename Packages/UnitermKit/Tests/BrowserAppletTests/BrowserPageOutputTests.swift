import AppKit
import AppletKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's PDF output, find in page, and page settings against a real browser, through
/// shared dispatch. Each test waits on a real web view, since only WebKit lays a page out, writes
/// its PDF, finds text in it, applies a zoom or a media type, and sends a user agent. The store's
/// caps and the text writers are proved without a page, in `ResultStoreTests` and `ResultTextTests`.
@MainActor
final class BrowserPageOutputTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/tall":
      return Pages.page(
        "Tall",
        "<div style='height:4000px'>top</div><p id=n style='margin:0'>needle</p>"
          + "<style>body { margin: 0 } @media print { body { background: red } }</style>")

    case "/dialog":
      return Pages.page("Dialog")

    case "/input":
      return Pages.page("Input", "<input id=a value=draft>")

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private let capture: Set<AppletCommandPermission> = [.paneCapture]
  private let navigation: Set<AppletCommandPermission> = [.browserNavigation]

  private func make(
    services: BrowserServices = .testing(), hosting: BrowserHarness.Hosting = .window
  ) async throws -> BrowserHarness {
    try await BrowserHarness.make(services: services, hosting: hosting, handler: Self.pages)
  }

  private func opened(_ driver: ControllerDriver, _ path: String, titled title: String) async throws
    -> (String, BrowserTab)
  {
    let (reference, tab) = try driver.open(path)

    await driver.harness.host.until("the page titled \(title) loads") {
      tab.pageTitle == title && !tab.isLoading
    }

    return (reference, tab)
  }

  private func handle(
    _ result: Result<AppletReply, AppletCommandError>?, _ driver: ControllerDriver
  )
    throws -> String
  {
    let fields = try driver.fields(result)

    guard case .string(let handle)? = fields["handle"] else {
      XCTFail("no handle in \(fields)")
      throw AppletCommandError(.failed, "no handle")
    }

    return handle
  }

  /// Every byte of a finished result, read in chunks through read-result under pane capture alone.
  private func bytes(
    of handle: String, on tab: String, _ driver: ControllerDriver,
    kind: AppletCallerKind = .script
  ) async throws -> (data: Data, chunks: Int, error: JSONValue?) {
    var first: (fields: [String: JSONValue], data: Data?) = ([:], nil)

    await driver.harness.eventually("the handle \(handle) finishes") {
      let result = driver.send(
        "read-result", ["handle": .string(handle), "offset": .number(0)], on: tab,
        holding: self.capture, kind: kind)

      guard case .success(let reply)? = result, case .object(let fields) = reply.value else {
        return true
      }

      var data = reply.bytes["data"]

      if data == nil, case .string(let encoded)? = fields["data"] {
        data = Data(base64Encoded: encoded)
      }

      first = (fields, data)

      return fields["pending"] == nil
    }

    if let error = first.fields["error"] { return (Data(), 0, error) }

    var joined = Data()
    var chunks = 0
    var chunk = first

    while let data = chunk.data, !data.isEmpty {
      joined.append(data)
      chunks += 1

      let result = driver.send(
        "read-result", ["handle": .string(handle), "offset": .number(Double(joined.count))],
        on: tab, holding: capture, kind: kind)

      guard case .success(let reply)? = result, case .object(let fields) = reply.value else {
        break
      }

      var data = reply.bytes["data"]

      if data == nil, case .string(let encoded)? = fields["data"] {
        data = Data(base64Encoded: encoded)
      }

      chunk = (fields, data)
    }

    return (joined, chunks, nil)
  }

  // MARK: PDF

  /// Catches a PDF that is only the viewport, or one that cannot be read in pieces. A page 4000
  /// points tall is written as one PDF page at least that tall, and the document reads back whole
  /// in chunks of the script ceiling, a held controller that has pane capture and nothing else.
  func testAPdfCoversTheWholePageAndReadsBackInChunks() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.scriptChunkBytes = 1024

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/tall", titled: "Tall")
    let handle = try handle(driver.send("pdf", on: reference, holding: capture), driver)
    let read = try await bytes(of: handle, on: reference, driver)

    XCTAssertNil(read.error)
    XCTAssertEqual(String(decoding: read.data.prefix(5), as: UTF8.self), "%PDF-")
    XCTAssertGreaterThan(read.chunks, 1, "the PDF fit one chunk of \(read.data.count) bytes")

    let provider = try XCTUnwrap(CGDataProvider(data: read.data as CFData))
    let document = try XCTUnwrap(CGPDFDocument(provider))
    let page = try XCTUnwrap(document.page(at: 1))

    XCTAssertGreaterThanOrEqual(page.getBoxRect(.mediaBox).height, 4000)
  }

  /// Catches a PDF or a find that runs without the pane capture power, or whose refusal does not
  /// name it. A controller holding browser navigation, read, and script is refused each, and the
  /// error says pane-capture.
  func testPdfAndFindNeedPaneCaptureAndTheRefusalNamesIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/tall", titled: "Tall")
    let others: Set<AppletCommandPermission> = [.browserNavigation, .browserRead, .browserScript]

    for (name, arguments) in [
      ("pdf", [String: JSONValue]()), ("find", ["text": .string("needle")]),
    ] {
      let error = driver.error(driver.send(name, arguments, on: reference, holding: others))

      XCTAssertEqual(error?.code, .permissionMissing, name)
      XCTAssertTrue(error?.message.contains("pane-capture") == true, error?.message ?? "")
    }

    XCTAssertEqual(harness.applet.results.count, 0)
  }

  /// Catches a PDF over its cap that is kept. A result over the per-result cap, and a second one
  /// that would take the run past its cap, each read as an error and name the cap, and the
  /// finished event says it failed.
  func testAPdfOverTheResultOrRunCapIsRefused() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.bytesPerResult = 500

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    driver.powers.insert(.paneCapture)

    let start = try driver.events(on: reference, after: 0).cursor
    let first = try handle(driver.send("pdf", on: reference, holding: capture), driver)
    let refused = try await bytes(of: first, on: reference, driver)

    guard case .object(let error)? = refused.error, case .string(let message)? = error["message"]
    else { return XCTFail("a PDF over the cap was kept") }

    XCTAssertTrue(message.contains("most one result may keep"), message)

    let (event, _) = try await driver.waitFor("capture-finished", on: reference, after: start)

    XCTAssertEqual(event["error"], .bool(true))
    XCTAssertEqual(event["handle"], .string(first))
  }

  /// Catches a run that keeps more PDF bytes than its cap. Each PDF of a small page is a few
  /// kilobytes, so a run cap of 12 000 bytes refuses one of the first dozen, and the message says
  /// the run is full.
  func testAPdfThatWouldTakeTheRunPastItsCapIsRefused() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.bytesPerRun = 12_000

    let harness = try await make(services: services)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    var refusal: String?

    for _ in 0..<15 where refusal == nil {
      let next = try handle(driver.send("pdf", on: reference, holding: capture), driver)
      let read = try await bytes(of: next, on: reference, driver)

      if case .object(let error)? = read.error, case .string(let message)? = error["message"] {
        refusal = message
      }
    }

    XCTAssertTrue(try XCTUnwrap(refusal).contains("this run already keeps"), refusal ?? "")
    XCTAssertLessThanOrEqual(harness.applet.results.retainedBytes(of: driver.grant), 12_000)
  }

  /// Catches a pane's results counted apart from the window's own captures. A grant keeps a capture
  /// in the window's store and then asks for a PDF, and the two share one run cap. With a run cap of
  /// 12 000 bytes, a capture of 11 000 leaves too little for a PDF.
  func testAPdfAndACaptureOfOneGrantShareTheRunCap() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.bytesPerRun = 12_000

    let harness = try await make(services: services)
    defer { harness.stop() }

    let budget = ResultBudget()

    harness.applet.shareResults(budget)

    let captures = ResultStore(limits: services.resultLimits, budget: budget)
    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let image = try captures.reserve(owner: driver.grant, tab: tab.id, kind: .script)

    XCTAssertEqual(captures.complete(image, with: Data(count: 11_000)), 11_000)

    let pdf = try handle(driver.send("pdf", on: reference, holding: capture), driver)
    let read = try await bytes(of: pdf, on: reference, driver)

    guard case .object(let error)? = read.error, case .string(let message)? = error["message"]
    else { return XCTFail("the PDF fit beside the capture: \(read.data.count) bytes") }

    XCTAssertTrue(message.contains("this run already keeps"), message)
  }

  /// Catches a tab's handles counted apart between the pane and the window's captures. With a cap of
  /// two handles per tab, two capture handles on a tab leave no handle for a PDF of it.
  func testAPdfAndCapturesOfOneTabShareTheHandleCap() async throws {
    var services = BrowserServices.testing()

    services.resultLimits.handlesPerTab = 2

    let harness = try await make(services: services)
    defer { harness.stop() }

    let budget = ResultBudget()

    harness.applet.shareResults(budget)

    let captures = ResultStore(limits: services.resultLimits, budget: budget)
    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    for _ in 0..<2 { _ = try captures.reserve(owner: driver.grant, tab: tab.id, kind: .script) }

    let refused = try XCTUnwrap(driver.error(driver.send("pdf", on: reference, holding: capture)))

    XCTAssertEqual(refused.code, .busy)
  }

  // MARK: Events and handles

  /// Catches a finished PDF that no controller holding pane capture can wait for, and one whose
  /// event a controller without the power sees. A controller with pane capture alone reads next-events
  /// and sees capture-finished, with the handle and the byte size. One with browser read and script
  /// but no pane capture sees no such event.
  func testTheFinishedEventIsGatedByPaneCapture() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")
    let readers: Set<AppletCommandPermission> = [.browserRead, .browserScript]

    let head = try driver.events(on: reference, after: 0).cursor

    func kinds(_ held: Set<AppletCommandPermission>) throws -> [JSONValue] {
      let reply = try driver.fields(
        driver.send(
          "next-events", ["cursor": .number(Double(head)), "timeout-ms": .number(0)],
          on: reference, holding: held))

      guard case .array(let kinds)? = reply["kinds"] else { return [] }

      return kinds
    }

    XCTAssertTrue(try kinds(capture).contains(.string("capture-finished")))
    XCTAssertFalse(try kinds(readers).contains(.string("capture-finished")))

    let start = try driver.events(on: reference, after: 0).cursor
    let made = try handle(driver.send("pdf", on: reference, holding: capture), driver)
    let read = try await bytes(of: made, on: reference, driver)
    let seen = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(Double(start)), "timeout-ms": .number(0)],
        on: reference, holding: capture))

    guard case .array(let events)? = seen["events"], case .object(let event)? = events.first
    else { return XCTFail("no event: \(seen)") }

    XCTAssertEqual(event["kind"], .string("capture-finished"))
    XCTAssertEqual(event["handle"], .string(made))
    XCTAssertEqual(event["command"], .string("pdf"))

    guard case .number(let size)? = event["size"] else { return XCTFail("no size") }

    XCTAssertEqual(Int(size), read.data.count)

    let hidden = try driver.fields(
      driver.send(
        "next-events", ["cursor": .number(Double(start)), "timeout-ms": .number(0)],
        on: reference, holding: readers))

    if case .array(let others)? = hidden["events"] {
      XCTAssertFalse(
        others.contains {
          if case .object(let o) = $0 { o["handle"] == .string(made) } else { false }
        })
    }
  }

  /// Catches a PDF or a find on a page that waits on its own dialog, which WebKit would not answer
  /// until the dialog is. Both are refused at once with a structured error that says to answer it,
  /// and no handle is held.
  func testAPageWaitingOnADialogRefusesPdfAndFindAtOnce() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/dialog", titled: "Dialog")
    let start = try driver.events(on: reference, after: 0).cursor
    let held = try driver.run("return confirm('hold')", on: reference)
    let (event, _) = try await driver.waitFor("dialog-opened", on: reference, after: start)

    for (name, arguments) in [
      ("pdf", [String: JSONValue]()), ("find", ["text": .string("x")]),
    ] {
      let error = driver.error(driver.send(name, arguments, on: reference, holding: capture))

      XCTAssertEqual(error?.code, .failed, name)
      XCTAssertTrue(error?.message.contains("dialog") == true, error?.message ?? "")
    }

    XCTAssertEqual(harness.applet.results.count(on: try XCTUnwrap(harness.applet.tabs.last?.id)), 1)

    guard case .string(let id)? = event["dialog"] else { return XCTFail("no dialog") }

    _ = driver.send(
      "answer-dialog", ["dialog": .string(id), "action": .string("accept")], on: reference)
    _ = held
  }

  /// Catches a PDF asked of WebKit at the size a page claims. A page's script can report a content
  /// size of any height, and the byte caps apply only after WebKit has written the document. The rect
  /// WebKit is asked for stays inside the full page image's pixel limits, the call still finishes,
  /// and the event says the PDF was cut. A page inside the limits is asked for its whole size and
  /// the event says nothing of a cut.
  func testAPdfOfAPageThatClaimsAHugeSizeIsCutBeforeWebKitIsAsked() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let live = harness.applet.webCapture
    let page = PageClaim(size: CGSize(width: 1_000_000, height: 400_000_000))

    harness.applet.webCapture = WebPageCapture(
      snapshot: live.snapshot, contentSize: { _, done in done(page.size) },
      pdf: { _, rect, done in
        page.asked.append(rect)
        done(Data("%PDF-1.4 synthetic".utf8))
      })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    driver.powers.insert(.paneCapture)

    var cursor = try driver.events(on: reference, after: 0).cursor
    _ = try handle(driver.send("pdf", on: reference, holding: capture), driver)

    let (event, next) = try await driver.waitFor("capture-finished", on: reference, after: cursor)

    cursor = next

    let rect = try XCTUnwrap(page.asked.first)

    XCTAssertEqual(event["error"], .bool(false))
    XCTAssertEqual(event["clamped"], .bool(true))
    XCTAssertLessThanOrEqual(rect.width * rect.height, Double(FullPageGeometry.maximumPixels))
    XCTAssertLessThanOrEqual(rect.width, Double(FullPageGeometry.maximumSide))
    XCTAssertLessThanOrEqual(rect.height, Double(FullPageGeometry.maximumSide))

    page.size = CGSize(width: 800, height: 5000)
    _ = try handle(driver.send("pdf", on: reference, holding: capture), driver)

    let (second, _) = try await driver.waitFor("capture-finished", on: reference, after: cursor)

    XCTAssertNil(second["clamped"])
    XCTAssertEqual(page.asked.last?.height, 5000, "a page inside the limits is asked for whole")
  }

  /// Catches a PDF or a find that pends forever when its page's process ends. WebKit may never
  /// complete the call, so the applet fails the handle itself, with an interrupted error and a
  /// finished event.
  func testAPdfWaitingOnAPageProcessThatEndsFailsItsHandle() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let live = harness.applet.webCapture

    harness.applet.webCapture = WebPageCapture(
      snapshot: live.snapshot, contentSize: { _, done in done(CGSize(width: 800, height: 600)) },
      pdf: { _, _, _ in })

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    driver.powers.insert(.paneCapture)

    let start = try driver.events(on: reference, after: 0).cursor
    let made = try handle(driver.send("pdf", on: reference, holding: capture), driver)

    await harness.eventually("the PDF call is pending") {
      harness.applet.pendingOutputs[made] != nil
    }

    let first = try driver.read(made, offset: 0, on: reference)

    XCTAssertEqual(first.fields["pending"], .bool(true))

    await WebContent.crash(tab.webView, in: harness)

    let (event, _) = try await driver.waitFor("capture-finished", on: reference, after: start)

    XCTAssertEqual(event["error"], .bool(true))
    XCTAssertEqual(event["command"], .string("pdf"), "a failed handle names its own command")

    let read = try await bytes(of: made, on: reference, driver)

    guard case .object(let error)? = read.error else { return XCTFail("the handle never failed") }

    XCTAssertEqual(error["kind"], .string("interrupted"))
    XCTAssertTrue(harness.applet.pendingOutputs.isEmpty)
  }

  /// Catches a pending record that outlives its handle. A PDF whose handle the script discards
  /// before WebKit answers leaves no pending record, at the discard and after the late answer, and
  /// the late answer raises no event. A completed one leaves none either.
  func testADiscardedPendingPdfLeavesNoRecordAndALateAnswerDoesNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    var late: [@MainActor (Data?) -> Void] = []
    let live = harness.applet.webCapture

    harness.applet.webCapture = WebPageCapture(
      snapshot: live.snapshot, contentSize: { _, done in done(CGSize(width: 800, height: 600)) },
      pdf: { _, _, done in late.append(done) })

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    driver.powers.insert(.paneCapture)

    let start = try driver.events(on: reference, after: 0).cursor
    let made = try handle(driver.send("pdf", on: reference, holding: capture), driver)

    XCTAssertEqual(harness.applet.pendingOutputs[made]?.command, "pdf")

    _ = try driver.fields(
      driver.send("discard-result", ["handle": .string(made)], on: reference, holding: capture))

    XCTAssertNil(harness.applet.pendingOutputs[made], "the discard left its pending record")

    let completion = try XCTUnwrap(late.first)

    completion(Data("%PDF-1.4".utf8))

    XCTAssertNil(harness.applet.pendingOutputs[made])
    XCTAssertEqual(try driver.events(on: reference, after: start).events.count, 0)
  }

  /// Catches handles of PDF and find that sit outside the tab's cap, and ones that outlive the
  /// run. A tab holds 16 handles of any kind, so the 17th is refused as busy and says how to free
  /// one. A run's end, and a revocation, free them all.
  func testPdfAndFindHandlesCountTowardTheTabCapAndEndWithTheRun() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for index in 0..<16 {
      let name = index.isMultiple(of: 2) ? "pdf" : "find"
      let arguments: [String: JSONValue] = name == "find" ? ["text": .string("a")] : [:]

      _ = try handle(driver.send(name, arguments, on: reference, holding: capture), driver)
    }

    let full = driver.error(driver.send("pdf", on: reference, holding: capture))

    XCTAssertEqual(full?.code, .busy)
    XCTAssertTrue(full?.message.contains("discard-result") == true, full?.message ?? "")

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(harness.applet.results.count, 0)
    XCTAssertTrue(harness.applet.pendingOutputs.isEmpty)
  }

  // MARK: Find

  private func evaluate(_ script: String, in tab: BrowserTab) async -> Any? {
    try? await tab.webView.evaluateJavaScript(script)
  }

  /// Catches a find whose answer is lost or in the wrong form. A match and a miss each arrive under
  /// the handle as whether a match was found, in Janet notation for a script and in JSON for an
  /// exec driver, read in the form the caller reads.
  func testFindAnswersWhetherAMatchWasFoundInTheCallersForm() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/tall", titled: "Tall")

    for (text, found) in [("needle", true), ("absent-text", false)] {
      let script = try handle(
        driver.send("find", ["text": .string(text)], on: reference, holding: capture), driver)
      let scripted = try await bytes(of: script, on: reference, driver)

      XCTAssertEqual(
        String(decoding: scripted.data, as: UTF8.self), "{\"match-found\" \(found)}", text)

      let program = try handle(
        driver.send(
          "find", ["text": .string(text)], on: reference, holding: capture, kind: .driver),
        driver)
      let json = try await bytes(of: program, on: reference, driver, kind: .driver)

      XCTAssertEqual(
        String(decoding: json.data, as: UTF8.self), "{\"match-found\":\(found)}", text)
    }
  }

  /// Records what a find does to the page it searches, which the check asks to be recorded. A match
  /// is selected in the page, so the page shows a highlight, and it is scrolled into view, so the
  /// scroll position moves. A miss changes neither. The pin is the finding, not a wish: a build of
  /// WebKit that stops doing either shows here.
  func testAFindSelectsAndScrollsToItsMatchAndAMissChangesNothing() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/tall", titled: "Tall")

    let before = await evaluate("[window.scrollY, String(getSelection())]", in: tab) as? [Any]

    XCTAssertEqual(before?[0] as? Int, 0)
    XCTAssertEqual(before?[1] as? String, "")

    let miss = try handle(
      driver.send("find", ["text": .string("absent-text")], on: reference, holding: capture),
      driver)

    _ = try await bytes(of: miss, on: reference, driver)

    let afterMiss = await evaluate("[window.scrollY, String(getSelection())]", in: tab) as? [Any]

    XCTAssertEqual(afterMiss?[0] as? Int, 0)
    XCTAssertEqual(afterMiss?[1] as? String, "")

    let hit = try handle(
      driver.send("find", ["text": .string("needle")], on: reference, holding: capture), driver)

    _ = try await bytes(of: hit, on: reference, driver)

    let after = await evaluate("[window.scrollY, String(getSelection())]", in: tab) as? [Any]

    XCTAssertGreaterThan(after?[0] as? Double ?? Double(after?[0] as? Int ?? 0), 3000)
    XCTAssertEqual(after?[1] as? String, "needle")
  }

  /// Catches a find with no text or a hostile flag type. The text is required and non-empty.
  func testFindRefusesMissingOrEmptyText() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    for arguments: [String: JSONValue] in [[:], ["text": .string("")], ["text": .number(1)]] {
      let error = driver.error(driver.send("find", arguments, on: reference, holding: capture))

      XCTAssertEqual(error?.code, .badArgument, "\(arguments)")
    }

    XCTAssertEqual(harness.applet.results.count, 0)
  }

  // MARK: Unselected tabs

  /// Records what a PDF and a find of a tab that is not selected do. The first tab of a pane that
  /// opened a second is not the one on screen. Each either finishes with a result or fails with a
  /// structured error, and neither stays pending.
  func testAPdfAndAFindOfAnUnselectedTabFinishOrFailAndNeverPend() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (first, tab) = try await opened(driver, "/tall", titled: "Tall")
    let (_, other) = try await opened(driver, "/b", titled: "B")

    XCTAssertFalse(harness.applet.tab === tab)
    XCTAssertTrue(harness.applet.tab === other)

    let pdf = try handle(driver.send("pdf", on: first, holding: capture), driver)
    let written = try await bytes(of: pdf, on: first, driver)

    XCTAssertNil(written.error, "\(String(describing: written.error))")
    XCTAssertEqual(String(decoding: written.data.prefix(5), as: UTF8.self), "%PDF-")

    let search = try handle(
      driver.send("find", ["text": .string("needle")], on: first, holding: capture), driver)
    let found = try await bytes(of: search, on: first, driver)

    XCTAssertNil(found.error)
    XCTAssertEqual(String(decoding: found.data, as: UTF8.self), "{\"match-found\" true}")
  }

  // MARK: Page settings

  private func settings(
    _ driver: ControllerDriver, on tab: String, _ arguments: [String: JSONValue]
  ) -> Result<AppletReply, AppletCommandError>? {
    driver.send("set-page-settings", arguments, on: tab, holding: navigation)
  }

  /// Catches settings that reach the tab but not the page. A user agent reaches the server and the
  /// page, a zoom changes the width the page lays out in, and print media matches the page's own
  /// media query. Each is the page's own view of it, not only a property of the web view.
  func testUserAgentZoomAndPrintMediaReachThePageAndTheServer() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    let width = await evaluate("window.innerWidth", in: tab) as? Double ?? 0
    let plain = await evaluate("matchMedia('print').matches", in: tab) as? Bool

    XCTAssertGreaterThan(width, 0)
    XCTAssertEqual(plain, false)

    let reply = try driver.fields(
      settings(
        driver, on: reference,
        ["user-agent": .string("agent-x/1"), "zoom": .number(2), "print-media": .bool(true)]))

    XCTAssertEqual(reply["user-agent"], .string("agent-x/1"))
    XCTAssertEqual(reply["zoom"], .number(2))
    XCTAssertEqual(reply["print-media"], .bool(true))

    _ = driver.send(
      "navigate", ["url": .string(harness.server.url("/b").absoluteString)], on: reference)
    await harness.host.until("the next page loads") { tab.pageTitle == "B" && !tab.isLoading }

    let agent = harness.server.requests.last { $0.path == "/b" }?.headers["user-agent"]
    let seen =
      await evaluate(
        "[navigator.userAgent, window.innerWidth, matchMedia('print').matches]", in: tab) as? [Any]

    XCTAssertEqual(agent, "agent-x/1")
    XCTAssertEqual(seen?[0] as? String, "agent-x/1")
    XCTAssertEqual(Double(seen?[1] as? Int ?? 0), width / 2, accuracy: 2)
    XCTAssertEqual(seen?[2] as? Bool, true)

    _ = try driver.fields(settings(driver, on: reference, ["user-agent": .string("")]))

    XCTAssertNil(tab.pageSettings.userAgent, "an empty user agent restores the browser's own")
  }

  /// Catches a settings command that takes anything. It needs one setting, a zoom in range, and a
  /// user agent that can be a header, and it needs browser navigation and a tab the grant opened.
  func testPageSettingsRefuseBadValuesAndAControllerWithoutNavigation() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    for arguments: [String: JSONValue] in [
      [:], ["zoom": .number(0.1)], ["zoom": .number(9)], ["zoom": .string("2")],
      ["user-agent": .string("a\r\nX-Evil: 1")], ["user-agent": .string("caf\u{e9}")],
      ["user-agent": .string(String(repeating: "a", count: 513))],
    ] {
      let error = driver.error(settings(driver, on: reference, arguments))

      XCTAssertEqual(error?.code, .badArgument, "\(arguments)")
    }

    XCTAssertTrue(tab.pageSettings.isDefault)

    let refused = driver.error(
      driver.send(
        "set-page-settings", ["zoom": .number(2)], on: reference,
        holding: [.browserRead, .browserScript, .paneCapture]))

    XCTAssertEqual(refused?.code, .permissionMissing)
    XCTAssertTrue(refused?.message.contains("browser-navigation") == true)
    XCTAssertTrue(tab.pageSettings.isDefault)

    let other = AppletCaller(grant: "connection 2")
    let notOwned = driver.error(
      driver.send(
        "set-page-settings", ["zoom": .number(2)], on: reference, as: other, holding: navigation))

    XCTAssertEqual(notOwned?.code, .notOwned)
  }

  /// Catches settings that reach the saved layout. A pane described while a tab holds a user agent
  /// and zoom, and rebuilt from that description, has a tab with the browser's own. It does not
  /// cover a tab reopened from the undo part.
  func testPageSettingsAreNeverSavedInTheLayoutDescription() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _) = try await opened(driver, "/a", titled: "A")

    _ = try driver.fields(
      settings(
        driver, on: reference,
        ["user-agent": .string("agent-secret"), "zoom": .number(2), "print-media": .bool(true)]))

    let described = harness.applet.describe()
    let text = String(decoding: try JSONEncoder().encode(described.payload), as: UTF8.self)

    XCTAssertFalse(text.contains("agent-secret"), text)

    let rebuilt = try BrowserApplet(
      restoring: described, dataStore: .nonPersistent(), services: .testing())
    let second = BrowserHarness(server: harness.server, applet: rebuilt, starting: false)
    defer { rebuilt.close() }

    rebuilt.start(origin: .restore)
    await second.host.until("the restored pane loads") {
      rebuilt.title == "A" && !rebuilt.tab.isLoading
    }

    XCTAssertTrue(rebuilt.tab.pageSettings.isDefault)
    XCTAssertTrue((rebuilt.tab.webView.customUserAgent ?? "").isEmpty)
    XCTAssertEqual(rebuilt.tab.webView.pageZoom, 1)
    XCTAssertNil(rebuilt.tab.webView.mediaType)
  }

  /// Catches settings that outlive the run in a tab that is never rebuilt. A tab no script touched
  /// keeps its web view at run end, so the reset must reach that view.
  func testRunEndResetsASettingsOnlyTabThatIsNotRebuilt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")
    let view = tab.webView

    _ = try driver.fields(
      settings(
        driver, on: reference,
        ["user-agent": .string("agent-x"), "zoom": .number(2), "print-media": .bool(true)]))

    XCTAssertEqual(view.pageZoom, 2)

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(tab.webView === view, "a tab no script touched was rebuilt")
    XCTAssertTrue((view.customUserAgent ?? "").isEmpty)
    XCTAssertEqual(view.pageZoom, 1)
    XCTAssertNil(view.mediaType)
    XCTAssertTrue(tab.pageSettings.isDefault)
  }

  /// Catches a reset a spared tab skips, or one that leaves the rebuilt tab's new view or its first
  /// load with the settings. A scripted tab holding unsent input keeps its web view, and its
  /// settings go back at run end. A scripted tab that is rebuilt has a new view with the browser's
  /// own zoom, and the load the rebuild starts sends the browser's own user agent. The order of the
  /// reset and the rebuild is not observable, so this proves the end state and no more.
  func testRunEndResetsASparedTabAndARebuiltTabFirstLoadsWithNoSettings() async throws {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (spared, sparedTab) = try await opened(driver, "/input", titled: "Input")

    let run = try driver.run("return 1", on: spared)

    _ = try await driver.outcome(of: run, on: spared)
    _ = try driver.fields(settings(driver, on: spared, ["zoom": .number(2)]))

    await harness.run("var e = document.getElementById('a'); e.focus(); e.select();")
    (sparedTab.webView as? any NSTextInputClient)?.insertText(
      "typed", replacementRange: NSRange(location: NSNotFound, length: 0))
    await harness.host.until("the tab holds unsent input") { sparedTab.hasUnsentInput }

    let (rebuilt, rebuiltTab) = try await opened(driver, "/a", titled: "A")
    let second = try driver.run("return 1", on: rebuilt)

    _ = try await driver.outcome(of: second, on: rebuilt)
    _ = try driver.fields(
      settings(driver, on: rebuilt, ["zoom": .number(3), "user-agent": .string("agent-x")]))

    let sparedView = sparedTab.webView
    let oldView = rebuiltTab.webView

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertTrue(sparedTab.webView === sparedView, "the tab with unsent input was rebuilt")
    XCTAssertEqual(sparedView.pageZoom, 1)
    XCTAssertTrue(sparedTab.pageSettings.isDefault)
    XCTAssertTrue(rebuiltTab.webView !== oldView, "the scripted tab was not rebuilt")

    await harness.eventually("the rebuilt tab loads its page again") {
      harness.count("GET", "/a") >= 2
    }

    let agent = harness.server.requests.last { $0.path == "/a" }?.headers["user-agent"]

    XCTAssertFalse(agent?.contains("agent-x") ?? false, "the first load after the rebuild used it")
    XCTAssertEqual(rebuiltTab.webView.pageZoom, 1, "the new view was built while the zoom held")
    XCTAssertTrue((rebuiltTab.webView.customUserAgent ?? "").isEmpty)
    XCTAssertTrue(rebuiltTab.pageSettings.isDefault)
  }

  /// Catches settings that outlive a revocation, which ends the run as the grant's end does.
  func testARevocationOfTheControlResetsPageSettings() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 1))

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = try driver.fields(settings(driver, on: reference, ["zoom": .number(2)]))

    harness.applet.controlDidChange(
      PaneControl(access: .remoteControlled, driver: .none, generation: 2))

    XCTAssertTrue(tab.pageSettings.isDefault)
    XCTAssertEqual(tab.webView.pageZoom, 1)
  }

  /// Catches a web view rebuilt in the middle of a live run that loses the controller's settings. A
  /// page that stops and reloads while the run lives comes back with them.
  func testAWebViewRebuiltDuringALiveRunKeepsTheSettings() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try await opened(driver, "/a", titled: "A")

    _ = try driver.fields(
      settings(driver, on: reference, ["user-agent": .string("agent-x"), "zoom": .number(2)]))

    let old = tab.webView

    await WebContent.crash(old, in: harness)
    await harness.eventually("the stopped message shows") { tab.isStopped }

    harness.applet.reload()

    await harness.eventually("the page is back") {
      tab.webView !== old && tab.pageTitle == "A" && !tab.isLoading
    }

    XCTAssertEqual(tab.webView.customUserAgent, "agent-x")
    XCTAssertEqual(tab.webView.pageZoom, 2)
  }
}

/// What a stand-in page claims as its content size, and the rects WebKit was asked to print.
@MainActor
private final class PageClaim {
  var size: CGSize
  var asked: [CGRect] = []

  init(size: CGSize) { self.size = size }
}
