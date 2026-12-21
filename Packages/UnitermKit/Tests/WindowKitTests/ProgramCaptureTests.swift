import AppKit
import AppletKit
import ControllerPackage
import PaneModel
import ProcessInspection
import ScriptHost
import ScriptWire
import SourceAccess
import StatusKit
import XCTest

@testable import WindowKit

/// An applet that captures for a program, as the real ones do: it refuses by the shared rules, applies
/// the tab scope to every tab the image shows, and checks the caller's read scope against its file.
/// Its image is noise, so a PNG of it spans several chunks. A test holds a capture open, or makes it
/// fail with a reason.
@MainActor
final class ProgramCapturingApplet: FakeApplet, PaneCapturing, UserFileSourcing {
  enum Mode {
    case immediate
    case held
  }

  var mode = Mode.immediate
  var failure: CaptureFailure?
  var clamped = false

  /// The density of the image it makes, when it is not the request's.
  var imageScale: CGFloat?
  var userFileSource: String?

  func userFileSource(of tab: AppletTabID) -> String? { userFileSource }

  /// True for an applet that draws any tab it has, as the terminal does. A viewer that draws only
  /// the selected tab refuses another with `unselected-tab`.
  var capturesAnyTab = true

  override init() {
    super.init()
    scopeIncludesSourceTab = true
  }
  private(set) var requests: [CaptureRequest] = []
  private var held: [@MainActor () -> Void] = []

  var heldCount: Int { held.count }

  func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    requests.append(request)

    let shown = request.target == .pane ? tabIDs : [request.tab ?? publishedTabs.selected]

    if let refusal = refusal(for: request)
      ?? request.scopeRefusal(shown: shown, scope: tabScope(of: request.caller))
      ?? readRefusal(for: request)
    {
      completion(.failure(refusal))
      return
    }

    if let failure {
      completion(.failure(failure))
      return
    }

    let result = CaptureResult.success(image(for: request))

    switch mode {
    case .immediate: completion(result)
    case .held: held.append { completion(result) }
    }
  }

  private func refusal(for request: CaptureRequest) -> CaptureFailure? {
    guard capturesAnyTab, request.target != .pane, let tab = request.tab else {
      return request.refusal(tabs: publishedTabs)
    }

    var selected = request
    selected.tab = publishedTabs.contains(tab) ? publishedTabs.selected : tab

    return selected.refusal(tabs: publishedTabs)
  }

  /// Completes the oldest held capture.
  func finish() {
    guard !held.isEmpty else { return }

    held.removeFirst()()
  }

  /// The image's pixel size is fixed, whatever scale the window asks for. A runner's display can be
  /// 1x or 2x, and the chunking and the run cap's checks need the same PNG size on either.
  func image(for request: CaptureRequest) -> CapturedImage {
    let width = 200
    let height = 160
    var bytes = [UInt8](repeating: 0, count: width * height * 4)

    for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }

    let image = bytes.withUnsafeMutableBytes { raw in
      CGContext(
        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    }

    return CapturedImage(image: image, scale: imageScale ?? request.scale, isClamped: clamped)
  }
}

/// A script's capture, through the window side of the host API and real windows. Each check names
/// the contract a script reads and the regression it catches.
@MainActor
final class ProgramCaptureTests: XCTestCase {
  private var fixture: ScriptingFixture!
  private var controller: MainWindowController!
  private var pane: ScriptPaneReference!
  private var applet: ProgramCapturingApplet!
  private let wake = WakeScheduler()
  private let power: Set<ControllerPermission> = [.paneControl, .paneCapture]

  /// The powers the caller holds right now. A test changes it while a capture waits.
  private lazy var heldNow = power
  private let grant = AppletCaller(grant: "connection 1")

  override func setUp() async throws {
    fixture = ScriptingFixture()
    fixture.make = { ProgramCapturingApplet() }

    (controller, pane) = try fixture.openWindow()
    applet = try XCTUnwrap(fixture.made.first as? ProgramCapturingApplet)
    controller.commands.screenshots.schedule = wake.schedule
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    fixture = nil
    controller = nil
    pane = nil
    applet = nil
  }

  private var service: ScreenshotService { controller.commands.screenshots }
  private var paneID: NodeID { NodeID(rawValue: pane.pane) }

  private func capture(
    _ target: ScriptCaptureTarget = .tab, _ place: ScriptTarget? = nil,
    as caller: ScriptCaller? = nil, powers: Set<ControllerPermission>? = nil,
    on applet: ProgramCapturingApplet? = nil, access: ReadAccess = .none,
    stillAllowed: @escaping @MainActor () throws -> Void = {}
  ) async throws -> [String: ScriptValue] {
    let target = target
    let value = try await fixture.scripting.capture(
      of: target, place: place ?? self.place(of: applet ?? self.applet, target),
      caller: caller ?? fixture.caller, source: Self.source(of: caller ?? fixture.caller),
      access: { access }, powers: { powers ?? self.heldNow }, stillAllowed: stillAllowed)

    guard case .record(let fields) = value else {
      XCTFail("expected a record, got \(value)")
      return [:]
    }

    return fields
  }

  /// The status source a program's own posts come from, as the script host names it for a caller.
  private static func source(of caller: ScriptCaller) -> ScriptSourceRequest {
    ScriptSourceRequest(
      key: "test-program-\(caller.connection)", name: "Build program \(caller.connection)",
      window: caller.window, pane: caller.pane?.rawValue)
  }

