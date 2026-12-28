import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import HelperHost
import ImageTestSupport
import LookupPool
import LookupTestSupport
import PDFKit
import PaneModel
import Preferences
import SourceAccess
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import ImageViewerApplet
@testable import MapViewerApplet
@testable import TextViewerApplet
@testable import WindowKit

/// Windows and a router with the real viewers, whose files are looked at by the real helper.
@MainActor
final class ViewerRoutingFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-checked")
  let windows: WindowSet
  let opener: RoutedOpener
  let directory: URL

  init(look: @escaping FileLooker, checkedFiles: CheckedFileBudget = CheckedFileBudget()) throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-checked-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)

    let makeApplet: AppletFactory = { _, _ in FakeApplet() }

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingWith: applet,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      })

    let resolver = DirectoryResolver.testing()
    let factories: [String: AppletSourceFactory] = [
      "text": { file, start in
        try TextViewerApplet.opening(
          file, startDirectory: start, directories: resolver, sources: .testing())
      },
      "data": { file, start in
        try DataViewerApplet.opening(
          file, startDirectory: start, directories: resolver, sources: .testing())
      },
      "image": { file, start in
        // The helper built beside the tests, so a file that loads aside can be decoded.
        let applet = ImageViewerApplet(
          startDirectory: start,
          settings: HelperSettings(
            location: HelperLocation(url: ImageFixtures.packageHelper())),
          helperBudget: .shared, bitmapBudget: .shared, directories: resolver, sources: .testing())
        applet.selected.replace(with: file, startDirectory: start)

        return applet
      },
      "map": { file, start in
        MapViewerApplet.opening(
          file, startDirectory: start, directories: resolver, sources: .testing())
      },
    ]

    let declarations = [
      ("text", "com.adobe.pdf"), ("data", "public.comma-separated-values-text"),
      ("image", "public.png"), ("map", "public.geojson"), ("text", "public.rtf"),
      ("text", "net.daringfireball.markdown"),
    ].reduce(into: [String: [OpenedType]]()) { opens, pair in
      opens[pair.0, default: []].append(OpenedType(pair.1, rank: .owner))
    }.map { id, opens in
      AppletTypeDeclaration(typeID: id, displayName: id, symbolName: "doc", opens: opens)
    }

    opener = RoutedOpener(
      windows: windows, declarations: declarations, factories: factories, look: look,
      patience: patient, tabbedTypes: ["text", "data", "image", "map"],
      store: SavedChoiceStore(defaults: testDefaults.defaults), confirmBatch: { _, _ in true },
      checkedFiles: checkedFiles)

    windows.routedOpener = opener
  }

  func cleanUp() {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  /// Opens one file as the user does, and returns the applet it opened in.
  func open(_ file: URL) async throws -> any Applet {
    let report = await opener.openNearest([file], from: nil)

    XCTAssertEqual(report.failures, [])

    let placed = try XCTUnwrap(report.opened.first)

    return try XCTUnwrap(placed.controller.paneArea.applet(for: placed.pane))
  }
}

/// A viewer reads the file that the helper checked and opened, also when another file takes its
/// path between the look and the viewer's read. Catches a viewer that opens the path again.
@MainActor
final class CheckedFileViewerTests: XCTestCase {
  /// The bytes to put at the path once it has been looked at.
  private final class Swap: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?
    private var removes = false

    func arm(_ data: Data) { lock.withLock { bytes = data } }

    /// Takes the file off its path once it has been looked at, as a move or a delete does.
    func armRemoval() { lock.withLock { removes = true } }

