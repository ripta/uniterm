import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

/// The terminal applet's screenshot: which tabs it draws, which tabs a program may reach, and how it
/// composes the pane. Sessions are fakes that hand back a solid frame, so the image is the
/// applet's own composition. What libghostty draws is proved in `TerminalFrameCaptureTests`.
@MainActor
final class TerminalCaptureTests: XCTestCase {
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  private let grant = AppletCaller(grant: "connection 7")
  private let other = AppletCaller(grant: "connection 8")

  private func makeApplet() -> (TerminalApplet, FakeEngine) {
    let engine = FakeEngine()
    let applet = TerminalApplet(engine: engine, directories: .testing())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    addTeardownBlock { @MainActor in window.close() }

    let host = RecordingHost()
    hosts.append(host)
    applet.host = host
    applet.start(origin: .user)
    applet.view.layoutSubtreeIfNeeded()
    retained.append(applet)

    return (applet, engine)
  }

  /// A frame of one color, as the session would hand back.
  private func solid(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> TerminalFrame {
    let context = CGContext(
      data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    context.setFillColor(
      red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))

    return TerminalFrame(image: context.makeImage()!)
  }

  private func ids(_ applet: TerminalApplet) -> [AppletTabID] {
    applet.publishedTabs.all.map(\.id)
  }

  private func program(_ caller: AppletCaller, source: AppletTabID? = nil) -> CaptureCaller {
    CaptureCaller(identity: caller, sourceTab: source)
  }

  // MARK: Owners

  /// Catches a tab a program opened that nobody owns, which would leave a controller's own tab
  /// outside its scope. A tab the user opened stays unowned.
  func testAProgramsTabIsOwnedAndTheUsersIsNot() {
    let (applet, _) = makeApplet()

    let mine = applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant)
    let users = applet.openTab(startingIn: .testing("/synthetic/tab"), for: nil)

    XCTAssertEqual(applet.tabOwners[try! XCTUnwrap(mine)], grant)
    XCTAssertNil(applet.tabOwners[try! XCTUnwrap(users)])
    XCTAssertEqual(applet.tabScope(of: program(grant)), [try! XCTUnwrap(mine)])
    XCTAssertEqual(applet.tabScope(of: program(other)), [])
  }

  /// Catches a layout's first tab that no one owns. The host adopts it after it tells the applet the
  /// pane's control, and the program's scope holds it from then on.
  func testAdoptingTheFirstTabGivesItsOwnerThatTab() {
    let (applet, _) = makeApplet()

    applet.openResolvedTab()
    applet.adoptFirstTab(for: grant)

    XCTAssertEqual(applet.tabScope(of: program(grant)), [ids(applet)[0]])
  }