  /// The place a capture of the applet's pane names: its selected tab, or the pane for a pane
  /// capture.
  private func place(of applet: ProgramCapturingApplet, _ target: ScriptCaptureTarget)
    -> ScriptTarget
  {
    let id = paneID(of: applet)

    return target == .pane
      ? fixture.windows.target(window: pane.window, pane: id)
      : fixture.windows.target(window: pane.window, pane: id, tab: applet.publishedTabs.selected)
  }

  private func paneID(of applet: ProgramCapturingApplet) -> NodeID {
    controller.paneIDs.first { controller.paneArea.applet(for: $0) === applet } ?? paneID
  }

  private func failure(
    _ body: () async throws -> Any
  ) async -> ScriptCallError? {
    do {
      _ = try await body()
      return nil
    } catch let error as ScriptCallError {
      return error
    } catch {
      XCTFail("threw \(error)")
      return nil
    }
  }

  private func read(_ handle: String, as caller: ScriptCaller? = nil) throws -> [String:
    ScriptValue]
  {
    guard
      case .record(let fields) = try fixture.scripting.readCapture(
        handle: handle, offset: 0, caller: caller ?? fixture.caller)
    else { return [:] }

    return fields
  }

  private func texts() -> [String] { controller.statusCenter.history.map(\.text) }

  private func handle(_ fields: [String: ScriptValue]) throws -> String {
    guard case .string(let handle)? = fields["handle"] else {
      throw ScriptCallError.failed("no handle in \(fields)")
    }

    return handle
  }

  // MARK: The call

  /// Catches a capture whose PNG does not read back whole. The reply names a handle, the byte size,
  /// whether the image was clamped, and its scale. Reading from offset zero and then from each
  /// offset the last chunk reached joins to a valid PNG of exactly that size, in chunks no larger
  /// than a script reply holds, and an empty chunk ends the image. A read does not free the handle.
  func testAScriptCapturesATabAndItsPNGReadsBackInChunks() async throws {
    let scale = try XCTUnwrap(controller.window?.backingScaleFactor)
    let fields = try await capture()
    let handle = try handle(fields)

    XCTAssertEqual(fields["clamped"], .bool(false))
    XCTAssertEqual(fields["scale"], .number(Double(scale)))

    guard case .integer(let size)? = fields["size"] else { return XCTFail("no size") }

    var png = Data()
    var chunks = 0

    while true {
      guard
        case .record(let chunk) = try fixture.scripting.readCapture(
          handle: handle, offset: UInt64(png.count), caller: fixture.caller),
        case .bytes(let data)? = chunk["data"], case .integer(let offset)? = chunk["offset"]
      else { return XCTFail("a read answered no bytes") }

      XCTAssertEqual(Int(offset), png.count)
      XCTAssertLessThanOrEqual(data.count, 48 * 1024)

      if data.isEmpty { break }

      png.append(data)
      chunks += 1
    }

    XCTAssertEqual(png.count, Int(size))
    XCTAssertGreaterThan(chunks, 1, "the image fit one chunk, so the chunking went unproved")

    let info = try XCTUnwrap(PNGInfo(png))

    XCTAssertEqual(info.width, 200)
    XCTAssertEqual(info.height, 160)
    XCTAssertEqual(
      info.pixelsPerMeter, Int((72 * scale / 0.0254).rounded()),
      "the PNG records 72 dpi per point of the window's scale")
    XCTAssertEqual(applet.requests.last?.caller.identity, grant)
    XCTAssertEqual(applet.requests.last?.tab, applet.publishedTabs.selected)

    XCTAssertNotNil(try read(handle)["data"], "a read freed the handle")
  }

  /// Catches a capture that answers before its image is ready, or one that leaves the pane with no
  /// pending state. The call waits while the applet holds the image, the pane shows its pending
  /// state, and the reply comes with the handle once the image lands.
  func testTheReplyHoldsUntilTheImageIsReadyAndThePaneShowsItPending() async throws {
    applet.mode = .held

    var answered = false

    let call = Task {
      defer { answered = true }

      return try await self.capture()
    }

    let held = await waitUntil { self.applet.heldCount == 1 }

    XCTAssertTrue(held)
    XCTAssertEqual(controller.paneArea.paneView(for: paneID)?.capturePending, true)

    for _ in 0..<200 {
      await Task.yield()
      await Task.detached {}.value
    }

    XCTAssertFalse(answered, "the call answered while the applet still held the image")
    XCTAssertEqual(applet.heldCount, 1)

    applet.finish()

    let fields = try await call.value

    XCTAssertNotNil(fields["handle"])
    XCTAssertEqual(controller.paneArea.paneView(for: paneID)?.capturePending, false)
  }

  /// Catches a capture that runs without the capture grant. The refusal names the power, and the
  /// applet is never asked. A permission held at another edition is another permission, so an
  /// approval made before capture had commands holds none.
  func testACaptureWithoutTheGrantNamesThePower() async throws {
    for held: Set<ControllerPermission> in [
      [.paneControl], [.paneControl, ControllerPermission(.paneCapture, edition: 0)],
    ] {
      let error = await failure { try await self.capture(powers: held) }

      XCTAssertEqual(error?.kind, .refused)
      XCTAssertTrue(error?.text.contains("pane-capture") ?? false, error?.text ?? "")
    }

    XCTAssertEqual(applet.requests.count, 0)
  }