    /// Puts another file at the path, as a save by rename does.
    func perform(at url: URL) {
      let (data, removing) = lock.withLock { (bytes, removes) }

      if removing { try? FileManager.default.removeItem(at: url) }
      if let data { try? data.write(to: url, options: .atomic) }
    }
  }

  private var fixture: ViewerRoutingFixture!
  private let swap = Swap()

  override func setUp() async throws {
    let real = HelperFileLooker.looker(over: liveLookupPool())
    let swap = swap

    fixture = try ViewerRoutingFixture { url, again in
      let found = await real(url, again)
      swap.perform(at: url)

      return found
    }
  }

  override func tearDown() async throws {
    fixture.cleanUp()
  }

  private func file(_ name: String, _ data: Data, then other: Data) throws -> URL {
    let url = fixture.directory.appendingPathComponent(name)
    try data.write(to: url)
    swap.arm(other)

    return url
  }

  /// Whether a window has said, anywhere the user can find it, that a file was replaced.
  private func saysReplaced() -> Bool {
    fixture.windows.controllers.contains { controller in
      controller.statusCenter.history.contains { $0.text.contains("replaced by another file") }
    }
  }

  /// Catches a text viewer that shows the checked file and then watches its path without seeing
  /// that another file is there, so it goes on showing what the path no longer holds.
  func testTheTextViewerFollowsAFileThatReplacedTheCheckedOne() async throws {
    let url = try file("page.pdf", Self.pdf("checked"), then: Self.pdf("replacement"))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? TextViewerApplet)

    try await until {
      applet.selected.content.pdfView.document?.string?.contains("replacement") == true
    }
  }

  /// The same for the map viewer, whose watch starts after its read.
  func testTheMapViewerFollowsAFileThatReplacedTheCheckedOne() async throws {
    let url = try file("pins.geojson", Self.points(1), then: Self.points(2))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? MapViewerApplet)

    try await until { applet.selected.document == Self.points(2) }
  }

  /// The looks of one file, the second of which gets no answer.
  private final class SecondLookFails: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Bool] = []

    /// Whether each look was asked for again by the user, in order.
    var looks: [Bool] { lock.withLock { asked } }

    func next(again: Bool) -> Int {
      lock.withLock {
        asked.append(again)

        return asked.count
      }
    }
  }

  private func button(_ identifier: String, in fixture: ViewerRoutingFixture) -> NSButton? {
    var views = fixture.windows.controllers.compactMap { $0.window?.contentView }

    while let view = views.popLast() {
      if let button = view as? NSButton, button.accessibilityIdentifier() == identifier,
        !button.isHiddenOrHasHiddenAncestor
      {
        return button
      }

      views += view.subviews
    }

    return nil
  }

  /// Catches a viewer that shows nothing, or reads the path, when the file it was to read was let
  /// go and cannot be checked again. Also one that offers no way to ask again, or asks without
  /// going back to a helper at once.
  func testEveryViewerSaysWhenItsFileCannotBeCheckedAgain() async throws {
    let viewers: [(name: String, data: Data, button: String, reload: AppletCommandSet)] = [
      ("page.pdf", Self.pdf("unread"), "text-viewer-try-again", TextViewerApplet.commandSet),
      ("notes.md", Data("# unread".utf8), "text-viewer-try-again", TextViewerApplet.commandSet),
      (
        "letter.rtf", Data("{\\rtf1 unread}".utf8), "text-viewer-try-again",
        TextViewerApplet.commandSet
      ),
      (
        "rows.csv", Data("n\nunread\n".utf8), "data-viewer-try-again", DataViewerApplet.commandSet
      ),
      (
        "shot.png", ImageFixtures.png(width: 8, height: 8), "image-viewer-retry",
        ImageViewerApplet.commandSet
      ),
      ("pins.geojson", Self.points(1), "map-viewer-try-again", MapViewerApplet.commandSet),
    ]
    let real = HelperFileLooker.looker(over: liveLookupPool())

    for viewer in viewers {
      for byCommand in [false, true] {
        let what = "\(viewer.name), by command: \(byCommand)"
        let calls = SecondLookFails()
        let fixture = try ViewerRoutingFixture(
          look: { url, again in
            if calls.next(again: again) == 2 { return .unchecked("The drive did not answer.") }

            return await real(url, again)
          }, checkedFiles: CheckedFileBudget(limit: 0))
        addTeardownBlock { @MainActor in fixture.cleanUp() }

        let url = fixture.directory.appendingPathComponent(viewer.name)
        try viewer.data.write(to: url)

        let applet = try await fixture.open(url)

        try await until("\(what): the viewer says why") {
          fixture.windows.controllers.contains { controller in
            controller.statusCenter.history.contains {
              $0.text.contains("The drive did not answer.")
            }
          }
        }
        try await until("\(what): it offers to try again") {
          self.button(viewer.button, in: fixture) != nil
        }

        if button(viewer.button, in: fixture) == nil { return }

        if byCommand {
          let reload = try XCTUnwrap(viewer.reload.commands.first { $0.name == "reload" }, what)

          XCTAssertTrue(reload.isAvailable(applet), what)
          reload.run(applet)
        } else {
          button(viewer.button, in: fixture)?.performClick(nil)
        }

        try await until("\(what): a helper is asked again at once") { calls.looks.contains(true) }
        try await until("\(what): the offer goes") {
          self.button(viewer.button, in: fixture) == nil
        }

        if let data = applet as? DataViewerApplet {
          try await until(what) { data.selected.session.phase == .loaded }
        } else if let image = applet as? ImageViewerApplet {
          try await until(what) { image.selected.openFile != nil }
        } else if let map = applet as? MapViewerApplet {
          try await until(what) { map.selected.document == viewer.data }
        } else if let text = applet as? TextViewerApplet, viewer.name == "page.pdf" {
          try await until(what) {
            text.selected.content.pdfView.document?.string?.contains("unread") == true
          }
        }
      }
    }
  }

  /// Catches a viewer that keeps the file an open was handed after another file took its place, so
  /// that a Reload shows the first file under the second one's name.
  func testAFileThatCommitsBesideAnUnreadOneIsWhatTheViewerReadsAgain() async throws {
    let viewers: [(first: String, second: String, one: Data, two: Data, button: String)] = [
      ("a.pdf", "b.pdf", Self.pdf("aaaa"), Self.pdf("bbbb"), "text-viewer-try-again"),
      (
        "a.csv", "b.csv", Data("n\n1\n".utf8), Data("n\n1\n2\n".utf8), "data-viewer-try-again"
      ),
      (
        "a.png", "b.png", ImageFixtures.png(width: 8, height: 8),
        ImageFixtures.png(width: 16, height: 16), "image-viewer-retry"
      ),
      ("a.geojson", "b.geojson", Self.points(1), Self.points(2), "map-viewer-try-again"),
    ]
    let real = HelperFileLooker.looker(over: liveLookupPool())

    for viewer in viewers {
      let calls = SecondLookFails()
      let fixture = try ViewerRoutingFixture(
        look: { url, again in
          if calls.next(again: again) == 2 { return .unchecked("The drive did not answer.") }

          return await real(url, again)
        }, checkedFiles: CheckedFileBudget(limit: 0))
      addTeardownBlock { @MainActor in fixture.cleanUp() }

      let first = fixture.directory.appendingPathComponent(viewer.first)
      let second = fixture.directory.appendingPathComponent(viewer.second)
      try viewer.one.write(to: first)
      try viewer.two.write(to: second)

      let applet = try await fixture.open(first)
      try await until("\(viewer.first): it offers to try again") {
        self.button(viewer.button, in: fixture) != nil
      }

      let replacing = try XCTUnwrap(applet as? any SourceReplacing)

      try await replacing.replaceSource(
        withSent: second, startDirectory: fixture.directory.path
      ).value

      if let text = applet as? TextViewerApplet {
        XCTAssertNil(text.selected.currentSource)

        text.reload()

        try await until("the reload ends") {
          !text.selected.isLoading && text.selected.content.pdfView.document?.string != nil
        }

        XCTAssertEqual(text.selected.content.pdfView.document?.string?.contains("bbbb"), true)
        XCTAssertFalse(calls.looks.contains(true), "the first file was asked for again")

        text.selected.showInline("# inline", anchor: nil)
        XCTAssertNil(text.selected.currentSource)
      } else if let data = applet as? DataViewerApplet {
        XCTAssertNil(data.selected.source)
      } else if let image = applet as? ImageViewerApplet {
        XCTAssertNil(image.selected.currentSource)
        XCTAssertFalse(image.selected.tryAgain(atOnce: true))
      } else if let map = applet as? MapViewerApplet {
        XCTAssertNil(map.selected.currentSource)
      }
    }
  }

  /// Catches second looks that wait their turn in a viewer's load queue, where a few that never
  /// answer keep every file of a healthy drive from loading.
  func testAStuckSecondLookHoldsNoPlaceInTheMapLoadQueue() async throws {
    let real = HelperFileLooker.looker(over: liveLookupPool())
    let looked = Looked()
    let fixture = try ViewerRoutingFixture(
      look: { url, again in
        if url.lastPathComponent.hasPrefix("stuck"), looked.again(url) {
          try? await Task.sleep(for: .seconds(3600))
        }

        return await real(url, again)
      }, checkedFiles: CheckedFileBudget(limit: 0))
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let files = try ["stuck1", "stuck2", "stuck3", "stuck4", "healthy"].map { name in
      let url = fixture.directory.appendingPathComponent("\(name).geojson")
      try Self.points(1).write(to: url)

      return url
    }

    let report = await fixture.opener.openNearest(Array(files.dropLast()), from: nil)
    let placed = try XCTUnwrap(report.opened.first)
    let applet = try XCTUnwrap(
      placed.controller.paneArea.applet(for: placed.pane) as? MapViewerApplet)
    addTeardownBlock { @MainActor in applet.close() }

    // The healthy file is dropped only once the four that hang have started their second looks.
    try await until("the four are asked again") { looked.askedAgain == 4 }

    for add in applet.addTabs(dropped: [files[4]]) { await add.value }

    let healthy = applet.selected

    try await until("the healthy file loads") { healthy.document == Self.points(1) }
  }

  /// Catches a refused file that a pane swallows, so the user never learns why nothing opened.
  func testARefusedFileDroppedOnAPaneGetsATabThatSaysWhy() async throws {
    let first = fixture.directory.appendingPathComponent("first.csv")
    try Data("n\n1\n".utf8).write(to: first)

    let opened = try await fixture.open(first)
    let applet = try XCTUnwrap(opened as? DataViewerApplet)
    let missing = fixture.directory.appendingPathComponent("missing.csv")

    for add in applet.addTabs(dropped: [missing]) { await add.value }

    let tab = applet.selected

    XCTAssertEqual(tab.record.path, missing.path)
    try await until("the tab says why") {
      if case .failed(let error) = tab.session.phase {
        return error.errorDescription?.contains("missing.csv") == true
      }

      return false
    }
  }

  /// Catches a viewer that gives up on a file whose path lost it after the check, though the file
  /// was handed over open.
  func testEveryViewerShowsACheckedFileThatLeftItsPath() async throws {
    swap.armRemoval()

    let pdf = fixture.directory.appendingPathComponent("page.pdf")
    let csv = fixture.directory.appendingPathComponent("rows.csv")
    let png = fixture.directory.appendingPathComponent("shot.png")
    let pins = fixture.directory.appendingPathComponent("pins.geojson")
    try Self.pdf("checked").write(to: pdf)
    try Data("n\nchecked\n".utf8).write(to: csv)
    try ImageFixtures.png(width: 8, height: 8).write(to: png)
    try Self.points(1).write(to: pins)

    let opened = try await fixture.open(pdf)
    let text = try XCTUnwrap(opened as? TextViewerApplet)
    try await until("text") {
      text.selected.content.pdfView.document?.string?.contains("checked") == true
    }

    let tables = try await fixture.open(csv)
    let data = try XCTUnwrap(tables as? DataViewerApplet)
    try await until("data") { data.selected.session.snapshot.rowCount == 1 }

    let pictures = try await fixture.open(png)
    let image = try XCTUnwrap(pictures as? ImageViewerApplet)
    try await until("image") { image.selected.openFile != nil }

    let maps = try await fixture.open(pins)
    let map = try XCTUnwrap(maps as? MapViewerApplet)
    try await until("map") { map.selected.document == Self.points(1) }

    // A file that left its path was not replaced, so no viewer says it was.
    XCTAssertNil(data.selected.session.replacement)
    XCTAssertFalse(saysReplaced())
  }

  private static func pdf(_ text: String) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 300, height: 300)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!

    context.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    NSAttributedString(string: text).draw(at: CGPoint(x: 20, y: 150))
    NSGraphicsContext.restoreGraphicsState()
    context.endPDFPage()
    context.closePDF()

    return data as Data
  }

  private static func points(_ count: Int) -> Data {
    let features = (0..<count).map { index in
      """
      {"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[\(index),1]}}
      """
    }

    return Data(
      "{\"type\":\"FeatureCollection\",\"features\":[\(features.joined(separator: ","))]}".utf8)
  }

  func testTheTextViewerReadsTheCheckedFile() async throws {
    let url = try file("page.pdf", Self.pdf("checked"), then: Data("not a PDF".utf8))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? TextViewerApplet)
    await applet.selected.untilSettled()

    XCTAssertEqual(
      applet.selected.content.pdfView.document?.string?.contains("checked"), true,
      "the file at the path now is not a PDF, so these words came from the checked one")
  }

  func testTheDataViewerReadsTheCheckedFile() async throws {
    let url = try file("rows.csv", Data("n\nchecked\n".utf8), then: Data("n\n1\n2\n3\n".utf8))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? DataViewerApplet)
    let tab = applet.selected
    await tab.opening?.value
    try await until { tab.session.phase == .loaded }

    XCTAssertEqual(tab.session.snapshot.rowCount, 1)
    XCTAssertEqual(tab.session.snapshot.text(row: 0, column: 0), "checked")

    // Nothing watches a table's file, so the pane says it.
    // The path is looked at beside the read, so the answer may come after the rows.
    try await until { tab.session.replacement == .showingAsOpened }
    try await until { self.saysReplaced() }
  }

  func testTheImageViewerReadsTheCheckedFile() async throws {
    let checked = ImageFixtures.png(width: 64, height: 32)
    let url = try file("shot.png", checked, then: ImageFixtures.png(width: 8, height: 8))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? ImageViewerApplet)
    let tab = applet.selected
    try await until { tab.openFile != nil }

    let shown = try XCTUnwrap(tab.openFile)
    var bytes = [UInt8](repeating: 0, count: checked.count)
    let got = pread(shown.descriptor, &bytes, bytes.count, 0)

    XCTAssertEqual(Data(bytes.prefix(max(got, 0))), checked)
    try await until { self.saysReplaced() }
  }

  func testTheMapViewerReadsTheCheckedFile() async throws {
    let url = try file("pins.geojson", Self.points(1), then: Data("not GeoJSON".utf8))

    let opened = try await fixture.open(url)
    let applet = try XCTUnwrap(opened as? MapViewerApplet)
    await applet.selected.untilSettled()

    XCTAssertEqual(applet.selected.document, Self.points(1))
  }

  private func until(_ what: String = "", _ done: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)

    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }

    XCTAssertTrue(done(), what)
  }
}

