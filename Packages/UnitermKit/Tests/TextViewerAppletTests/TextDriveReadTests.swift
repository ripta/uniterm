import AppKit
import Darwin
import DocumentTestSupport
import LookupWire
import SourceAccess
import SourceTestSupport
import Synchronization
import WebKit
import XCTest
import os

@testable import TextViewerApplet

/// The turns a text tab's reads take on a file's drive. A made-up device number stands for a drive
/// of its own, which a test holds full as a drive that stopped answering is.
@MainActor
final class TextDriveReadTests: XCTestCase {
  private static let slow: UInt64 = 100

  private let reads = DriveReads()
  private var scratch: Scratch!

  override func setUp() async throws {
    scratch = try Scratch(self)
  }

  override func tearDown() async throws {
    await settle("every place given back") { self.reads.held == 0 && self.reads.waiting == 0 }
  }

  private func applet() -> TextViewerApplet {
    let applet = Harness.applet(
      startDirectory: scratch.url.path,
      sources: SourceResolver(lookups: .testing(), reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    return applet
  }

  /// A checked file that says it is on `device`.
  private func source(_ url: URL, on device: UInt64) throws -> SourceFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0, "the fixture could not be opened")

    return SourceFile(
      url,
      checked: CheckedFile(
        file: LookupFile(descriptor: descriptor, device: device),
        identity: FileIdentity(device: device, inode: 1)))
  }

  private func device(of url: URL) -> UInt64 {
    var found = stat()
    XCTAssertEqual(stat(url.path, &found), 0)

    return FileIdentity(found).device
  }

  private func settle(
    _ what: String, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @MainActor () -> Bool
  ) async {
    let met = await Harness.eventually { condition() }

    XCTAssertTrue(met, what, file: file, line: line)
  }

  /// A first tab with something in it, so a later tab is one that can be closed.
  private func openFirstTab(of applet: TextViewerApplet) async throws {
    let file = try scratch.write("first.pdf", DocumentFixtures.pdfWithOutline())
    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)

