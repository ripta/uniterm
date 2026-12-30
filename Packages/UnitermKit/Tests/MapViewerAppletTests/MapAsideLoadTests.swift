import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Stands in for the map's file reader. It counts the reads of each file, can hold a file's read
/// until a test lets it go, and can make a file fail on every read after its first, as a file does
/// that changes on disk between two reads.
final class ReadScript: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [String: Int] = [:]
  private var gates: [String: ReadHold] = [:]
  private var failsAfterFirst: Set<String> = []
  private var onStart: (@Sendable (String) -> Void)?

  /// Tells a test that a read began, so it learns which tabs hold a slot without polling.
  func notifyOnStart(_ onStart: @escaping @Sendable (String) -> Void) {
    lock.lock()
    self.onStart = onStart
    lock.unlock()
  }

  func hold(_ name: String) -> ReadHold {
    let gate = ReadHold()

    lock.lock()
    gates[name] = gate
    lock.unlock()

    return gate
  }

  func failAfterTheFirstRead(of name: String) {
    lock.lock()
    failsAfterFirst.insert(name)
    lock.unlock()
  }

  func reads(of name: String) -> Int {
    lock.lock()
    defer { lock.unlock() }

    return counts[name, default: 0]
  }

  private func record(_ name: String) -> (Int, ReadHold?, Bool) {
    lock.lock()
    defer { lock.unlock() }

    counts[name, default: 0] += 1
    onStart?(name)

    return (counts[name, default: 0], gates[name], failsAfterFirst.contains(name))
  }

  func read(
    _ file: URL, _ limits: GeoJSONLimits, _ parse: @Sendable () async -> MapDocumentRead
  ) async -> MapDocumentRead {
    let (count, gate, fails) = record(file.lastPathComponent)

    if let gate { await gate.wait() }

    if fails && count > 1 {
      return .failure(.invalid(path: file.path, reason: "it changed on disk."))
    }

    return await parse()
  }
}

actor ReadHold {
  private var continuation: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func wait() async {
    if isOpen { return }

    await withCheckedContinuation { continuation = $0 }
  }

  func open() {
    isOpen = true
    continuation?.resume()
    continuation = nil
  }
}

/// A sent map file loads beside the file the pane shows, and the pane swaps only once
/// the new file has parsed.
@MainActor
final class MapAsideLoadTests: XCTestCase {
  private struct Pane {
    let applet: MapViewerApplet
    let host: RecordingHost
    let script: ReadScript
    let scratch: GeoScratch
    let good: URL
  }

  /// A pane that shows `a.geojson` with the one pin "A", reading through a script.
  private func pane() async throws -> Pane {
    let scratch = try GeoScratch(self)
    let good = try scratch.write(
      "a.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
    let script = ReadScript()
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    applet.host = host
    applet.readDocument = { await script.read($0, $1, $2) }
    applet.replaceSource(with: good, startDirectory: scratch.url.path)
    await applet.opening?.value

    return Pane(applet: applet, host: host, script: script, scratch: scratch, good: good)
  }

  private func write(_ pane: Pane, _ name: String, label: String) throws -> URL {
    try pane.scratch.write(name, GeoFixtures.collection([GeoFixtures.point(label, 5, 5)]))
  }

  private func settle(_ times: Int = 60) async {
    for _ in 0..<times { await Task.yield() }
  }

  private func warnings(_ pane: Pane, mentioning name: String) -> [String] {
    pane.host.sent.filter { $0.level == .warning && $0.text.contains(name) }.map(\.text)
  }

  // MARK: Reads

  /// Catches a sent map file that is read twice, once by a check and once by the load. The file
  /// is read once, and the pane shows its pins.
  func testASentFileIsReadOnce() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")

    _ = await (try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path))
      .result

