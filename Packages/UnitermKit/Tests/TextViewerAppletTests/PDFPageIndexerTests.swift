import Darwin
import DocumentTestSupport
import DocumentWire
import HelperHost
import SourceAccess
import SourceTestSupport
import XCTest
import os

@testable import TextViewerApplet

/// The seam the app hands a PDF input's descriptor to. The seam checks the descriptor itself, so a
/// descriptor that is not a regular file never starts a helper. The helper's own reading of the
/// outline is proved in the helper's tests, and under the shipped sandbox in `HelperSandboxTests`.
@MainActor
final class PDFPageIndexerTests: XCTestCase {
  private func settings() -> DocumentHelperSettings {
    Harness.settings(location: HelperLocation(url: DocumentFixtures.packageHelper()))
  }

  private func index(of data: Data, named name: String = "deck.pdf") async throws -> Result<
    PDFPageIndexResult, PDFPageIndexFailure
  > {
    let scratch = try Scratch(self)
    let file = try scratch.write(name, data)
    let descriptor = open(file.path, O_RDONLY)

    defer { close(descriptor) }

    let result = await PDFPageIndexer.index(descriptor: descriptor, settings: settings())

    XCTAssertEqual(lseek(descriptor, 0, SEEK_CUR), 0, "the caller's descriptor moved")

    return result
  }

  /// Catches an index that loses a title, a page, or the caller's descriptor.
  func testAnOutlinedPDFGivesItsCountAndTitlesAndLeavesTheDescriptorAlone() async throws {
    let result = try await index(of: DocumentFixtures.pdfWithOutline())

    XCTAssertEqual(
      result,
      .success(
        PDFPageIndexResult(
          pageCount: 3,
          titles: [
            .init(page: 1, title: "Intro"), .init(page: 2, title: "Second"),
            .init(page: 3, title: "Third"),
          ])))
  }

  /// Catches a locked or unparseable PDF taken for a deck, or reported with no reason. The text is
  /// what the run ends with, so it names the cause.
  func testALockedPDFAndGarbageAreRefusedWithAReason() async throws {
    guard case .failure(.declined(let locked)) = try await index(of: DocumentFixtures.lockedPDF())
    else { return XCTFail("a locked PDF was indexed") }

    XCTAssertEqual(locked, PDFPageIndexer.text(for: .unreadable))
    XCTAssertTrue(locked.contains("locked"), locked)

    guard case .failure(.declined(let garbage)) = try await index(of: Data("nope".utf8))
    else { return XCTFail("garbage was indexed") }

    XCTAssertEqual(garbage, PDFPageIndexer.text(for: .unreadable))
    XCTAssertTrue(garbage.contains("not a PDF"), garbage)
  }

  /// Catches an index that fails because there is no room for a copy of another drive's PDF.
  func testWithNoRoomForACopyTheIndexReadsTheFileItself() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("deck.pdf", DocumentFixtures.pdfWithOutline())
    let descriptor = open(file.path, O_RDONLY)
    defer { close(descriptor) }

    let asked = OSAllocatedUnfairLock(initialState: 0)
    let reads = DriveReads(volumes: { [] })

    reads.freeSpace = { _ in
      asked.withLock { $0 += 1 }

      return 0
    }

    let result = await PDFPageIndexer.index(
      descriptor: descriptor, settings: settings(), reads: reads)