  /// Catches the capture call going unseen by the power check that asks a controller about a power
  /// it declared and does not yet hold.
  func testACaptureNeedsThePaneCapturePowerAndTheHostAsksAboutIt() {
    let tab = ScriptTarget.ownTab

    XCTAssertEqual(
      fixture.scripting.extraPower(for: .capture(of: .tab, place: tab), caller: fixture.caller),
      .paneCapture)
    XCTAssertNil(
      fixture.scripting.extraPower(
        for: .readCapture(handle: "h1", offset: 0), caller: fixture.caller))
  }

  // MARK: Where a capture may go

  /// Catches a capture that names the wrong kind of place. A pane capture names a pane and no tab,
  /// and one that names a tab is refused by name. A content or full-page capture that names no tab is
  /// refused by name too.
  func testAPaneCaptureNamesAPaneAndATabCaptureNamesATab() async throws {
    let tab = place(of: applet, .tab)
    let paneTarget = place(of: applet, .pane)

    let pane = await failure { try await self.capture(.pane, tab) }
    let tabWithPane = await failure { try await self.capture(.tab, paneTarget) }
    let fullPage = await failure { try await self.capture(.fullPage, paneTarget) }
    let own = await failure { try await self.capture(.pane, .ownTab) }

    for error in [pane, tabWithPane, fullPage, own] {
      XCTAssertEqual(error?.kind, .badArgument, error?.text ?? "")
    }

    XCTAssertTrue(pane?.text.contains("names a pane, and no tab") ?? false, pane?.text ?? "")
    XCTAssertTrue(tabWithPane?.text.contains("names a tab") ?? false, tabWithPane?.text ?? "")
    XCTAssertEqual(applet.requests.count, 0)

    let whole = try await capture(.pane, paneTarget)

    XCTAssertNotNil(whole["handle"])
    XCTAssertEqual(applet.requests.last?.target, .pane)
    XCTAssertNil(applet.requests.last?.tab)
  }

  /// Catches a capture of a pane outside the program's targets. A pane the user opened and did not
  /// connect answers as one that is not open, so the answer tells nothing.
  func testAPaneOutsideTheProgramsTargetsIsRefused() async throws {
    let other = ProgramCapturingApplet()
    let id = try controller.paneArea.split(controller.focusedPane, .row, adding: other)
    let target = fixture.windows.target(
      window: pane.window, pane: id, tab: other.publishedTabs.selected)
    let paneTarget = fixture.windows.target(window: pane.window, pane: id)

    for (of, place) in [(ScriptCaptureTarget.tab, target), (.pane, paneTarget)] {
      let error = await failure { try await self.capture(of, place) }

      XCTAssertEqual(error?.kind, .notFound, "\(of)")
    }

    XCTAssertEqual(other.requests.count, 0)
  }

  /// Catches a script that captures a tab it did not open. The script runs in the pane's second
  /// tab, which counts as its own. Its capture of that tab by the own-tab alias works, and it keeps
  /// working after the user selects another tab. The user's first tab is refused with the scope's
  /// reason, and so is a pane capture, since the tab bar shows that tab's title.
  func testAScriptCapturesItsSourceTabAndIsRefusedItsSiblings() async throws {
    applet.tabCount = 2
    applet.tabOwners = [applet.tabID(0): AppletCaller(grant: "connection 99")]

    let root = ProcessIdentity(pid: 4242, started: 1)

    controller.sessionTabs[root] = (paneID, applet.tabID(1), 1)

    let script = ScriptCaller(
      connection: 1, window: pane.window, pane: paneID, root: root)

    let own = try await capture(.tab, .ownTab, as: script)

    XCTAssertNotNil(own["handle"])
    XCTAssertEqual(applet.requests.last?.tab, applet.tabID(1))
    XCTAssertEqual(applet.requests.last?.caller.sourceTab, applet.tabID(1))

    applet.selectedTabIndex = 0

    let after = try await capture(.tab, .ownTab, as: script)

    XCTAssertNotNil(after["handle"], "the source tab stopped working after a switch")

    let sibling = fixture.windows.target(
      window: pane.window, pane: paneID, tab: applet.tabID(0))
    let named = await failure { try await self.capture(.tab, sibling, as: script) }
    let bar = await failure {
      try await self.capture(.pane, self.place(of: self.applet, .pane), as: script)
    }

    for error in [named, bar] {
      XCTAssertEqual(error?.kind, .refused, error?.text ?? "")
      XCTAssertTrue(error?.text.hasPrefix("outside-tab-scope:") ?? false, error?.text ?? "")
    }

    controller.sessionTabs[root] = nil

    let lost = await failure { try await self.capture(.tab, .ownTab, as: script) }

    XCTAssertEqual(lost?.kind, .refused, "a root with no tab names none")
  }

  /// Catches an external program that reaches a tab it did not open. It runs in no tab, so it has no
  /// source tab, and its scope is the tabs it opened. In a pane it owns, its own tab works and a tab
  /// the user opened there is refused, including a pane capture that would show the user's title.
  func testAnExternalProgramIsRefusedATabOutsideTheTabsItOpened() async throws {
    let owned = try await fixture.openOwned(beside: pane)
    let ownedApplet = try XCTUnwrap(fixture.made.last as? ProgramCapturingApplet)

    ownedApplet.tabCount = 2
    ownedApplet.tabOwners = [ownedApplet.tabID(0): grant]

    let external = ScriptCaller(connection: 1, source: .external(window: pane.window))
    let ownTab = fixture.windows.target(
      window: pane.window, pane: owned, tab: ownedApplet.tabID(0))
    let userTab = fixture.windows.target(
      window: pane.window, pane: owned, tab: ownedApplet.tabID(1))
    let wholePane = fixture.windows.target(window: pane.window, pane: owned)

    let works = try await capture(.tab, ownTab, as: external, on: ownedApplet)

    XCTAssertNotNil(works["handle"])

    for (of, place) in [(ScriptCaptureTarget.tab, userTab), (.pane, wholePane)] {
      let error = await failure {
        try await self.capture(of, place, as: external, on: ownedApplet)
      }

      XCTAssertTrue(
        error?.text.hasPrefix("outside-tab-scope:") ?? false, "\(of): \(error?.text ?? "")")
    }
  }

