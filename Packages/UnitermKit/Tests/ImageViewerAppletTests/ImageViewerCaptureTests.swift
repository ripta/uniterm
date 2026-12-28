import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import SourceTestSupport
import XCTest

@testable import ImageViewerApplet

/// The image viewer's screenshot. The pane is one view of raw layers, so these read pixels: a
/// capture that saved the backdrop alone, or one flipped, would still be an image.
@MainActor
final class ImageViewerCaptureTests: XCTestCase {
  private var folder: URL!
  private var applets: [ImageTab] = []

  override func setUp() async throws {
    folder = try ImageFixtures.makeFolder()
  }

  override func tearDown() async throws {
    for applet in applets { applet.close() }

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func solid(_ pixel: ImageFixtures.Pixel, size: Int) -> CGImage {
    ImageFixtures.bitmap(width: size, height: size) { _, _ in pixel }
  }

  private func shown(_ view: ImageViewerView) {
    view.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
    view.backingScaleSource = { 2 }
    view.show(
      image: ImageFixtures.quadrants(width: 400, height: 400),
      native: PixelSize(width: 400, height: 400),
      actualScale: 1, hdr: false)
    view.layoutSubtreeIfNeeded()
  }

  /// Names how the image viewer's layers render. `cacheDisplay` draws views, and the image and its
  /// tiles are raw layers with images for contents. It leaves them out, so the capture renders the
  /// layer tree instead. Catches a route change to `cacheDisplay`, which would save a blank pane
  /// and report success.
  func testCacheDisplayLeavesOutTheLayersAndTheLayerRouteDrawsThem() throws {
    let view = ImageViewerView()
    shown(view)

    let viaViews = try ViewCapture.image(of: view, scale: 2).get()
    let viaLayers = try ViewCapture.layerImage(of: view, scale: 2).get()

    XCTAssertFalse(
      CapturePixels(viaViews).isNear(100, 100, [255, 0, 0]),
      "cacheDisplay drew the image layer, so the layer route is not needed")
    XCTAssertTrue(CapturePixels(viaLayers).isNear(100, 100, [255, 0, 0]), "red top left")
    XCTAssertTrue(CapturePixels(viaLayers).isNear(300, 100, [0, 255, 0]), "green top right")
    XCTAssertTrue(CapturePixels(viaLayers).isNear(100, 300, [0, 0, 255]), "blue bottom left")
    XCTAssertTrue(CapturePixels(viaLayers).isNear(300, 300, [255, 255, 255]), "white bottom right")
  }

  /// Catches tiles left out of a capture. A tile that holds a color the backdrop does not have
  /// shows in the image, in its own corner.
  func testATileShowsInTheCapture() throws {
    let view = ImageViewerView()
    shown(view)

    XCTAssertTrue(view.zoom(.actual))
    view.setTiles([
      TileSprite(
        key: TileKey(level: 400, column: 0, row: 0), image: solid((255, 0, 255, 255), size: 100),
        rect: (x: 100, y: 100, width: 100, height: 100), ratio: 1, hdr: false)
    ])

    let pixels = CapturePixels(try ViewCapture.layerImage(of: view, scale: 2).get())
    let top = view.imageFrame.map { Int(($0.minY + 100) * 2 + 20) } ?? 0
    let left = view.imageFrame.map { Int(($0.minX + 100) * 2 + 20) } ?? 0

    XCTAssertTrue(pixels.isNear(left, top, [255, 0, 255]), "the magenta tile is in the capture")
  }

  private func openedApplet(_ pixel: ImageFixtures.Pixel? = nil, named: String = "a.png")
    async throws -> ImageTab
  {
    let pane = ImageViewerApplet(
      startDirectory: folder.path, settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())
    let applet = pane.selected

    applet.view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
    applet.content.backingScaleSource = { 2 }
    applet.view.layoutSubtreeIfNeeded()
    applets.append(applet)
    PaneKeeper.keep(pane)

    let data =
      pixel.map {
        ImageFixtures.encode(solid($0, size: 300), as: .png)
      } ?? ImageFixtures.png(width: 300, height: 300)
    let file = try ImageFixtures.write(data, named: named, in: folder)

    try applet.replaceSource(with: file, startDirectory: folder.path)

    let showing = await Harness.eventually { applet.phase == .showing }
    XCTAssertTrue(showing)

    return applet
  }

  /// Catches a capture that is blank, flipped, at the wrong scale, or taken of another tab. A
  /// photo of four quadrants at fit shows red top left and white bottom right, at twice the
  /// pane's size in pixels. The tab and the pane are the same view, so both targets agree.
  func testACaptureMatchesWhatTheViewerShows() async throws {
    let applet = try await openedApplet()

    for target in [CaptureTarget.tab, .pane] {
      let result = captureNow(applet.applet, CaptureRequest(target: target, scale: 2))
      let image = try XCTUnwrap(result).get()

      XCTAssertEqual(image.scale, 2)
      XCTAssertEqual(image.image.width, 600)
      XCTAssertEqual(image.image.height, 600)

      let pixels = CapturePixels(image.image)

      XCTAssertTrue(pixels.isNear(150, 150, [255, 0, 0]), "red top left")
      XCTAssertTrue(pixels.isNear(450, 150, [0, 255, 0]), "green top right")
      XCTAssertTrue(pixels.isNear(150, 450, [0, 0, 255]), "blue bottom left")
      XCTAssertTrue(pixels.isNear(450, 450, [255, 255, 255]), "white bottom right")
    }
  }

  /// Catches a capture that keeps the first image. After the pane shows another image, the next
  /// capture shows the new one, and a request for a hidden or minimized pane returns a structured
  /// error and never the old frame.
  func testACaptureAfterTheContentChangesIsCurrentAndAHiddenPaneIsRefused() async throws {
    let applet = try await openedApplet((255, 0, 0, 255), named: "red.png")
    let first = try XCTUnwrap(captureNow(applet.applet, CaptureRequest(target: .pane, scale: 2)))
      .get()

    XCTAssertTrue(CapturePixels(first.image).isNear(300, 300, [255, 0, 0]))

    let other = try ImageFixtures.write(
      ImageFixtures.encode(solid((0, 0, 255, 255), size: 300), as: .png), named: "blue.png",
      in: folder)
    try applet.replaceSource(with: other, startDirectory: folder.path)

    let switched = await Harness.eventually {
      guard
        case .success(let image)? = captureNow(
          applet.applet, CaptureRequest(target: .pane, scale: 2))
      else { return false }

      return CapturePixels(image.image).isNear(300, 300, [0, 0, 255])
    }

    XCTAssertTrue(switched, "the capture still shows the first image")

    for (state, reason) in [
      (CaptureViewState.hidden, CaptureReason.paneHidden),
      (.minimized, .windowMinimized),
    ] {
      let result = captureNow(applet.applet, CaptureRequest(target: .pane, state: state, scale: 2))

      XCTAssertEqual(result?.errorValue?.reason, reason)
    }
  }

  /// Catches a capture of a tab the pane does not have, which would show another tab or nothing.
  func testATabThePaneDoesNotHaveIsRefused() async throws {
    let applet = try await openedApplet()
    let result = captureNow(
      applet.applet, CaptureRequest(target: .tab, tab: AppletTabID.make(), scale: 2))

    XCTAssertEqual(result?.errorValue?.reason, .unknownTab)
  }

  /// Catches a pane with no image that saves a blank success. The empty pane's message and its
  /// buttons render through the view route, so the capture is an image of the pane.
  func testAnEmptyPaneCapturesItsMessage() throws {
    let pane = ImageViewerApplet(
      startDirectory: folder.path, settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
      directories: DirectoryResolver.testing(), sources: .testing())
    let applet = pane.selected

    applet.view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
    applets.append(applet)
    PaneKeeper.keep(pane)

    let image = try XCTUnwrap(captureNow(applet.applet, CaptureRequest(target: .pane, scale: 2)))
      .get()

    XCTAssertEqual(image.image.width, 600)
  }

  // MARK: Read scope

  private func program(_ access: ReadAccess?) -> CaptureCaller {
    CaptureCaller(identity: AppletCaller(grant: "connection 1"), access: access)
  }

  private func access(holding directory: String) throws -> ReadAccess {
    let scope = try ReadScope(directories: [directory])

    return ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
  }

  /// Catches a program that captures the user's photo with no scope that holds it. The viewer
  /// withholds the image's path from such a caller, so its pixels are withheld too, with a named
  /// reason. A program whose scope holds the folder gets the image, and so does the user's own
  /// command, which holds no scope. A program built with no access reads nothing.
  func testAProgramWithoutReadAccessToThePhotoIsRefusedByName() async throws {
    let applet = try await openedApplet()
    let held = try access(holding: folder.path)
    let elsewhere = try access(holding: NSTemporaryDirectory() + "uniterm-elsewhere")

    for (access, readable) in [(held, true), (elsewhere, false), (ReadAccess.none, false)] {
      let result = captureNow(
        applet.applet, CaptureRequest(target: .tab, caller: program(access), scale: 2))

      XCTAssertEqual(result?.errorValue?.reason, readable ? nil : .outsideReadScope)
    }

    XCTAssertEqual(
      captureNow(applet.applet, CaptureRequest(target: .tab, caller: program(nil), scale: 2))?
        .errorValue?.reason, .outsideReadScope, "a program with no access object reads nothing")
    XCTAssertNil(captureNow(applet.applet, CaptureRequest(target: .pane, scale: 2))?.errorValue)
  }

  /// Catches a capture and a reply that disagree about what a caller may see. The viewer's replies
  /// tell a caller about the image only when its scope holds both the source and the image's real
  /// path. A capture succeeds for exactly the scopes that pass the same test.
  func testACaptureAndTheViewersRepliesAgreeOnWhatTheCallerMaySee() async throws {
    let applet = try await openedApplet()
    let held = try access(holding: folder.path)
    let outside = try access(holding: NSTemporaryDirectory() + "uniterm-elsewhere")

    for access in [held, outside, ReadAccess.none] {
      let captured =
        captureNow(
          applet.applet, CaptureRequest(target: .tab, caller: program(access), scale: 2))?
        .errorValue
        == nil

      XCTAssertEqual(captured, applet.mayTell(access), "\(access)")
    }
  }
}
