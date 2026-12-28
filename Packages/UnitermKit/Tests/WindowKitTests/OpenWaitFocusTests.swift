import AppKit
import AppletKit
import DirectoryResolution
import PaneModel
import SourceAccess
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import FileExplorerApplet
@testable import ImageViewerApplet
@testable import MapViewerApplet
@testable import TextViewerApplet
@testable import WindowKit

extension MainWindowController {
  /// Adds tabs for paths, as an open adds them for files it looked at.
  fileprivate func addRoutedTabs(_ files: [URL], to pane: NodeID, focus: Bool = true)
    -> [Task<Void, Never>]?
  {
    let items = files.map {
      WalkItem(
        source: SourceFile($0),
        startDirectory: SourceStartDirectory.of($0, isFolder: $0.hasDirectoryPath), type: "")
    }

    return addRoutedTabs(items, to: pane, focus: focus)
  }
}

/// A pane with two fields. It gives the keyboard to the first when it is focused, so a test tells
/// a user who moved to the second from one who was never moved.
@MainActor
private final class TwoFieldApplet: FakeApplet {
  let first = NSTextField()
  let second = NSTextField()

  override init() {
    super.init()

    view.addSubview(first)
    view.addSubview(second)
  }

  override func focus() {
    view.window?.makeFirstResponder(first)
  }
}