  /// Catches a capture that shows a file the program may not read. The pane shows the user's file,
  /// and a program whose read scope does not hold it is refused by name, through the same scope the
  /// viewer's replies use. A scope that holds the file gets the image.
  func testAProgramIsRefusedAFileItsReadScopeDoesNotHold() async throws {
    applet.userFileSource = "/synthetic/user/photo.png"

    let held = try ReadScope(directories: ["/synthetic/user"])
    let error = await failure { try await self.capture(access: .none) }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertTrue(error?.text.hasPrefix("outside-read-scope:") ?? false, error?.text ?? "")

    let fine = try await capture(access: ReadAccess(scope: held))

    XCTAssertNotNil(fine["handle"])
    XCTAssertEqual(applet.requests.last?.caller.access, ReadAccess(scope: held))
  }

  // MARK: Results

  /// Catches a result that stays past its bound. A tab holds sixteen handles, and the seventeenth
  /// capture is refused as busy with a way out. A discard frees a slot. A result over the per-result
  /// cap, and one that takes a run over its cap, are refused with the cap's reason, and neither
  /// keeps a slot. Another grant's handle is never readable or discardable.
  func testResultsAreCappedPerTabPerResultAndPerRun() async throws {
    var handles: [String] = []

    for _ in 0..<16 { handles.append(try handle(try await capture())) }

    let full = await failure { try await self.capture() }

    XCTAssertEqual(full?.kind, .busy)
    XCTAssertTrue(full?.text.contains("discard-capture") ?? false, full?.text ?? "")

    _ = try fixture.scripting.discardCapture(handle: handles[0], caller: fixture.caller)

    let again = try await capture()

    XCTAssertNotNil(again["handle"])

    var small = ResultLimits()
    small.bytesPerResult = 1000
    controller.programCaptures = ProgramCaptureHandles(limits: small)

    let big = await failure { try await self.capture() }

    XCTAssertEqual(big?.kind, .failed)
    XCTAssertTrue(big?.text.contains("1000") ?? false, big?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0, "a refused result kept its slot")

    var perRun = ResultLimits()
    perRun.bytesPerRun = 150_000
    controller.programCaptures = ProgramCaptureHandles(limits: perRun)

    _ = try await capture()

    let over = await failure { try await self.capture() }

    XCTAssertEqual(over?.kind, .failed)
    XCTAssertTrue(over?.text.contains("150000") ?? false, over?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 1)
  }

  /// Catches a window whose captures and whose panes' results are counted apart. A grant's run cap
  /// and a tab's handle cap hold across both only when the window hands one budget to its own
  /// capture store and to every applet it hosts. The applet that took the pane holds the same
  /// budget object as the capture store.
  func testTheWindowCountsItsCapturesAndItsPanesResultsInOneBudget() {
    XCTAssertTrue(applet.sharedBudget === controller.resultBudget)
    XCTAssertTrue(controller.programCaptures.store.budget === controller.resultBudget)
    XCTAssertTrue(controller.resultBudget === fixture.windows.resultBudget)
  }

  /// Catches two programs spending one cap. A driver's owner number is what names its grant, and a
  /// window that counted its own numbers gave two windows' drivers the same one, so the app-wide
  /// budget summed them as one grant. The window set issues one counter, so the numbers differ, the
  /// grants differ, and one driver's results never fill the other's cap.
  func testTwoDriversInTwoWindowsDoNotShareARunCap() throws {
    let second = try fixture.windows.open()
    let first = controller.nextDriverOwner()
    let other = second.nextDriverOwner()

    XCTAssertNotEqual(first, other, "two windows issued the same driver owner number")

    var small = ResultLimits()

    small.bytesPerRun = 100

    controller.programCaptures = ProgramCaptureHandles(
      limits: small, budget: controller.resultBudget)
    second.programCaptures = ProgramCaptureHandles(limits: small, budget: second.resultBudget)

    let one = AppletCaller(grant: GroupOwner(driver: first).description)
    let two = AppletCaller(grant: GroupOwner(driver: other).description)
    let slot = try controller.programCaptures.store.reserve(owner: one, tab: .make(), kind: .driver)

    XCTAssertEqual(controller.programCaptures.store.complete(slot, with: Data(count: 90)), 90)

    let mine = try second.programCaptures.store.reserve(owner: two, tab: .make(), kind: .driver)

    XCTAssertEqual(
      second.programCaptures.store.complete(mine, with: Data(count: 90)), 90,
      "another driver's results filled this one's cap")
  }

