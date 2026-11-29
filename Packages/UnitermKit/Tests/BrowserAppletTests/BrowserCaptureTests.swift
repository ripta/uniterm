import AppKit
import AppletKit
import AppletTestSupport
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// The browser's screenshots against a real web view and a local server. Each check reads pixels,
/// since a web view that draws in another process would still return an image.
@MainActor
final class BrowserCaptureTests: XCTestCase {
  /// Three stacked sections of known color, a fixed square, a transformed square, and a canvas, so
  /// each layer kind has a known place on a page 3000 points long.
  private nonisolated static let tallPage = """
    <title>Tall</title><style>body{margin:0}
    .s{width:600px;height:1000px}
    #fx{position:fixed;top:0;left:0;width:60px;height:60px;background:#ffff00}
    #tf{position:absolute;top:2300px;left:0;width:100px;height:100px;background:#00ffff;
      transform:translate(300px,50px)}
    #cv{position:absolute;top:2600px;left:0}
    </style><body>
    <div class=s style="background:#ff0000"></div><div class=s style="background:#00ff00"></div>
    <div class=s style="background:#0000ff"></div>
    <div id=fx></div><div id=tf></div><canvas id=cv width=100 height=100></canvas>
    <script>var c=document.getElementById('cv').getContext('2d');
    c.fillStyle='#ff00ff';c.fillRect(0,0,100,100);</script></body>
    """

  private static let red: [UInt8] = [255, 0, 0]
  private static let green: [UInt8] = [0, 255, 0]
  private static let blue: [UInt8] = [0, 0, 255]
  private static let yellow: [UInt8] = [255, 255, 0]
  private static let cyan: [UInt8] = [0, 255, 255]
  private static let magenta: [UInt8] = [255, 0, 255]

  private func make(_ html: String = BrowserCaptureTests.tallPage) async throws -> BrowserHarness {
    let harness = try await BrowserHarness.make(hosting: .window) { _ in
      FixtureServer.Response(status: 200, headers: Pages.noStore, body: Data(html.utf8))
    }

    await harness.load("/", expecting: "Tall")

    harness.applet.content.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    harness.applet.content.layoutSubtreeIfNeeded()

    return harness
  }

  private func capture(
    _ applet: BrowserApplet, _ request: CaptureRequest
  ) async -> CaptureResult {
    await withCheckedContinuation { continuation in
      applet.capture(request) { continuation.resume(returning: $0) }
    }
  }

  private func image(
    _ applet: BrowserApplet, _ target: CaptureTarget, scale: CGFloat = 2
  ) async throws -> CapturedImage {
    try await capture(applet, CaptureRequest(target: target, scale: scale)).get()
  }

  // MARK: Viewport

  /// Catches a tab capture that holds the toolbar, a pane capture that leaves it out, or a web
  /// view drawn blank. The tab image is the web view's area and starts with the page's red. The
  /// pane image is the whole view, its top rows are the toolbar and not the page, and the page
  /// sits below them.
  func testATabCaptureIsThePageAndAPaneCaptureAddsTheToolbar() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let content = harness.applet.content
    let web = harness.tab.webView
    let tab = try await image(harness.applet, .tab)
    let pane = try await image(harness.applet, .pane)
    let tabPixels = CapturePixels(tab.image)
    let panePixels = CapturePixels(pane.image)

    XCTAssertEqual(tab.image.width, 1200)
    XCTAssertEqual(tab.image.height, Int(web.frame.height * 2))
    XCTAssertTrue(tabPixels.isNear(100, 200, Self.red), "\(tabPixels.pixel(100, 200))")
    XCTAssertFalse(tab.isClamped)

    XCTAssertEqual(pane.image.width, 1200)
    XCTAssertEqual(pane.image.height, Int(content.bounds.height * 2))
    XCTAssertFalse(panePixels.isNear(600, 6, Self.red), "the toolbar is missing")

    let toolbarRows = Int((content.bounds.height - web.frame.maxY) * 2)

