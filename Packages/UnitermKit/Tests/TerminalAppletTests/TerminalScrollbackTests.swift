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
    let id = try store.write("secret\n")

    let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)

    let file = directory.appending(path: "\(id).txt")
    let fileAttributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

    XCTAssertEqual(store.take(id), "secret\n")
    XCTAssertEqual(files(), [])
    XCTAssertNil(store.take(id))
  }

  /// Catches an ID from a layout file that reaches outside the store. Only an ID the store makes
  /// is read or deleted.
  func testAnIDThatIsNotTheStoresIsRefused() throws {
    let outside = directory.deletingLastPathComponent().appending(path: "outside-\(UUID()).txt")
    try Data("outside\n".utf8).write(to: outside)
    defer { try? FileManager.default.removeItem(at: outside) }

    let id = try store.write("inside\n")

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
    let old = try store.write("old\n")
    let recent = try store.write("recent\n")
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-ScrollbackStore.staleAge - 60)],
      ofItemAtPath: directory.appending(path: "\(old).txt").path)

    let new = try store.write("new\n")

    XCTAssertEqual(files(), ["\(new).txt", "\(recent).txt"].sorted())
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
    let replays = restored.tabs.compactMap { ($0.session as? FakeSession)?.launch.replay }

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
    let id = try store.write("carried\n")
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

    XCTAssertEqual(store.take(saved), "carried\n")
  }

  /// Catches a restore build that reads the scrollback file on the main thread. The registered step
  /// reads the file and leaves it on disk. The file is then deleted by hand, so a build that read
  /// it again would find nothing. The text still reaches the shell. This shows where the read
  /// happens. It does not measure main-thread time.
  func testTheRestoreStepReadsTheScrollbackAndTheBuildDoesNot() async throws {
    let id = try store.write("text\n")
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
    XCTAssertEqual(engine.sessions[0].launch.replay, "text\n")
  }

  /// Catches a restore that leaves the file on disk after the tab has its text. The step keeps the
  /// file, and the build deletes it.
  func testTheRestoreBuildDeletesTheFileTheStepLeft() throws {
    let id = try store.write("text\n")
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

    let id = try store.write("left over\n")
    let description = try TerminalDescription(
      mode: .program, command: "/bin/sleep 30",
      tabs: [.init(workingDirectory: "/tmp", scrollback: id)]
    ).appletDescription()

    let restored = try await restore(description, engine: FakeEngine())

    XCTAssertTrue(restored.isAwaitingRun)
    XCTAssertEqual(files(), [])
  }
}