  /// Catches a run cap that each window counts alone. The docs promise one program's results
  /// together stay under one cap, and a program may work in every window its run opened. A grant
  /// that keeps part of the cap in one window's captures is refused the rest in another's, and a
  /// result in either window frees the share when it is discarded.
  func testOneGrantsResultsInTwoWindowsShareTheRunCap() throws {
    let second = try fixture.windows.open()

    XCTAssertTrue(second.resultBudget === controller.resultBudget)

    var small = ResultLimits()

    small.bytesPerRun = 100

    controller.programCaptures = ProgramCaptureHandles(
      limits: small, budget: controller.resultBudget)
    second.programCaptures = ProgramCaptureHandles(limits: small, budget: second.resultBudget)

    let grant = AppletCaller(grant: "connection 1")
    let tab = AppletTabID.make()
    let first = try controller.programCaptures.store.reserve(owner: grant, tab: tab, kind: .script)

    XCTAssertEqual(controller.programCaptures.store.complete(first, with: Data(count: 60)), 60)

    let other = try second.programCaptures.store.reserve(
      owner: grant, tab: .make(), kind: .script)

    XCTAssertNil(second.programCaptures.store.complete(other, with: Data(count: 60)))

    try controller.programCaptures.store.discard(first, by: grant)

    let again = try second.programCaptures.store.reserve(
      owner: grant, tab: .make(), kind: .script)

    XCTAssertEqual(second.programCaptures.store.complete(again, with: Data(count: 60)), 60)
  }

