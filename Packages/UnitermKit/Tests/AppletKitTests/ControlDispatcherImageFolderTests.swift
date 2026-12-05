import AppKit
import AppletFixtures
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
      reader: { await spy.read($0) })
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