    XCTAssertEqual(try result.get().pageCount, 3)
    XCTAssertEqual(asked.withLock { $0 }, 1, "the fixture's drive took no copy")
  }

  /// Catches an index that looks at a program's file outside its drive's turns, on the main thread
  /// where a drive that does not answer stops the app, and a cancelled one that stays in line.
  func testAnIndexWaitsItsDrivesTurnAndCancellingItLeavesTheLine() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("deck.pdf", DocumentFixtures.pdfWithOutline())
    let descriptor = open(file.path, O_RDONLY)
    defer { close(descriptor) }

    var found = stat()
    XCTAssertEqual(fstat(descriptor, &found), 0)

    let reads = DriveReads()
    let held = await HeldDrive(reads, device: FileIdentity(found).device)
    let settings = settings()

    func start() -> Task<Result<PDFPageIndexResult, PDFPageIndexFailure>, Never> {
      Task { @MainActor in
        await PDFPageIndexer.index(descriptor: descriptor, settings: settings, reads: reads)
      }
    }

    let cancelled = start()
    let waiting = start()
    let inLine = await Harness.eventually { reads.waiting == 2 }
    XCTAssertTrue(inLine)

    cancelled.cancel()
    let answered = await cancelled.value
    XCTAssertEqual(answered, .failure(.cancelled))

    await held.release()
    let result = await waiting.value
    XCTAssertEqual(try result.get().pageCount, 3)
    XCTAssertEqual(reads.held, 0)
  }

  /// Catches helper bytes reaching the user. Each way a helper can end has one fixed text, and the
  /// text the helper put in a failure or an end changes nothing.
  func testEveryHelperEndAndFailureKindHasOneFixedText() {
    let hostile = "bad\u{1B}[31m\nline"

    XCTAssertEqual(
      PDFPageIndexer.text(for: HelperEnd.crashed(hostile)),
      PDFPageIndexer.text(for: HelperEnd.crashed("other")))
    XCTAssertEqual(
      PDFPageIndexer.text(for: HelperEnd.misbehaved(hostile)),
      PDFPageIndexer.text(for: HelperEnd.misbehaved("other")))
    XCTAssertEqual(
      PDFPageIndexer.text(for: HelperEnd.unavailable(hostile)),
      PDFPageIndexer.text(for: HelperEnd.unavailable("other")))

    let ends: [HelperEnd] = [
      .crashed(hostile), .unresponsive, .overranTimeBound, .overFootprint, .misbehaved(hostile),
      .versionMismatch, .unavailable(hostile),
    ]

    for text in ends.map({ PDFPageIndexer.text(for: $0) })
      + [DocumentFailureKind.unreadable, .limit, .noSource].map({ PDFPageIndexer.text(for: $0) })
    {
      XCTAssertFalse(text.contains("\u{1B}") || text.contains("\n"), text)
      XCTAssertFalse(text.isEmpty)
    }
  }

  /// Catches a descriptor that is not a regular file reaching the helper. A folder, a pipe end, a
  /// socket, and the null device are each declined, and no helper starts for any of them, so the
  /// helper's start count stays zero.
  func testADescriptorThatIsNotARegularFileIsDeclinedBeforeAnyHelperStarts() async throws {
    var pipeEnds: [Int32] = [0, 0]
    var sockets: [Int32] = [0, 0]

    XCTAssertEqual(pipe(&pipeEnds), 0)
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)

    let folder = open(NSTemporaryDirectory(), O_RDONLY)
    let null = open("/dev/null", O_RDONLY)

    defer { for descriptor in pipeEnds + sockets + [folder, null] { close(descriptor) } }

    for (name, descriptor) in [
      ("a folder", folder), ("a pipe", pipeEnds[0]), ("a socket", sockets[0]),
      ("the null device", null),
    ] {
      let result = await PDFPageIndexer.index(descriptor: descriptor, settings: settings())

      XCTAssertEqual(result, .failure(.declined("The input is not a regular file.")), name)
    }
  }

  /// Catches a PDF over the viewer's size cap taken whole. The seam refuses it from its size alone.
  func testAPDFOverTheViewersCapIsDeclinedFromItsSize() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("big.pdf", DocumentFixtures.pdf())
    let descriptor = open(file.path, O_RDONLY)

    defer { close(descriptor) }

    var capped = settings()

    capped.limits.maxPDFBytes = 8

    guard
      case .failure(.declined(let text)) = await PDFPageIndexer.index(
        descriptor: descriptor, settings: capped)
    else { return XCTFail("an oversized PDF was indexed") }

    XCTAssertTrue(text.contains("over the 8 bytes"), text)
  }
}