  /// Catches a handle that another grant can read or free. A handle is its grant's alone, so a second
  /// connection's read and discard answer as for a handle that is gone, and the first grant's handle
  /// reads on until it discards it.
  func testAnotherGrantNeverReadsOrDiscardsAHandle() async throws {
    let handle = try handle(try await capture())
    let other = ScriptCaller(connection: 2, window: pane.window, pane: paneID)

    XCTAssertThrowsError(try read(handle, as: other)) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .notFound)
    }

    XCTAssertThrowsError(try fixture.scripting.discardCapture(handle: handle, caller: other)) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .notFound)
    }

    XCTAssertNotNil(try read(handle)["data"])

    _ = try fixture.scripting.discardCapture(handle: handle, caller: fixture.caller)

    XCTAssertThrowsError(try read(handle)) {
      XCTAssertEqual(($0 as? ScriptCallError)?.kind, .notFound, "a discarded handle reads")
    }
  }

  /// Catches a reply that hides a cut image. A program's reply says `clamped`.
  func testTheReplySaysWhenTheImageWasClamped() async throws {
    applet.clamped = true

    let fields = try await capture()

    XCTAssertEqual(fields["clamped"], .bool(true))
  }

  /// Catches a script reply whose `scale` is the window's, not the image's. The applet makes an
  /// image at a density the window does not have. The reply's `scale` must equal the density the
  /// PNG's own pHYs chunk records, which the test reads from the bytes.
  func testTheReplysScaleIsTheDensityTheImageRecords() async throws {
    let window = try XCTUnwrap(controller.window?.backingScaleFactor)
    let own: CGFloat = window == 3 ? 2 : 3

    applet.imageScale = own

    let fields = try await capture()
    let handle = try handle(fields)

    guard
      case .record(let chunk) = try fixture.scripting.readCapture(
        handle: handle, offset: 0, caller: fixture.caller),
      case .bytes(let data)? = chunk["data"]
    else { return XCTFail("no bytes") }

    let info = try XCTUnwrap(PNGInfo(data), "the first chunk holds the PNG's header chunks")
    let recorded = Double(try XCTUnwrap(info.pixelsPerMeter)) * 0.0254 / 72

    guard case .number(let scale)? = fields["scale"] else { return XCTFail("no scale") }

    XCTAssertEqual(scale, recorded, accuracy: 0.01)
    XCTAssertEqual(scale, Double(own), accuracy: 0.01)
    XCTAssertNotEqual(scale, Double(window), "the reply took the window's scale")
  }

  /// Catches a completed result nobody read that outlives its pane or its run. Pane close frees it,
  /// and so does the grant's end. Each leaves the store empty.
  func testPaneCloseAndRunEndFreeAFinishedResultThatWasNeverRead() async throws {
    let otherPane = try await fixture.openOwned(beside: pane)
    let other = try XCTUnwrap(fixture.made.last as? ProgramCapturingApplet)

    let held = try handle(
      try await capture(
        .tab,
        fixture.windows.target(
          window: pane.window, pane: otherPane, tab: other.publishedTabs.selected),
        on: other))

    XCTAssertTrue(controller.programCaptures.isHeld(held))

    controller.closePane(otherPane, appletEnded: false)

    XCTAssertFalse(controller.programCaptures.isHeld(held), "a closed pane kept its result")
    XCTAssertEqual(controller.programCaptures.store.count, 0)

    _ = try await capture()

    XCTAssertEqual(controller.programCaptures.store.count, 1)

    controller.controllerEnded(1)

    XCTAssertEqual(controller.programCaptures.store.count, 0, "a run's end kept its result")
  }

  // MARK: Pending

  /// Catches a pending capture that the user's cancel leaves running. The program's call fails with
  /// the cancelled reason, the slot is freed, the pane stops showing pending, and the user is not told
  /// of a cancel they made.
  func testTheUsersCancelFailsTheProgramsPendingCapture() async throws {
    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.cancelScreenshot(of: paneID)

    let error = await failure { try await call.value }

    XCTAssertTrue(error?.text.hasPrefix("cancelled:") ?? false, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
    XCTAssertEqual(controller.paneArea.paneView(for: paneID)?.capturePending, false)
    XCTAssertFalse(texts().contains { $0.contains("No screenshot") }, "a cancel raised a notice")
  }

  /// Catches a pending capture that never ends. The time bound fails the call with its reason, frees
  /// the slot, and tells the user once, naming the pane and the program. The clock is injected.
  func testTheTimeBoundFailsAPendingCaptureAndTellsTheUser() async throws {
    applet.mode = .held
    applet.title = "Build output"

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    wake.fire()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .failed)
    XCTAssertTrue(error?.text.hasPrefix("timed-out:") ?? false, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)

    let notices = texts().filter { $0.contains("No screenshot") }

    XCTAssertEqual(notices.count, 1)
    XCTAssertTrue(notices[0].contains("Build output"), notices[0])
    XCTAssertTrue(notices[0].contains("connection 1"), "the notice names the requester")
  }

  /// Catches a revocation that leaves a pending capture running. The grant's end fails the call and
  /// frees its slot at once, and a pane close does the same. Neither tells the user of a capture they
  /// ended themselves.
  func testRevocationAndPaneCloseFailAPendingCapture() async throws {
    applet.mode = .held

    let revoked = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.controllerEnded(1)

    let first = await failure { try await revoked.value }

    XCTAssertEqual(first?.kind, .ended, first?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)

    let otherPane = try await fixture.openOwned(beside: pane)
    let other = try XCTUnwrap(fixture.made.last as? ProgramCapturingApplet)

    other.mode = .held

    let target = fixture.windows.target(
      window: pane.window, pane: otherPane, tab: other.publishedTabs.selected)
    let closing = Task { try await self.capture(.tab, target, on: other) }

    _ = await waitUntil { other.heldCount == 1 }

    controller.closePane(otherPane, appletEnded: false)

    let second = await failure { try await closing.value }

    XCTAssertEqual(second?.kind, .ended, second?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
    XCTAssertFalse(texts().contains { $0.contains("No screenshot") })
  }

  /// Catches a capture that lands after its authority is gone. The check runs as the image lands, and
  /// a refusal there frees the slot, so a program that lost its power meanwhile gets nothing.
  func testACaptureThatFailsTheAuthorityCheckAtCompletionFreesItsSlot() async throws {
    applet.mode = .held

    var allowed = true

    let call = Task {
      try await self.capture(stillAllowed: {
        if !allowed { throw ScriptCallError.refused("the run ended") }
      })
    }

    _ = await waitUntil { self.applet.heldCount == 1 }
    XCTAssertEqual(controller.programCaptures.store.count, 1, "the slot is reserved at the start")

    allowed = false
    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertTrue(error?.text.contains("the run ended") ?? false, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
  }

  /// Catches a program's pending capture that stops the user's own capture of the pane, which
  /// ADR-14 P15 forbids. With a program's capture pending, the user's starts at once with no notice
  /// that one is already running, and the applet holds both. A second program capture of the pane is
  /// refused as busy.
  func testAProgramsPendingCaptureNeverRefusesTheUsers() async throws {
    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.takeScreenshot(of: paneID, target: .tab, action: .copy)

    XCTAssertEqual(applet.heldCount, 2, "the user's capture was refused")
    XCTAssertFalse(texts().contains { $0.contains("already being taken") })

    let second = await failure { try await self.capture() }

    XCTAssertEqual(second?.kind, .busy, second?.text ?? "")
    XCTAssertEqual(applet.requests.count, 2, "a second program capture reached the applet")

    service.cancel(
      ScreenshotService.Key(
        window: ObjectIdentifier(controller), pane: paneID, requester: .user))
    applet.finish()

    _ = try await call.value
  }

  // MARK: What the user sees

  /// Catches a refusal that shows the user something. A capture refused before it starts, for its
  /// scope or its read scope, replies to the program alone: no notice is posted, and the pane never
  /// shows a pending state.
  func testARefusalBeforeTheCaptureStartsShowsNothing() async throws {
    applet.tabCount = 2
    applet.tabOwners = [applet.tabID(0): AppletCaller(grant: "connection 99")]
    applet.selectedTabIndex = 0

    var pendingStates: [Bool] = []
    let view = try XCTUnwrap(controller.paneArea.paneView(for: paneID))
    let before = texts().count

    let observed = Task { @MainActor in
      while !Task.isCancelled {
        pendingStates.append(view.capturePending)
        await Task.yield()
      }
    }

    let error = await failure { try await self.capture() }

    observed.cancel()

    XCTAssertTrue(error?.text.hasPrefix("outside-tab-scope:") ?? false, error?.text ?? "")
    XCTAssertEqual(texts().count, before, "a refusal raised a notice")
    XCTAssertFalse(pendingStates.contains(true), "a refusal showed a pending state")
    XCTAssertFalse(service.isPending(window: ObjectIdentifier(controller), pane: paneID))
  }

  /// Catches a page-blocked failure that loses the waiting tab on its way to a caller. The applet
  /// names the tab whose dialog waits. The program's error carries its words whole after the
  /// reason's name, and the user's notice of the program's failure and the user's own screenshot
  /// line carry them after the pane's name.
  func testAPageBlockedFailureCarriesTheWaitingTabToEveryCaller() async throws {
    let words = "the page waits on a dialog in the tab \u{201C}Opener\u{201D}. Answer it there."

    applet.failure = CaptureFailure(pageBlocked: .tab("Opener"))
    applet.title = "Pop-up"

    let error = await failure { try await self.capture() }

    XCTAssertEqual(error?.kind, .failed)
    XCTAssertEqual(error?.text, "page-blocked: " + words)

    let notices = texts().filter { $0.contains("No screenshot") }

    XCTAssertEqual(notices.count, 1)
    XCTAssertTrue(notices.first?.hasSuffix(": " + words) == true, "\(notices)")

    controller.takeScreenshot(of: paneID, target: .tab, action: .copy)

    let line = await waitUntil {
      self.texts().contains { $0.hasPrefix("No screenshot of") && !$0.contains(" for ") }
    }

    XCTAssertTrue(line, "the user's screenshot posted no failure: \(texts())")
    XCTAssertTrue(
      texts().contains { $0.hasPrefix("No screenshot of") && $0.hasSuffix("\u{201D}: " + words) },
      "\(texts())")
  }

  /// Catches a notice that tells the user only what a program may hear. The applet may name the
  /// waiting tab to the user while the program hears only that it is in another pane. The program's
  /// error keeps its own words, and the user's notice names the tab.
  func testAPageBlockedNoticeNamesTheTabTheProgramMayNotHearOf() async throws {
    applet.failure = CaptureFailure(pageBlocked: .otherPane, user: .tab("Opener"))
    applet.title = "Pop-up"

    let error = await failure { try await self.capture() }

    XCTAssertEqual(
      error?.text,
      "page-blocked: the page waits on a dialog in a tab in another pane. Answer it there.")

    let notices = texts().filter { $0.contains("No screenshot") }

    XCTAssertEqual(notices.count, 1)
    XCTAssertTrue(
      notices.first?.hasSuffix(
        ": the page waits on a dialog in the tab \u{201C}Opener\u{201D}. Answer it there.") == true,
      "\(notices)")
  }

  /// Catches a capture-failure notice posted as the host. The host's own lines are never budgeted, so
  /// a controller that fails captures in many panes would raise one for each. The notice is posted
  /// under the program's own status source, which the bar labels with the program and the per-source
  /// budget counts.
  func testTheFailureNoticeIsPostedUnderTheProgramsOwnSource() async throws {
    applet.failure = CaptureFailure(.renderFailed)
    applet.title = "Logs"

    _ = await failure { try await self.capture() }

    let notice = try XCTUnwrap(
      controller.statusCenter.history.last { $0.text.contains("No screenshot") })
    let expected = Self.source(of: fixture.caller)

    guard case .script(_, let name, let notified) = notice.source else {
      return XCTFail("the notice came from \(notice.source)")
    }

    XCTAssertEqual(name, expected.name)
    XCTAssertEqual(notified, expected.pane)
    XCTAssertNotEqual(notice.source.label, "uniterm")
  }

  /// Catches a controller that retries a failing capture and raises a notice for each try. The first
  /// failure tells the user, naming the pane and the program. The next two reach only their replies,
  /// and each reply carries the reason. Once the grant ends, a later failure may tell the user again.
  func testARetryingControllerPostsOneNoticePerPanePerRun() async throws {
    applet.failure = CaptureFailure(.renderFailed)
    applet.title = "Logs"

    for _ in 0..<3 {
      let error = await failure { try await self.capture() }

      XCTAssertEqual(error?.kind, .failed)
      XCTAssertTrue(error?.text.hasPrefix("render-failed:") ?? false, error?.text ?? "")
    }

    var notices = texts().filter { $0.contains("No screenshot") }

    XCTAssertEqual(notices.count, 1)
    XCTAssertTrue(notices[0].contains("Logs"), notices[0])
    XCTAssertTrue(notices[0].contains("connection 1"), notices[0])

    controller.controllerEnded(1)
    _ = await failure { try await self.capture() }

    notices = texts().filter { $0.contains("No screenshot") }

    XCTAssertEqual(notices.count, 2, "a new run was never told of its first failure")
  }

  // MARK: Checks as the image lands

  /// Catches a capture that lands after the program lost its power. The check as the image lands
  /// asks the held powers again, so a power taken away while the applet drew refuses the reply and
  /// frees the slot. Pane control alone is not enough.
  func testAPowerLostWhileTheImageDrawsRefusesTheReply() async throws {
    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    heldNow = [.paneControl]
    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertTrue(error?.text.contains("pane-capture") ?? false, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
  }

  /// Catches a capture that lands on a place the call no longer names. A script's own-tab alias
  /// follows the session's tab, so when the session moves to another tab while the applet draws, the
  /// image is of a tab the call did not name. The reply is refused as a place that is not there, and
  /// the slot is freed.
  func testATargetThatResolvesElsewhereWhenTheImageLandsIsRefused() async throws {
    applet.tabCount = 2
    applet.mode = .held

    let root = ProcessIdentity(pid: 4242, started: 1)

    controller.sessionTabs[root] = (paneID, applet.tabID(1), 1)

    let script = ScriptCaller(connection: 1, window: pane.window, pane: paneID, root: root)
    let call = Task { try await self.capture(.tab, .ownTab, as: script) }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.sessionTabs[root] = (paneID, applet.tabID(0), 1)
    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .notFound, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
  }

  /// Catches a capture that lands after the pane's control changed in a way that raised no
  /// notification of its own. The generation the call started under is read again, and a new one
  /// refuses the reply. A bump made straight on the table leaves the pane's pending captures running,
  /// so only this check can refuse it.
  func testAControlGenerationThatChangedWhileTheImageDrewRefusesTheReply() async throws {
    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    _ = controller.paneControls.bump(paneID)
    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertTrue(error?.text.contains("control changed") ?? false, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
  }

  /// Catches a change of the pane's control that leaves a program's capture running. Disconnecting or
  /// reconnecting the pane pushes a new control to it, and a pending capture of it ends at once with
  /// the ended kind, with no wait for the applet or the time bound. Its slot is freed.
  func testAChangeOfThePanesControlEndsAPendingCaptureAtOnce() async throws {
    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.pushControl(controller.paneControls.bump(paneID), to: paneID)

    let endedAtOnce =
      !service.isPending(window: ObjectIdentifier(controller), pane: paneID)
      && controller.programCaptures.store.count == 0

    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertTrue(endedAtOnce, "the capture kept running after the control changed")
    XCTAssertEqual(error?.kind, .ended, error?.text ?? "")
  }

  /// Catches a window that closes with a program's capture still pending. Closing the window closes
  /// each pane, which ends the capture with the ended kind and frees what the program kept.
  func testClosingTheWindowEndsAPendingCaptureAndFreesWhatWasKept() async throws {
    let kept = try handle(try await capture())

    XCTAssertTrue(controller.programCaptures.isHeld(kept))

    applet.mode = .held

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.window?.close()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .ended, error?.text ?? "")
    XCTAssertEqual(controller.programCaptures.store.count, 0)
    XCTAssertFalse(controller.programCaptures.isHeld(kept))
  }

  /// Catches one notice that covers every pane a grant fails in. The allowance is spent for a pane
  /// and a grant, so a failure in a second pane tells the user too, and a second failure in either
  /// stays quiet.
  func testTheNoticeAllowanceIsPerPane() async throws {
    applet.failure = CaptureFailure(.renderFailed)

    let otherPane = try await fixture.openOwned(beside: pane)
    let other = try XCTUnwrap(fixture.made.last as? ProgramCapturingApplet)

    other.failure = CaptureFailure(.renderFailed)

    let target = fixture.windows.target(
      window: pane.window, pane: otherPane, tab: other.publishedTabs.selected)

    _ = await failure { try await self.capture() }
    _ = await failure { try await self.capture(.tab, target, on: other) }
    _ = await failure { try await self.capture() }
    _ = await failure { try await self.capture(.tab, target, on: other) }

    XCTAssertEqual(texts().filter { $0.contains("No screenshot") }.count, 2)
  }

  // MARK: Kinds of caller

  /// Catches a handle read or freed by the other kind of caller. A result is kept in the form its
  /// caller reads, so a handle reserved for an exec driver is refused to a script, for a read and
  /// for a discard, and the driver reads and frees it.
  func testAHandleReservedForOneKindOfCallerIsRefusedToTheOther() throws {
    let handles = ProgramCaptureHandles()
    let tab = AppletTabID.make()
    let handle = try handles.reserve(owner: grant, pane: paneID, tab: tab, kind: .driver)

    XCTAssertTrue(handles.store.complete(handle, with: Data([1, 2, 3])) != nil)

    XCTAssertThrowsError(try handles.read(handle, by: grant, kind: .script, offset: 0)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .refused)
    }

    XCTAssertThrowsError(try handles.discard(handle, by: grant, kind: .script)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .refused)
    }

    XCTAssertTrue(handles.isHeld(handle))

    guard case .chunk(let data, _) = try handles.read(handle, by: grant, kind: .driver, offset: 0)
    else { return XCTFail("the driver could not read its own handle") }

    XCTAssertEqual(data, Data([1, 2, 3]))

    try handles.discard(handle, by: grant, kind: .driver)

    XCTAssertFalse(handles.isHeld(handle))
  }

  /// Catches a pane-control change that ends the capture of the caller it keeps, and one that spares
  /// another caller's. A driver's own capture of its anchor lives through the anchor's control
  /// changes. Any other caller's capture of the same pane ends at once. The caller kept is the
  /// capture's own owner in the first half, and a stranger in the second.
  func testKeepingASlotLeavesOnlyThatCallersCaptureAlone() async throws {
    applet.mode = .held

    let owner = AppletCaller(grant: GroupOwner(connection: fixture.caller.connection).description)
    let stranger = AppletCaller(grant: "someone else")

    let call = Task { try await self.capture() }
    _ = await waitUntil { self.applet.heldCount == 1 }

    controller.programCapturesEnded(pane: paneID, keeping: owner)

    XCTAssertTrue(
      service.isPending(window: ObjectIdentifier(controller), pane: paneID),
      "the kept caller's capture ended")
    XCTAssertEqual(controller.programCaptures.store.count, 1)

    controller.programCapturesEnded(pane: paneID, keeping: stranger)

    XCTAssertFalse(
      service.isPending(window: ObjectIdentifier(controller), pane: paneID),
      "another caller's capture was kept")
    XCTAssertEqual(controller.programCaptures.store.count, 0)

    applet.finish()

    let error = await failure { try await call.value }

    XCTAssertEqual(error?.kind, .ended, error?.text ?? "")
  }

  /// Catches a slot release that frees the slot of the caller it keeps, or keeps another caller's.
  func testReleasingAPaneKeepsOnlyTheNamedCallersSlots() throws {
    let handles = ProgramCaptureHandles()
    let tab = AppletTabID.make()
    let kept = AppletCaller(grant: "driver")
    let other = AppletCaller(grant: "script")

    let mine = try handles.reserve(owner: kept, pane: paneID, tab: tab, kind: .driver)
    let theirs = try handles.reserve(owner: other, pane: paneID, tab: tab, kind: .script)

    handles.release(pane: paneID, keeping: kept)

    XCTAssertTrue(handles.isHeld(mine))
    XCTAssertFalse(handles.isHeld(theirs))
  }
}