  /// Catches an owner that outlives its grant, its tab, or the pane's control. Each ends the
  /// ownership it recorded, so a later capture of those tabs is refused.
  func testOwnershipEndsWithTheGrantTheTabAndAChangeOfControl() async throws {
    let (applet, _) = makeApplet()
    let first = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant))
    let second = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: other))
    let third = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant))

    applet.grantDidEnd(grant)

    XCTAssertEqual(applet.tabScope(of: program(grant)), [])
    XCTAssertEqual(applet.tabScope(of: program(other)), [second])

    XCTAssertNotEqual(first, third)

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 1))
    let fourth = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant))

    XCTAssertEqual(applet.tabScope(of: program(grant)), [fourth])

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 1))

    XCTAssertEqual(applet.tabScope(of: program(grant)), [fourth], "the same generation kept it")

    applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 2))

    XCTAssertEqual(applet.tabScope(of: program(grant)), [])
    let again = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant))
    _ = await applet.closeTabs(ids: [again])

    XCTAssertEqual(applet.tabScope(of: program(grant)), [])
    XCTAssertNil(applet.tabOwners[again], "a closed tab left its owner behind")
  }

  // MARK: Tab scope

  /// Catches a program that captures the user's sibling tab, such as an ssh session beside the tab
  /// the program runs in. The source tab works, and so does the program's own tab.
  func testAProgramCapturesItsSourceTabAndItsOwnButNotTheUsersSibling() throws {
    let (applet, engine) = makeApplet()
    let source = ids(applet)[0]
    let mine = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: grant))
    let sibling = try XCTUnwrap(applet.openTab(startingIn: .testing("/synthetic/tab"), for: nil))

    for session in engine.sessions { session.frameResult = .success(solid(255, 0, 0)) }

    for allowed in [source, mine] {
      let request = CaptureRequest(
        target: .tab, caller: program(grant, source: source), tab: allowed, scale: 2)

      XCTAssertNotNil(try captureNow(applet, request)?.get(), "\(allowed) was refused")
    }

    let refused = CaptureRequest(
      target: .tab, caller: program(grant, source: source), tab: sibling, scale: 2)

    XCTAssertEqual(captureNow(applet, refused)?.errorValue?.reason, .outsideTabScope)
    XCTAssertEqual(engine.sessions[2].frameRequests, 0, "the sibling's frame was read first")
  }

  /// Catches a source tab that only works while it is selected. The user switches to another tab,
  /// and the program's capture of the source tab still gives that tab's frame.
  func testTheSourceTabCapturesAfterTheUserSwitchesTabs() throws {
    let (applet, engine) = makeApplet()
    let source = ids(applet)[0]

    applet.openResolvedTab()

    XCTAssertEqual(applet.selectedTabIndex, 1)

    engine.sessions[0].frameResult = .success(solid(0, 255, 0))
    engine.sessions[1].frameResult = .success(solid(255, 0, 0))

    let request = CaptureRequest(
      target: .tab, caller: program(grant, source: source), tab: source, scale: 2)
    let image = try XCTUnwrap(captureNow(applet, request)).get().image

    XCTAssertTrue(CapturePixels(image).isNear(5, 5, [0, 255, 0], tolerance: 3))
    XCTAssertEqual(engine.sessions[1].frameRequests, 0)
  }

  /// Catches a pane capture that hides a title it shows. The tab bar names every tab, so a program
  /// that owns one of two tabs may not capture the pane, and may when it owns both.
  func testAPaneCaptureNeedsEveryTitleInTheBarInScope() throws {
    let (applet, engine) = makeApplet()
    let source = ids(applet)[0]

    applet.openResolvedTab()
    applet.selectTab(at: 0)
    for session in engine.sessions { session.frameResult = .success(solid(255, 0, 0)) }

    let request = CaptureRequest(
      target: .pane, caller: program(grant, source: source), scale: 2)

    XCTAssertEqual(captureNow(applet, request)?.errorValue?.reason, .outsideTabScope)

    applet.adoptFirstTab(for: grant)
    XCTAssertEqual(captureNow(applet, request)?.errorValue?.reason, .outsideTabScope)

    let second = ids(applet)[1]
    let both = CaptureRequest(target: .pane, caller: program(grant, source: second), scale: 2)

    XCTAssertNotNil(try captureNow(applet, both)?.get())
  }

  /// Catches a pane of one tab that asks for more than the one tab. With one tab the bar is hidden,
  /// so the source tab alone covers it. A program with no source tab, as an external one, reaches
  /// only the tabs it opened.
  func testAOneTabPaneNeedsOnlyThatTabAndAnExternalProgramOnlyItsOwn() throws {
    let (applet, engine) = makeApplet()

    engine.sessions[0].frameResult = .success(solid(255, 0, 0))

    let inside = CaptureRequest(
      target: .pane, caller: program(grant, source: ids(applet)[0]), scale: 2)

    XCTAssertNotNil(try captureNow(applet, inside)?.get())

    let external = CaptureRequest(target: .pane, caller: program(grant), scale: 2)

    XCTAssertEqual(captureNow(applet, external)?.errorValue?.reason, .outsideTabScope)

    applet.adoptFirstTab(for: grant)

    XCTAssertNotNil(try captureNow(applet, external)?.get())
  }

  /// Catches a scope check that binds the user. The user's own capture has no grant, and takes any
  /// tab, selected or not.
  func testTheUserCapturesAnyTab() throws {
    let (applet, engine) = makeApplet()

    applet.openResolvedTab()
    for session in engine.sessions { session.frameResult = .success(solid(255, 0, 0)) }

    for tab in ids(applet) {
      let request = CaptureRequest(target: .tab, tab: tab, scale: 2)

      XCTAssertNotNil(try captureNow(applet, request)?.get())
    }
  }

  /// Catches a title that leaks into a program's pane capture. The scope is checked before the
  /// frame is drawn, and the tab bar is drawn after it. A tab the user opens in between shows its
  /// title in the bar, so the capture is refused when the frame lands.
  func testATabOpenedWhileAPaneCaptureWaitsIsRefused() throws {
    let (applet, engine) = makeApplet()
    let source = ids(applet)[0]

    engine.sessions[0].holdsFrames = true
    applet.adoptFirstTab(for: grant)

    var result: CaptureResult?

    applet.capture(CaptureRequest(target: .pane, caller: program(grant, source: source), scale: 2))
    {
      result = $0
    }

    XCTAssertNil(result)

    applet.openTab(startingIn: .testing("/synthetic/tab"), for: nil)
    engine.sessions[0].heldFrames[0](.success(solid(255, 0, 0)))

    XCTAssertEqual(try XCTUnwrap(result).errorValue?.reason, .outsideTabScope)
  }

  // MARK: Targets and states

  /// Catches a pane capture of a tab that is not showing, which would put another tab's chrome
  /// round this tab's frame. A tab that is not in the pane is unknown, which is a different refusal from an unselected one.
  func testAPaneCaptureOfAnUnselectedTabIsRefused() {
    let (applet, engine) = makeApplet()
    let first = ids(applet)[0]

    applet.openResolvedTab()
    for session in engine.sessions { session.frameResult = .success(solid(255, 0, 0)) }

    let request = CaptureRequest(target: .pane, tab: first, scale: 2)

    XCTAssertEqual(captureNow(applet, request)?.errorValue?.reason, .unselectedTab)

    let unknown = CaptureRequest(target: .tab, tab: .make(), scale: 2)

    XCTAssertEqual(captureNow(applet, unknown)?.errorValue?.reason, .unknownTab)
  }

  /// Catches a terminal that refuses a hidden or minimized pane, or one that reports a frame it
  /// kept. The session draws fresh, so both states ask it and give what it returns.
  func testAHiddenOrMinimizedPaneAsksTheSessionForACurrentFrame() throws {
    let (applet, engine) = makeApplet()

    engine.sessions[0].frameResult = .success(solid(255, 0, 0))

    for state in [CaptureViewState.hidden, .minimized] {
      let request = CaptureRequest(target: .tab, state: state, scale: 2)

      XCTAssertNotNil(try captureNow(applet, request)?.get())
    }

    XCTAssertEqual(engine.sessions[0].frameRequests, 2)

    engine.sessions[0].frameResult = .failure(.empty)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, state: .hidden, scale: 2))?
        .errorValue?.reason, .noContent)
  }

  /// Catches a session failure that surfaces as the wrong reason. Programs switch on the names.
  func testEachSessionFailureHasItsOwnReason() {
    let (applet, engine) = makeApplet()
    let cases: [(TerminalFrameFailure, CaptureReason)] = [
      (.empty, .noContent), (.failed, .renderFailed), (.tooLarge, .tooLarge),
      (.unsupported, .unsupportedContent),
    ]

    for (failure, reason) in cases {
      engine.sessions[0].frameResult = .failure(failure)

      XCTAssertEqual(
        captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.errorValue?.reason, reason)
    }

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .fullPage, scale: 2))?.errorValue?.reason,
      .unsupportedContent)
  }

  // MARK: Composition

  /// Catches a pane capture that leaves out the tab bar, or a tab capture that has it. The tab is the
  /// frame alone, and the pane is the whole view with the frame where the terminal sits, under the
  /// bar. The bar shows from two tabs.
  func testATabIsTheFrameAndAPaneAddsTheBarAroundIt() throws {
    let (applet, engine) = makeApplet()

    applet.openResolvedTab()
    applet.view.layoutSubtreeIfNeeded()
    engine.sessions[1].frameResult = .success(solid(255, 0, 0))

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let pane = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(tab.image.width, 80)
    XCTAssertEqual(pane.image.width, 800)
    XCTAssertEqual(pane.image.height, 600)

    let pixels = CapturePixels(pane.image)
    let barBottom = Int(AppletTabBar.height * 2)

    XCTAssertTrue(pixels.isNear(400, barBottom + 100, [255, 0, 0], tolerance: 3), "the frame")
    XCTAssertFalse(pixels.isNear(400, 4, [255, 0, 0], tolerance: 60), "the bar")
  }

  /// Catches a terminal that has no session yet and reports a blank image. A tab that waits for its
  /// command to run shows its prompt, and the capture is of what the pane shows.
  func testATabWithNoSessionCapturesWhatThePaneShows() throws {
    let (applet, engine) = makeApplet()

    applet.close()
    engine.sessions[0].frameResult = .success(solid(255, 0, 0))

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()

    XCTAssertEqual(tab.image.width, 800, "the area the terminal would fill")
    XCTAssertEqual(engine.sessions[0].frameRequests, 0, "a closed session was asked for a frame")
  }

  // MARK: Overlap

  /// Catches two captures of one terminal that share a result. A program's capture and the user's
  /// overlap, and finish in the opposite order. Each gets the frame its own request drew.
  func testAUserCaptureAndAProgramCaptureAtOnceEachGetTheirOwnFrame() throws {
    let (applet, engine) = makeApplet()
    let source = ids(applet)[0]

    engine.sessions[0].holdsFrames = true

    var user: CaptureResult?
    var scripted: CaptureResult?

    applet.capture(CaptureRequest(target: .tab, scale: 2)) { user = $0 }
    applet.capture(
      CaptureRequest(target: .tab, caller: program(grant, source: source), tab: source, scale: 2)
    ) { scripted = $0 }

    let held = engine.sessions[0].heldFrames

    XCTAssertEqual(held.count, 2)

    held[1](.success(solid(0, 0, 255)))

    XCTAssertNil(user)
    XCTAssertNotNil(scripted)

    held[0](.success(solid(255, 0, 0)))

    let userPixels = CapturePixels(try XCTUnwrap(user).get().image)
    let scriptedPixels = CapturePixels(try XCTUnwrap(scripted).get().image)

    XCTAssertTrue(userPixels.isNear(5, 5, [255, 0, 0], tolerance: 3))
    XCTAssertTrue(scriptedPixels.isNear(5, 5, [0, 0, 255], tolerance: 3))
  }
}
