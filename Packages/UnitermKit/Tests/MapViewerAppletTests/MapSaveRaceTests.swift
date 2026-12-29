import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DirectoryTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Saves that meet another program's write: while a question about the file is up, between the
/// save's read and its replacement, and at a new name the user chose. The other program's work is
/// written through the tab's read, question, and write hooks, so no test waits on time.
///
/// These cannot prove what happens to a write that lands inside the replacement call itself, which
/// nothing can stop.
@MainActor
final class MapSaveRaceTests: XCTestCase {
  private struct Rig {
    let applet: MapViewerApplet
    let scratch: GeoScratch
    let file: URL

    @MainActor var tab: MapTab { applet.selected }
  }

  /// A tab on a file of one pin, holding one added pin that the file does not hold yet.
  private func rig() async throws -> Rig {
    let scratch = try GeoScratch(self)
    let file = try scratch.write("a.geojson", Self.collection("A"))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await applet.editing?.value
    addTeardownBlock { @MainActor in applet.close() }

    return Rig(applet: applet, scratch: scratch, file: file)
  }

  private nonisolated static func collection(_ name: String) -> String {
    GeoFixtures.collection([GeoFixtures.point(name, 1, 1)])
  }

  /// What another program writes to the file.
  private nonisolated static func write(_ name: String, to url: URL) {
    XCTAssertNoThrow(try Data(collection(name).utf8).write(to: url))
  }

  private nonisolated static func bytes(_ name: String) -> Data {
    Data(collection(name).utf8)
  }

  /// Runs `before` on the way into each write, then writes as the shipped writer does.
  private func interpose(_ tab: MapTab, _ before: @escaping @Sendable (URL) -> Void) {
    tab.writeFile = { bytes, url, expected, mayReplace in
      before(url)

      return await FileReplacement.write(
        bytes, to: url, over: expected, replacingIf: mayReplace)
    }
  }

  /// Answers the question about a file that appeared, or changed, at the name Save As chose.
  private func answerTaken(
    _ applet: MapViewerApplet, _ answer: @escaping @MainActor () -> SaveConflictChoice
  ) {
    applet.resolveTaken = { _, _ in answer() }
  }