/// Which files were looked at before.
private final class Looked: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: Set<String> = []
  private var repeats = 0

  var askedAgain: Int { lock.withLock { repeats } }

  func again(_ url: URL) -> Bool {
    lock.withLock {
      let again = !seen.insert(url.lastPathComponent).inserted
      if again { repeats += 1 }

      return again
    }
  }
}

/// Puts the next of its contents at a path, by rename, each time it is asked.
private final class Rewrites: @unchecked Sendable {
  private let lock = NSLock()
  private let url: URL
  private var contents: [String]

  init(_ url: URL, with contents: [String]) {
    self.url = url
    self.contents = contents
  }

  func next() {
    let text = lock.withLock { contents.isEmpty ? nil : contents.removeFirst() }

    if let text { try? Data(text.utf8).write(to: url, options: .atomic) }
  }
}

/// Opens from a viewer's own pane, and batches larger than the files that may be held open.
@MainActor
final class CheckedFileBatchTests: XCTestCase {
  private final class Swap: @unchecked Sendable {
    private let lock = NSLock()
    private var armed: URL?
    private var count = 0

    var looks: Int { lock.withLock { count } }

    func arm(_ url: URL) { lock.withLock { armed = url } }

    func looked(at url: URL) {
      let swaps = lock.withLock {
        count += 1

        return armed?.lastPathComponent == url.lastPathComponent
      }

      if swaps { try? Data("n\n1\n2\n".utf8).write(to: url, options: .atomic) }
    }
  }

