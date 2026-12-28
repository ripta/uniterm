import AppKit
import Darwin
import DocumentTestSupport
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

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