/// Where a file that answers late leaves the keyboard, and which windows and tabs it may touch.
@MainActor
final class OpenWaitFocusTests: XCTestCase {
  private func fixture(ambiguous: Bool = false) throws -> StuckFixture {
    let fixture = try StuckFixture(ambiguous: ambiguous)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func wait(
    _ what: String, until done: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    for _ in 0..<500 where !done() {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(done(), what, file: file, line: line)
  }

  private func holds(_ fixture: StuckFixture, _ applet: any Applet) -> Bool {
    fixture.controllers.contains { $0.paneArea.paneID(for: applet) != nil }
  }

  /// A responder's own identity, or the field a window's shared field editor types into.
  private func typedInto(_ window: MainWindowController) -> AnyObject? {
    let responder = window.window?.firstResponder

    if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate }

    return responder
  }

  private enum Moved: CaseIterable {
    case nothing, key, pane, window, field
  }

  private struct Scene {
    let fixture: StuckFixture
    let window: MainWindowController
    let applet: TwoFieldApplet
    let other: MainWindowController
    let origin: NodeID
    let beside: NodeID
  }

  private func scene() throws -> Scene {
    let fixture = try fixture()
    let other = try fixture.routing.windows.open()
    let applet = TwoFieldApplet()
    let window = try fixture.routing.windows.open(routing: applet)
    let origin = window.focusedPane
    let beside = try XCTUnwrap(window.placeRouted(FakeApplet(), beside: origin, focus: false))
    fixture.routing.windows.noteKey(window)
    window.paneArea.focus(origin)

    return Scene(
      fixture: fixture, window: window, applet: applet, other: other, origin: origin,
      beside: beside)
  }

  private func move(_ moved: Moved, in scene: Scene) {
    switch moved {
    case .nothing: break
    case .key: scene.fixture.secondsSinceKey = 0.1
    case .pane: scene.window.paneArea.focus(scene.beside, keyboard: false)
    case .window: scene.fixture.routing.windows.noteKey(scene.other)
    case .field: scene.window.window?.makeFirstResponder(scene.applet.second)
    }
  }

  /// Catches each way the user moves on that a late file overlooks, with the banner already up.
  /// The file takes the keyboard only when the user did none of them.
  func testALateFileTakesTheKeyboardOnlyFromAUserWhoDidNothing() async throws {
    for moved in Moved.allCases {
      let scene = try scene()
      let fixture = scene.fixture

      let report = await fixture.opener.openNearest(
        [try fixture.stuck("one.txt")],
        from: RouteAnchor(controller: scene.window, pane: scene.origin))

      move(moved, in: scene)

      let pane = scene.window.focusedPane
      let typing = typedInto(scene.window)
      fixture.clock = 30

      if moved != .key { fixture.secondsSinceKey = 1000 }
      if moved == .key { fixture.secondsSinceKey = 5 }

      fixture.slow.comeBack()
      await report.waiting?.value

      let routed = try XCTUnwrap(fixture.routing.box.made.last)
      let took = scene.window.paneArea.paneID(for: routed) == scene.window.focusedPane

      XCTAssertEqual(took, moved == .nothing, "\(moved)")

      if moved != .nothing {
        XCTAssertEqual(scene.window.focusedPane, pane, "\(moved)")
        XCTAssertTrue(typedInto(scene.window) === typing, "\(moved) changed the first responder")
      }
    }
  }

  /// Catches a key or a move in the half second before the banner, forgotten because the focus was
  /// first looked at when the banner went up.
  func testAKeyOrAMoveBeforeTheBannerIsNotForgotten() async throws {
    for moved in [Moved.key, .pane, .window, .field] {
      let scene = try scene()
      let fixture = scene.fixture
      fixture.holdsPatience = true

      let open = Task { @MainActor in
        await fixture.opener.openNearest(
          [try fixture.stuck("one.txt")],
          from: RouteAnchor(controller: scene.window, pane: scene.origin))
      }

      try await wait("the file is asked for") { !fixture.slow.opened.isEmpty }

      // The key comes 0.2 seconds after the open was asked for, and the banner at 0.5.
      move(moved, in: scene)
      fixture.clock = 0.5
      fixture.secondsSinceKey = moved == .key ? 0.3 : 1000
      fixture.holdsPatience = false

      let report = try await open.value
      let pane = scene.window.focusedPane

      fixture.clock = 30
      if moved == .key { fixture.secondsSinceKey = 29.8 }

      fixture.slow.comeBack()
      await report.waiting?.value

      XCTAssertEqual(scene.window.focusedPane, pane, "\(moved)")
    }
  }

  /// Catches a late file that takes the keyboard from the file of the same open that opened first,
  /// on either way an open is made.
  func testALateFileLeavesTheKeyboardWithTheOneThatOpenedFirst() async throws {
    for program in [false, true] {
      let fixture = try fixture()
      let key = try fixture.routing.windows.open()
      let window = try fixture.routing.windows.open()
      fixture.healthy = 1
      let files = [try fixture.routing.textFile("a.txt"), try fixture.stuck("slow.txt")]
      // The open is for a window that never becomes the key one, as when the app is in the back. The
      // key window stays as it was, so only the open itself tells a late file that another of its
      // files has the keyboard.
      fixture.routing.windows.noteKey(key)
      let anchor = RouteAnchor(controller: window, pane: window.focusedPane)

      let report =
        program
        ? await fixture.opener.open(files, from: anchor)
        : await fixture.opener.openNearest(files, from: anchor)

      let early = try XCTUnwrap(report.opened.first)
      fixture.slow.comeBack()
      await report.waiting?.value

      XCTAssertEqual(fixture.routing.box.made.count, 2)
      XCTAssertEqual(early.controller.focusedPane, early.pane, "program: \(program)")
    }
  }

  /// Catches a tab added behind that is in the list and never reads its file, which shows nothing
  /// once the user selects it.
  func testATabAddedBehindReadsItsFile() async throws {
    let fixture = try fixture()
    let folder = fixture.routing.directory

    let image = folder.appendingPathComponent("one.png")
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ))
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: image)

    let text = folder.appendingPathComponent("one.md")
    try Data("# Title\n".utf8).write(to: text)
    let table = folder.appendingPathComponent("one.csv")
    try Data("a,b\n1,2\n".utf8).write(to: table)
    let map = folder.appendingPathComponent("one.geojson")
    try Data(
      #"{"type":"Feature","geometry":{"type":"Point","coordinates":[1,2]},"properties":{}}"#.utf8
    ).write(to: map)

    let path = folder.path
    let textViewer = TextViewerApplet(
      startDirectory: path, directories: .testing(), sources: .testing())
    let imageViewer = ImageViewerApplet(
      startDirectory: path, directories: .testing(), sources: .testing())
    let dataViewer = DataViewerApplet(
      startDirectory: path, directories: .testing(), sources: .testing())
    let mapViewer = MapViewerApplet(
      startDirectory: path, directories: .testing(), sources: .testing())
    let explorer = FileExplorerApplet(
      showing: path, home: DirectoryResolver.testing().home,
      lister: FolderLister(looking: liveLookupPool()))

    let viewers: [(String, any Applet, URL, @MainActor (AppletTabID) -> Bool)] = [
      (
        "text", textViewer, text,
        { id in
          guard let tab = textViewer.tabByID[id] else { return false }
          if case .message = tab.content.body { return false }
          return true
        }
      ),
      // No image decoder runs here, so a read ends in a picture or in a problem the tab shows.
      (
        "image", imageViewer, image,
        { id in
          let phase = imageViewer.tabByID[id]?.phase

          return phase != .empty && phase != .opening
        }
      ),
      ("data", dataViewer, table, { dataViewer.tabByID[$0]?.primary.phase == .loaded }),
      ("map", mapViewer, map, { mapViewer.tabByID[$0]?.document != nil }),
      ("explorer", explorer, folder, { explorer.list.byID[$0]?.listing != nil }),
    ]

    for (name, applet, file, loaded) in viewers {
      let window = try fixture.routing.windows.open()
      let pane = try XCTUnwrap(window.placeRouted(applet, beside: window.focusedPane))
      addTeardownBlock { @MainActor in applet.close() }

      let first = try XCTUnwrap(window.addRoutedTabs([file], to: pane))
      for add in first { await add.value }

      let selected = applet.publishedTabs.selected
      let added = try XCTUnwrap(window.addRoutedTabs([file], to: pane, focus: false))
      for add in added { await add.value }

      let behind = try XCTUnwrap(applet.publishedTabs.all.map(\.id).last)
      XCTAssertNotEqual(behind, selected, name)
      try await wait("\(name) reads the tab behind") { loaded(behind) }
    }
  }

  /// Catches a tab added to an empty viewer the user sits in, which would replace what they have
  /// their keys in.
  func testAnEmptyViewerWithTheKeyboardKeepsItsTab() async throws {
    let fixture = try fixture()
    let path = fixture.routing.directory.path

    let viewers: [(String, any Applet)] = [
      (
        "text", TextViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      (
        "image",
        ImageViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      (
        "data", DataViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      ("map", MapViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())),
    ]

    for (name, applet) in viewers {
      let window = try fixture.routing.windows.open(routing: applet)
      addTeardownBlock { @MainActor in applet.close() }
      window.paneArea.focus(window.focusedPane)

      let selected = applet.publishedTabs.selected
      let typing = typedInto(window)

      let added = try XCTUnwrap(
        window.addRoutedTabs(
          [URL(fileURLWithPath: path + "/one")], to: window.focusedPane, focus: false))
      for add in added { await add.value }

      XCTAssertEqual(applet.publishedTabs.count, 2, name)
      XCTAssertEqual(applet.publishedTabs.selected, selected, name)
      XCTAssertTrue(typedInto(window) === typing, name)
    }
  }

  /// Catches a pane placed without focus that moves the keyboard inside the pane it left, as from a
  /// browser's address bar to its page, or from a terminal's find field to its shell.
  func testAPanePlacedWithoutFocusLeavesTheFirstResponder() throws {
    let scene = try scene()
    scene.window.window?.makeFirstResponder(scene.applet.second)

    XCTAssertNotNil(scene.window.placeRouted(FakeApplet(), beside: scene.origin, focus: false))

    XCTAssertTrue(typedInto(scene.window) === scene.applet.second)
    XCTAssertEqual(scene.window.focusedPane, scene.origin)
  }

  /// Catches a tab added without focus that is selected, so it replaces what the user is looking at
  /// or typing in. Every applet that takes routed files as tabs is here.
  func testATabAddedWithoutFocusIsNotSelected() async throws {
    let fixture = try fixture()
    let path = fixture.routing.directory.path

    let viewers: [(String, any Applet)] = [
      (
        "text", TextViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      (
        "image",
        ImageViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      (
        "data", DataViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())
      ),
      ("map", MapViewerApplet(startDirectory: path, directories: .testing(), sources: .testing())),
      (
        "explorer",
        FileExplorerApplet(
          showing: path, home: DirectoryResolver.testing().home,
          lister: FolderLister(looking: liveLookupPool()))
      ),
    ]

    for (name, applet) in viewers {
      // The user types in the second field of another pane.
      let user = TwoFieldApplet()
      let window = try fixture.routing.windows.open(routing: user)
      let origin = window.focusedPane
      let pane = try XCTUnwrap(window.placeRouted(applet, beside: origin))
      addTeardownBlock { @MainActor in applet.close() }

      let first = try XCTUnwrap(
        window.addRoutedTabs([URL(fileURLWithPath: path + "/first")], to: pane))
      for add in first { await add.value }

      window.paneArea.focus(origin)
      window.window?.makeFirstResponder(user.second)

      let selected = applet.publishedTabs.selected
      let count = applet.publishedTabs.count
      let typing = typedInto(window)

      let added = try XCTUnwrap(
        window.addRoutedTabs(
          [URL(fileURLWithPath: path + "/second"), URL(fileURLWithPath: path + "/third")], to: pane,
          focus: false))
      for add in added { await add.value }

      XCTAssertEqual(applet.publishedTabs.count, count + 2, name)
      XCTAssertEqual(applet.publishedTabs.selected, selected, name)
      XCTAssertEqual(window.focusedPane, origin, name)
      XCTAssertTrue(
        typedInto(window) === typing,
        "\(name) \(String(describing: typing)) -> \(String(describing: typedInto(window)))")
    }
  }

  /// Catches a window made for a late file that covers the one being typed in.
  func testAWindowMadeForALateFileStaysBehind() async throws {
    let fixture = try fixture()
    let window = try fixture.routing.windows.open()

    let report = await fixture.opener.open(
      [try fixture.stuck("one.txt"), try fixture.stuck("two.txt")],
      from: fixture.routing.windows.launchAnchor())

    fixture.secondsSinceKey = 0
    fixture.clock = 30
    fixture.slow.comeBack()
    await report.waiting?.value

    let made = try XCTUnwrap(fixture.controllers.last)
    XCTAssertFalse(made === window)
    XCTAssertLessThan(
      try XCTUnwrap(window.window).orderedIndex, try XCTUnwrap(made.window).orderedIndex)
  }

  /// Catches a launcher closed while the user types in it, when the file it waited beside lands.
  func testALauncherTheUserTypedInStays() async throws {
    let fixture = try fixture()

    let report = await fixture.opener.openNearest([try fixture.stuck("one.txt")], from: nil)

    let window = try XCTUnwrap(fixture.controllers.first)
    let launcher = try XCTUnwrap(
      window.paneArea.applet(for: window.focusedPane) as? LauncherApplet)
    launcher.launcher.setFilter("term")
    fixture.secondsSinceKey = 0

    fixture.slow.comeBack()
    await report.waiting?.value

    XCTAssertEqual(window.paneIDs.count, 2)
    XCTAssertTrue(window.paneArea.applet(for: window.focusedPane) === launcher)
  }

  /// Catches a file that lands in a window closed while the file was still being looked at, where
  /// nobody can see it.
  func testAFileNeverLandsInAClosedWindow() async throws {
    let fixture = try fixture()
    _ = try fixture.routing.windows.open()
    let window = try fixture.routing.windows.open()
    let anchor = RouteAnchor(controller: window, pane: window.focusedPane)
    fixture.holdsPatience = true

    let open = Task { @MainActor in
      await fixture.opener.open([try fixture.stuck("one.txt")], from: anchor)
    }

    try await wait("the file is asked for") { !fixture.slow.opened.isEmpty }
    window.window?.close()
    fixture.slow.comeBack()

    let report = try await open.value

    let routed = try XCTUnwrap(fixture.routing.box.made.last)
    XCTAssertTrue(holds(fixture, routed))
    XCTAssertEqual(report.opened.count, 1)
    XCTAssertTrue(report.opened.allSatisfy { fixture.routing.windows.holds($0.controller) })
  }

  /// Catches a late file that lands in its window after the window closed on the chooser.
  func testAWindowClosedOnTheChooserSendsTheFileElsewhere() async throws {
    for program in [false, true] {
      let fixture = try fixture(ambiguous: true)
      _ = try fixture.routing.windows.open()
      let window = try fixture.routing.windows.open()
      let anchor = RouteAnchor(controller: window, pane: window.focusedPane)
      fixture.choose = {
        window.window?.close()
        return "viewer"
      }

      let report =
        program
        ? await fixture.opener.open([try fixture.stuck("one.txt")], from: anchor)
        : await fixture.opener.openNearest([try fixture.stuck("one.txt")], from: anchor)

      fixture.slow.comeBack()
      await report.waiting?.value

      let routed = try XCTUnwrap(fixture.routing.box.made.last, "program: \(program)")
      XCTAssertTrue(holds(fixture, routed), "program: \(program)")
    }
  }
}