    XCTAssertEqual(pane.script.reads(of: "b.geojson"), 1)
    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["B"])
  }

  /// Catches a load that fails after an earlier read of the same file passed, which leaves the
  /// description naming a file whose pins the pane dropped. Whatever the second read does, the pane
  /// shows the file its description names. It cannot make a file fail only on its load, since the
  /// load is the only read now.
  func testTheDescriptionNeverNamesAFileThePaneDoesNotShow() async throws {
    let pane = try await pane()
    let late = try write(pane, "late.geojson", label: "L")

    pane.script.failAfterTheFirstRead(of: "late.geojson")

    _ = await (try pane.applet.replaceSource(withSent: late, startDirectory: pane.scratch.url.path))
      .result
    await pane.applet.opening?.value

    let path = try MapViewerDescription.decode(pane.applet.describe()).path
    let labels = pane.applet.filePinsShown.map(\.label)

    switch path {
    case pane.good.path: XCTAssertEqual(labels, ["A"])
    case late.path: XCTAssertEqual(labels, ["L"])
    default: XCTFail("the description names \(String(describing: path))")
    }
  }

  // MARK: Failures

  /// Catches a file that fails to read or parse and takes the old document, its pins, its edits, or
  /// its undo steps with it. A swap into the tab keeps all of them, asks nothing, and warns once.
  /// A drop and an open add a tab beside it, so the edited tab is never touched.
  func testAFailedFileKeepsTheDocumentThePinsTheEditsAndTheUndoHistory() async throws {
    let pane = try await pane()
    let applet = pane.applet
    let tab = applet.selected

    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value

    let edited = applet.document
    let undoable = applet.undoManager.canUndo

    XCTAssertTrue(applet.isDirty)
    XCTAssertTrue(undoable)

    let bad = try pane.scratch.write("broken.geojson", #"{ "type": "FeatureCollection", "#)

    _ = await (try applet.replaceSource(withSent: bad, startDirectory: pane.scratch.url.path))
      .result

    XCTAssertEqual(applet.document, edited)
    XCTAssertTrue(applet.isDirty)
    XCTAssertTrue(applet.undoManager.canUndo)
    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertEqual(try MapViewerDescription.decode(applet.describe()).path, pane.good.path)
    XCTAssertTrue(pane.host.confirmations.isEmpty, "a file that fails asked about discarding")
    XCTAssertEqual(warnings(pane, mentioning: "broken.geojson").count, 1)

    XCTAssertTrue(applet.handleDrop([bad]))
    await SourceOpening.open(applet, picker: { _, _ in [bad] })?.value

    for each in applet.tabs { await each.untilSettled() }

    XCTAssertEqual(applet.tabCount, 3)
    XCTAssertEqual(tab.document, edited)
    XCTAssertTrue(tab.isDirty)
    XCTAssertTrue(tab.undoManager.canUndo)
    XCTAssertTrue(pane.host.confirmations.isEmpty)
  }

  // MARK: The discard question

  /// Catches a question asked before the file has parsed, or one that reads whether the pane has
  /// edits when the choice is made. The pane has no edits at the choice and gets one while the file
  /// parses, so the question is asked once the parse ends.
  func testTheDiscardQuestionIsAskedAfterTheParseAndReadsTheEditsThen() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")
    let hold = pane.script.hold("b.geojson")

    pane.host.answer = true

    let swap = try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path)
    await settle()

    pane.applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await pane.applet.editing?.value

    XCTAssertTrue(pane.host.confirmations.isEmpty, "the question came before the parse ended")

    await hold.open()
    _ = await swap.result

    XCTAssertEqual(pane.host.confirmations.count, 1)
    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["B"])
  }

  /// Catches an answer to an earlier choice's question that still opens the earlier file. A second
  /// choice made while the first one's question is up makes that answer do nothing. The pane shows
  /// the second file once its own question is answered.
  func testASecondSendMakesTheEarlierAnswerDoNothing() async throws {
    let pane = try await pane()
    let first = try write(pane, "b.geojson", label: "B")
    let second = try write(pane, "c.geojson", label: "C")
    let hold = pane.script.hold("c.geojson")

    pane.applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await pane.applet.editing?.value
    pane.host.holdsQuestions = true

    // Each question comes after its file's read, so no count of turns is enough on a loaded
    // machine. The host signals each question as it is asked.
    var questions = pane.host.questions.stream.makeAsyncIterator()

    let earlier = try pane.applet.replaceSource(
      withSent: first, startDirectory: pane.scratch.url.path)
    await questions.next()
    XCTAssertEqual(pane.host.confirmations.count, 1, "the first choice never asked")

    let later = try pane.applet.replaceSource(
      withSent: second, startDirectory: pane.scratch.url.path)
    await settle()

    pane.host.pendingAnswer?.resume(returning: true)
    pane.host.pendingAnswer = nil
    await settle()

    XCTAssertEqual(pane.applet.filePinsShown.count, 2, "the earlier answer opened its file")
    XCTAssertEqual(try MapViewerDescription.decode(pane.applet.describe()).path, pane.good.path)

    await hold.open()
    await questions.next()

    pane.host.pendingAnswer?.resume(returning: true)
    pane.host.pendingAnswer = nil
    _ = await later.result
    _ = await earlier.result

    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["C"])
    XCTAssertEqual(pane.host.confirmations.count, 2)
  }

  /// Catches a superseded discard question that stays on the window. The earlier choice's question
  /// carries a lifetime, and a later choice ends it, so the host takes the sheet down. Without the
  /// lifetime the user answers a question that no longer means anything.
  func testASecondSendEndsTheEarlierQuestionAndTheNewOneStaysLive() async throws {
    let pane = try await pane()
    let first = try write(pane, "b.geojson", label: "B")
    let second = try write(pane, "c.geojson", label: "C")

    pane.applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await pane.applet.editing?.value
    pane.host.holdsQuestions = true

    var questions = pane.host.questions.stream.makeAsyncIterator()

    let earlier = try pane.applet.replaceSource(
      withSent: first, startDirectory: pane.scratch.url.path)
    await questions.next()

    let earlierLifetime = try XCTUnwrap(
      pane.host.confirmLifetimes.first ?? nil, "the first question carried no lifetime")

    XCTAssertFalse(earlierLifetime.hasEnded)

    let later = try pane.applet.replaceSource(
      withSent: second, startDirectory: pane.scratch.url.path)
    await questions.next()

    XCTAssertTrue(earlierLifetime.hasEnded, "the later choice left the earlier question up")

    let laterLifetime = try XCTUnwrap(pane.host.confirmLifetimes.last ?? nil)

    XCTAssertFalse(laterLifetime.hasEnded, "the current question was ended too")

    pane.host.pendingAnswer?.resume(returning: false)
    pane.host.pendingAnswer = nil
    _ = await later.result
    _ = await earlier.result
  }

  /// Catches a discard question for Clear File Pins that outlives the pane or a later choice. The
  /// question carries a lifetime that closing the pane ends. A file chosen meanwhile ends it too,
  /// so a late Discard cannot clear the file that replaced it.
  func testTheClearFileQuestionEndsWhenThePaneClosesOrAFileIsSent() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")

    pane.applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await pane.applet.editing?.value
    pane.host.holdsQuestions = true

    var questions = pane.host.questions.stream.makeAsyncIterator()

    pane.applet.clearFile()
    await questions.next()

    let clearing = try XCTUnwrap(
      pane.host.confirmLifetimes.first ?? nil, "the clear question carried no lifetime")

    XCTAssertFalse(clearing.hasEnded)

    let swap = try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path)

    await questions.next()

    XCTAssertTrue(clearing.hasEnded, "a chosen file left the clear question up")

    pane.host.pendingAnswer?.resume(returning: false)
    pane.host.pendingAnswer = nil
    _ = await swap.result
    await pane.applet.asking?.value

    pane.applet.clearFile()
    await questions.next()

    let closing = try XCTUnwrap(pane.host.confirmLifetimes.last ?? nil)

    XCTAssertFalse(closing.hasEnded)

    pane.applet.close()

    XCTAssertTrue(closing.hasEnded, "closing the pane left the clear question up")

    pane.host.pendingAnswer?.resume(returning: false)
    pane.host.pendingAnswer = nil
  }

  // MARK: While the file loads

  /// Catches an aside load that drops the old pins while it parses, and a status bar that does not
  /// name the file being opened. The old pins stay, the segment names the file until the commit,
  /// and it is gone afterwards.
  func testTheOldPinsStayAndTheStatusBarNamesTheFileUntilTheCommit() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")
    let hold = pane.script.hold("b.geojson")
    let opening = "Opening b.geojson"

    let swap = try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path)
    await settle()

    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["A"])
    XCTAssertTrue(pane.applet.segments.contains { $0.text == opening }, "\(pane.applet.segments)")
    XCTAssertEqual(try MapViewerDescription.decode(pane.applet.describe()).path, pane.good.path)

    await hold.open()
    _ = await swap.result

    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["B"])
    XCTAssertFalse(pane.applet.segments.contains { $0.text == opening })
  }

  /// Catches a segment that stays after the load fails, or a failure that is silent.
  func testTheSegmentClearsWhenTheFileFails() async throws {
    let pane = try await pane()
    let bad = try pane.scratch.write("broken.geojson", "{")
    let hold = pane.script.hold("broken.geojson")

    let swap = try pane.applet.replaceSource(withSent: bad, startDirectory: pane.scratch.url.path)
    await settle()

    XCTAssertTrue(pane.applet.segments.contains { $0.text == "Opening broken.geojson" })

    await hold.open()
    _ = await swap.result

    XCTAssertFalse(pane.applet.segments.contains { $0.text?.hasPrefix("Opening") == true })
    XCTAssertEqual(warnings(pane, mentioning: "broken.geojson").count, 1)
  }

  /// Catches the disk checker dropping an aside load. The old file changes on disk while the new
  /// one parses, and the checker reads the old file again. The new file still commits.
  func testTheDiskCheckerNeverDropsTheAsideLoad() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")
    let hold = pane.script.hold("b.geojson")

    let swap = try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path)
    await settle()

    try Data(GeoFixtures.collection([GeoFixtures.point("A2", 1, 1)]).utf8).write(to: pane.good)
    pane.applet.fileChangedOnDisk()
    await pane.applet.checkingDisk?.value
    await pane.applet.opening?.value

    await hold.open()
    _ = await swap.result

    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["B"])
    XCTAssertEqual(try MapViewerDescription.decode(pane.applet.describe()).path, next.path)
  }

  /// Catches a pane that closes during an aside load and still takes the file, or says the load
  /// failed. The load is cancelled, the pane is untouched, and nothing is posted.
  func testClosingDuringAnAsideLoadReleasesItAndSaysNothing() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")
    let hold = pane.script.hold("b.geojson")
    let posts = pane.host.sent.count

    let swap = try pane.applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path)
    await settle()

    pane.applet.close()

    await hold.open()
    _ = await swap.result

    XCTAssertEqual(pane.applet.filePinsShown.map(\.label), ["A"])
    XCTAssertEqual(pane.host.sent.count, posts)
  }

  // MARK: Sent files

  /// Catches a send that replaces at once, one that gives the host no load to wait on, and a failed
  /// send that does not keep the old document. A good send returns a load that commits. A send that
  /// fails to parse keeps the old pins and description, posts one warning, and throws from its
  /// load.
  func testASentFileThatFailsToParseKeepsTheOldDocumentAndWarnsOnce() async throws {
    let pane = try await pane()
    let applet = pane.applet
    let good = try write(pane, "sent-good.geojson", label: "S")
    let bad = try pane.scratch.write("sent-bad.geojson", "{")

    let committed = try XCTUnwrap(
      try applet.replaceSource(withSent: good, startDirectory: pane.scratch.url.path))
    try await committed.value

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["S"])

    let failed = try XCTUnwrap(
      try applet.replaceSource(withSent: bad, startDirectory: pane.scratch.url.path))

    do {
      try await failed.value
      XCTFail("a file that does not parse committed")
    } catch is CancellationError {
      XCTFail("a failure was reported as a cancel")
    } catch {}

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["S"])
    XCTAssertEqual(try MapViewerDescription.decode(applet.describe()).path, good.path)
    XCTAssertEqual(warnings(pane, mentioning: "sent-bad.geojson").count, 1)
  }

  /// Catches a send that a later send supersedes and still speaks, or still shows. The earlier
  /// load is cancelled and says nothing. The later file is the one shown.
  func testASupersededSendSaysNothing() async throws {
    let pane = try await pane()
    let applet = pane.applet
    let first = try write(pane, "first.geojson", label: "F")
    let second = try write(pane, "second.geojson", label: "G")
    let hold = pane.script.hold("first.geojson")

    let earlier = try XCTUnwrap(
      try applet.replaceSource(withSent: first, startDirectory: pane.scratch.url.path))
    await settle()

    let later = try XCTUnwrap(
      try applet.replaceSource(withSent: second, startDirectory: pane.scratch.url.path))

    try await later.value
    await hold.open()

    do {
      try await earlier.value
      XCTFail("a superseded load committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a superseded load failed with \(error)")
    }

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["G"])
    XCTAssertTrue(warnings(pane, mentioning: "first.geojson").isEmpty)
  }

  /// Catches a send that discards a map's unsaved edits without asking, and one that posts a
  /// warning when the user declines. A send into a map with edits asks the discard question, as a
  /// replace always did. A decline is a cancel: the edits stay and nothing is posted.
  func testASendIntoAMapWithEditsAsksAndADeclineKeepsThemSilently() async throws {
    let pane = try await pane()
    let applet = pane.applet
    let next = try write(pane, "sent.geojson", label: "S")

    applet.addPin(at: GeoCoordinate(latitude: 2, longitude: 2))
    await applet.editing?.value
    pane.host.answer = false

    let load = try XCTUnwrap(
      try applet.replaceSource(withSent: next, startDirectory: pane.scratch.url.path))

    do {
      try await load.value
      XCTFail("a declined question committed")
    } catch is CancellationError {
    }

    XCTAssertEqual(pane.host.confirmations.count, 1)
    XCTAssertTrue(applet.isDirty)
    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertTrue(warnings(pane, mentioning: "sent.geojson").isEmpty)
  }

  /// Catches a closed pane that still starts an aside load, which sets aside state and tells the
  /// host the pane changed. The load throws a cancellation and starts nothing.
  func testAClosedPaneStartsNoAsideLoad() async throws {
    let pane = try await pane()
    let next = try write(pane, "b.geojson", label: "B")

    pane.applet.close()

    let changes = pane.host.changes
    let load = pane.applet.beginAsideLoad(of: next, startDirectory: pane.scratch.url.path)

    XCTAssertEqual(pane.host.changes, changes)

    do {
      try await load.value
      XCTFail("a closed pane's load committed")
    } catch is CancellationError {
    } catch {
      XCTFail("a closed pane's load failed instead of cancelling: \(error)")
    }

    XCTAssertEqual(pane.script.reads(of: "b.geojson"), 0)
    XCTAssertTrue(warnings(pane, mentioning: "b.geojson").isEmpty)
  }
}