  /// Catches an Overwrite answer spent on a change the question never showed.
  func testASecondChangeWhileTheQuestionIsOpenAsksAgain() async throws {
    let rig = try await rig()
    let file = rig.file
    var asked = 0

    Self.write("First", to: file)
    rig.applet.resolveConflict = { _, _ in
      asked += 1

      guard asked == 1 else { return .cancel }

      Self.write("Second", to: file)
      return .overwrite
    }

    let saved = await rig.tab.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 2)
    XCTAssertEqual(try Data(contentsOf: file), Self.bytes("Second"))
    XCTAssertTrue(rig.tab.isDirty)
  }

  /// Catches a save that asks again only once, and then replaces whatever it finds.
  func testAThirdChangeAfterTheSecondQuestionAsksAThirdTime() async throws {
    let rig = try await rig()
    let file = rig.file
    var asked = 0

    Self.write("First", to: file)
    rig.applet.resolveConflict = { _, _ in
      asked += 1

      if asked < 3 { Self.write("Change \(asked)", to: file) }

      return .overwrite
    }

    let saved = await rig.tab.save()

    XCTAssertTrue(saved)
    XCTAssertEqual(asked, 3)
    XCTAssertEqual(try Data(contentsOf: file), rig.tab.document)
    XCTAssertFalse(rig.tab.isDirty)
  }

  /// Catches a change made after the save read the file, which a save that looked once replaces
  /// with no question.
  func testAChangeBetweenTheReadAndTheReplacementAsks() async throws {
    let rig = try await rig()
    let file = rig.file
    let once = Once()
    var asked = 0

    interpose(rig.tab) { url in
      if once.first() { Self.write("Between", to: url) }
    }
    rig.applet.resolveConflict = { _, _ in
      asked += 1
      return .cancel
    }

    let saved = await rig.tab.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(try Data(contentsOf: file), Self.bytes("Between"))
  }

  /// Catches an Overwrite that recreates, without a word, a file removed while the question was
  /// up. A save of a file already gone asks first, and asks about a removal.
  func testAFileRemovedWhileTheQuestionIsOpenIsTreatedAsAMissingFile() async throws {
    let rig = try await rig()
    let file = rig.file
    var changed = 0
    var removed = 0

    Self.write("First", to: file)
    rig.applet.resolveConflict = { _, _ in
      changed += 1

      if changed == 1 { try? FileManager.default.removeItem(at: file) }

      return .overwrite
    }
    rig.applet.resolveRemoved = { _, _ in
      removed += 1
      return .overwrite
    }

    let saved = await rig.tab.save()

    XCTAssertTrue(saved)
    XCTAssertEqual([changed, removed], [1, 1])
    XCTAssertEqual(try Data(contentsOf: file), rig.tab.document)
  }

  /// Catches a removed file asked about as a changed one, with a Revert that has nothing to go
  /// back to, or a file that is there and cannot be read asked about as removed.
  func testARemovedFileAndAnUnreadableOneAreAskedAboutAsWhatTheyAre() async throws {
    for removes in [true, false] {
      let rig = try await rig()
      let file = rig.file
      var changed = 0
      var removed = 0

      if removes {
        try FileManager.default.removeItem(at: file)
      } else {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      }

      rig.applet.resolveConflict = { _, _ in
        changed += 1
        return .cancel
      }
      rig.applet.resolveRemoved = { _, _ in
        removed += 1
        return .cancel
      }

      let saved = await rig.tab.save()

      XCTAssertFalse(saved)
      XCTAssertEqual([changed, removed], removes ? [0, 1] : [1, 0], "removes: \(removes)")
    }
  }

  /// How a test takes away the tab a save would ask in.
  private enum Leaving: CaseIterable {
    case tab
    case pane
  }

  /// A rig whose pane has a host, and a second tab so the first can close alone.
  private func hostedRig() async throws -> (Rig, RecordingHost) {
    let rig = try await rig()
    let host = RecordingHost()
    let second = try rig.scratch.write("b.geojson", Self.collection("B"))
    let first = rig.tab

    rig.applet.host = host
    rig.applet.addTab(opening: second, startDirectory: rig.scratch.url.path, for: nil)
    await rig.applet.selected.untilSettled()
    rig.applet.select(first)

    return (rig, host)
  }

  private func leave(_ leaving: Leaving, _ rig: Rig, _ tab: MapTab) {
    switch leaving {
    case .tab: tab.shutDown()
    case .pane: rig.applet.close()
    }
  }

  private func unsavedNotices(_ host: RecordingHost) -> [String] {
    host.posts.map(\.text).filter { $0.contains("was not saved") }
  }

  /// Catches a write refused after its tab or pane closed that ends in silence, so the user takes
  /// the edits to be saved.
  func testASaveRefusedAfterItsTabOrPaneClosedSaysSo() async throws {
    for leaving in Leaving.allCases {
      for isSaveAs in [false, true] {
        let (rig, host) = try await hostedRig()
        let tab = rig.applet.tabs[0]
        let target = isSaveAs ? rig.scratch.url.appendingPathComponent("new.geojson") : rig.file
        let step = HeldStep()

        rig.applet.chooseSaveLocation = { _, _ in target }
        tab.writeFile = { bytes, url, expected, mayReplace in
          await step.wait()
          Self.write("Theirs", to: url)

          return await FileReplacement.write(
            bytes, to: url, over: expected, replacingIf: mayReplace)
        }

        let saving = Task { if isSaveAs { await tab.saveAs() } else { await tab.save() } }

        await step.entered()
        leave(leaving, rig, tab)
        await step.open()

        let saved = await saving.value
        let context = "\(leaving), Save As: \(isSaveAs)"

        XCTAssertFalse(saved, context)
        XCTAssertEqual(unsavedNotices(host).count, 1, "\(context): \(host.sent)")
        XCTAssertEqual(try Data(contentsOf: target), Self.bytes("Theirs"), context)
      }
    }
  }

  /// Catches a tab that closes while the question after a refused write is up, and leaves the
  /// refusal unsaid.
  func testATabThatClosesAtTheQuestionAfterARefusedWriteSaysSo() async throws {
    let (rig, host) = try await hostedRig()
    let tab = rig.tab
    let target = rig.scratch.url.appendingPathComponent("new.geojson")

    rig.applet.chooseSaveLocation = { _, _ in target }
    interpose(tab) { Self.write("Theirs", to: $0) }
    answerTaken(rig.applet) {
      tab.shutDown()
      return .cancel
    }

    let saved = await tab.saveAs()

    XCTAssertFalse(saved)
    XCTAssertEqual(unsavedNotices(host).count, 1, "\(host.sent)")
  }

  /// Catches the notice of a refused write reaching past a Stop Saving, which says nothing.
  func testAStoppedSaveSaysNothingOfARefusedWrite() async throws {
    let (rig, host) = try await hostedRig()
    let tab = rig.tab
    let file = rig.file
    let step = HeldStep()

    tab.writeFile = { bytes, url, expected, mayReplace in
      await step.wait()
      Self.write("Theirs", to: url)

      return await FileReplacement.write(bytes, to: url, over: expected, replacingIf: mayReplace)
    }

    let saving = Task { await tab.save() }

    await step.entered()

    let work = tab.saveWork

    tab.stopSaves()
    tab.shutDown()
    await step.open()

    for task in work { await task.value }
    _ = await saving.value

    XCTAssertEqual(unsavedNotices(host), [], "\(host.sent)")
    XCTAssertEqual(try Data(contentsOf: file), Self.bytes("Theirs"))
  }

  // MARK: Revert

  /// Catches a Revert of a file that is gone, unreadable, or no longer GeoJSON that drops the
  /// pins, the edits, and the undo history before it finds there is nothing to read.
  func testARevertThatCannotReadTheFileKeepsTheEditsAndSaysWhy() async throws {
    for trouble in ["removed", "locked", "not GeoJSON"] {
      let (rig, host) = try await hostedRig()
      let tab = rig.tab
      let file = rig.file
      let edited = tab.document
      let pins = tab.filePinsShown.map(\.label)

      switch trouble {
      case "removed": try FileManager.default.removeItem(at: file)
      case "locked":
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      default: try Data("not a map".utf8).write(to: file)
      }

      tab.revert()
      await tab.untilSettled()

      XCTAssertEqual(tab.document, edited, trouble)
      XCTAssertEqual(tab.filePinsShown.map(\.label), pins, trouble)
      XCTAssertTrue(tab.isDirty, trouble)
      XCTAssertTrue(tab.undoManager.canUndo, trouble)
      XCTAssertEqual(
        host.posts.filter { $0.text.contains("so your edits are kept") }.count, 1,
        "\(trouble): \(host.sent)")
    }
  }

  /// Catches the Revert answer at the save's question losing the edits to a file it cannot read.
  func testRevertAtTheQuestionKeepsTheEditsWhenTheFileCannotBeRead() async throws {
    let rig = try await rig()
    let file = rig.file
    let tab = rig.tab
    let edited = tab.document

    try Data("not a map".utf8).write(to: file)
    rig.applet.resolveConflict = { _, _ in .revert }

    let saved = await tab.save()

    await tab.untilSettled()

    XCTAssertFalse(saved)
    XCTAssertEqual(tab.document, edited)
    XCTAssertTrue(tab.undoManager.canUndo)
  }

  /// Catches a Revert that no longer takes the file as it is, with its edits and undo steps gone.
  func testARevertThatReadsTheFileDropsTheEdits() async throws {
    let rig = try await rig()
    let file = rig.file
    let tab = rig.tab

    Self.write("Theirs", to: file)
    tab.revert()
    await tab.untilSettled()

    XCTAssertEqual(tab.document, Self.bytes("Theirs"))
    XCTAssertEqual(tab.filePinsShown.map(\.label), ["Theirs"])
    XCTAssertFalse(tab.isDirty)
    XCTAssertFalse(tab.undoManager.canUndo)
  }

  /// Catches a stop that a save between two questions does not see, so it asks again, or writes.
  func testAStopBetweenTwoQuestionsEndsTheSave() async throws {
    let rig = try await rig()
    let file = rig.file
    let tab = rig.tab
    let reread = HeldStep()
    let answered = Once()
    var asked = 0

    Self.write("First", to: file)
    tab.readOnDisk = { _, read in
      // The file watch can check the file under the save's mark, so counting marked reads would not
      // tell the save's second read. Nothing is held before the first answer.
      if SaveMark.inSave, answered.isDone { await reread.wait() }

      return await read()
    }
    rig.applet.resolveConflict = { _, _ in
      asked += 1

      Self.write("Second", to: file)
      _ = answered.first()

      return .overwrite
    }

    let saving = Task { await SaveMark.$inSave.withValue(true) { await tab.save() } }
    await reread.entered()
    let work = tab.saveWork

    tab.stopSaves()

    let saved = await saving.value

    await reread.open()
    for task in work { await task.value }

    XCTAssertFalse(saved)
    XCTAssertFalse(tab.isSaving)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(try Data(contentsOf: file), Self.bytes("Second"))
  }

  /// Catches a Save As that replaces a file which appeared at its new name after the panel closed.
  func testAFileThatAppearsAtTheNewNameIsAskedAbout() async throws {
    let rig = try await rig()
    let target = rig.scratch.url.appendingPathComponent("new.geojson")
    var asked = 0

    rig.applet.chooseSaveLocation = { _, _ in target }
    interpose(rig.tab) { Self.write("Appeared", to: $0) }
    answerTaken(rig.applet) {
      asked += 1
      return .cancel
    }

    let saved = await rig.tab.saveAs()

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(try Data(contentsOf: target), Self.bytes("Appeared"))
    XCTAssertEqual(
      rig.tab.record.path.map { URL(fileURLWithPath: $0).lastPathComponent }, "a.geojson")
  }

  /// Catches a Replace answer at that question spent on a later file, or one that never writes.
  func testReplacingAFileThatAppearedCoversOnlyThatFile() async throws {
    let rig = try await rig()
    let target = rig.scratch.url.appendingPathComponent("new.geojson")
    let once = Once()
    var asked = 0

    rig.applet.chooseSaveLocation = { _, _ in target }
    interpose(rig.tab) { url in
      if once.first() { Self.write("Appeared", to: url) }
    }
    answerTaken(rig.applet) {
      asked += 1

      if asked == 1 { Self.write("Changed again", to: target) }

      return .overwrite
    }

    let saved = await rig.tab.saveAs()

    XCTAssertTrue(saved)
    XCTAssertEqual(asked, 2)
    XCTAssertEqual(try Data(contentsOf: target), rig.tab.document)
  }

  /// Catches a Save As that no longer replaces the file the panel already asked about.
  func testTheFileThePanelAgreedToReplaceIsReplacedWithNoQuestion() async throws {
    let rig = try await rig()
    let target = try rig.scratch.write("taken.geojson", Self.collection("Taken"))
    var asked = 0

    rig.applet.chooseSaveLocation = { _, _ in target }
    answerTaken(rig.applet) {
      asked += 1
      return .cancel
    }

    let saved = await rig.tab.saveAs()

    XCTAssertTrue(saved)
    XCTAssertEqual(asked, 0)
    XCTAssertEqual(try Data(contentsOf: target), rig.tab.document)
  }

  /// Catches the panel's agreement covering a file another program wrote after the panel closed.
  func testAChangeToTheAgreedFileAsks() async throws {
    let rig = try await rig()
    let target = try rig.scratch.write("taken.geojson", Self.collection("Taken"))
    var asked = 0

    rig.applet.chooseSaveLocation = { _, _ in target }
    interpose(rig.tab) { Self.write("Newer work", to: $0) }
    answerTaken(rig.applet) {
      asked += 1
      return .cancel
    }

    let saved = await rig.tab.saveAs()

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 1)
    XCTAssertEqual(try Data(contentsOf: target), Self.bytes("Newer work"))
  }
}

/// Set around a save, so a read hook can tell the save's reads from the file watcher's.
private enum SaveMark {
  @TaskLocal static var inSave = false
}

/// True for the first caller only, from any thread.
private final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false

  /// True once a caller was first.
  var isDone: Bool { lock.withLock { done } }

  func first() -> Bool {
    lock.withLock {
      defer { done = true }

      return !done
    }
  }
}
