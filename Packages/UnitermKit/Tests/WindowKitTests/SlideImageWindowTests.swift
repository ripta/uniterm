import AppKit
import AppletFixtures
import AppletKit
import AppletTestSupport
import ControllerPackage
import LookupTestSupport
import PaneModel
import ScriptTestSupport
import ScriptWire
import SourceAccess
import XCTest

@testable import ScriptHost
@testable import TextViewerApplet
@testable import WindowKit

/// A slide's image folder through the window side of the host API, as a script reaches it. The
/// package tests of the open, of dispatch, and of the viewer prove each rule alone. These prove
/// that the window hands the grant to a command that declares it, asks the host again at each
/// read, and does not make a loop that keeps a closed pane's applet alive.
@MainActor
final class SlideImageWindowTests: XCTestCase {
  /// A value the test changes while closures the window keeps read it.
  @MainActor
  private final class Cell<Value> {
    var value: Value

    init(_ value: Value) { self.value = value }
  }

  private struct Revoked: Error {}

  private var base = ""

  override func setUp() async throws {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-slide-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(
      at: url.appendingPathComponent("grant/deck"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: url.appendingPathComponent("outside"), withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    guard let pointer = realpath(url.path, nil) else { throw CocoaError(.fileNoSuchFile) }

    defer { free(pointer) }

    base = String(cString: pointer)

    try Self.png(width: 5).write(to: URL(fileURLWithPath: base + "/grant/deck/a.png"))
    try Self.png(width: 8).write(to: URL(fileURLWithPath: base + "/outside/b.png"))
  }

  private static func png(width: Int) -> Data {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 1, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!

    return rep.representation(using: .png, properties: [:])!
  }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    fixture.windows.imageFolderLookup = WindowScripting.imageFolderLookup(over: liveLookupPool())
    return fixture
  }

  private func send(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID, type: String,
    command: String, arguments: String, folder: Cell<InputFolderScope?>?, allowed: Cell<Bool>
  ) async throws -> ScriptValue {
    let caller = ScriptCaller(
      connection: 1, window: controller.scriptWindowID, pane: controller.focusedPane)

    let target = fixture.commandTarget(controller, pane)

    if let folder {
      return try await fixture.scripting.sendCommand(
        to: target, appletType: type, schemaVersion: ScriptSchemaVersion(major: 0),
        command: command, arguments: arguments, caller: caller, inputFolder: { folder.value },
        budget: .testing, stillAllowed: { if !allowed.value { throw Revoked() } })
    }

    return try await fixture.scripting.sendCommand(
      to: target, appletType: type, schemaVersion: ScriptSchemaVersion(major: 0),
      command: command, arguments: arguments, caller: caller,
      budget: .testing, stillAllowed: { if !allowed.value { throw Revoked() } })
  }

  private func pathsPane(
    _ controller: MainWindowController
  ) throws -> (pane: NodeID, applet: PathsFixture) {
    let pane = try XCTUnwrap(
      controller.openPane(
        .hosted(typeID: PathsFixture.typeID), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)
    controller.enableRemoteControl(pane)

    return (pane, try XCTUnwrap(controller.paneArea.applet(for: pane) as? PathsFixture))
  }

  private func scope() -> Cell<InputFolderScope?> {
    var scope = InputFolderScope(
      folder: base + "/grant", recorded: [], comparison: .exact, canonical: base + "/grant")

    scope.followed = FolderHold(links: [])

    return Cell(scope)
  }

  private func json(_ text: String) -> String {
    String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self)
  }

  // MARK: Hand-off

  /// Catches a window that hands dispatch another folder than the run holds, or drops the links
  /// the run follows.
  func testTheRunsFolderReachesDispatchAsTheRunHoldsIt() {
    var scope = InputFolderScope(
      folder: "/shown", recorded: [], comparison: .exact, canonical: "/real")

    scope.followed = FolderHold(links: ["/shown"])

    let through = WindowScripting.appletInputFolder(scope, finding: diskImageFolderLookup)

    XCTAssertEqual(through.folder, "/real")
    XCTAssertEqual(through.written, "/shown")
    XCTAssertEqual(through.hold, scope.followed)

    scope.followed = FolderHold(links: [])

    let plain = WindowScripting.appletInputFolder(scope, finding: diskImageFolderLookup)

    XCTAssertEqual(plain.written, "/real")
    XCTAssertEqual(plain.hold, FolderHold(links: []))

    scope.followed = nil

    let unheld = WindowScripting.appletInputFolder(scope, finding: diskImageFolderLookup)

    XCTAssertEqual(unheld.written, "/shown")
    XCTAssertNil(unheld.hold)
  }

  /// Catches an image read from the folder a program claims its input folder leads to, when
  /// uniterm could not confirm the claim.
  func testAnUnconfirmedClaimIsNeverRead() async throws {
    let written = base + "/grant/deck"
    let look = await InputFolderLook.of(
      written: written, claimed: base + "/outside", using: diskFolders,
      trace: { _ in .unchecked("Its drive did not answer.") })

    XCTAssertNil(look.canonical)

    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    let folder = Cell<InputFolderScope?>(
      InputFolderScope(folder: written, comparison: look.comparison, canonical: look.canonical))

    _ = try await send(
      fixture, controller, pane, type: PathsFixture.typeID, command: "show-images",
      arguments: #"{"base":\#(json(written))}"#, folder: folder, allowed: Cell(true))

    let grant = try XCTUnwrap(applet.imageFolder)
    let own = await grant.readImage(named: "a.png", limit: 1 << 20)
    let claimed = await grant.readImage(named: "b.png", limit: 1 << 20)

    XCTAssertEqual(own, Self.png(width: 5))
    XCTAssertNil(claimed)
  }

  /// Catches a folder behind a link that uniterm could not check, allowed for the run, whose images
  /// never load, or one that serves an image from outside where the written folder leads. A command
  /// names the base folder by where the folder leads, or as it was written.
  func testAFolderThatWasNotCheckedIsFollowedWhereverItLeads() async throws {
    let shown = base + "/shown"

    try FileManager.default.createSymbolicLink(
      atPath: shown, withDestinationPath: base + "/grant/deck")

    let allowed = ControllerPermission(.inputFolder(InputFolderScope(folder: shown, recorded: [])))
      .followingAsShown([shown: .unchecked("Its drive did not answer.")])
    guard case .inputFolder(let scope) = allowed.kind else { return XCTFail("no input folder") }

    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)

    func show(_ folder: String) async throws -> ImageFolderGrant {
      _ = try await send(
        fixture, controller, pane, type: PathsFixture.typeID, command: "show-images",
        arguments: #"{"base":\#(json(folder))}"#, folder: Cell(scope), allowed: Cell(true))

      return try XCTUnwrap(applet.imageFolder)
    }

    for folder in [shown, base + "/grant/deck"] {
      let image = await (try await show(folder)).readImage(named: "a.png", limit: 1 << 20)

      XCTAssertEqual(image, Self.png(width: 5), folder)
    }

    let outside = await (try await show(base + "/outside"))
      .readImage(named: "b.png", limit: 1 << 20)

    XCTAssertNil(outside)
  }

  /// Catches a window that hands no read to the applet, or one that never asks the host again. The
  /// read serves a file under the base folder while the run holds its folder. It serves nothing
  /// once the host's check fails, and nothing once the run holds no folder.
  func testTheWindowHandsAReadThatTheHostCanEnd() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    let folder = scope()
    let allowed = Cell(true)

    _ = try await send(
      fixture, controller, pane, type: PathsFixture.typeID, command: "show-images",
      arguments: #"{"base":\#(json(base + "/grant"))}"#, folder: folder, allowed: allowed)

    let grant = try XCTUnwrap(applet.imageFolder)
    let served = await grant.readImage(named: "deck/a.png", limit: 1 << 20)

    XCTAssertEqual(served, Self.png(width: 5))

    let outside = await grant.readImage(named: "../outside/b.png", limit: 1 << 20)

    XCTAssertNil(outside)

    allowed.value = false

    let revoked = await grant.readImage(named: "deck/a.png", limit: 1 << 20)

    XCTAssertNil(revoked, "a read ran after the host's check failed")

    allowed.value = true
    folder.value = nil

    let none = await grant.readImage(named: "deck/a.png", limit: 1 << 20)

    XCTAssertNil(none, "a read ran after the run lost its folder")
  }

  /// Catches a base folder outside the run's folder, and a run with no folder, that reach the
  /// applet. Each is refused through the window and leaves the applet with no read. A command that
  /// declares no granted folder gets none, though the run holds one.
  func testARefusedBaseFolderNeverReachesTheApplet() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    let allowed = Cell(true)

    for (arguments, folder) in [
      (#"{"base":\#(json(base + "/outside"))}"#, scope()),
      (#"{"base":\#(json(base))}"#, scope()),
      (#"{"base":\#(json(base + "/grant"))}"#, nil),
    ] {
      do {
        _ = try await send(
          fixture, controller, pane, type: PathsFixture.typeID, command: "show-images",
          arguments: arguments, folder: folder, allowed: allowed)
        XCTFail("a base folder was accepted: \(arguments)")
      } catch let error as ScriptCallError {
        XCTAssertEqual(error.kind, .refused, arguments)
      }
    }

    XCTAssertNil(applet.imageFolder)

    _ = try await send(
      fixture, controller, pane, type: PathsFixture.typeID, command: "show-note", arguments: "{}",
      folder: scope(), allowed: allowed)

    XCTAssertFalse(applet.lastCommandHeldGrant)
  }

  /// Catches a loop through the window's authority check. The applet keeps the read, and the read
  /// keeps the check. When the check holds the pane's applet strongly, a closed pane's applet
  /// never frees. The applet must free while the read is still held. A pane that holds no read
  /// frees at the same point, so a pane kept alive for another reason fails the control first.
  func testAClosedPanesAppletFreesWhileItsReadIsStillHeld() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let folder = scope()
    let allowed = Cell(true)

    func freed(sendingBase: Bool) async throws -> (applet: Bool, grant: ImageFolderGrant?) {
      var (pane, applet): (NodeID, PathsFixture?) = try pathsPane(controller)

      if sendingBase {
        _ = try await send(
          fixture, controller, pane, type: PathsFixture.typeID, command: "show-images",
          arguments: #"{"base":\#(json(base + "/grant"))}"#, folder: folder, allowed: allowed)
      }

      let grant = applet?.imageFolder
      let weakApplet = WeakBox(applet)

      applet = nil
      controller.closePane(pane, appletEnded: true)
      await Task.yield()

      return (weakApplet.value == nil, grant)
    }

    let control = try await freed(sendingBase: false)

    XCTAssertTrue(control.applet, "a closed pane's applet is kept for another reason")

    let held = try await freed(sendingBase: true)
    let grant = try XCTUnwrap(held.grant)

    XCTAssertTrue(held.applet, "the closed pane's applet is kept by its own read")

    let served = await grant.readImage(named: "deck/a.png", limit: 1 << 20)

    XCTAssertNil(served, "a read served for a pane that is gone")
  }

  // MARK: The real viewer

  /// Catches a slide that never reaches the real viewer's page through the window, and a Reload
  /// after the run's check fails that still reads. The image loads under the run's folder. Once
  /// the check fails and the page's process ends, a Reload shows no image.
  func testARealViewerShowsAnImageOnlyWhileTheRunHoldsItsFolder() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.textViewer, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    fixture.adopt(
      controller, pane,
      as: ScriptCaller(
        connection: 1, window: controller.scriptWindowID, pane: controller.focusedPane))

    let viewer = try XCTUnwrap(controller.paneArea.applet(for: pane) as? TextViewerApplet)
    let folder = scope()
    let allowed = Cell(true)

    _ = try await send(
      fixture, controller, pane, type: "text-viewer", command: "show-markdown",
      arguments:
        #"{"text":"![pic](a.png)","style":"slide","base-folder":\#(json(base + "/grant/deck"))}"#,
      folder: folder, allowed: allowed)

    func imageWidth() async -> Double? {
      let body = """
        const image = document.querySelector('img');

        if (!image) return -1;

        if (!image.complete) {
          await new Promise(function (resolve) {
            image.addEventListener('load', resolve, { once: true });
            image.addEventListener('error', resolve, { once: true });
          });
        }

        return image.naturalWidth;
        """

      let rendered = await SlideWait.until {
        viewer.content.markdownView?.isRendered == true
      }

      guard rendered else { return nil }

      return (await viewer.content.markdownView?.run(body) as? NSNumber)?.doubleValue
    }

    let shown = await imageWidth()

    XCTAssertEqual(shown, 5)

    allowed.value = false

    let view = try XCTUnwrap(viewer.content.markdownView)
    let before = view.generation

    view.onTerminated?()
    viewer.reload()

    let again = await SlideWait.until {
      guard let current = viewer.content.markdownView else { return false }

      return current.generation > before && current.isRendered
    }

    XCTAssertTrue(again)

    let ended = await imageWidth()

    XCTAssertEqual(ended, 0)
  }
}

private final class WeakBox<Value: AnyObject> {
  weak var value: Value?

  init(_ value: Value?) { self.value = value }
}

/// Polls for a condition the page reaches in another process. The real-viewer test cannot be
/// cheaper than a real window and a real page: it proves the window's wiring reaches WebKit's
/// scheme handler, which no fixture applet has. It costs about 0.3 seconds, and the other three
/// tests in the file use a fixture applet and cost under 0.1 second each.
@MainActor
private enum SlideWait {
  static func until(seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)

    while ContinuousClock.now < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(10))
    }

    return condition()
  }
}
