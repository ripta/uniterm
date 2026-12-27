import AppKit
import AppletKit
import AppletTestSupport
import Darwin
import DirectoryTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import SourceTestSupport
import XCTest

@testable import AppletKit
@testable import ImageViewerApplet

/// What each tab of an image pane does for itself. Each test names the regression it catches. Every
/// wait is on a state the tab reaches.
@MainActor
final class ImageTabBehaviorTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
    panes = PaneFactory(folder: folder)

    for name in ["a", "b", "c", "d"] {
      try ImageFixtures.write(
        ImageFixtures.png(width: 64, height: 32), named: "\(name).png", in: folder)
    }
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

  private func shows(_ tab: ImageTab, _ name: String) async -> Bool {
    await tab.untilQuiet()

    return tab.phase == .showing && tab.committedName == name
  }

  private func rig(
    adding names: [String] = [], sleeper: ManualSleeper? = nil
  ) async throws -> (ImageViewerApplet, RecordingHost) {
    let pane = panes.makePane(sleeper: sleeper)
    let (first, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let shown = await shows(first, "a.png")
    XCTAssertTrue(shown)

    for name in names {
      let id = pane.addTab(opening: file(name), startDirectory: folder.path, for: nil)
      let loaded = await shows(try XCTUnwrap(pane.tabByID[id]), name)

      XCTAssertTrue(loaded, name)
    }

    return (pane, host)
  }

  private func access(_ directories: [String]) throws -> ReadAccess {
    let scope = try ReadScope(directories: directories)

    return ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
  }

  // MARK: Adding

  /// Catches tabs that land in the order their start directories answered. The second file's answer
  /// comes first, and its tab still sits after the first file's.
  func testAddsLandInTheOrderOfTheOpensWhenTheirAnswersComeBackReversed() async throws {
    let (pane, _) = try await rig()
    let gate = OpenGate()
    let answered = OpenGate()
    let home = folder.path

    pane.sourceAdds.startDirectory = { url in
      if url.lastPathComponent == "b.png" {
        await gate.wait()
      } else {
        await answered.release()
      }

      return .directory(home)
    }

    let first = pane.addTab(chosen: file("b.png"))
    let second = pane.addTab(chosen: file("c.png"))

    await answered.wait()

    XCTAssertEqual(pane.tabCount, 1, "the second add did not wait for the first")

    await gate.release()
    await first.value
    await second.value

    for tab in pane.tabs { await tab.untilQuiet() }

    XCTAssertEqual(
      pane.tabs.map { $0.record.path.map { ($0 as NSString).lastPathComponent } },
      [
        "a.png", "b.png", "c.png",
      ])
  }

  // MARK: Notices

  /// Catches a notice from a hidden tab that does not say which file it is about, and a notice from
  /// the tab on screen that names a file the user is looking at. The hidden one names its file.
  func testAHiddenTabsNoticeNamesItsFileAndTheSelectedTabsDoesNot() async throws {
    let (pane, host) = try await rig(adding: ["b.png"])
    let hidden = pane.tabs[0]
    let shown = pane.tabs[1]

    hidden.notify(.warning, "Something went wrong.", delivery: .message)

    XCTAssertTrue(
      try XCTUnwrap(host.sent.last).text.contains("a.png"), "\(host.sent.map(\.text))")

    shown.notify(.warning, "Something else went wrong.", delivery: .message)

    let last = try XCTUnwrap(host.sent.last).text

    XCTAssertTrue(last.contains("Something else"))
    XCTAssertFalse(last.contains("b.png"), last)
  }

  // MARK: Capture

  /// Catches a capture that shows a title the program's read scope withholds, and a pane capture
  /// that loses the image on screen. Tabs in two folders, and a caller that reads one: the other
  /// title is drawn blank, and the image's own color is at the center of the pane.
  func testACaptureBlanksTheOtherFoldersTitleAndKeepsTheImageAtTheCenter() async throws {
    let elsewhere = try ImageFixtures.makeFolder("elsewhere")

    defer { try? FileManager.default.removeItem(at: elsewhere.deletingLastPathComponent()) }

    let red = ImageFixtures.encode(
      ImageFixtures.bitmap(width: 300, height: 300) { _, _ in (255, 0, 0, 255) }, as: .png)
    let blue = ImageFixtures.encode(
      ImageFixtures.bitmap(width: 300, height: 300) { _, _ in (0, 0, 255, 255) }, as: .png)

    try ImageFixtures.write(red, named: "red.png", in: folder)
    try ImageFixtures.write(blue, named: "blue.png", in: elsewhere)

    let pane = panes.makePane()
    let (first, _) = panes.prepare(pane)

    pane.selected.content.backingScaleSource = { 2 }

    try pane.replaceSource(with: file("red.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let firstShown = await shows(first, "red.png")
    XCTAssertTrue(firstShown)

    let outsideID = pane.addTab(
      opening: elsewhere.appendingPathComponent("blue.png"), startDirectory: elsewhere.path,
      for: nil)
    let outside = try XCTUnwrap(pane.tabByID[outsideID])

    outside.content.backingScaleSource = { 2 }

    let outsideShown = await shows(outside, "blue.png")
    XCTAssertTrue(outsideShown)

    pane.select(first)
    pane.view.layoutSubtreeIfNeeded()

    let grant = AppletCaller(grant: "connection 1")

    func caller(_ directories: [String]) throws -> CaptureCaller {
      CaptureCaller(identity: grant, access: try access(directories))
    }

    let narrow = CaptureRequest(target: .pane, caller: try caller([folder.path]), scale: 2)
    let wide = CaptureRequest(
      target: .pane, caller: try caller([folder.path, elsewhere.path]), scale: 2)

    XCTAssertEqual(pane.titlesToBlank(for: narrow), [outsideID])
    XCTAssertTrue(pane.titlesToBlank(for: wide).isEmpty)

    let blanked = try XCTUnwrap(captureNow(pane, narrow)).get()
    let whole = try XCTUnwrap(captureNow(pane, wide)).get()

    XCTAssertGreaterThan(
      CapturePixels(blanked.image).differences(from: CapturePixels(whole.image)), 0,
      "the withheld title was drawn")
    XCTAssertTrue(
      CapturePixels(whole.image).isNear(300, 330, [255, 0, 0]), "the image is not at the center")
  }

  // MARK: Read scope

  /// Catches a read scope judged by the selected tab when a caller asks about another. Each tab
  /// answers for its own folder, and the pane's own answer follows the selected tab.
  func testEachTabAnswersItsOwnFolderForTheReadScope() async throws {
    let elsewhere = try ImageFixtures.makeFolder("elsewhere")

    defer { try? FileManager.default.removeItem(at: elsewhere.deletingLastPathComponent()) }

    try ImageFixtures.write(ImageFixtures.png(), named: "z.png", in: elsewhere)

    let (pane, _) = try await rig()
    let first = pane.publishedTabs.first.id
    let second = pane.addTab(
      opening: elsewhere.appendingPathComponent("z.png"), startDirectory: elsewhere.path,
      for: nil)
    let reading = try access([folder.path])

    XCTAssertEqual(pane.userFileSource(of: first), file("a.png").path)
    XCTAssertEqual(pane.userFileSource(of: second), elsewhere.appendingPathComponent("z.png").path)
    XCTAssertEqual(pane.userFileSource, pane.userFileSource(of: second))
    XCTAssertNil(pane.userFileSource(of: AppletTabID.make()))
    XCTAssertTrue(pane.mayShow(reading, tab: first))
    XCTAssertFalse(pane.mayShow(reading, tab: second))
  }

  // MARK: Places

  /// Catches a zoom, a folder, or a position that one tab leaves for the next. Two tabs zoom to
  /// different levels, and each keeps its own through two switches.
  func testEachTabKeepsItsOwnZoomAndFolderAcrossTwoSwitches() async throws {
    let (pane, _) = try await rig(adding: ["b.png"])
    let first = pane.tabs[0]
    let second = pane.tabs[1]

    second.zoomIn()
    second.zoomIn()
    pane.select(first)
    first.zoomIn()

    let firstScale = try XCTUnwrap(first.content.viewport).scale
    let secondScale = try XCTUnwrap(second.content.viewport).scale

    XCTAssertNotEqual(firstScale, secondScale)

    for _ in 0..<2 {
      pane.select(second)
      XCTAssertEqual(second.content.viewport?.scale, secondScale)
      pane.select(first)
      XCTAssertEqual(first.content.viewport?.scale, firstScale)
    }

    XCTAssertEqual(first.record.startDirectory, folder.path)
    XCTAssertEqual(second.record.startDirectory, folder.path)
  }

  // MARK: Gates

  /// Catches an animation, a slideshow timer, or a prefetch that keeps running in a tab nobody looks
  /// at, and one that does not start again when the tab returns.
  func testAnimationSlideshowAndPrefetchStopOnLeavingAndRunAgainOnReturn() async throws {
    let sleeper = ManualSleeper()
    let gif = try ImageFixtures.write(
      ImageFixtures.animatedGIF(colors: [(255, 0, 0, 255), (0, 255, 0, 255)], delays: [0.5, 0.5]),
      named: "0.gif", in: folder)
    let (pane, _) = try await rig(sleeper: sleeper)
    let id = pane.addTab(opening: gif, startDirectory: folder.path, for: nil)
    let animated = try XCTUnwrap(pane.tabByID[id])

    await animated.untilQuiet()

    XCTAssertNotNil(animated.playing, "the setup has no animation running")

    animated.startSlideshow()

    XCTAssertTrue(animated.isSlideshowTimerRunning)
    XCTAssertTrue(animated.isPlaying)

    pane.select(pane.tabs[0])

    XCTAssertNil(animated.playing, "a hidden tab kept animating")
    XCTAssertFalse(animated.isSlideshowTimerRunning, "a hidden tab kept its slideshow timer")
    XCTAssertNil(animated.prefetch)
    XCTAssertTrue(animated.isPlaying, "the slideshow forgot that it was playing")

    pane.select(animated)

    XCTAssertNotNil(animated.playing)
    XCTAssertTrue(animated.isSlideshowTimerRunning)

    let other = pane.tabs[0]

    await other.untilQuiet()

    pane.select(other)
    await other.untilQuiet()

    XCTAssertNotNil(other.cache.prefetched, "the returning tab did not prefetch again")
  }

  // MARK: A crash

  /// Catches a decoder crash that fails the wrong tab. The tab whose request was in flight shows
  /// the failure and names its file. The other tab keeps its image.
  ///
  /// Cost: the file spins the decoder until the time bound of 1.5 s ends it.
  func testACrashWithAHiddenTabsRequestInFlightFailsThatTabAndSparesTheOther() async throws {
    try ImageFixtures.fault("spin").write(to: file("slow.png"))

    let pane = panes.makePane(settings: Harness.settings(timeBound: .milliseconds(1500)))
    let (first, host) = panes.prepare(pane)

    TabReportReplayer.attach(to: host, for: pane) { XCTFail($0) }

    try pane.replaceSource(with: file("a.png"), startDirectory: folder.path)
    pane.start(origin: .user)

    let firstShown = await shows(first, "a.png")
    XCTAssertTrue(firstShown)

    let id = pane.addTab(opening: file("slow.png"), startDirectory: folder.path, for: nil)

    pane.select(first)

    let slow = try XCTUnwrap(pane.tabByID[id])

    XCTAssertTrue(slow.isOffScreen)

    await slow.untilQuiet()
    await first.untilQuiet()

    guard case .problem(let message) = slow.phase else {
      return XCTFail("the hidden tab shows \(slow.phase)")
    }

    XCTAssertTrue(message.text.contains("slow.png"), message.text)
    XCTAssertTrue(host.sent.contains { $0.text.contains("slow.png") }, "\(host.sent.map(\.text))")
    XCTAssertEqual(first.phase, .showing)
    XCTAssertEqual(first.committedName, "a.png")
  }

  // MARK: Closing and reopening

  /// Catches a reopened tab that comes back owned by the program that opened it before.
  func testAReopenedTabHasNoOwner() async throws {
    let (pane, _) = try await rig()
    let caller = AppletCaller(grant: "connection 1")
    let id = pane.addTab(opening: file("b.png"), startDirectory: folder.path, for: caller)

    XCTAssertEqual(pane.tabOwner(of: id), caller)

    await pane.tabByID[id]?.untilQuiet()

    let closed = await pane.closeCurrentTab()

    XCTAssertEqual(closed, .closed)

    let stamp = try XCTUnwrap(pane.closedTabStamps.first)

    XCTAssertEqual(
      pane.reopenTab(stamp: stamp, startingIn: .none, select: true), .reopened(title: "b.png"))
    XCTAssertNil(pane.tabOwner(of: pane.publishedTabs.selected))
  }

  // MARK: Saved state

  /// Catches a restore that rewrites a tab nobody selected. An unselected tab saves back what it
  /// was given, a field this build does not know included.
  func testAnUnselectedRestoredTabSavesBackUnchangedWithItsUnknownField() throws {
    let selected = try ImageViewerDescription(startDirectory: "/d", path: "/d/a.png")
      .appletDescription().payload
    let hiddenValue = try ImageViewerDescription(startDirectory: "/d", path: "/d/b.png")
      .appletDescription().payload

    guard case .object(var fields) = hiddenValue else { return XCTFail("not an object") }

    fields["from-the-future"] = .string("kept")

    let payload = JSONValue.object([
      "tabs": .array([selected, .object(fields)]), "selected": .number(0),
    ])
    let description = AppletDescription(type: "image-viewer", version: 2, payload: payload)
    let restored = try ImageViewerApplet(
      restoring: description, settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())

    PaneKeeper.keep(restored)
    defer { restored.close() }

    guard case .object(let saved) = restored.describe().payload,
      case .array(let tabs)? = saved["tabs"], tabs.count == 2,
      case .object(let hiddenSaved) = tabs[1]
    else { return XCTFail("the pane did not save two tabs") }

    XCTAssertEqual(hiddenSaved["from-the-future"], .string("kept"))
    XCTAssertEqual(tabs[1], .object(fields))
  }

  /// Catches a restored tab nobody selected that shows the placeholder title in the bar. Each
  /// tab's title comes from its saved path, with nothing built or opened.
  func testRestoredTabsShowTheirFileNamesBeforeAnyIsSelected() throws {
    let tabs = try ["a.png", "b.png", "c.png"].map {
      try ImageViewerDescription(startDirectory: "/d", path: "/d/\($0)").appletDescription().payload
    }
    let payload = JSONValue.object(["tabs": .array(tabs), "selected": .number(1)])
    let description = AppletDescription(type: "image-viewer", version: 2, payload: payload)
    let restored = try ImageViewerApplet(
      restoring: description, settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())

    PaneKeeper.keep(restored)
    defer { restored.close() }

    XCTAssertEqual(restored.publishedTabs.all.map(\.title), ["a.png", "b.png", "c.png"])
  }

  /// Catches a saved state that does not move when the selection, the tabs, or the image changes,
  /// and a change check that builds a description. The revision moves on each, and reading it
  /// builds nothing.
  func testTheRevisionMovesOnSelectCloseAndStepAndACheckBuildsNothing() async throws {
    let (pane, _) = try await rig(adding: ["b.png"])
    let builds = pane.payloadBuilds
    var revision = try XCTUnwrap(pane.savedStateRevision)

    XCTAssertEqual(pane.savedStateRevision, revision)
    XCTAssertEqual(pane.payloadBuilds, builds, "a change check built a description")

    pane.select(pane.tabs[0])
    await pane.selected.untilQuiet()

    XCTAssertNotEqual(pane.savedStateRevision, revision, "a select did not move it")
    revision = try XCTUnwrap(pane.savedStateRevision)

    pane.selected.step(.next)
    await pane.selected.untilQuiet()

    XCTAssertNotEqual(pane.savedStateRevision, revision, "a step did not move it")
    revision = try XCTUnwrap(pane.savedStateRevision)

    _ = await pane.closeTabs(ids: [pane.tabs[1].id])

    XCTAssertNotEqual(pane.savedStateRevision, revision, "a close did not move it")
    XCTAssertEqual(pane.payloadBuilds, builds)
  }
}
