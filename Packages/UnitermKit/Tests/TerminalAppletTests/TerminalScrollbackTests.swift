import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

/// A terminal's scrollback from a quit to the next launch: the store's files, and the applet that
/// writes them at quit and reads them on restore.
@MainActor
final class TerminalScrollbackTests: XCTestCase {
  private var directory: URL!
  private var store: ScrollbackStore!

  /// A session holds its applet weakly, and an applet holds its host weakly.
  private var retained: [TerminalApplet] = []
  private var hosts: [RecordingHost] = []

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-scrollback-\(UUID().uuidString)", directoryHint: .isDirectory)
    store = ScrollbackStore(directory: directory)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func files() -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.sorted() ?? []
  }

  private func started(_ applet: TerminalApplet) -> TerminalApplet {
    let host = RecordingHost()
    host.answer = true
    hosts.append(host)
    applet.host = host
    applet.start(origin: .restore)
    retained.append(applet)
    return applet
  }

  private func shell(tabs: Int, engine: FakeEngine) -> TerminalApplet {
    let applet = started(
      TerminalApplet(
        engine: engine, start: .resolved(.testing("/tmp")), directories: .testing(),
        scrollbackStore: store))

    for _ in 1..<max(tabs, 1) { applet.openResolvedTab() }
    return applet
  }

  private func restore(_ description: AppletDescription, engine: FakeEngine) async throws
    -> TerminalApplet
  {
    let applet = started(
      try TerminalApplet(
        engine: engine, restoring: description, directories: .testing(),
        scrollbackStore: store))

    await applet.settleStarts()
    return applet
  }

  // MARK: Store

  /// Catches saved output that other users could read, and a take that leaves the file behind.
  func testTheStoreKeepsPrivateFilesUntilTaken() throws {
    let id = try store.write(TerminalScrollback(text: "secret\n"))

    let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)

    let file = directory.appending(path: "\(id).txt")
    let fileAttributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

    XCTAssertEqual(store.take(id)?.text, "secret\n")
    XCTAssertEqual(files(), [])
    XCTAssertNil(store.take(id))
  }

  /// Catches an ID from a layout file that reaches outside the store. Only an ID the store makes
  /// is read or deleted.
  func testAnIDThatIsNotTheStoresIsRefused() throws {
    let outside = directory.deletingLastPathComponent().appending(path: "outside-\(UUID()).txt")
    try Data("outside\n".utf8).write(to: outside)
    defer { try? FileManager.default.removeItem(at: outside) }

    let id = try store.write(TerminalScrollback(text: "inside\n"))

    for bad in [
      "../\(outside.deletingPathExtension().lastPathComponent)", "", "x", id.lowercased(),
    ] {
      XCTAssertNil(store.take(bad), bad)
      store.remove(bad)
    }

    XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    XCTAssertEqual(files(), ["\(id).txt"])
  }

  /// Catches files from quits whose layout never came back piling up for good. A write deletes
  /// files older than the age, and keeps newer ones.
  func testAWriteDeletesStaleFiles() throws {
    let old = try store.write(TerminalScrollback(text: "old\n"))
    let recent = try store.write(TerminalScrollback(text: "recent\n"))
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-ScrollbackStore.staleAge - 60)],
      ofItemAtPath: directory.appending(path: "\(old).txt").path)

    let new = try store.write(TerminalScrollback(text: "new\n"))

    XCTAssertEqual(files(), ["\(new).txt", "\(recent).txt"].sorted())
  }

  // MARK: Command marks

  /// One failed command over its output.
  private let marked = TerminalScrollback(
    text: "$ false\nfailed\n",
    commands: [
      TerminalSavedCommand(
        prompt: 0, input: [2], output: 8, end: 15, exitCode: 1, nanoseconds: 7, line: "false")
    ])

  private func marksFile(_ id: String) -> URL { directory.appending(path: "\(id).marks.txt") }

  private func permissions(_ file: URL) throws -> Int? {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue
  }

  /// Catches marks that do not come back, a marks file others could read, one written for output
  /// with no marks, and a take or a removal that leaves a file behind.
  func testTheStoreKeepsCommandMarksBesideTheText() throws {
    let plain = try store.write(TerminalScrollback(text: "plain\n"))
    XCTAssertEqual(files(), ["\(plain).txt"])

    let id = try store.write(marked)
    XCTAssertEqual(try permissions(marksFile(id)), 0o600)
    XCTAssertEqual(store.peek(id), marked)
    XCTAssertEqual(store.peek(id), marked, "a peek keeps both files")

    XCTAssertEqual(store.take(id), marked)
    XCTAssertEqual(files(), ["\(plain).txt"])

    let removed = try store.write(marked)
    store.remove(removed)
    XCTAssertEqual(files(), ["\(plain).txt"])
  }

  /// Catches a field added to, taken from, or renamed in the marks file while its version stays at 1,
  /// which another build would read wrong. A change here needs a decision about the version first. An
  /// optional field left nil is not encoded, so the fields are read from the types too.
  func testTheMarksFileKeepsItsVersionOneShape() throws {
    let command = TerminalSavedCommand(
      prompt: 0, input: [2], output: 8, end: 15, release: 15, exitCode: 1, nanoseconds: 7,
      line: "false")
    let data = try XCTUnwrap(
      ScrollbackMarks.encoded(for: TerminalScrollback(text: marked.text, commands: [command])))
    let file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let saved = try XCTUnwrap((file["commands"] as? [[String: Any]])?.first)

    let fileKeys: Set = ["version", "textLength", "commands"]
    let commandKeys: Set = [
      "prompt", "input", "output", "end", "release", "exitCode", "nanoseconds", "line",
    ]

    XCTAssertEqual(file["version"] as? Int, 1)
    XCTAssertEqual(Set(file.keys), fileKeys)
    XCTAssertEqual(Set(saved.keys), commandKeys)

    let marks = try JSONDecoder().decode(ScrollbackMarks.self, from: data)
    XCTAssertEqual(Set(Mirror(reflecting: marks).children.compactMap(\.label)), fileKeys)
    XCTAssertEqual(Set(Mirror(reflecting: command).children.compactMap(\.label)), commandKeys)
  }

  /// Catches a marks file that the sweep misses. A build that knows no marks sweeps by the same
  /// suffix, reads only the text, and leaves the marks file behind it, which no ID reaches.
  func testAnOrphanedMarksFileIsNeverReadAndIsSwept() throws {
    let id = try store.write(marked)

    // What an older build does at a restore: it reads and deletes the text alone.
    try FileManager.default.removeItem(at: directory.appending(path: "\(id).txt"))

    XCTAssertNil(store.peek(id))
    XCTAssertNil(store.peek("\(id).marks"))
    XCTAssertEqual(files(), ["\(id).marks.txt"])

    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-ScrollbackStore.staleAge - 60)],
      ofItemAtPath: marksFile(id).path)
    store.removeStaleFiles()

    XCTAssertEqual(files(), [])
  }

  /// Catches a marks file that is trusted when it should not be. Each of these gives the text with
  /// no commands, so the restore shows it plain.
  func testAMarksFileInDoubtGivesNoCommands() throws {
    let id = try store.write(marked)
    let good = try XCTUnwrap(String(contentsOf: marksFile(id), encoding: .utf8))
    let text = TerminalScrollback(text: marked.text)

    let doubts: [(String, Data)] = [
      (
        "a newer version",
        Data(good.replacingOccurrences(of: #""version":1"#, with: #""version":2"#).utf8)
      ),
      ("truncated", Data(good.utf8.prefix(good.utf8.count / 2))),
      ("not JSON", Data("no".utf8)),
      (
        "another text's length",
        Data(good.replacingOccurrences(of: #""textLength":15"#, with: #""textLength":14"#).utf8)
      ),
      (
        "a command past the text",
        Data(good.replacingOccurrences(of: #""end":15"#, with: #""end":99"#).utf8)
      ),
      ("oversized", Data(good.utf8) + Data(repeating: 0x20, count: ScrollbackMarks.limit)),
    ]

    for (name, data) in doubts {
      XCTAssertNotEqual(data, Data(good.utf8), name)
      try data.write(to: marksFile(id))
      XCTAssertEqual(store.peek(id), text, name)
    }

    try Data(good.utf8).write(to: marksFile(id))
    XCTAssertEqual(store.peek(id), marked)

    // The text changed under the marks.
    try Data("$ true\ndone\n".utf8).write(to: directory.appending(path: "\(id).txt"))
    XCTAssertEqual(store.peek(id)?.commands, [])

    try FileManager.default.removeItem(at: marksFile(id))
    XCTAssertEqual(store.peek(id)?.commands, [])
  }

  /// Catches a failed write that leaves marks with no text, or loses the text for want of marks. A
  /// folder stands where each file would go.
  func testAFailedWriteNeverLeavesMarksWithoutTheirText() throws {
    let textFails = UUID().uuidString
    let marksFail = UUID().uuidString
    for blocked in ["\(textFails).txt/inside", "\(marksFail).marks.txt/inside"] {
      try FileManager.default.createDirectory(
        at: directory.appending(path: blocked), withIntermediateDirectories: true)
    }

    store.makeID = { textFails }
    XCTAssertThrowsError(try store.write(marked))
    XCTAssertFalse(files().contains("\(textFails).marks.txt"))

    store.makeID = { marksFail }
    XCTAssertEqual(try store.write(marked), marksFail)
    XCTAssertEqual(store.peek(marksFail), TerminalScrollback(text: marked.text))
  }

  /// Measures what the store's part of a save costs on the main thread, as a quit pays it for each
  /// tab after the session's read: the marks' encoding and both writes, for a full scrollback with a
  /// command on every other row. The bound is loose, and the numbers are printed to be recorded.
  func testWritingAFullScrollbacksMarksStaysQuick() throws {
    let count = 29_042
    let scrollback = TerminalScrollback(
      text: String(repeating: "$ c\no\n", count: count),
      commands: (0..<count).map {
        TerminalSavedCommand(
          prompt: $0 * 6, input: [$0 * 6 + 2], output: $0 * 6 + 4, end: $0 * 6 + 6, exitCode: 0,
          nanoseconds: 1_500_000, line: "c")
      })
    let writer = store.writer()
    var costs: [Duration] = []
    var id = ""

    for _ in 0..<5 {
      let start = ContinuousClock.now
      id = try writer.write(scrollback)
      costs.append(start.duration(to: .now))
    }

    let size = try FileManager.default.attributesOfItem(atPath: marksFile(id).path)[.size] as? Int
    costs.sort()
    print("write cost: median \(costs[2]), most \(costs[4]), marks file \(size ?? 0) bytes")

    XCTAssertEqual(store.peek(id), scrollback, "no command was dropped")
    XCTAssertLessThan(costs[4], .seconds(2))

    // The same scrollback's size in one command's output.
    let long = TerminalScrollback(
      text: String(repeating: "123456\n", count: 58_000),
      commands: [TerminalSavedCommand(prompt: 0, output: 7, end: 406_000)])
    let start = ContinuousClock.now
    _ = try writer.write(long)
    print("write cost: one long output: \(start.duration(to: .now))")
  }

  /// Catches a marks file that grows past what a restore reads. The oldest commands go first.
  func testMarksTooLargeForTheFileKeepTheNewestCommands() throws {
    let count = 40
    let scrollback = TerminalScrollback(
      text: String(repeating: "x\n", count: count),
      commands: (0..<count).map { TerminalSavedCommand(prompt: $0 * 2, end: $0 * 2 + 2) })

    let data = try XCTUnwrap(ScrollbackMarks.encoded(for: scrollback, limit: 600))

    XCTAssertLessThanOrEqual(data.count, 600)
    let kept = ScrollbackMarks.commands(
      in: data, textBytes: count * 2, text: scrollback.text)
    XCTAssertFalse(kept.isEmpty)
    XCTAssertEqual(kept, Array(scrollback.commands.suffix(kept.count)))
    XCTAssertNil(try ScrollbackMarks.encoded(for: scrollback, limit: 10))
  }

  /// Catches a quit that saves no marks, a relaunch whose tab gets none back, and files left on
  /// disk. A tab with no marks saves its text alone.
  func testEachTabGetsItsCommandsBackAfterARelaunch() async throws {
    let before = FakeEngine()
    let applet = shell(tabs: 2, engine: before)
    before.sessions[0].scrollback = marked.text
    before.sessions[0].savedCommands = marked.commands
    before.sessions[1].scrollback = "no marks\n"

    applet.willQuit()
    XCTAssertEqual(files().filter { $0.hasSuffix(".marks.txt") }.count, 1)
    let description = applet.describe()

    let restored = try await restore(description, engine: FakeEngine())
    let replays = restored.tabs.compactMap { ($0.session as? FakeSession)?.launch.replay }

    XCTAssertEqual(replays, [marked, TerminalScrollback(text: "no marks\n")])
    XCTAssertEqual(files(), [])
  }

  /// Catches a restored tab whose shell never started losing its marks at the next quit.
  func testATabThatHasNotStartedSavesItsCommandsAgain() throws {
    let id = try store.write(marked)
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let applet = try TerminalApplet(
      engine: FakeEngine(), restoring: description, directories: .testing(),
      scrollbackStore: store)
    retained.append(applet)

    applet.willQuit()
    let saved = try XCTUnwrap(TerminalDescription.decode(applet.describe()).tabs[0].scrollback)

    XCTAssertEqual(store.take(saved), marked)
    XCTAssertEqual(files(), [])
  }

  // MARK: Quit and restore

  /// Catches a quit that lists the scrollback folder once for each tab. The list grows by a file
  /// with each tab saved, so that work would grow with the square of the tab count. A quit of five
  /// tabs lists the folder once, and still saves every tab.
  func testAQuitListsTheFolderOnceHoweverManyTabsItSaves() throws {
    let engine = FakeEngine()
    let applet = shell(tabs: 5, engine: engine)

    for (index, session) in engine.sessions.enumerated() { session.scrollback = "tab \(index)\n" }

    let before = store.sweeps.value

    applet.willQuit()

    XCTAssertEqual(store.sweeps.value - before, 1)
    XCTAssertEqual(files().count, 5)
  }

  /// Catches a relaunch that loses a tab's output, shows it in the wrong tab, or leaves it on
  /// disk. Two tabs save at quit. The restored tabs show their own text, and the files are gone.
  func testEachTabShowsItsOwnOutputAfterARelaunch() async throws {
    let before = FakeEngine()
    let applet = shell(tabs: 2, engine: before)
    before.sessions[0].scrollback = "first tab\n"
    before.sessions[1].scrollback = "second tab\n"

    applet.willQuit()
    let description = applet.describe()
    XCTAssertEqual(files().count, 2)

    let after = FakeEngine()
    let restored = try await restore(description, engine: after)

    // The tabs resolve at once and may answer in any order, so each is read through its own tab.
    let replays = restored.tabs.compactMap { ($0.session as? FakeSession)?.launch.replay?.text }

    XCTAssertEqual(replays, ["first tab\n", "second tab\n"])
    XCTAssertEqual(files(), [])
  }

  /// Catches scrollback saved outside a quit. A description made while the app runs holds no ID,
  /// so the layout saved on every change never points at a file, and nothing is written.
  func testOnlyAQuitSavesScrollback() throws {
    let engine = FakeEngine()
    let applet = shell(tabs: 1, engine: engine)
    engine.sessions[0].scrollback = "running\n"

    let description = try TerminalDescription.decode(applet.describe())

    XCTAssertNil(description.tabs[0].scrollback)
    XCTAssertEqual(files(), [])
  }

  /// Catches a tab with no output that saves an empty file, and a terminal with no store that
  /// fails at quit.
  func testATabWithNoOutputSavesNothing() throws {
    let engine = FakeEngine()
    let applet = shell(tabs: 2, engine: engine)
    engine.sessions[1].scrollback = "only the second\n"

    applet.willQuit()
    let saved = try TerminalDescription.decode(applet.describe())

    XCTAssertNil(saved.tabs[0].scrollback)
    XCTAssertNotNil(saved.tabs[1].scrollback)
    XCTAssertEqual(files().count, 1)

    let bare = started(TerminalApplet(engine: engine, directories: .testing()))
    bare.willQuit()
    XCTAssertNil(try TerminalDescription.decode(bare.describe()).tabs[0].scrollback)
  }

  /// Catches a restored tab whose shell never started losing its text at the next quit. The text it
  /// was going to show is saved again.
  func testATabThatHasNotStartedSavesTheTextItWasGoingToShow() throws {
    let id = try store.write(TerminalScrollback(text: "carried\n"))
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let applet = try TerminalApplet(
      engine: FakeEngine(), restoring: description, directories: .testing(),
      scrollbackStore: store)
    retained.append(applet)

    applet.willQuit()
    let saved = try XCTUnwrap(
      TerminalDescription.decode(applet.describe()).tabs[0].scrollback)

    XCTAssertEqual(store.take(saved)?.text, "carried\n")
  }

  /// Catches a restored tab that loses its earlier output for good when the session could not show
  /// it, and a loss the user is never told of. The engine hands the replay back. The quit saves the
  /// earlier output and then the new session's, with the new command's marks moved past the earlier
  /// text, and the status bar warned once.
  func testAReplayTheSessionCouldNotShowIsSavedAgainAheadOfTheNewOutput() async throws {
    let id = try store.write(TerminalScrollback(text: "EARLIER-OUTPUT\n"))
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let engine = FakeEngine()
    engine.showsNoReplay = true

    let applet = try await restore(description, engine: engine)

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertEqual(files(), [], "the restore left the saved file")

    engine.sessions[0].scrollback = "% new\n"
    engine.sessions[0].savedCommands = [TerminalSavedCommand(prompt: 0, end: 6)]

    applet.willQuit()

    let saved = try XCTUnwrap(TerminalDescription.decode(applet.describe()).tabs[0].scrollback)
    let kept = try XCTUnwrap(store.take(saved))

    XCTAssertEqual(kept.text, "EARLIER-OUTPUT\n% new\n")
    XCTAssertEqual(kept.commands, [TerminalSavedCommand(prompt: 15, end: 21)])

    let warnings = try XCTUnwrap(hosts.last).posts.filter { $0.level == .warning }

    XCTAssertEqual(warnings.map(\.text), [TerminalApplet.undeliveredReplayNotice])
  }

  /// Catches a join that leaves the later commands' marks where they were, or lets the earlier
  /// text's last command claim the later rows. The later marks move by the earlier text's bytes,
  /// counted after its last line is ended.
  func testOutputFollowedByLaterOutputMovesTheLaterMarks() {
    let earlier = TerminalScrollback(
      text: "% é\nout",
      commands: [TerminalSavedCommand(prompt: 0, input: [2, 4], output: 5, end: 8)])
    let later = TerminalScrollback(
      text: "% ls\na\n",
      commands: [TerminalSavedCommand(prompt: 0, input: [2, 4], output: 5, end: 7, release: 7)])

    let joined = earlier.followed(by: later)

    XCTAssertEqual(joined.text, "% é\nout\n% ls\na\n")
    XCTAssertEqual(
      joined.commands,
      [
        TerminalSavedCommand(prompt: 0, input: [2, 4], output: 5, end: 8, release: 9),
        TerminalSavedCommand(prompt: 9, input: [11, 13], output: 14, end: 16, release: 16),
      ])
    XCTAssertTrue(joined.commandsFitText)
  }

  /// Catches a restore build that reads the scrollback file on the main thread. The registered step
  /// reads the file and leaves it on disk. The file is then deleted by hand, so a build that read
  /// it again would find nothing. The text still reaches the shell. This shows where the read
  /// happens. It does not measure main-thread time.
  func testTheRestoreStepReadsTheScrollbackAndTheBuildDoesNot() async throws {
    let id = try store.write(TerminalScrollback(text: "text\n"))
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let engine = FakeEngine()
    let restorers = AppletRestorers([
      TerminalApplet.restoration(
        engine: engine, directories: .testing(), scrollbackStore: store)
    ])

    let prepared = restorers.prepare(description)
    XCTAssertEqual(files(), ["\(id).txt"])

    try FileManager.default.removeItem(at: directory.appending(path: "\(id).txt"))

    let applet = started(try XCTUnwrap(try prepared.build() as? TerminalApplet))
    await applet.settleStarts()

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertEqual(engine.sessions[0].launch.replay?.text, "text\n")
  }

  /// Catches a restore that leaves the file on disk after the tab has its text. The step keeps the
  /// file, and the build deletes it.
  func testTheRestoreBuildDeletesTheFileTheStepLeft() throws {
    let id = try store.write(TerminalScrollback(text: "text\n"))
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let restorers = AppletRestorers([
      TerminalApplet.restoration(
        engine: FakeEngine(), directories: .testing(), scrollbackStore: store)
    ])

    let prepared = restorers.prepare(description)
    XCTAssertEqual(files(), ["\(id).txt"])

    retained.append(try XCTUnwrap(try prepared.build() as? TerminalApplet))
    XCTAssertEqual(files(), [])
  }

  /// Catches a missing file that fails the restore. A tab whose file is gone starts with no text.
  func testAMissingFileRestoresATabWithNoText() async throws {
    let description = try TerminalDescription(
      mode: .shell, tabs: [.init(workingDirectory: "/tmp", scrollback: UUID().uuidString)]
    ).appletDescription()

    let engine = FakeEngine()
    _ = try await restore(description, engine: engine)

    XCTAssertEqual(engine.sessions.count, 1)
    XCTAssertNil(engine.sessions[0].launch.replay)
  }

  /// Catches a program-mode terminal that saves output, or keeps a saved file it will never show.
  /// Its tab comes back waiting to run, so its file is deleted unread.
  func testAProgramTerminalSavesNoneAndDropsAnySavedFile() async throws {
    let engine = FakeEngine()
    let program = started(
      try TerminalApplet(engine: engine, program: "/bin/sleep 30", directories: .testing()))
    engine.sessions[0].scrollback = "program output\n"
    program.willQuit()
    XCTAssertEqual(files(), [])

    let id = try store.write(
      TerminalScrollback(
        text: "left over\n", commands: [TerminalSavedCommand(prompt: 0, end: 10)]))
    XCTAssertEqual(files().count, 2)
    let description = try TerminalDescription(
      mode: .program, command: "/bin/sleep 30",
      tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let restored = try await restore(description, engine: FakeEngine())

    XCTAssertTrue(restored.isAwaitingRun)
    XCTAssertEqual(files(), [])
  }
}