  private let swap = Swap()
  private var fixture: ViewerRoutingFixture!
  private let budget = CheckedFileBudget(limit: 4)

  override func setUp() async throws {
    let real = HelperFileLooker.looker(over: liveLookupPool())
    let swap = swap

    fixture = try ViewerRoutingFixture(
      look: { url, again in
        let found = await real(url, again)
        swap.looked(at: url)

        return found
      }, checkedFiles: budget)
  }

  override func tearDown() async throws {
    fixture.cleanUp()
  }

  private func csv(_ name: String) throws -> URL {
    let url = fixture.directory.appendingPathComponent(name)
    try Data("n\nchecked\n".utf8).write(to: url)

    return url
  }

  private func until(_ what: String, _ done: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(120)

    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }

    XCTAssertTrue(done(), what)
  }

  /// Catches a batch that holds every file open until its turn, which runs out of descriptors,
  /// and one that drops or reads by path the files past the limit.
  func testABatchOfSeveralHundredFilesOpensWhileFewAreHeld() async throws {
    let files = try (0..<300).map { try csv("\($0).csv") }
    var most = 0

    let report = await fixture.opener.openNearest(files, from: nil)

    XCTAssertEqual(report.failures, [])

    let placed = try XCTUnwrap(report.opened.first)
    let applet = try XCTUnwrap(
      placed.controller.paneArea.applet(for: placed.pane) as? DataViewerApplet)

    XCTAssertEqual(applet.publishedTabs.count, 300)

    for tab in applet.tabs {
      most = max(most, budget.held)
      _ = applet.selectTab(id: tab.id)
      try await until("\(tab.record.path ?? "") loads") { tab.session.phase == .loaded }
      XCTAssertEqual(tab.session.snapshot.text(row: 0, column: 0), "checked")
    }

    XCTAssertLessThanOrEqual(most, 4)
    XCTAssertEqual(budget.held, 0, "every file was taken or let go")
    XCTAssertGreaterThan(swap.looks, 300, "the files past the limit were looked at again")
  }

  /// Catches a file past the limit that is read by its path when its turn comes, unchecked,
  /// where it was to be looked at again and read from what that look opened.
  func testAFilePastTheLimitIsReadFromTheFileItsSecondLookOpened() async throws {
    let url = try csv("past.csv")
    let rewrites = Rewrites(
      url, with: ["n\n1\n2\n", "n\n1\n2\n3\n", "n\n1\n2\n3\n4\n"])
    let real = HelperFileLooker.looker(over: liveLookupPool())
    let past = try ViewerRoutingFixture(
      look: { url, again in
        let found = await real(url, again)
        rewrites.next()

        return found
      }, checkedFiles: CheckedFileBudget(limit: 0))
    addTeardownBlock { @MainActor in past.cleanUp() }

    let opened = try await past.open(url)
    let applet = try XCTUnwrap(opened as? DataViewerApplet)
    let tab = applet.selected

    try await until("the file loads") { tab.session.phase == .loaded }
    // The file is looked at to route it, again ahead of its turn, and again when its turn comes.
    XCTAssertEqual(tab.session.snapshot.rowCount, 3, "the last look opened the three rows")
  }

  /// Catches an open from inside a pane that hands the viewer a path, so it reads whatever took
  /// the path after the check.
  func testAnOpenInAViewersPaneReadsTheCheckedFile() async throws {
    let first = try csv("first.csv")
    let second = try csv("second.csv")
    let report = await fixture.opener.openNearest([first], from: nil)
    let placed = try XCTUnwrap(report.opened.first)
    let applet = try XCTUnwrap(
      placed.controller.paneArea.applet(for: placed.pane) as? DataViewerApplet)

    swap.arm(second)

    for add in applet.addTabs(dropped: [second]) { await add.value }

    let tab = applet.selected

    XCTAssertEqual(tab.record.path, second.path)
    try await until("the dropped file loads") { tab.session.phase == .loaded }
    XCTAssertEqual(tab.session.snapshot.rowCount, 1)
  }
}