    await settle("the first tab") { applet.content.pdfView.document != nil }
  }

  private func rtf(_ name: String, _ body: String) throws -> URL {
    try scratch.write(name, DocumentFixtures.rtf(body: body))
  }

  /// Catches a reload that keeps the old page and says nothing while its lookup gets no answer, and
  /// words that stay after the pane stopped waiting.
  func testAReloadThatWaitsForItsLookupSaysWhichDrive() async throws {
    let gate = LookupGate()
    let held = OSAllocatedUnfairLock(initialState: false)
    var lookups = SourceLookups.testing()
    let look = lookups.look

    lookups.look = { path, ask in
      if held.withLock({ $0 }) { await gate.wait() }

      return await look(path, ask)
    }

    let reads = DriveReads()
    reads.askLookups { _ in .named("share") }

    let applet = Harness.applet(
      startDirectory: scratch.url.path, sources: SourceResolver(lookups: lookups, reads: reads))
    addTeardownBlock { @MainActor in applet.close() }
    applet.content.readWait.patience = {}

    let file = try rtf("a.rtf", "a")
    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    await settle("the file") { !applet.selected.isLoading && applet.content.readWait.text == nil }

    held.withLock { $0 = true }
    applet.selected.reload()

    await settle("the words") {
      applet.content.readWait.text == "Waiting for \u{201C}share\u{201D}."
    }

    await gate.release()

    await settle("the words gone") {
      !applet.selected.isLoading && applet.content.readWait.text == nil
    }
  }

  /// Catches words that blame the drive for a reload that has read its file and waits to decode it.
  func testTheWordsOfAReloadEndOnceTheFileIsRead() async throws {
    let reads = DriveReads()
    reads.askLookups { _ in .named("share") }

    let applet = Harness.applet(
      startDirectory: scratch.url.path,
      sources: SourceResolver(lookups: .testing(), reads: reads))
    addTeardownBlock { @MainActor in applet.close() }

    let file = try rtf("a.rtf", "a")
    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
    await settle("the file") { !applet.selected.isLoading && applet.content.readWait.text == nil }

    var isPatienceOver = false

    applet.content.readWait.patience = { isPatienceOver = true }

    let gate = applet.loadGate

    for _ in 0..<gate.limit { gate.request(isSelected: { false }, admitted: {}) }

    applet.selected.reload()

    await settle("the reload at the gate") { gate.waitingCount == 1 && isPatienceOver }
    XCTAssertNil(applet.content.readWait.text, "the words blame the drive for the decode's wait")
    XCTAssertTrue(applet.selected.isLoading)

    for _ in 0..<gate.limit { gate.leave() }

    await settle("the reload") { !applet.selected.isLoading }
  }

  /// Catches opening words that name no drive for a file that a link leads to another drive.
  func testTheOpeningWordsNameADriveThatTheLookupReachesLater() async throws {
    let reads = LateDriveName().reads()
    let applet = Harness.applet(
      startDirectory: scratch.url.path,
      sources: SourceResolver(lookups: .testing(), reads: reads))
    addTeardownBlock { @MainActor in applet.close() }
    let file = try rtf("a.rtf", "a")
    let held = await HeldDrive(reads, device: device(of: file))
    let named = "Opening \u{201C}a.rtf\u{201D} on \u{201C}share\u{201D}\u{2026}"

    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)

    await settle("the drive in the words") {
      applet.content.body == .message(named, offersOpen: false, offersReload: false)
    }

    await held.release()
    await settle("the place back") { reads.held == 0 && reads.waiting == 0 }
  }

  /// Catches an image of a Markdown page read outside its drive's turns, one that stays in its
  /// drive's line after the page stopped wanting it, and a withdrawn one answered as missing.
  func testAMarkdownImageWaitsItsTurnAndLeavesTheLineWhenWithdrawn() async throws {
    guard case .success(let assets) = MarkdownAssets.shared else {
      throw XCTSkip("the bundled web assets are missing")
    }

    try Pixels.png(width: 2).write(to: scratch.url.appendingPathComponent("a.png"))

    let folder = try ConfinedFile.Folder.at(path: scratch.url.path).get()
    let handler = MarkdownSchemeHandler(assets: assets, limits: .standard, reads: reads)
    handler.document = MarkdownDocument(text: Data(), folder: folder)

    let web = WKWebView()
    let url = try XCTUnwrap(URL(string: "\(MarkdownScheme.name)://app/image?p=a.png"))
    let held = await HeldDrive(reads, device: device(of: scratch.url))

    let withdrawn = SchemeTask(url: url)
    handler.webView(web, start: withdrawn)
    await settle("the read in line") { self.reads.waiting == 1 }

    handler.cancelDraws()

    await settle("the line is empty") { self.reads.waiting == 0 }
    XCTAssertEqual(handler.pendingImageReads, 0)

    let stopped = SchemeTask(url: url)
    handler.webView(web, start: stopped)
    await settle("the read in line") { self.reads.waiting == 1 }

    handler.webView(web, stop: stopped)

    await settle("the line is empty") { self.reads.waiting == 0 }

    let answered = SchemeTask(url: url)
    handler.webView(web, start: answered)
    await settle("the read in line") { self.reads.waiting == 1 }

    await held.release()

    await settle("the image") { answered.finished }
    XCTAssertEqual(answered.body, try Pixels.png(width: 2))
    XCTAssertNil(withdrawn.status)
    XCTAssertNil(stopped.status)
  }

  /// Catches a PDF page of a Markdown document drawn from another drive outside its drive's turns.
  func testAPDFPageOfAMarkdownImageWaitsItsTurn() async throws {
    guard case .success(let assets) = MarkdownAssets.shared else {
      throw XCTSkip("the bundled web assets are missing")
    }

    try DocumentFixtures.pdfWithOutline().write(to: scratch.url.appendingPathComponent("a.pdf"))

    let folder = try ConfinedFile.Folder.at(path: scratch.url.path).get()
    let handler = MarkdownSchemeHandler(
      assets: assets, limits: .standard,
      pageDrawer: PageDrawer(settings: Harness.settings(limits: .standard)), reads: reads)
    handler.document = MarkdownDocument(text: Data(), folder: folder)

    let web = WKWebView()
    let url = try XCTUnwrap(
      URL(string: "\(MarkdownScheme.name)://app/image?p=a.pdf&page=1&w=64&h=64"))
    let held = await HeldDrive(reads, device: device(of: scratch.url))

    let drawn = SchemeTask(url: url)
    handler.webView(web, start: drawn)
    await settle("the read in line") { self.reads.waiting == 1 }
    XCTAssertNil(drawn.status)

    await held.release()

    await settle("the page") { drawn.finished }
    XCTAssertEqual(drawn.status, 200)
    XCTAssertFalse(drawn.body.isEmpty)
    handler.cancelAll()
  }

  /// Catches a PDF read outside its drive's turns, one line for every drive, a tab that waits and
  /// says nothing, and words that stay once it has its place.
  func testAPDFWaitsForItsOwnDriveAloneAndSaysSo() async throws {
    let stuck = try scratch.write("stuck.pdf", DocumentFixtures.pdfWithOutline())
    let healthy = try scratch.write("healthy.pdf", DocumentFixtures.pdfWithOutline())
    let applet = applet()
    let held = await HeldDrive(reads, device: Self.slow)

    applet.addTab(
      opening: try source(stuck, on: Self.slow), startDirectory: scratch.url.path, for: nil)
    let waiting = applet.selected
    waiting.content.readWait.patience = {}

    await settle("the words of the wait") { waiting.content.readWait.text != nil }
    XCTAssertEqual(reads.waiting, 1)
    XCTAssertNil(waiting.content.pdfView.document)

    applet.addTab(opening: healthy, startDirectory: scratch.url.path, for: nil)
    let other = applet.selected

    await settle("the other drive's file") { other.content.pdfView.document != nil }
    XCTAssertEqual(reads.waiting, 1)

    await held.release()

    await settle("the waiting file") { waiting.content.pdfView.document != nil }
    XCTAssertNil(waiting.content.readWait.text)
  }

  /// Catches a file opened by its path, as a program's send and a drop on a tab are, that is read
  /// outside its drive's turns.
  func testAFileOpenedByItsPathWaitsItsTurn() async throws {
    let file = try scratch.write("notes.md", Data("# notes".utf8))
    let applet = applet()
    let held = await HeldDrive(reads, device: device(of: file))

    applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)

    await settle("the read in line") { self.reads.waiting == 1 }

    await held.release()
    await settle("the file") { applet.content.markdownView != nil }
  }

  /// Catches a reload that reads ahead of the line, one that clears the document while it waits,
  /// and a late read that replaces what the tab has shown since.
  func testAReloadKeepsTheDocumentAndGivesWayToANewerOne() async throws {
    let first = try rtf("first.rtf", "First words.")
    let applet = applet()

    applet.addTab(opening: first, startDirectory: scratch.url.path, for: nil)
    let tab = applet.selected
    await settle("the first document") { tab.content.textView.string.contains("First words.") }

    let held = await HeldDrive(reads, device: device(of: first))
    try DocumentFixtures.rtf(body: "Changed words.").write(to: first)
    applet.reload()

    await settle("the reload in line") { self.reads.waiting == 1 }
    XCTAssertTrue(tab.content.textView.string.contains("First words."))

    // A file the viewer does not read, so the newer content needs no turn of its own.
    let newer = try scratch.write("newer.zip", Data("PK".utf8))
    tab.replace(with: SourceFile(newer), startDirectory: scratch.url.path)

    await settle("the reload out of the line") { self.reads.waiting == 0 }
    await held.release()

    await settle("the newer content") { !tab.isLoading }
    XCTAssertFalse(tab.content.textView.string.contains("First words."))
    XCTAssertNotNil(tab.messageText)
  }

  /// Catches a closed tab whose read stays in the line.
  func testAClosedTabLeavesTheLine() async throws {
    let stuck = try rtf("stuck.rtf", "Never.")
    let applet = applet()
    try await openFirstTab(of: applet)
    let held = await HeldDrive(reads, device: Self.slow)

    let id = applet.addTab(
      opening: try source(stuck, on: Self.slow), startDirectory: scratch.url.path, for: nil)

    await settle("the read in line") { self.reads.waiting == 1 }

    _ = await applet.closeTabs(ids: [id])

    await settle("the line empty") { self.reads.waiting == 0 }
    await held.release()
  }

  /// Catches a closed tab that stays in the decoder's line and keeps its drive's place.
  func testAClosedTabLeavesTheDecodeGateAndGivesItsPlaceBack() async throws {
    let file = try rtf("letter.rtf", "Words.")
    let applet = applet()
    try await openFirstTab(of: applet)

    for _ in 0..<applet.loadGate.limit {
      applet.loadGate.request(isSelected: { false }, admitted: {})
    }

    let id = applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)

    await settle("the tab at the gate") { applet.loadGate.waitingCount == 1 }
    XCTAssertEqual(reads.held, 1)

    _ = await applet.closeTabs(ids: [id])

    await settle("the gate and the place free") {
      applet.loadGate.waitingCount == 0 && self.reads.held == 0
    }

    for _ in 0..<applet.loadGate.limit { applet.loadGate.leave() }

    XCTAssertEqual(applet.loadGate.running, 0)
  }

  private func decoderFile(of url: URL, on device: UInt64, limit: Int = 1 << 20) async throws
    -> OpenedDocumentFile
  {
    try await reads.read(try source(url, on: device), as: .view) { checked, turn in
      try OpenedDocumentFile.reading(checked, path: url.path, limit: limit, turn: turn)
    }
  }

  /// Catches a decoder handed a file of a drive that can stop answering, which it maps and then
  /// waits on outside any limit, and a startup disk's file copied for nothing.
  func testADocumentOfAnotherDriveReachesTheDecoderAsALocalCopy() async throws {
    let file = try rtf("letter.rtf", "Words.")
    var original = stat()
    XCTAssertEqual(stat(file.path, &original), 0)

    let near = try await decoderFile(of: file, on: FileIdentity(original).device)
    let far = try await decoderFile(of: file, on: Self.slow)

    var found = stat()
    XCTAssertEqual(fstat(near.descriptor, &found), 0)
    XCTAssertEqual(found.st_ino, original.st_ino)

    XCTAssertEqual(fstat(far.descriptor, &found), 0)
    XCTAssertNotEqual(found.st_ino, original.st_ino)
    XCTAssertEqual(found.st_nlink, 0)
    XCTAssertEqual(far.size, Int(original.st_size))

    do {
      _ = try await decoderFile(of: file, on: Self.slow, limit: 4)
      XCTFail("a file over the limit was handed on")
    } catch {
      XCTAssertEqual(
        error as? FileReadError,
        .tooLarge(path: file.path, bytes: Int(original.st_size), limit: 4))
    }
  }

  /// Catches a copy that the tab's decoder cannot read.
  func testADocumentOfAnotherDriveShows() async throws {
    let file = try rtf("letter.rtf", "Copied words.")
    let applet = applet()

    applet.addTab(
      opening: try source(file, on: Self.slow), startDirectory: scratch.url.path, for: nil)

    await settle("the document") { applet.content.textView.string.contains("Copied words.") }
  }
}

/// A scheme task that keeps what the handler sends it.
@MainActor
private final class SchemeTask: NSObject, @MainActor WKURLSchemeTask {
  let request: URLRequest
  private(set) var status: Int?
  private(set) var body = Data()
  private(set) var finished = false

  init(url: URL) {
    request = URLRequest(url: url)
  }

  func didReceive(_ response: URLResponse) {
    status = (response as? HTTPURLResponse)?.statusCode
  }

  func didReceive(_ data: Data) {
    body.append(data)
  }

  func didFinish() {
    finished = true
  }

  func didFailWithError(_ error: any Error) {}
}