    XCTAssertGreaterThan(toolbarRows, 20)
    XCTAssertTrue(panePixels.isNear(100, toolbarRows + 200, Self.red), "the page is not below it")
  }

  /// Catches a tab bar that shows in a tab capture. With two tabs the bar takes room above the
  /// toolbar, and only the pane capture is taller for it.
  func testTheTabBarAppearsInThePaneCaptureOnly() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let first = try await image(harness.applet, .pane)

    harness.applet.openTab()
    harness.applet.content.layoutSubtreeIfNeeded()
    await harness.load("/", expecting: "Tall")
    harness.applet.content.layoutSubtreeIfNeeded()

    let tab = try await image(harness.applet, .tab)
    let pane = try await image(harness.applet, .pane)

    XCTAssertEqual(pane.image.height, first.image.height)
    XCTAssertEqual(
      tab.image.height, Int(harness.applet.tab.webView.frame.height * 2),
      "the tab capture holds the bar or the toolbar")
    XCTAssertLessThan(tab.image.height, pane.image.height - 40)
  }

  // MARK: Full page

  /// Catches a full page capture that is only the viewport with the rest left blank, which is
  /// what `takeSnapshot` gives for a rect past the visible area. The page is 3000 points long. The
  /// image is 6000 pixels high at 2x, and each known layer sits where the page draws it: a fixed
  /// square once at the top, a transformed square, a canvas, and the last section at the bottom.
  func testAFullPageCaptureRendersOffScreenContentAndEveryLayerKind() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let result = try await image(harness.applet, .fullPage)
    let pixels = CapturePixels(result.image)

    XCTAssertEqual(result.image.width, 1200)
    XCTAssertEqual(result.image.height, 6000)
    XCTAssertFalse(result.isClamped)

    let expected: [(String, Int, Int, [UInt8])] = [
      ("red section", 300, 400, Self.red), ("green section", 300, 3000, Self.green),
      ("blue section", 300, 5800, Self.blue), ("fixed square", 20, 20, Self.yellow),
      ("below the fixed square", 20, 2020, Self.green),
      ("transformed square", 700, 4800, Self.cyan), ("canvas", 100, 5300, Self.magenta),
    ]

    for (name, x, y, color) in expected {
      XCTAssertTrue(pixels.isNear(x, y, color), "\(name): \(pixels.pixel(x, y))")
    }
  }

  /// Catches a full page capture past the clamp that fails, scales, or reports plain success. At
  /// 2x the page is 7.2 million pixels, so a 2 million pixel limit crops it to the top: the image
  /// keeps its full width, holds no more than the limit, starts with the page's red, and says it
  /// was clamped. At 1x the same page is 1.8 million pixels, under the limit, and whole. So the
  /// page reaches the clamp at half the length at 2x.
  func testAFullPagePastTheClampIsCroppedAndSaysSo() async throws {
    let harness = try await make()
    defer { harness.stop() }

    harness.applet.webCapture.maximumPixels = 2_000_000

    let doubled = try await image(harness.applet, .fullPage, scale: 2)
    let single = try await image(harness.applet, .fullPage, scale: 1)

    XCTAssertTrue(doubled.isClamped)
    XCTAssertEqual(doubled.image.width, 1200)
    XCTAssertLessThanOrEqual(doubled.image.width * doubled.image.height, 2_000_000)
    XCTAssertEqual(doubled.image.height, 1666)
    XCTAssertTrue(CapturePixels(doubled.image).isNear(300, 400, Self.red))

    XCTAssertFalse(single.isClamped)
    XCTAssertEqual(single.image.height, 3000)
  }

  /// Catches a page that forces a bitmap past the clamp by reporting or having a huge size. A real
  /// page 200 000 points long is cropped to the side limit, within the area limit.
  func testAHugePageCannotForceABitmapPastTheClamp() async throws {
    let harness = try await make(
      """
      <title>Tall</title><body style='margin:0'>
      <div style='height:200000px;background:#f00'></div></body>
      """)
    defer { harness.stop() }

    let result = try await image(harness.applet, .fullPage)

    XCTAssertTrue(result.isClamped)
    XCTAssertTrue(CapturePixels(result.image).isNear(300, 400, Self.red), "the image is blank")
    XCTAssertLessThanOrEqual(result.image.height, FullPageGeometry.maximumSide)
    XCTAssertLessThanOrEqual(
      result.image.width * result.image.height, FullPageGeometry.maximumPixels)
  }

  /// The geometry against sizes a page may report, which are untrusted. None passes the limits, a
  /// non-number is refused, and the clamp crops the bottom and the right, keeping the top left.
  func testTheGeometryNeverPassesTheLimitsForAnySizeAPageReports() {
    let sizes: [CGSize] = [
      CGSize(width: 600, height: 1e9), CGSize(width: 1e9, height: 600),
      CGSize(width: 1e9, height: 1e9), CGSize(width: 1e300, height: 1e300),
      CGSize(width: 1, height: 1e7), CGSize(width: 600, height: 3000),
    ]

    for scale: CGFloat in [1, 2, 3] {
      for size in sizes {
        guard case .success(let geometry) = FullPageGeometry.make(content: size, scale: scale)
        else { return XCTFail("\(size) at \(scale) gave no geometry") }

        XCTAssertLessThanOrEqual(geometry.pixelWidth, FullPageGeometry.maximumSide)
        XCTAssertLessThanOrEqual(geometry.pixelHeight, FullPageGeometry.maximumSide)
        XCTAssertLessThanOrEqual(
          geometry.pixelWidth * geometry.pixelHeight, FullPageGeometry.maximumPixels)
        XCTAssertEqual(geometry.rect.origin, .zero)
        XCTAssertEqual(geometry.rect.width * scale, CGFloat(geometry.pixelWidth))
        XCTAssertEqual(geometry.rect.height * scale, CGFloat(geometry.pixelHeight))
      }
    }

    let whole = FullPageGeometry.make(content: CGSize(width: 600, height: 3000), scale: 2)

    XCTAssertEqual(try whole.get().isClamped, false)
    XCTAssertEqual(try whole.get().pixelHeight, 6000)

    XCTAssertEqual(
      FullPageGeometry.make(content: CGSize(width: CGFloat.nan, height: 10), scale: 2)
        .errorValue?.reason,
      .renderFailed)
    XCTAssertEqual(
      FullPageGeometry.make(content: CGSize(width: 10, height: CGFloat.infinity), scale: 2)
        .errorValue?.reason, .renderFailed)
    XCTAssertEqual(
      FullPageGeometry.make(content: CGSize(width: 0, height: 10), scale: 2).errorValue?.reason,
      .noContent)
    XCTAssertEqual(
      FullPageGeometry.make(content: CGSize(width: 10, height: 10), scale: 2, maximumPixels: 1)
        .errorValue?.reason, .tooLarge)
  }

  /// Catches a 2x capture that reaches the clamp no sooner than a 1x one. A page of 8000 by 4000
  /// points holds 32 million pixels at 1x, under the limit, and 128 million at 2x.
  func testAPageReachesTheClampAtHalfTheLengthAt2x() throws {
    let size = CGSize(width: 8000, height: 4000)

    XCTAssertFalse(try FullPageGeometry.make(content: size, scale: 1).get().isClamped)
    XCTAssertTrue(try FullPageGeometry.make(content: size, scale: 2).get().isClamped)
  }

  // MARK: Overlays

  /// Catches a full page rect that is taken from the scroll position. `createPDF` takes its rect in
  /// the page's coordinates, and a reader may have scrolled. The page is scrolled to 1500 points,
  /// and the image still starts at the top of the document and ends at its bottom.
  func testAFullPageCaptureOfAScrolledPageStartsAtTheTopOfTheDocument() async throws {
    let harness = try await make()
    defer { harness.stop() }

    await harness.run("window.scrollTo(0, 1500)")
    await harness.eventuallyAsync("the page scrolled") {
      (await harness.run("window.scrollY") as? NSNumber)?.intValue == 1500
    }

    let result = try await image(harness.applet, .fullPage)
    let pixels = CapturePixels(result.image)

    XCTAssertEqual(result.image.height, 6000)
    XCTAssertTrue(pixels.isNear(300, 400, Self.red), "the top is not the document's top")
    XCTAssertTrue(pixels.isNear(300, 5800, Self.blue), "the bottom is missing")
    XCTAssertTrue(pixels.isNear(700, 4800, Self.cyan), "the transformed square moved")
  }

  /// Catches a tab whose first load failed being refused as empty. Such a tab shows the error
  /// page and may have no URL. Every target returns the image the screen shows.
  func testATabWhoseFirstLoadFailedCapturesTheErrorPage() async throws {
    let harness = try await BrowserHarness.make(hosting: .window)
    defer { harness.stop() }

    harness.applet.content.frame = NSRect(x: 0, y: 0, width: 600, height: 400)

    let secure = try XCTUnwrap(URL(string: "https://127.0.0.1:\(harness.server.port)/"))

    harness.tab.load(secure, assumed: AssumedLoad(url: secure, typed: harness.server.address()))
    await harness.host.until("the error page shows") {
      !harness.applet.content.errorPage.isHidden
    }

    harness.applet.content.layoutSubtreeIfNeeded()

    for target in [CaptureTarget.tab, .pane, .fullPage] {
      let result = await capture(harness.applet, CaptureRequest(target: target, scale: 2))

      XCTAssertNotNil(try? result.get(), "\(target): \(String(describing: result.errorValue))")
    }
  }

  /// Catches a capture that shows the page behind the error page. With the error page up, the
  /// tab capture differs from the page's own, and a full page capture returns the viewport the
  /// screen shows, not the document behind it.
  func testACaptureWhileTheErrorPageShowsGivesWhatTheScreenShows() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let before = try await image(harness.applet, .tab)

    harness.applet.content.show(
      error: .certificate(host: "example.test", reason: "It is not trusted."))
    harness.applet.content.layoutSubtreeIfNeeded()

    let during = try await image(harness.applet, .tab)
    let full = try await image(harness.applet, .fullPage)
    let pane = try await image(harness.applet, .pane)

    XCTAssertEqual(during.image.height, before.image.height)
    XCTAssertGreaterThan(
      CapturePixels(before.image).differences(from: CapturePixels(during.image)), 100_000)
    XCTAssertEqual(full.image.height, during.image.height, "the full page ignored the error page")
    XCTAssertEqual(
      CapturePixels(full.image).differences(from: CapturePixels(during.image)), 0)
    XCTAssertFalse(
      CapturePixels(pane.image).isNear(100, pane.image.height - 100, Self.red),
      "the page shows through the error page")
  }

  /// Catches a capture that waits on a page stopped in its own dialog. WebKit's snapshot of such
  /// a page does not finish until the dialog is answered, so the capture is refused at once with a
  /// named reason, for every target. Once the dialog is answered, the capture works.
  func testACaptureWhileAPageDialogWaitsIsRefusedAndWorksAfterTheAnswer() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let web = harness.tab.webView
    let script = Task { @MainActor () -> Bool in
      _ = try? await web.evaluateJavaScript("alert('hello'); 1")
      return true
    }

    await harness.host.until("a dialog shows") {
      harness.applet.content.dialogView.shown != nil
    }

    for target in [CaptureTarget.tab, .pane, .fullPage] {
      let result = await capture(harness.applet, CaptureRequest(target: target, scale: 2))

      XCTAssertEqual(result.errorValue?.reason, .pageBlocked, "\(target)")
    }

    harness.applet.content.dialogView.accept()
    _ = await script.value

    let after = try await image(harness.applet, .tab)

    XCTAssertTrue(CapturePixels(after.image).isNear(100, 200, Self.red))
  }

  // MARK: Time bound, hidden panes, and overlap

  /// Catches a hidden or minimized pane that returns a frame the view kept, or a tab that is not
  /// selected that returns the selected tab's page. The page changes after a first capture, then
  /// each refused state returns a named reason and no image.
  func testAHiddenMinimizedOrUnselectedCaptureIsRefusedNotStale() async throws {
    let harness = try await make()
    defer { harness.stop() }

    _ = try await image(harness.applet, .tab)

    await harness.run("document.body.style.background = '#0f0'")

    let states: [(CaptureViewState, CaptureReason)] = [
      (.hidden, .paneHidden), (.minimized, .windowMinimized),
    ]

    for (state, reason) in states {
      for target in [CaptureTarget.tab, .pane, .fullPage] {
        let result = await capture(
          harness.applet, CaptureRequest(target: target, state: state, scale: 2))

        XCTAssertEqual(result.errorValue?.reason, reason, "\(state) \(target)")
      }
    }

    let other = await capture(
      harness.applet, CaptureRequest(target: .tab, tab: AppletTabID.make(), scale: 2))

    XCTAssertEqual(other.errorValue?.reason, .unknownTab)
  }

  /// Catches a capture that shares state with another of the pane. A user's tab capture and a
  /// program's full page capture run together, and each returns its own image: the first is the
  /// viewport, the second the whole page.
  func testTwoCapturesOfOnePaneEachReturnTheirOwnImage() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let grant = AppletCaller(grant: "fixture-grant")
    let program = CaptureCaller(identity: grant)

    harness.applet.tabOwners[harness.applet.tab.id] = grant

    let applet = harness.applet
    let user = Task { @MainActor in
      await self.capture(applet, CaptureRequest(target: .tab, scale: 2))
    }
    let other = Task { @MainActor in
      await self.capture(applet, CaptureRequest(target: .fullPage, caller: program, scale: 2))
    }

    let first = await user.value
    let second = await other.value

    XCTAssertEqual(try first.get().image.height, Int(harness.tab.webView.frame.height * 2))
    XCTAssertEqual(try second.get().image.height, 6000)
  }

  /// Catches a pane that has loaded nothing hanging a capture or saving a blank image. WebKit
  /// fails a snapshot of a web view with no page, so every target is refused at once with a named
  /// reason.
  func testAPaneThatHasLoadedNothingIsRefusedForEveryTarget() async throws {
    let applet = BrowserApplet(dataStore: .nonPersistent(), services: .testing())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.contentView = applet.content
    applet.start(origin: .user)
    defer { applet.close() }

    for target in [CaptureTarget.tab, .pane, .fullPage] {
      let result = await capture(applet, CaptureRequest(target: target, scale: 2))

      XCTAssertEqual(result.errorValue?.reason, .noContent, "\(target)")
    }
  }

  // MARK: Tab scope

  /// Catches a program's capture that shows a tab it did not open. The pane holds the user's first
  /// tab and a second one a program opened. A tab capture shows the selected tab, and a pane capture
  /// also shows every title in the tab bar, so each needs every tab it shows to be the program's
  /// own. Each is refused with the scope's reason, and the user's own capture shows all of it. A
  /// real web view proves the answer holds with a page loaded, which no cheaper layer proves.
  func testAProgramCapturesOnlyTabsItOpened() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let grant = AppletCaller(grant: "connection 1")
    let program = CaptureCaller(identity: grant)

    harness.applet.openTab()
    harness.applet.content.layoutSubtreeIfNeeded()
    await harness.load("/", expecting: "Tall")
    harness.applet.content.layoutSubtreeIfNeeded()

    let tabs = harness.applet.publishedTabs.all.map(\.id)

    XCTAssertEqual(tabs.count, 2)

    harness.applet.tabOwners[tabs[1]] = grant

    XCTAssertEqual(harness.applet.tabScope(of: program), [tabs[1]])
    XCTAssertEqual(harness.applet.tabScope(of: .user), Set(tabs))
    XCTAssertEqual(
      harness.applet.tabScope(of: CaptureCaller(identity: AppletCaller(grant: "connection 2"))), [])

    let own = await capture(
      harness.applet, CaptureRequest(target: .tab, caller: program, scale: 2))

    XCTAssertNotNil(try? own.get(), "the program's own tab is refused")

    for target in [CaptureTarget.pane, .fullPage] {
      let result = await capture(
        harness.applet, CaptureRequest(target: target, caller: program, scale: 2))

      XCTAssertEqual(
        result.errorValue?.reason, target == .pane ? .outsideTabScope : nil, "\(target)")
    }

    XCTAssertTrue(harness.applet.selectTab(id: tabs[0]))

    let user = await capture(
      harness.applet, CaptureRequest(target: .tab, caller: program, scale: 2))

    XCTAssertEqual(user.errorValue?.reason, .outsideTabScope, "the user's selected tab")
    let everything = await capture(harness.applet, CaptureRequest(target: .pane, scale: 2))

    XCTAssertNil(everything.errorValue, "the user's own pane capture is refused")
  }

  /// Catches a scope that is asked only when a capture starts. The page and the tab bar are drawn
  /// while WebKit works, so a tab that leaves the program's scope meanwhile must still refuse the
  /// image. The owner is taken away right after each capture starts, for a tab, a full page, and a
  /// pane, and each is refused as the image lands. A real web view proves the answer holds across
  /// WebKit's own completion, which no fake of it does.
  func testATabThatLeavesTheScopeWhileThePageDrawsIsRefused() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let grant = AppletCaller(grant: "connection 1")
    let applet = harness.applet
    let tab = applet.tab.id

    for target in [CaptureTarget.tab, .fullPage, .pane] {
      applet.tabOwners[tab] = grant

      let result: CaptureResult = await withCheckedContinuation { continuation in
        applet.capture(
          CaptureRequest(target: target, caller: CaptureCaller(identity: grant), scale: 2)
        ) { continuation.resume(returning: $0) }

        applet.tabOwners[tab] = nil
      }

      XCTAssertEqual(result.errorValue?.reason, .outsideTabScope, "\(target)")
    }
  }
}
