import AppKit
import AppletFixtures
import AppletTestSupport
import SourceTestSupport
import XCTest

@testable import AppletKit
@testable import SourceAccess

/// A granted-folder argument through shared dispatch. The dispatcher checks the base folder by its
/// name alone, hands the applet a read of images and never the path, and asks again as it delivers.
@MainActor
final class ControlDispatcherImageFolderTests: XCTestCase {
  /// What a reader spy was asked, and a gate a test holds a read behind.
  private final class Spy: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ImageFolderRead] = []
    private var waiting: CheckedContinuation<Void, Never>?
    var gated = false

    var reads: [ImageFolderRead] { lock.withLock { recorded } }

    func read(_ request: ImageFolderRead) async -> Data? {
      lock.withLock { recorded.append(request) }

      if gated {
        await withCheckedContinuation { continuation in
          lock.withLock { waiting = continuation }
        }
      }

      return Data("image".utf8)
    }

    func release() {
      lock.withLock {
        waiting?.resume()
        waiting = nil
      }
    }

    var isWaiting: Bool { lock.withLock { waiting != nil } }
  }

  /// A value a test changes while closures that the dispatcher keeps read it.
  @MainActor
  private final class Cell<Value> {
    var value: Value

    init(_ value: Value) { self.value = value }
  }

  private var turns: [@MainActor () -> Void] = []

  private func dispatcher() -> ControlDispatcher {
    ControlDispatcher { [weak self] body in self?.turns.append(body) }
  }

  private func turn() {
    let bodies = turns
    turns = []
    for body in bodies { body() }
  }

  private func input(
    _ folder: String = "/g", comparison: PathComparison = .exact, spy: Spy,
    protected: ProtectedLocations = ProtectedLocations(home: "/g/home")
  ) -> AppletInputFolder {
    AppletInputFolder(
      folder: folder, comparison: comparison, protected: protected,
      lookup: diskImageFolderLookup, reader: { await spy.read($0) })
  }

  private func submit(
    _ arguments: JSONValue, command name: String = "show-images", to applet: PathsFixture,
    dispatch: ControlDispatcher? = nil, authority: @escaping ControlDispatcher.Authority = { nil },
    caller: @escaping @MainActor () -> CommandCaller
  ) -> Result<JSONValue, AppletCommandError>? {
    var result: Result<JSONValue, AppletCommandError>?
    let dispatch = dispatch ?? dispatcher()

    dispatch.submit(
      AppletCommandSubmission(
        appletType: PathsFixture.typeID, schemaVersion: AppletSchemaVersion(0, 0), name: name,
        arguments: arguments),
      to: applet, authority: authority, caller: caller, reply: { result = $0 })

    turn()

    return result
  }

  private func base(_ path: String) -> JSONValue { .object(["base": .string(path)]) }

  /// Catches a base folder that reaches the applet as a path, or a grant that is not built. The
  /// argument reads as null, and the read goes to the caller's folder and below the base.
  func testABaseFolderInsideTheGrantReachesTheAppletAsAReadAndNeverAPath() async {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = input(spy: spy)

    let result = submit(base("/g/talk/deck"), to: applet) {
      CommandCaller(identity: nil, inputFolder: folder)
    }

    XCTAssertEqual(result, .success(.object([:])))
    XCTAssertEqual(applet.lastArguments["base"], .null)

    let data = await applet.imageFolder?.readImage(named: "a.png", limit: 100)

    XCTAssertEqual(data, Data("image".utf8))
    XCTAssertEqual(spy.reads.count, 1)
    XCTAssertEqual(spy.reads.first?.folder, "/g")
    XCTAssertEqual(spy.reads.first?.relative, ["talk", "deck"])
    XCTAssertEqual(spy.reads.first?.name, "a.png")
    XCTAssertEqual(spy.reads.first?.limit, 100)
  }

  /// Catches a base folder named as the input folder was written being refused, a read that does
  /// not go by that writing, and a protected place reached under the other name.
  func testABaseFolderNamedAsTheInputFolderWasWrittenIsAccepted() async {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = AppletInputFolder(
      folder: "/g/home", written: "/shown", hold: FolderHold(links: ["/shown"]),
      protected: ProtectedLocations(home: "/g/home"),
      lookup: diskImageFolderLookup, reader: { await spy.read($0) })

    for path in ["/shown/deck", "/g/home/deck"] {
      let result = submit(base(path), to: applet) {
        CommandCaller(identity: nil, inputFolder: folder)
      }

      XCTAssertEqual(result, .success(.object([:])), path)

      _ = await applet.imageFolder?.readImage(named: "a.png", limit: 100)

      XCTAssertEqual(spy.reads.last?.folder, "/shown", path)
      XCTAssertEqual(spy.reads.last?.relative, ["deck"], path)
    }

    let under = AppletInputFolder(
      folder: "/g", written: "/shown", hold: FolderHold(links: ["/shown"]),
      protected: ProtectedLocations(home: "/g"),
      lookup: diskImageFolderLookup, reader: { await spy.read($0) })
    let refused = submit(base("/shown/Documents"), to: applet) {
      CommandCaller(identity: nil, inputFolder: under)
    }

    XCTAssertNotEqual(refused, .success(.object([:])))
  }

  /// Catches a folder that follows no link being read under another spelling of its name, which
  /// its lookup would refuse.
  func testAFolderThatFollowsNoLinkIsReadWhereItWasFound() {
    let folder = AppletInputFolder(
      folder: "/g/pics", written: "/g/Pics", lookup: diskImageFolderLookup)

    XCTAssertEqual(folder.written, "/g/pics")
  }

  /// Catches a read of a granted folder outside its drive's turns, and one that serves what it
  /// read after the grant was revoked.
  func testAGrantRevokedWhileItsReadWaitsServesNothing() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-grant-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let canonical = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
    let file = folder.appendingPathComponent("a.png")
    try Data("image".utf8).write(to: file)

    var found = stat()
    XCTAssertEqual(stat(file.path, &found), 0)

    let reads = DriveReads()
    let applet = PathsFixture()
    let held = Cell<AppletInputFolder?>(nil)

    held.value = AppletInputFolder(
      folder: canonical, comparison: .exact, protected: ProtectedLocations(home: "/g/home"),
      lookup: diskImageFolderLookup, reads: reads)

    _ = submit(base(canonical), to: applet) {
      CommandCaller(identity: nil, inputFolder: held.value)
    }

    let grant = try XCTUnwrap(applet.imageFolder)
    let standing = await grant.readImage(named: "a.png", limit: 100)

    XCTAssertEqual(standing, Data("image".utf8))

    let stuck = await HeldDrive(reads, device: FileIdentity(found).device)
    let read = Task { await grant.readImage(named: "a.png", limit: 100) }

    while reads.waiting == 0 { await Task.yield() }

    held.value = nil
    await stuck.release()

    let revoked = await read.value

    XCTAssertNil(revoked)
  }

  /// Catches a base folder outside the grant that gets as far as a read. Each outside spelling is
  /// refused before the applet runs, and no reader call is made.
  func testABaseFolderOutsideTheGrantIsRefusedBeforeAnythingIsRead() {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = input(spy: spy)

    for outside in ["/other", "/gx/deck", "/", "/g/home/Documents/deck", "/G/deck"] {
      let result = submit(base(outside), to: applet) {
        CommandCaller(identity: nil, inputFolder: folder)
      }

      guard case .failure(let error)? = result else {
        XCTFail("\(outside) was not refused: \(String(describing: result))")
        continue
      }

      XCTAssertEqual(error.code, .refused, outside)
    }

    XCTAssertNil(applet.imageFolder)
    XCTAssertTrue(spy.reads.isEmpty)
  }

  /// Catches a base folder with a `.`, a `..`, or an empty component being walked as a name. The
  /// argument is not a plain path, so it is a bad argument and nothing reads.
  func testABaseFolderThatIsNotAPlainPathIsABadArgument() {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = input(spy: spy)

    for bad in ["/g/../etc", "/g/./a", "/g//a", "/g/a/", "relative", "/g/a\u{1}"] {
      let result = submit(base(bad), to: applet) {
        CommandCaller(identity: nil, inputFolder: folder)
      }

      guard case .failure(let error)? = result else {
        XCTFail("\(bad) was not refused")
        continue
      }

      XCTAssertEqual(error.code, .badArgument, bad)
    }

    XCTAssertNil(applet.imageFolder)
  }

  /// Catches the base folder being compared as raw text. A case-sensitive volume keeps `/G` out of
  /// `/g`, a case-insensitive one lets it in, and the read still starts at the canonical `/g`.
  func testTheBaseFolderIsComparedAsTheVolumeComparesNames() async {
    let spy = Spy()
    let sensitive = PathsFixture()
    let insensitive = PathsFixture()

    let refused = submit(base("/G/sub"), to: sensitive) {
      CommandCaller(identity: nil, inputFolder: self.input("/g", comparison: .exact, spy: spy))
    }

    let allowed = submit(base("/G/sub"), to: insensitive) {
      CommandCaller(
        identity: nil,
        inputFolder: self.input(
          "/g", comparison: PathComparison(isCaseSensitive: false), spy: spy))
    }

    XCTAssertEqual(
      refused,
      .failure(
        AppletCommandError(.refused, "the base folder must lie inside this run's input folder")))
    XCTAssertEqual(allowed, .success(.object([:])))

    _ = await insensitive.imageFolder?.readImage(named: "a.png", limit: 10)

    XCTAssertEqual(spy.reads.first?.folder, "/g")
    XCTAssertEqual(spy.reads.first?.relative, ["sub"])
  }

  /// Catches a caller with no input folder reaching an applet with a base folder. It is refused
  /// before any effect, and an exec driver's caller, which names none, is refused too.
  func testACallerWithNoInputFolderIsRefused() {
    let applet = PathsFixture()

    for caller in [CommandCaller.none, CommandCaller(identity: AppletCaller(grant: "g"))] {
      let result = submit(base("/g/deck"), to: applet) { caller }

      XCTAssertEqual(
        result, .failure(AppletCommandError(.refused, "this run holds no input folder")))
    }

    XCTAssertNil(applet.imageFolder)
  }

  /// Catches the grant reaching a command that never declared it. A command with no granted
  /// folder field is handed none, even when the caller holds a folder.
  func testACommandThatDeclaresNoGrantedFolderIsHandedNone() {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = input(spy: spy)

    let result = submit(.object([:]), command: "show-note", to: applet) {
      CommandCaller(identity: nil, inputFolder: folder)
    }

    XCTAssertEqual(result, .success(.object([:])))
    XCTAssertFalse(applet.lastCommandHeldGrant)
  }

  /// Catches a grant that stays live after the caller's folder changes. The grant asks the
  /// dispatcher's caller again at each read, so a read after the folder ends serves nothing.
  func testAReadAfterTheGrantEndsServesNothingAndStartsNoRead() async {
    let spy = Spy()
    let applet = PathsFixture()
    let held = Cell<AppletInputFolder?>(input(spy: spy))

    _ = submit(base("/g/deck"), to: applet) {
      CommandCaller(identity: nil, inputFolder: held.value)
    }

    let before = await applet.imageFolder?.readImage(named: "a.png", limit: 10)

    XCTAssertNotNil(before)

    held.value = nil

    let after = await applet.imageFolder?.readImage(named: "a.png", limit: 10)

    XCTAssertNil(after)
    XCTAssertEqual(spy.reads.count, 1, "a read started after the grant ended")

    held.value = input("/other", spy: spy)

    let other = await applet.imageFolder?.readImage(named: "a.png", limit: 10)

    XCTAssertNil(other, "another folder")
    XCTAssertEqual(spy.reads.count, 1)
  }

  /// Catches a file open that reaches the applet as a path, that skips the grant check, or that
  /// goes through the byte reader. The opener sees the folder, the relative path, the name, and the
  /// limit. An open that finds no file produces no result, and no open starts after the grant ended.
  /// The two tests after it prove that a result finishing after the grant ended is dropped.
  func testAFileOpenAsksTheCallersFolderAndNeverOutlivesTheGrant() async {
    let spy = Spy()
    let applet = PathsFixture()
    let held = Cell<AppletInputFolder?>(nil)
    let asked = Cell<[ImageFolderRead]>([])
    let opener: ImageFolderOpener = { request in
      await MainActor.run { asked.value.append(request) }

      return nil
    }

    held.value = AppletInputFolder(
      folder: "/g", comparison: .exact, protected: ProtectedLocations(home: "/g/home"),
      lookup: diskImageFolderLookup,
      reader: { await spy.read($0) }, opener: opener)

    _ = submit(base("/g/talk/deck"), to: applet) {
      CommandCaller(identity: nil, inputFolder: held.value)
    }

    var used = 0
    let open = await applet.imageFolder?.withFile(named: "a.pdf", limit: 50) { _ in
      used += 1

      return 1
    }

    XCTAssertNil(open, "an open that found no file produced a result")
    XCTAssertEqual(used, 0)
    XCTAssertEqual(asked.value.count, 1)
    XCTAssertEqual(asked.value.first?.folder, "/g")
    XCTAssertEqual(asked.value.first?.relative, ["talk", "deck"])
    XCTAssertEqual(asked.value.first?.name, "a.pdf")
    XCTAssertEqual(asked.value.first?.limit, 50)
    XCTAssertTrue(spy.reads.isEmpty, "an open went through the byte reader")

    held.value = nil

    let after = await applet.imageFolder?.withFile(named: "a.pdf", limit: 50) { _ in 1 }

    XCTAssertNil(after)
    XCTAssertEqual(asked.value.count, 1, "an open started after the grant ended")
  }

  /// A caller that holds each opener call, or each use, until a test opens it.
  private final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var opened = false

    var isWaiting: Bool { lock.withLock { waiting != nil } }

    func wait() async {
      await withCheckedContinuation { continuation in
        let passes = lock.withLock { () -> Bool in
          if opened { return true }

          waiting = continuation

          return false
        }

        if passes { continuation.resume() }
      }
    }

    func open() {
      let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
        opened = true

        defer { waiting = nil }

        return waiting
      }

      continuation?.resume()
    }
  }

  private func heldFile(_ hold: Hold) -> ImageFolderOpener {
    { _ in
      await hold.wait()

      let descriptor = Darwin.open("/dev/null", O_RDONLY)

      return descriptor >= 0 ? GrantedFile(descriptor: descriptor, size: 0) : nil
    }
  }

  /// Catches a file that is handed to the applet after the grant ended. The opener is held, the
  /// caller's folder goes away, the opener returns a real file, and the applet never sees it.
  func testAFileOpenedAfterTheGrantEndedIsNeverHandedOver() async {
    let hold = Hold()
    let applet = PathsFixture()
    let held = Cell<AppletInputFolder?>(nil)

    held.value = AppletInputFolder(
      folder: "/g", comparison: .exact, protected: ProtectedLocations(home: "/g/home"),
      lookup: diskImageFolderLookup, opener: heldFile(hold))

    _ = submit(base("/g/deck"), to: applet) {
      CommandCaller(identity: nil, inputFolder: held.value)
    }

    var used = 0
    let grant = applet.imageFolder
    let task = Task { @MainActor in
      await grant?.withFile(named: "a.pdf", limit: 10) { _ -> Int? in
        used += 1

        return 1
      }
    }

    while !hold.isWaiting { await Task.yield() }

    held.value = nil
    hold.open()

    let result = await task.value

    XCTAssertNil(result)
    XCTAssertEqual(used, 0, "the applet was handed a file the grant no longer allowed")
  }

  /// Catches a result that outlives the grant. The applet's use of the file is held, the caller's
  /// folder goes away, the use finishes, and its result is dropped.
  func testAResultThatFinishesAfterTheGrantEndedIsDropped() async {
    let opened = Hold()
    let using = Hold()
    let applet = PathsFixture()
    let held = Cell<AppletInputFolder?>(nil)

    opened.open()

    held.value = AppletInputFolder(
      folder: "/g", comparison: .exact, protected: ProtectedLocations(home: "/g/home"),
      lookup: diskImageFolderLookup, opener: heldFile(opened))

    _ = submit(base("/g/deck"), to: applet) {
      CommandCaller(identity: nil, inputFolder: held.value)
    }

    let grant = applet.imageFolder
    let task = Task { @MainActor in
      await grant?.withFile(named: "a.pdf", limit: 10) { _ -> Int? in
        await using.wait()

        return 7
      }
    }

    while !using.isWaiting { await Task.yield() }

    held.value = nil
    using.open()

    let result = await task.value

    XCTAssertNil(result, "a result that finished after the grant ended was handed back")
  }

  /// Catches a read in flight that serves bytes after the run's authority ended. The read is held
  /// open, the authority is revoked, and the bytes are dropped.
  func testAReadInFlightWhenTheAuthorityEndsServesNothing() async {
    let spy = Spy()
    let applet = PathsFixture()
    let folder = input(spy: spy)
    let revoked = Cell(false)

    _ = submit(
      base("/g/deck"), to: applet,
      authority: { revoked.value ? AppletCommandError(.refused, "revoked") : nil },
      caller: { CommandCaller(identity: nil, inputFolder: folder) })

    spy.gated = true

    let grant = applet.imageFolder
    let read = Task { @MainActor in await grant?.readImage(named: "a.png", limit: 10) }

    while !spy.isWaiting { await Task.yield() }

    revoked.value = true
    spy.release()

    let data = await read.value

    XCTAssertNil(data)
    XCTAssertEqual(spy.reads.count, 1)
  }

  /// Catches a stale queued command that carries a grant its caller lost. The folder goes away
  /// between the submission and the delivery, and the command is refused whole.
  func testAFolderLostBeforeDeliveryRefusesTheCommand() {
    let spy = Spy()
    let applet = PathsFixture()
    let dispatch = dispatcher()
    let held = Cell<AppletInputFolder?>(input(spy: spy))
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      AppletCommandSubmission(
        appletType: PathsFixture.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "show-images", arguments: base("/g/deck")),
      to: applet, authority: { nil },
      caller: { CommandCaller(identity: nil, inputFolder: held.value) },
      reply: { result = $0 })

    held.value = nil
    turn()

    XCTAssertEqual(
      result, .failure(AppletCommandError(.refused, "this run holds no input folder")))
    XCTAssertNil(applet.imageFolder)
  }
}
