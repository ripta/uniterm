import AppKit
import AppletKit
import AppletTestSupport
import ImageTestSupport
import ImageViewerModel
import SourceAccess
import SourceTestSupport
import StatusKit
import XCTest
import os

@testable import AppletKit
@testable import ImageViewerApplet

/// Collects the events a pane emits, as an exec driver's channel would receive them.
@MainActor
private final class EventRecorder: AppletEventSink {
  private(set) var events: [(name: String, data: JSONValue)] = []

  /// What the receiver may be told, which a test changes as a grant comes and goes.
  var readAccess: ReadAccess = .none

  func deliver(event name: String, data: JSONValue) { events.append((name, data)) }

  func outletClosed() {}
}

extension JSONValue {
  fileprivate var objectFields: [String: JSONValue] {
    if case .object(let fields) = self { return fields }

    return [:]
  }

  fileprivate var doubleValue: Double? {
    if case .number(let number) = self { return number }

    return nil
  }

  fileprivate var intValue: Int? { doubleValue.map { Int($0) } }
}

/// A read grant's name, which a test changes to end the grant.
@MainActor
private final class GrantToken {
  var value: UInt64?

  init(_ value: UInt64?) { self.value = value }
}

/// One command sent through shared dispatch. The reply lands in `result`, at once or later.
@MainActor
private final class Call {
  var result: Result<JSONValue, AppletCommandError>? {
    didSet {
      guard result != nil else { return }

      let waiting = waiters

      waiters = []

      for waiter in waiting { waiter.resume() }
    }
  }

  private var waiters: [CheckedContinuation<Void, Never>] = []

  /// Returns once the command has answered. It waits on the answer itself, never on a clock.
  func answered() async {
    guard result == nil else { return }

    await withCheckedContinuation { waiters.append($0) }
  }

  var fields: [String: JSONValue] {
    if case .success(.object(let fields))? = result { return fields }

    return [:]
  }

  var handle: Int? {
    guard case .string(let text)? = fields["handle"] else { return nil }

    return HandleText.serial(text)
  }
}

/// The image viewer's control commands, sent through the dispatcher a window uses and run against
/// a real helper. The folder holds three images, a text file, and a link to an image outside it.
///
/// The scope of the controllers here is the folder. The package's other tests prove the scoped
/// open itself. These prove what the pane tells a controller, and what it never does.
@MainActor
final class ImageViewerControlTests: XCTestCase {
  private var folder: URL!
  private var outside: URL!
  private var panes: PaneFactory!
  private var scope: ReadScope!

  /// A folder of three images and nothing else, inside a scope that holds the whole fixture.
  private var plain: URL!
  private var wide: ReadScope!
  private var turns: [@MainActor () -> Void] = []
  private var dispatcher: ControlDispatcher!

  override func setUp() async throws {
    // A scope is compared as written, and the pane reports real paths, so the fixture is real too.
    let made = try ImageFixtures.makeFolder("scope")

    folder = URL(
      fileURLWithPath: try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) }))
    panes = PaneFactory(folder: folder)

    let root = folder.deletingLastPathComponent()

    outside = root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    for name in ["a.png", "b.png", "c.png"] {
      try ImageFixtures.write(ImageFixtures.png(width: 64, height: 32), named: name, in: folder)
    }

    try ImageFixtures.write(ImageFixtures.png(width: 40, height: 40), named: "o.png", in: outside)
    try Data("not an image".utf8).write(to: folder.appendingPathComponent("notes.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("link.png").path,
      withDestinationPath: outside.appendingPathComponent("o.png").path)

    scope = try ReadScope(directories: [folder.path])

    plain = root.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)

    for name in ["a.png", "b.png", "c.png"] {
      try ImageFixtures.write(ImageFixtures.png(width: 64, height: 32), named: name, in: plain)
    }

    wide = try ReadScope(directories: [root.path])
    dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  // MARK: Support

  private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

  private func send(
    _ name: String, _ arguments: [String: JSONValue] = [:], to applet: ImageTab,
    scope given: ReadScope?? = nil, version: AppletSchemaVersion = AppletSchemaVersion(0, 0),
    grant: @escaping @MainActor () -> UInt64? = { nil }, tab: AppletTabID? = nil,
    caller: AppletCaller? = nil
  ) -> Call {
    let call = Call()
    let granted = given ?? scope
    let submission = AppletCommandSubmission(
      appletType: ImageViewerDescription.typeID, schemaVersion: version, name: name,
      arguments: .object(arguments))
    var opened: [String: Result<OpenedPath, ScopedOpenError>] = [:]

    for (argument, path) in dispatcher.pathArguments(of: submission, for: applet.applet) {
      opened[argument] =
        granted.map { scopedOpen(path, in: $0) } ?? .failure(.unavailable)
    }

    dispatcher.submit(
      submission, to: applet.applet, authority: { nil },
      reads: CommandReads(
        opened: opened, access: { ReadAccess(scope: granted) }, grant: grant),
      caller: {
        caller.map {
          CommandCaller(
            identity: $0, kind: .script, inputFolder: nil,
            budget: ProgramBudgetSource(key: "k", name: "k", window: nil, pane: nil))
        } ?? .none
      },
      tab: tab ?? applet.publishedTabs.selected, reply: { call.result = $0 })

    let bodies = turns
    turns = []

    for body in bodies { body() }

    return call
  }

  private func settled(_ call: Call) async {
    await call.answered()
  }

  /// Sends a command with an effect and waits on its handle.
  private func run(
    _ name: String, _ arguments: [String: JSONValue] = [:], to applet: ImageTab,
    scope given: ReadScope?? = nil
  ) async throws -> [String: JSONValue] {
    let started = send(name, arguments, to: applet, scope: given)

    guard case .success? = started.result, let handle = started.handle else {
      XCTFail("\(name) was refused: \(String(describing: started.result))")
      return [:]
    }

    let waited = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet,
      scope: given)

    await settled(waited)

    return waited.fields
  }

  private func pane(scanPace: ScanPace = ScanPace()) -> (ImageTab, RecordingHost) {
    panes.make(scanPace: scanPace)
  }

  private func listed(_ applet: ImageTab) async {
    let complete = await Harness.eventually { applet.listing.isComplete }

    XCTAssertTrue(complete)
  }

  // MARK: Show

  /// Catches a show that never reaches the pane, or a wait that answers with something other than
  /// what is on screen. A file in the scope shows, and its siblings are listed beside it.
  func testShowingAFileInTheScopeAnswersWithItsPathIndexAndCount() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(path("b.png"))], to: applet)
    await listed(applet)

    let again = try await run("show", ["path": .string(path("b.png"))], to: applet)

    XCTAssertEqual(again["state"], .string("shown"))
    XCTAssertEqual(again["path"], .string(path("b.png")))
    XCTAssertEqual(again["outside-scope"], .bool(false))
    XCTAssertEqual(applet.committedName, "b.png")
  }

  /// Catches a folder show that lands on the wrong image, or that mislabels the listing. The folder
  /// shows its first image, and the count names the listed images once the scan ends.
  func testShowingAFolderShowsItsFirstImageAndReportsTheListing() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(folder.path)], to: applet)
    await listed(applet)

    let next = try await run("first", to: applet)

    XCTAssertEqual(next["path"], .string(path("a.png")))
    XCTAssertEqual(next["index"], .number(0))
    XCTAssertEqual(next["count"], .number(4), "three images and a link, and no text file")
    XCTAssertEqual(next["partial"], .bool(false))
  }

  /// Catches a path that was not checked against the scope, or a refusal that tells causes apart. A
  /// file outside, a missing one, a link out, and a relative path in the scope all fail before
  /// any effect, and the first three read alike.
  func testAPathOutsideTheScopeOrRelativeIsRefusedAndChangesNothing() {
    let (applet, _) = pane()
    var refusals: [AppletCommandError] = []

    for named in [
      outside.appendingPathComponent("o.png").path, outside.appendingPathComponent("no.png").path,
      path("link.png"), "/etc/hosts",
    ] {
      let call = send("show", ["path": .string(named)], to: applet)

      guard case .failure(let error)? = call.result else {
        return XCTFail("\(named) was not refused")
      }

      refusals.append(error)
    }

    XCTAssertEqual(Set(refusals.map(\.message)).count, 1, "\(refusals)")
    XCTAssertEqual(refusals.first, ControlDispatcher.unreadable)

    let relative = send("show", ["path": .string("a.png")], to: applet)

    guard case .failure(let error)? = relative.result else { return XCTFail("a relative path ran") }

    XCTAssertEqual(error.code, .badArgument)
    XCTAssertEqual(applet.phase, .empty)
    XCTAssertEqual(applet.remote.table.entries.count, 0)
  }

  /// Catches a file in the scope that is not an image reading as the one outside-scope error, or
  /// opening. Inside the scope it keeps its own cause.
  func testAFileInTheScopeThatIsNotAnImageFailsWithItsOwnCode() async throws {
    let (applet, _) = pane()
    let reply = try await run("show", ["path": .string(path("notes.txt"))], to: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("not-an-image"))
  }

  /// Catches a folder with no image, shown to a controller, reading as a success.
  func testAFolderWithNoImageFailsWithItsOwnCode() async throws {
    let empty = outside.appendingPathComponent("empty", isDirectory: true)

    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    let (applet, _) = pane()
    let wide = try ReadScope(directories: [outside.path])
    let reply = try await run("show", ["path": .string(empty.path)], to: applet, scope: wide)

    XCTAssertEqual(reply["code"], .string("no-images"))
  }

  /// Catches the entry point forking. A user's open replaces what a controller showed, the
  /// controller's step works on that source in its scope, and a controller's show replaces the
  /// user's source. Both reach one load.
  func testAUsersOpenAndAControllersShowShareOneLoadPath() async throws {
    let (applet, _) = pane()

    try applet.replaceSource(
      with: folder.appendingPathComponent("a.png"), startDirectory: folder.path)

    let opened = await Harness.eventually { applet.committedName == "a.png" }
    XCTAssertTrue(opened)
    await listed(applet)

    let stepped = try await run("next", to: applet)

    XCTAssertEqual(stepped["path"], .string(path("b.png")))

    let shown = send("show", ["path": .string(path("c.png"))], to: applet)
    let handle = try XCTUnwrap(shown.handle)

    try applet.replaceSource(
      with: folder.appendingPathComponent("a.png"), startDirectory: folder.path)

    let waited = send("wait", ["handle": .string("h\(handle)")], to: applet)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("superseded"), "a new load replaces the wait")
  }

  /// Catches a pane a controller filled that stores more than a path. The description names the real
  /// path of what was shown, like any pane, and restores with no grant.
  func testAPaneAControllerFilledDescribesTheRealPathOnly() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(folder.path)], to: applet)

    let record = try ImageViewerDescription.decode(applet.describe())

    XCTAssertEqual(record.path, folder.path)
    XCTAssertEqual(record.kind, .folder)
  }

  // MARK: Stepping

  /// Catches stepping that cannot reach every image, or that errors at an end. Next and previous
  /// move through the order, first and last jump, and a step past either end answers with the image
  /// on screen.
  func testSteppingMovesThroughTheFolderAndAnswersWithTheCurrentImageAtEachEnd() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(plain.path)], to: applet, scope: wide)
    await listed(applet)

    func image(_ name: String) -> JSONValue { .string(plain.appendingPathComponent(name).path) }

    var reply = try await run("next", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("b.png"))

    reply = try await run("previous", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("a.png"))

    reply = try await run("previous", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("a.png"), "the first image stays")
    XCTAssertEqual(reply["index"], .number(0))

    reply = try await run("last", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("c.png"))
    XCTAssertEqual(reply["index"], .number(2))

    reply = try await run("next", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("c.png"), "the last image stays")
    XCTAssertEqual(reply["state"], .string("shown"))

    reply = try await run("first", to: applet, scope: wide)
    XCTAssertEqual(reply["path"], image("a.png"))
    XCTAssertEqual(reply["count"], .number(3))
  }

  /// Catches a count that claims to be final while the folder still lists. The scan is held after
  /// its first batch, the reply says partial, and the flag clears once the scan ends.
  func testTheCountIsPartialWhileTheFolderIsStillListing() async throws {
    let gate = ScanHold()
    let (applet, _) = pane(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          if batch == 1 { gate.hold() }
        }))

    let held = try await run("show", ["path": .string(plain.path)], to: applet, scope: wide)

    XCTAssertEqual(held["partial"], .bool(true), "\(held)")

    gate.release()
    await listed(applet)

    let later = try await run("first", to: applet, scope: wide)

    XCTAssertEqual(later["partial"], .bool(false))
    XCTAssertEqual(later["count"], .number(3))
  }

  // MARK: Scope

  /// Catches a step that tells a controller what a folder it may not read holds. The user opened a
  /// folder outside the controller's scope, so every stepping command is refused with the scope
  /// error, and a handle another controller made reads as outside the scope with no path, index, or
  /// count.
  func testAUserOpenedSourceOutsideTheScopeRefusesSteppingAndHidesWhatItShows() async throws {
    let other = outside.appendingPathComponent("more", isDirectory: true)

    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try ImageFixtures.write(ImageFixtures.png(), named: "x.png", in: other)
    try ImageFixtures.write(ImageFixtures.png(), named: "y.png", in: other)

    let (applet, _) = pane()
    let mine = send("show", ["path": .string(path("a.png"))], to: applet)
    let handle = try XCTUnwrap(mine.handle)

    try applet.replaceSource(with: other, startDirectory: other.path)

    let shown = await Harness.eventually { applet.committedName == "x.png" }
    XCTAssertTrue(shown)
    await listed(applet)

    for step in ["next", "previous", "first", "last"] {
      let call = send(step, to: applet)

      XCTAssertEqual(call.result, .failure(ControlDispatcher.unreadable), step)
    }

    let outsiderOnly = try ReadScope(directories: [outside.path])
    let wide = send("wait", ["handle": .string("h\(handle)")], to: applet, scope: outsiderOnly)

    await settled(wide)

    XCTAssertEqual(wide.fields["state"], .string("superseded"))

    let user = send("zoom", ["to": .string("fit")], to: applet)
    let zoomed = try XCTUnwrap(user.handle)
    let waited = send(
      "wait", ["handle": .string("h\(zoomed)"), "timeout-ms": .number(20_000)], to: applet)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("done"), "zoom stays a pane command")
    XCTAssertNil(waited.fields["path"])
  }

  /// Catches the outside-scope reply carrying anything but the fact. A controller shows an image in
  /// its scope, and a second controller whose scope holds none of it waits on that handle.
  func testAHandleReadByACallerOutsideItsScopeCarriesNoPathIndexOrCount() async throws {
    let (applet, _) = pane()
    let started = send("show", ["path": .string(path("a.png"))], to: applet)
    let handle = try XCTUnwrap(started.handle)
    let elsewhere = try ReadScope(directories: [outside.path])
    let waited = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet,
      scope: elsewhere)

    await settled(waited)

    XCTAssertEqual(
      waited.fields, ["state": .string("shown"), "outside-scope": .bool(true)])
  }

  /// Catches a symlink in an in-scope folder that a user opened reaching a controller. Stepping to
  /// the link shows its image to the user, and the controller learns only that it is outside the
  /// scope, while the images beside it report their paths.
  func testALinkOutOfTheScopeInAFolderTheUserOpenedWithholdsPathIndexAndCount() async throws {
    let (applet, _) = pane()

    try applet.replaceSource(with: folder, startDirectory: folder.path)

    let shown = await Harness.eventually { applet.committedName == "a.png" }
    XCTAssertTrue(shown)
    await listed(applet)

    let link = try await run("last", to: applet)

    XCTAssertEqual(link, ["state": .string("shown"), "outside-scope": .bool(true)])
    XCTAssertEqual(applet.committedName, "link.png", "the user sees the image")

    let back = try await run("previous", to: applet)

    XCTAssertEqual(back["path"], .string(path("c.png")))
  }

  /// Catches a folder a controller opened handing a symlinked member out of the scope to the
  /// pane. Members open through the scope, so the link is skipped like a deleted file, and nothing
  /// from outside is ever shown or told.
  func testAFolderAControllerOpenedNeverOpensALinkedMemberOutsideItsScope() async throws {
    let (applet, host) = pane()

    _ = try await run("show", ["path": .string(folder.path)], to: applet)
    await listed(applet)

    let reply = try await run("last", to: applet)

    XCTAssertNotEqual(applet.committedName, "link.png")
    XCTAssertEqual(reply["state"], .string("superseded"), "the skipped step shows nothing")
    XCTAssertFalse("\(reply)".contains("outside"), "\(reply)")
    XCTAssertNotEqual(reply["path"], .string(outside.appendingPathComponent("o.png").path))
    XCTAssertTrue(host.sent.contains { $0.text.contains("link.png") }, "the skip was said")
  }

  // MARK: Events

  /// Catches an exec driver learning a path, an index, or a count it holds no scope for. With no
  /// access, every `shown` says only that the image is outside the scope, and each event fits the
  /// schema.
  func testADriversShownEventsCarryOnlyTheOutsideScopeFlag() async throws {
    let (applet, _) = pane()
    let recorder = EventRecorder()

    XCTAssertTrue(applet.events.connect(recorder))

    _ = try await run("show", ["path": .string(folder.path)], to: applet)
    await listed(applet)
    _ = try await run("next", to: applet)

    XCTAssertGreaterThanOrEqual(recorder.events.count, 2)

    let declared = try XCTUnwrap(applet.commandSchema.event(named: "shown"))

    for event in recorder.events {
      XCTAssertEqual(event.name, "shown")
      XCTAssertEqual(
        event.data,
        .object([
          "tab": .string(applet.publishedTabs.selected.replyText), "outside-scope": .bool(true),
        ]))

      guard case .object(let fields) = event.data else { return XCTFail("not an object") }

      XCTAssertNoThrow(try declared.arguments.validate(fields, at: "the event"))
    }
  }

  /// Catches an event built with the wrong access: a driver whose scope holds the image hearing
  /// nothing about it, one whose scope does not hold it hearing more than the flag, and a grant
  /// that ended still telling the path. The access is the one the driver holds when the event is
  /// built, and every payload fits the schema.
  func testAShownEventCarriesTheAccessTheDriverHoldsWhenItIsBuilt() async throws {
    let (applet, _) = pane()
    let recorder = EventRecorder()
    let declared = try XCTUnwrap(applet.commandSchema.event(named: "shown"))

    XCTAssertTrue(applet.events.connect(recorder))
    XCTAssertEqual(applet.events.access, .none)

    recorder.readAccess = ReadAccess(scope: scope)
    XCTAssertEqual(applet.events.access, recorder.readAccess)

    _ = try await run("show", ["path": .string(path("b.png"))], to: applet)
    await listed(applet)

    let counted = await Harness.eventually {
      recorder.events.last?.data.objectFields["partial"] == .bool(false)
    }

    XCTAssertTrue(counted, "the listing's last count never reached the driver")

    let held = try XCTUnwrap(recorder.events.last)

    guard case .object(let fields) = held.data else { return XCTFail("not an object") }

    XCTAssertEqual(fields["outside-scope"], .bool(false))
    XCTAssertEqual(fields["path"], .string(path("b.png")))
    XCTAssertEqual(fields["index"], .number(1))
    XCTAssertEqual(fields["count"], .number(4))
    XCTAssertNoThrow(try declared.arguments.validate(fields, at: "the event"))

    recorder.readAccess = ReadAccess(scope: try ReadScope(directories: [outside.path]))

    _ = try await run("next", to: applet)

    XCTAssertEqual(
      recorder.events.last?.data,
      .object([
        "tab": .string(applet.publishedTabs.selected.replyText), "outside-scope": .bool(true),
      ]))

    recorder.readAccess = .none

    _ = try await run("next", to: applet)

    XCTAssertEqual(
      recorder.events.last?.data,
      .object([
        "tab": .string(applet.publishedTabs.selected.replyText), "outside-scope": .bool(true),
      ]))
    XCTAssertEqual(applet.events.access, .none)

    applet.events.disconnect(recorder)

    XCTAssertEqual(applet.events.access, .none, "an outlet with no sink tells nothing")
  }

  /// Catches a wait that answers after the grant it was built under ended, in the applet that holds
  /// the longest waits, and a file show that still commits after its grant ended. The show, sent
  /// under the grant, stays pending on a slow decode, the wait joins it, and the grant ends. The
  /// wait fails as the grant ended, the show stops with its handle failed while the helper still
  /// decodes, and the pane keeps showing its image.
  ///
  /// Cost: the show must still be decoding when the grant ends, which a real helper spinning on
  /// the file gives.
  func testAWaitBuiltUnderAGrantFailsWhenTheGrantEnds() async throws {
    try ImageFixtures.fault("spin").write(to: folder.appendingPathComponent("slow.png"))

    let (applet, _) = panes.make(settings: Harness.settings(timeBound: .seconds(30)))
    let token = GrantToken(3)

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let started = send(
      "show", ["path": .string(path("slow.png"))], to: applet, grant: { token.value })
    let handle = try XCTUnwrap(started.handle)
    let waiting = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet,
      grant: { token.value })

    XCTAssertNil(waiting.result, "the wait answered before the image decoded")
    XCTAssertEqual(dispatcher.pendingCount, 1)

    dispatcher.revalidatePending()

    XCTAssertNil(waiting.result, "a grant that stands failed the wait")

    let decoding = await Harness.eventually { applet.aside?.isWaitingOnHelper == true }

    XCTAssertTrue(decoding, "the show never reached the helper")

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertEqual(waiting.result, .failure(ControlDispatcher.grantEnded))
    XCTAssertEqual(dispatcher.pendingCount, 0)
    XCTAssertNil(applet.aside, "the show still waits on the helper after the grant ended")

    let now = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet)

    XCTAssertEqual(now.fields, ["state": .string("failed"), "code": .string("unreadable")])
    XCTAssertEqual(applet.shot?.name, "a.png")
  }

  /// Catches a driver's folder show that keeps loading after the driver's read grant ended, and
  /// then commits a folder the driver may no longer read. The pane shows an image, the driver shows
  /// the plain folder under its grant, and the folder's scan is held before its first batch. A
  /// revalidation while the grant stands changes nothing. Once the grant ends, a revalidation stops
  /// the load at once, while the scan is still held: the handle reads failed with no path, the pane
  /// keeps its image, and the user is told why. A later show still lands.
  ///
  /// This cannot show that the held scan thread stops reading. It shows that nothing it finds can
  /// reach the pane.
  func testEndingTheGrantStopsADriversFolderShowThatIsStillLoading() async throws {
    let armed = OSAllocatedUnfairLock(initialState: false)
    let arrived = OSAllocatedUnfairLock(initialState: false)
    let release = DispatchSemaphore(value: 0)
    let (applet, host) = pane(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          guard batch == 0, armed.withLock({ $0 }) else { return }

          armed.withLock { $0 = false }
          arrived.withLock { $0 = true }
          release.wait()
        }))

    defer { release.signal() }

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)
    await listed(applet)

    armed.withLock { $0 = true }

    let token = GrantToken(5)
    let started = send(
      "show", ["path": .string(plain.path)], to: applet, scope: wide, grant: { token.value })
    let handle = try XCTUnwrap(started.handle)
    let reached = await Harness.eventually { arrived.withLock { $0 } }

    XCTAssertTrue(reached, "the folder's scan never started")

    dispatcher.revalidatePending()

    XCTAssertNotNil(applet.aside, "a grant that stands stopped the load")

    token.value = nil
    dispatcher.revalidatePending()

    let now = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
      scope: wide)

    XCTAssertEqual(now.fields, ["state": .string("failed"), "code": .string("unreadable")])
    XCTAssertNil(applet.aside, "the load still runs after the grant ended")
    XCTAssertEqual(applet.committedName, "a.png")
    XCTAssertEqual(applet.record.path, path("a.png"))

    await expectEventually("the user was not told why the folder did not open") {
      host.sent.contains { $0.text.contains("read grant ended") }
    }

    release.signal()

    let later = try await run("show", ["path": .string(path("c.png"))], to: applet)

    XCTAssertEqual(later["path"], .string(path("c.png")))
    XCTAssertEqual(applet.record.path, path("c.png"))
  }

  /// A folder whose only image makes the helper spin, so its decode never ends while a test runs.
  /// It is the only one, since a fresh folder shows the first image in the order the disk gives.
  private func spinningFolder() throws -> URL {
    let spinning = folder.deletingLastPathComponent().appendingPathComponent("spinning")

    try FileManager.default.createDirectory(at: spinning, withIntermediateDirectories: true)
    try ImageFixtures.fault("spin").write(to: spinning.appendingPathComponent("a.png"))

    return spinning
  }

  /// Catches a driver's open of a folder that sits on "Opening…" for good, with its handle never
  /// answered, when the driver's read grant ends before the folder lists an image. The new tab's
  /// scan is held before its first batch, so the tab has no image and loads none. The grant ends:
  /// the tab says why, the open's handle fails with no path, and the user is told.
  func testEndingTheGrantBeforeAnOpenedFolderListsAnImageFailsTheOpen() async throws {
    let armed = OSAllocatedUnfairLock(initialState: false)
    let arrived = OSAllocatedUnfairLock(initialState: false)
    let release = DispatchSemaphore(value: 0)
    let (applet, host) = pane(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          guard batch == 0, armed.withLock({ $0 }) else { return }

          armed.withLock { $0 = false }
          arrived.withLock { $0 = true }
          release.wait()
        }))

    defer { release.signal() }

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)
    await listed(applet)

    armed.withLock { $0 = true }

    let token = GrantToken(9)
    let opened = send(
      "open", ["path": .string(plain.path)], to: applet, scope: wide, grant: { token.value },
      caller: AppletCaller(grant: "9"))
    let handle = try XCTUnwrap(opened.handle)
    let tab = applet.applet.selected

    XCTAssertFalse(tab === applet, "the open made no tab")

    let reached = await Harness.eventually { arrived.withLock { $0 } }

    XCTAssertTrue(reached, "the opened folder's scan never started")
    XCTAssertEqual(tab.phase, .opening)
    XCTAssertNil(tab.loadingName)

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertEqual(
      tab.phase,
      .problem(
        PaneMessage(
          text: ImageTab.drivenGrantEndedText, offersOpen: true, offersRetry: false)))
    XCTAssertNil(tab.scanTask, "the listing still runs after the grant ended")
    XCTAssertFalse(
      tab.segmentsForState().contains { $0.text == "Folder not fully listed" },
      "a folder that listed nothing has nothing to step through")

    let now = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
      scope: wide, tab: tab.id)

    XCTAssertEqual(now.fields, ["state": .string("failed"), "code": .string("unreadable")])
    XCTAssertTrue(host.sent.contains { $0.text.contains("read grant ended") })
    XCTAssertEqual(applet.committedName, "a.png", "the first tab lost its image")
  }

  /// A pane where a driver showed the plain folder under `token`, with the folder's scan held on
  /// `gate` before its third batch. Two images are listed and the first is on screen. A prefetch's
  /// open waits on `opens`, so a step to the second image is still loading when the test ends the
  /// grant, whether it rides the prefetch or opens the file itself.
  private func driverShowedPartlyListedFolder(
    token: GrantToken, gate: ScanHold, opens: OpenGate
  ) async throws -> (ImageTab, RecordingHost) {
    let (applet, host) = pane(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          if batch == 2 { gate.hold() }
        }))

    applet.prefetchOpener = { folder, name in
      await opens.wait()

      return await SourceLoader.openImage(in: folder, named: name)
    }

    let started = send(
      "show", ["path": .string(plain.path)], to: applet, scope: wide, grant: { token.value })
    let waited = send(
      "wait",
      ["handle": .string("h\(try XCTUnwrap(started.handle))"), "timeout-ms": .number(20_000)],
      to: applet, scope: wide)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("shown"), "\(waited.fields)")
    XCTAssertEqual(waited.fields["partial"], .bool(true), "\(waited.fields)")

    let two = await Harness.eventually { applet.listing.count >= 2 }

    XCTAssertTrue(two, "the folder never listed a second image")
    XCTAssertNotNil(applet.scanTask)
    XCTAssertNotNil(applet.drivenLoad)

    return (applet, host)
  }

  /// Catches a driver's folder show that, once committed, keeps listing the folder after the
  /// driver's read grant ended, and a listing it stopped that never ends. The show settles on its
  /// first image while the scan is held with two images listed. The grant ends: the scan stops,
  /// the listing ends with what it has, the pane keeps its image, and the user is told once. The
  /// count is final, a sort the user picks applies, and a segment says the folder is not fully
  /// listed until a Reload lists it.
  ///
  /// This cannot show that the held scan thread stops reading. It shows that the tab has left that
  /// scan, so nothing it lists reaches the tab.
  func testEndingTheGrantStopsTheListingOfAFolderADriverShowed() async throws {
    // Newest last, so the newest-first order reverses the name order of any two images.
    for (name, time) in [("a.png", 100.0), ("b.png", 200.0), ("c.png", 300.0)] {
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: time)],
        ofItemAtPath: plain.appendingPathComponent(name).path)
    }

    let gate = ScanHold()
    let opens = OpenGate()

    defer {
      gate.release()

      Task { await opens.release() }
    }

    let token = GrantToken(4)
    let (applet, host) = try await driverShowedPartlyListedFolder(
      token: token, gate: gate, opens: opens)
    let shown = try XCTUnwrap(applet.committedName)

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNil(applet.scanTask, "the listing still runs after the grant ended")
    XCTAssertNil(applet.drivenLoad)
    XCTAssertEqual(applet.phase, .showing)
    XCTAssertEqual(applet.committedName, shown)
    XCTAssertEqual(host.sent.filter { $0.text.contains("was not listed to the end") }.count, 1)
    XCTAssertTrue(applet.listing.isComplete, "a stopped listing waits for a scan that is gone")

    let names = applet.listing.images.map(\.name)
    let texts = applet.segmentsForState().compactMap(\.text)

    XCTAssertEqual(names, names.sorted())
    XCTAssertTrue(texts.contains("Folder not fully listed"), "\(texts)")
    XCTAssertTrue(
      texts.contains { $0.hasSuffix("of \(names.count)") }, "the count is not final: \(texts)")

    applet.setSort(.dateModified)

    await expectEventually("the sort the user picked never applied") {
      applet.listing.images.map(\.name) == names.reversed()
    }

    gate.release()
    applet.reloadFolder()

    await expectEventually("a Reload never listed the folder") { applet.listing.count == 3 }

    XCTAssertFalse(applet.segmentsForState().contains { $0.text == "Folder not fully listed" })
  }

  /// Catches the end of a driver's grant stopping a step the user took after the driver's folder
  /// showed, while the folder still lists. The grant's end replaced the image on screen with its
  /// message, and failed the step. Now only the driver's listing stops: the image stays, and the
  /// user's step shows its image.
  func testEndingTheGrantLeavesAUsersStepInAFolderADriverShowed() async throws {
    let gate = ScanHold()
    let opens = OpenGate()

    defer {
      gate.release()

      Task { await opens.release() }
    }

    let token = GrantToken(10)
    let (applet, _) = try await driverShowedPartlyListedFolder(
      token: token, gate: gate, opens: opens)
    let first = try XCTUnwrap(applet.committedName)
    let second = applet.listing.images[1].name

    XCTAssertTrue(applet.handle(key: .right))
    XCTAssertEqual(applet.loadingName, second, "the step is not loading")

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNil(applet.scanTask, "the driver's listing still runs after the grant ended")
    XCTAssertEqual(applet.phase, .showing, "the grant's end replaced the image on screen")
    XCTAssertEqual(applet.shot?.name, first)
    XCTAssertEqual(applet.loadingName, second, "the grant's end stopped the user's step")

    await opens.release()

    await expectEventually("the user's step never showed its image") {
      applet.committedName == second && applet.phase == .showing
    }
  }

  /// Catches the end of a driver's grant failing a controller's step taken after the driver's
  /// folder showed, while the folder still lists. The controller's access did not end, so its
  /// step goes on, and its handle settles on the image it asked for.
  func testEndingTheGrantLeavesAControllersStepInAFolderADriverShowed() async throws {
    let gate = ScanHold()
    let opens = OpenGate()

    defer {
      gate.release()

      Task { await opens.release() }
    }

    let token = GrantToken(11)
    let (applet, _) = try await driverShowedPartlyListedFolder(
      token: token, gate: gate, opens: opens)
    let first = try XCTUnwrap(applet.committedName)
    let second = applet.listing.images[1].name
    let step = send("next", to: applet, scope: wide)
    let handle = try XCTUnwrap(step.handle)

    XCTAssertEqual(applet.loadingName, second, "the step is not loading")

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNil(applet.scanTask, "the driver's listing still runs after the grant ended")
    XCTAssertEqual(applet.phase, .showing, "the grant's end replaced the image on screen")
    XCTAssertEqual(applet.shot?.name, first)

    await opens.release()

    let waited = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet,
      scope: wide)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("shown"), "\(waited.fields)")
    XCTAssertEqual(waited.fields["path"], .string(plain.appendingPathComponent(second).path))
  }

  /// Catches the end of a driver's grant cancelling a Reload the user started after the driver's
  /// folder showed, while the driver's listing still ran. The Reload replaced that listing, so it
  /// is the user's, and it runs to its end.
  func testEndingTheGrantLeavesAUsersReloadOfAFolderADriverShowed() async throws {
    let gate = ScanHold()
    let opens = OpenGate()

    defer {
      gate.release()

      Task { await opens.release() }
    }

    let token = GrantToken(12)
    let (applet, host) = try await driverShowedPartlyListedFolder(
      token: token, gate: gate, opens: opens)

    applet.reloadFolder()

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNotNil(applet.scanTask, "the grant's end stopped the user's Reload")
    XCTAssertFalse(host.sent.contains { $0.text.contains("was not listed to the end") })

    gate.release()

    await expectEventually("the user's Reload never ended") {
      applet.listing.isComplete && applet.listing.count == 3
    }

    XCTAssertTrue(host.sent.contains { $0.text == "Reloaded. 3 images." })
  }

  /// Catches a display open's failure that the pane swallows because a driver's grant once ended
  /// while an image decoded. The tab keeps the source it dropped then. The connection delivers a
  /// failed open with no request only for the source the tab shows, so such a failure is the shown
  /// source's, and the pane shows it.
  ///
  /// The real sequence needs a reopen whose open fails after the user stepped to an image the cache
  /// held, which no fixture forces. So the answer is handed to the tab as the connection delivers
  /// it, and this pins the fix rather than reproducing the sequence.
  func testAFailedOpenOfTheShownSourceShowsAfterADriversGrantDroppedAnother() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    applet.droppedSource = .max
    applet.client.onEvent?(.failed(nil, .unreadable, "The image could not be read."))

    XCTAssertEqual(
      applet.phase,
      .problem(
        PaneMessage(text: "The image could not be read.", offersOpen: true, offersRetry: false)))
  }

  /// Catches a driver's folder show whose first image still decodes, and then shows, after the
  /// driver's read grant ended. The folder's first image makes the helper spin. The grant ends:
  /// the image does not load, the pane says why, and the handle fails with no path.
  func testEndingTheGrantStopsTheFirstImageOfAFolderADriverShowed() async throws {
    let spinning = try spinningFolder()
    let (applet, host) = panes.make(settings: Harness.settings(timeBound: .seconds(30)))
    let token = GrantToken(6)
    let started = send(
      "show", ["path": .string(spinning.path)], to: applet, scope: wide, grant: { token.value })
    let handle = try XCTUnwrap(started.handle)
    let decoding = await Harness.eventually {
      applet.loadingName == "a.png" && applet.aside == nil && applet.drivenLoad != nil
    }

    XCTAssertTrue(decoding, "the folder's first image never started to decode")

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNil(applet.loadingName, "the first image still loads after the grant ended")
    XCTAssertEqual(
      applet.phase,
      .problem(
        PaneMessage(
          text: ImageTab.drivenGrantEndedText, offersOpen: true, offersRetry: false)))

    let now = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
      scope: wide)

    XCTAssertEqual(now.fields, ["state": .string("failed"), "code": .string("unreadable")])
    XCTAssertTrue(host.sent.contains { $0.text.contains("read grant ended") })
  }

  /// Catches a driver's open whose new tab keeps loading after the driver's read grant ended. The
  /// folder's first image makes the helper spin. The grant ends: the tab's image does not load,
  /// the tab says why, and the open's handle fails with no path.
  func testEndingTheGrantStopsTheLoadOfADriversOpen() async throws {
    let spinning = try spinningFolder()
    let (applet, _) = panes.make(settings: Harness.settings(timeBound: .seconds(30)))
    let pane = applet.applet

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let token = GrantToken(8)
    let opened = send(
      "open", ["path": .string(spinning.path)], to: applet, scope: wide, grant: { token.value },
      caller: AppletCaller(grant: "9"))
    let handle = try XCTUnwrap(opened.handle)
    let tab = pane.selected

    XCTAssertFalse(tab === applet, "the open made no tab")

    let decoding = await Harness.eventually { tab.loadingName == "a.png" }

    XCTAssertTrue(decoding, "the opened folder's first image never started to decode")

    token.value = nil
    dispatcher.revalidatePending()

    XCTAssertNil(tab.loadingName, "the open still loads after the grant ended")
    XCTAssertEqual(
      tab.phase,
      .problem(
        PaneMessage(
          text: ImageTab.drivenGrantEndedText, offersOpen: true, offersRetry: false)))

    let now = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
      scope: wide, tab: tab.id)

    XCTAssertEqual(now.fields, ["state": .string("failed"), "code": .string("unreadable")])
    XCTAssertEqual(applet.committedName, "a.png", "the first tab lost its image")
  }

  /// Catches a driver flooded with identical events. Its payload never carries the count, so a
  /// listing that grows batch by batch sends nothing after the image's own event, and the next
  /// image sends one more.
  func testADriverGetsOneShownPerImageWhileTheCountGrows() async throws {
    let gate = ScanHold()
    let (applet, _) = pane(
      scanPace: ScanPace(
        batchSize: 1,
        beforeBatch: { batch in
          if batch == 1 { gate.hold() }
        }))
    let recorder = EventRecorder()

    applet.events.connect(recorder)

    _ = try await run("show", ["path": .string(plain.path)], to: applet, scope: wide)

    let before = recorder.events.count

    XCTAssertEqual(before, 1)

    gate.release()
    await listed(applet)

    XCTAssertEqual(recorder.events.count, before, "the count grew and the payload did not")

    _ = try await run("next", to: applet, scope: wide)

    XCTAssertEqual(recorder.events.count, before + 1)
  }

  /// Catches a driver that attaches mid-session hearing nothing until the image changes. The outlet
  /// tells the pane a sink arrived, and the pane sends the image on screen once.
  func testADriverThatAttachesLaterGetsTheImageOnScreen() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(plain.path)], to: applet, scope: wide)

    XCTAssertNil(applet.lastEmitted, "with no driver and no waiting command nothing is built")

    let recorder = EventRecorder()

    applet.events.connect(recorder)
    XCTAssertTrue(recorder.events.isEmpty)

    applet.events.sinkAttached(recorder)

    XCTAssertEqual(recorder.events.count, 1)
    XCTAssertEqual(
      recorder.events.first?.data,
      .object([
        "tab": .string(applet.publishedTabs.selected.replyText), "outside-scope": .bool(true),
      ]))
  }

  // MARK: Zoom

  /// Shows a 1200 by 800 image. Its fit-size backdrop is 600 by 400.
  ///
  /// The fixture folder holds three small neighbors, and the pane prefetches them in the
  /// background, so the budget a test sees depends on how many have landed. `alone` puts the image
  /// in a folder of its own, for a test that counts the budget's bytes.
  private func large(_ applet: ImageTab, alone: Bool = false) async throws {
    var home: URL = folder

    if alone {
      home = folder.appendingPathComponent("alone", isDirectory: true)
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    let url = try ImageFixtures.write(
      ImageFixtures.png(width: 1200, height: 800), named: "big.png", in: home)

    applet.content.backingScaleSource = { 2 }
    _ = try await run("show", ["path": .string(url.path)], to: applet)
  }

  /// Catches a zoom command that does nothing, or a reply that settles before the pane shows
  /// detail. Zoom takes a multiple of actual size or fit, and its reply names what the pane holds.
  func testZoomSetsAScaleThenFitAndEachReplyNamesTheResult() async throws {
    let (applet, _) = pane()

    try await large(applet)

    let zoomed = try await run("zoom", ["scale": .number(1)], to: applet)

    XCTAssertEqual(zoomed["state"], .string("done"))
    XCTAssertEqual(zoomed["fit"], .bool(false))
    XCTAssertEqual(zoomed["scale"]?.doubleValue ?? 0, 1, accuracy: 0.001)
    XCTAssertGreaterThan(applet.tiles.entries.count, 0, "the reply came with detail")

    let fit = try await run("zoom", ["to": .string("fit")], to: applet)

    XCTAssertEqual(fit["fit"], .bool(true))

    let actual = try await run("zoom", ["to": .string("actual")], to: applet)

    XCTAssertEqual(actual["fit"], .bool(false))
  }

  /// Catches a zoom argument that is accepted when it makes no sense. No argument, both, a scale
  /// past the ceiling, and a zoom with no image are all refused with nothing changed.
  func testZoomRefusesBadArgumentsAndAPaneWithNoImage() async throws {
    let (applet, _) = pane()

    XCTAssertEqual(
      send("zoom", ["to": .string("fit")], to: applet).result,
      .failure(AppletCommandError(.refused, "the pane shows no image to zoom")))

    try await large(applet)

    for arguments: [String: JSONValue] in [
      [:], ["to": .string("fit"), "scale": .number(2)], ["scale": .number(500)],
      ["to": .string("fill")],
    ] {
      guard case .failure(let error)? = send("zoom", arguments, to: applet).result else {
        return XCTFail("\(arguments) ran")
      }

      XCTAssertEqual(error.code, .badArgument, "\(arguments)")
    }

    XCTAssertTrue(applet.content.viewport?.isFit == true)
  }

  /// Catches a refused zoom that never reaches the caller. The decode is past the helper's cap, so
  /// the handle fails with the zoom limit and the pane goes back to fit.
  func testAZoomThePaneRefusesFailsTheHandleWithTheZoomLimit() async throws {
    let (applet, _) = panes.make(settings: Harness.settings(maxImageBytes: 2 << 20))

    applet.content.backingScaleSource = { 2 }

    let url = try ImageFixtures.write(
      ImageFixtures.png(width: 1500, height: 1000), named: "wide.png", in: folder)

    _ = try await run("show", ["path": .string(url.path)], to: applet)

    let reply = try await run("zoom", ["scale": .number(1)], to: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("zoom-limit"))
    XCTAssertTrue(applet.content.viewport?.isFit == true)
  }

  /// Catches a zoom reply, or a refusal, that tells a caller the size of an image it may not see. At
  /// fit the scale follows from the image's size, and the ceiling follows from its resolution. A
  /// caller outside the scope gets the zoom with `done` alone, and no refusal for any scale.
  func testZoomTellsACallerOutsideTheScopeNothingAboutTheImage() async throws {
    let (applet, _) = pane()

    try await large(applet)

    let elsewhere = try ReadScope(directories: [outside.path])
    for scope in [elsewhere, nil] as [ReadScope?] {
      let given: ReadScope?? = .some(scope)

      for arguments: [String: JSONValue] in [
        ["to": .string("fit")], ["scale": .number(500)], ["scale": .number(1)],
      ] {
        let reply = try await run("zoom", arguments, to: applet, scope: given)

        XCTAssertEqual(reply, ["state": .string("done")], "\(arguments)")
      }
    }

    let inside = try await run("zoom", ["to": .string("fit")], to: applet, scope: wide)

    XCTAssertEqual(inside["fit"], .bool(true), "a caller that may see the image still does")
  }

  /// Catches a zoom that tells a caller outside the scope whether the user's file decodes. A pane
  /// whose file is a problem answers such a caller as a pane with an image does, with a handle that
  /// ends `done`. A caller that may see the file is still refused. A pane with no file of the user's
  /// has nothing to hide, so it is refused for every caller.
  func testZoomAnswersACallerOutsideTheScopeTheSameWithOrWithoutAnImage() async throws {
    let (applet, _) = pane()
    let elsewhere = try ReadScope(directories: [plain.path])
    let refusal = AppletCommandError(.refused, "the pane shows no image to zoom")

    XCTAssertEqual(
      send("zoom", ["to": .string("fit")], to: applet, scope: .some(elsewhere)).result,
      .failure(refusal), "no file of the user's")

    let bad = outside.appendingPathComponent("bad.png")

    try Data("not a picture".utf8).write(to: bad)
    try applet.replaceSource(with: bad, startDirectory: outside.path)

    let failed = await Harness.eventually {
      if case .problem = applet.phase { return true }

      return false
    }
    XCTAssertTrue(failed)

    for scope in [elsewhere, nil] as [ReadScope?] {
      let reply = try await run("zoom", ["scale": .number(2)], to: applet, scope: .some(scope))

      XCTAssertEqual(reply, ["state": .string("done")], "a pane showing a problem")
    }

    XCTAssertEqual(
      send("zoom", ["to": .string("fit")], to: applet, scope: .some(wide)).result,
      .failure(refusal))
  }

  /// Asks for a zoom and then waits on its handle for no time at all. It returns what a `wait` that
  /// gives the pane no time to answer reads.
  private func answerAtOnce(
    _ arguments: [String: JSONValue], on applet: ImageTab, scope given: ReadScope?
  ) throws -> [String: JSONValue] {
    let started = send("zoom", arguments, to: applet, scope: .some(given))
    let handle = try XCTUnwrap(started.handle, "\(String(describing: started.result))")

    return waitNow(handle, on: applet, scope: given)
  }

  private func waitNow(_ handle: Int, on applet: ImageTab, scope given: ReadScope?)
    -> [String: JSONValue]
  {
    send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
      scope: .some(given)
    ).fields
  }

  /// Catches a zoom handle whose state tells a caller outside the scope what the image is. The
  /// handle of such a caller ends `done` before the call returns, so a wait that gives no time reads
  /// the same while tiles are still coming. The helper refuses the second pane's zoom after the
  /// call returned. The handle still reads `done`, the pane goes back to fit, and nothing crashes.
  func testAZoomHandleOfACallerOutsideTheScopeEndsDoneBeforeTheHelperAnswers() async throws {
    let elsewhere: ReadScope? = try ReadScope(directories: [plain.path])
    let (decoded, _) = pane()

    try await large(decoded)

    let first = try answerAtOnce(["scale": .number(1)], on: decoded, scope: elsewhere)

    XCTAssertEqual(first, ["state": .string("done")], "while the tiles are still coming")

    let tiled = await Harness.eventually { !decoded.tiles.entries.isEmpty }
    XCTAssertTrue(tiled, "the zoom still reached the pane")

    let (limited, host) = panes.make(settings: Harness.settings(maxImageBytes: 2 << 20))
    let url = try ImageFixtures.write(
      ImageFixtures.png(width: 1500, height: 1000), named: "wide.png", in: folder)

    limited.content.backingScaleSource = { 2 }
    _ = try await run("show", ["path": .string(url.path)], to: limited)

    let started = send("zoom", ["scale": .number(1)], to: limited, scope: .some(elsewhere))
    let handle = try XCTUnwrap(started.handle)

    XCTAssertEqual(waitNow(handle, on: limited, scope: elsewhere), ["state": .string("done")])

    let refused = await Harness.eventually {
      host.sent.contains { $0.level == .warning && $0.text.contains("zoom limit was reached") }
    }
    XCTAssertTrue(refused, "the helper's refusal arrived after the handle ended")
    XCTAssertEqual(waitNow(handle, on: limited, scope: elsewhere), ["state": .string("done")])
    XCTAssertTrue(limited.content.viewport?.isFit == true, "the pane went back to fit")
  }

  // MARK: Zoom off screen

  /// Starts a wait on `handle` that holds until the handle ends, and returns its reply.
  private func waitLong(_ handle: Int, on applet: ImageTab) async -> [String: JSONValue] {
    let waited = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet)

    await settled(waited)

    return waited.fields
  }

  /// Catches a zoom on a pane off screen whose wait hangs until the pane comes back. The pane asks
  /// the helper for one tile and draws nothing. The handle stays pending until that tile arrives,
  /// then ends `done`, and the pane lets the tile go. Coming back on screen brings the detail back.
  func testAZoomOnAStillOffScreenEndsOnceItsOneTileArrives() async throws {
    let (applet, _) = pane()

    try await large(applet)

    let backdrop = try XCTUnwrap(applet.shot).bytes

    applet.leaveScreen()

    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)

    XCTAssertEqual(waitNow(handle, on: applet, scope: scope), ["state": .string("pending")])
    XCTAssertEqual(applet.client.tileRegionsOutstanding.count, 1, "one tile is asked for")

    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("done"))
    XCTAssertEqual(reply["fit"], .bool(false))
    XCTAssertEqual(applet.content.tileCount, 0, "a pane off screen draws no tile")
    XCTAssertTrue(applet.tiles.entries.isEmpty, "the tile went once the zoom ended")
    XCTAssertEqual(applet.bitmapBudget.held(by: applet.lease), backdrop)

    applet.returnToScreen()

    let back = await Harness.eventually { applet.content.tileCount > 0 }
    XCTAssertTrue(back, "coming back shows the zoom's detail")
  }

  /// Catches a zoom already running when the pane leaves the screen that never ends. Its first tile is still
  /// on the way, and the handle ends `done` once it arrives off screen.
  func testAZoomStillWaitingForItsTileWhenThePaneLeavesTheScreenEnds() async throws {
    let (applet, _) = pane()

    try await large(applet)

    let backdrop = try XCTUnwrap(applet.shot).bytes
    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)

    XCTAssertFalse(applet.client.tileRegionsOutstanding.isEmpty, "the first tile is on the way")

    applet.leaveScreen()

    XCTAssertEqual(waitNow(handle, on: applet, scope: scope), ["state": .string("pending")])

    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("done"))
    XCTAssertEqual(applet.content.tileCount, 0)
    XCTAssertTrue(applet.tiles.entries.isEmpty)
    XCTAssertEqual(applet.bitmapBudget.held(by: applet.lease), backdrop)
  }

  /// Catches a zoom on an animation off screen whose wait hangs, or that throws away the frames the
  /// pane holds. The pane keeps its frames and asks for the frame on screen at the zoom's level.
  /// The handle ends `done` once it arrives, and the pane goes back to its backdrop. Coming back plays
  /// the zoomed frames.
  func testAZoomOnAnAnimationOffScreenEndsOnceOneFrameArrivesAtItsLevel() async throws {
    let (applet, _) = pane()
    let gif = try ImageFixtures.write(
      ImageFixtures.animatedGIF(
        colors: [ImageFixtures.red, ImageFixtures.green, ImageFixtures.blue, ImageFixtures.white],
        delays: [0.06, 0.06, 0.06, 0.06], size: 1200),
      named: "loop.gif", in: folder)

    applet.content.backingScaleSource = { 2 }
    _ = try await run("show", ["path": .string(gif.path)], to: applet)

    let playing = await Harness.eventually { applet.isAnimating && applet.frames.count >= 2 }
    XCTAssertTrue(playing)

    let backdrop = try XCTUnwrap(applet.shot).bytes

    applet.leaveScreen()

    let drained = await Harness.eventually { applet.client.outstandingFrames.isEmpty }
    XCTAssertTrue(drained)

    let held = applet.frames.mapValues(\.bytes)
    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)

    XCTAssertEqual(applet.frames.mapValues(\.bytes), held, "the held frames stay")
    XCTAssertEqual(waitNow(handle, on: applet, scope: scope), ["state": .string("pending")])
    XCTAssertEqual(
      applet.client.outstandingFrames.map(\.maxPixel), [1200], "one frame at the zoom's level")

    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("done"))
    XCTAssertNil(applet.zoomLevel)
    XCTAssertTrue(applet.frames.values.allSatisfy { $0.zoomLevel == nil && $0.bytes == 0 })
    XCTAssertEqual(applet.bitmapBudget.held(by: applet.lease), backdrop)

    applet.returnToScreen()

    let sharp = await Harness.eventually {
      applet.isAnimating && applet.zoomLevel == 1200
        && applet.frames.values.contains { $0.zoomLevel == 1200 }
    }
    XCTAssertTrue(sharp, "coming back plays the zoomed frames")
  }

  /// Catches a zoom on a pane off screen that ends `done` for a decode the helper refuses, or never
  /// ends. The tile is past the helper's cap, so the handle fails with the zoom limit.
  func testAZoomTheHelperRefusesOnAPaneOffScreenFailsWithTheZoomLimit() async throws {
    let (applet, _) = panes.make(settings: Harness.settings(maxImageBytes: 2 << 20))

    applet.content.backingScaleSource = { 2 }

    let url = try ImageFixtures.write(
      ImageFixtures.png(width: 1500, height: 1000), named: "wide.png", in: folder)

    _ = try await run("show", ["path": .string(url.path)], to: applet)

    applet.leaveScreen()

    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)
    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("zoom-limit"))
    XCTAssertTrue(applet.content.viewport?.isFit == true)
  }

  /// Catches a zoom wait that hangs when the bitmap budget refuses every tile the zoom needs. The
  /// budget holds the backdrop and nothing more, so each tile is denied. The handle fails with the
  /// zoom limit and the pane goes back to fit. It cannot prove a refusal by the helper, which has
  /// its own test.
  func testAZoomWhoseEveryTileTheBudgetRefusesFailsWithTheZoomLimit() async throws {
    let backdrop = 600 * 400 * 4
    let (applet, _) = panes.make(bitmapBudget: ImageBitmapBudget(limit: 1, floor: backdrop))

    try await large(applet, alone: true)

    XCTAssertEqual(
      applet.bitmapBudget.held(by: applet.lease), backdrop, "the budget holds the backdrop only")

    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)
    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("zoom-limit"))
    XCTAssertTrue(applet.content.viewport?.isFit == true)
    XCTAssertTrue(applet.tiles.entries.isEmpty)
  }

  /// Catches a partial refusal that fails a zoom which worked. The budget takes some tiles and
  /// refuses the rest, so the handle ends `done` and the pane keeps the zoom.
  ///
  /// The pane asks for tiles one at a time, and the handle ends once it shows detail. The refusals
  /// come after that, so the test waits for one before it checks that the zoom held.
  func testAZoomWhoseSomeTilesTheBudgetRefusesStillEndsDone() async throws {
    let (applet, _) = panes.make(bitmapBudget: ImageBitmapBudget(limit: 1, floor: 1200 * 800 * 4))

    try await large(applet, alone: true)

    let started = send("zoom", ["scale": .number(1)], to: applet)
    let handle = try XCTUnwrap(started.handle)
    let reply = await waitLong(handle, on: applet)

    XCTAssertEqual(reply["state"], .string("done"))
    XCTAssertEqual(reply["fit"], .bool(false))

    let refused = await Harness.eventually { !applet.tileDenied.isEmpty }

    XCTAssertTrue(refused, "the budget refused no tile")
    XCTAssertFalse(applet.tiles.entries.isEmpty, "the refusal dropped the tiles the pane kept")
    XCTAssertTrue(applet.content.viewport?.isFit == false, "the refusal undid the zoom")
  }

  /// Catches a zoom that tells a caller whether a linked image outside its scope decodes. The user
  /// opened a folder in the controller's scope whose one member links to a file outside it. The
  /// pane shows that file, fails on it, or has not opened it yet. A zoom answers `done` in all
  /// three, as a wait that gives no time reads it too.
  func testZoomAnswersTheSameWhetherALinkedImageOutsideTheScopeDecodesFailsOrIsNotOpenYet()
    async throws
  {
    let root = folder.deletingLastPathComponent()
    let garbage = outside.appendingPathComponent("garbage.png")

    try Data("not a picture".utf8).write(to: garbage)

    var answers: [String: [String: JSONValue]] = [:]

    for (state, target) in [
      ("decodes", outside.appendingPathComponent("o.png")), ("fails", garbage),
      ("not open yet", outside.appendingPathComponent("o.png")),
    ] {
      let linked = root.appendingPathComponent(
        "linked-\(state.replacingOccurrences(of: " ", with: "-"))")

      try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        atPath: linked.appendingPathComponent("x.png").path, withDestinationPath: target.path)

      let (applet, _) = pane()
      let given: ReadScope? = try ReadScope(directories: [linked.path])

      try applet.replaceSource(with: linked, startDirectory: linked.path)

      if state != "not open yet" {
        let shown = await Harness.eventually { applet.committedName == "x.png" }
        XCTAssertTrue(shown, state)
      }

      answers[state] = try answerAtOnce(["scale": .number(1)], on: applet, scope: given)
    }

    for (state, answer) in answers {
      XCTAssertEqual(answer, ["state": .string("done")], state)
    }
  }

  /// Catches a failure code that says what is wrong with a file outside the scope. The user opened
  /// a folder in the controller's scope, and one member links to a file outside it that cannot
  /// decode. The controller steps onto it and is told `unreadable`, as for any path outside.
  func testAFailureOnALinkedImageOutsideTheScopeReadsAsUnreadable() async throws {
    try Data("not a picture".utf8).write(to: outside.appendingPathComponent("bad.png"))
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("zlink.png").path,
      withDestinationPath: outside.appendingPathComponent("bad.png").path)

    let (applet, _) = pane()

    try applet.replaceSource(with: folder, startDirectory: folder.path)

    let shown = await Harness.eventually { applet.committedName == "a.png" }
    XCTAssertTrue(shown)
    await listed(applet)

    let reply = try await run("last", to: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("unreadable"))
  }

  // MARK: Loading aside

  private var damagedPNG: Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("not really a png".utf8)
  }

  /// The state a wait on `handle` reports now, without holding for it.
  private func state(of handle: Int, in applet: ImageTab) async -> [String: JSONValue] {
    let call = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet)

    await settled(call)

    return call.fields
  }

  /// Catches a show of a file that fails its decode taking the image the pane shows. The old image
  /// and its saved path stay, and the handle ends failed in today's reply shape.
  func testAFailedShowKeepsTheOldImageAndItsWaitReportsFailed() async throws {
    try damagedPNG.write(to: folder.appendingPathComponent("damaged.png"))

    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let reply = try await run("show", ["path": .string(path("damaged.png"))], to: applet)

    XCTAssertEqual(reply["state"], .string("failed"), "\(reply)")
    XCTAssertNotNil(reply["code"])
    XCTAssertEqual(applet.phase, .showing)
    XCTAssertEqual(applet.shot?.name, "a.png")
    XCTAssertEqual(try ImageViewerDescription.decode(applet.describe()).path, path("a.png"))
  }

  /// Catches a pending step on the old folder failed by a show that did not load. The failed show
  /// fails only its own handle. A step still waiting for an image of the old folder keeps waiting,
  /// and the old image stays on screen.
  func testAFailedShowFailsOnlyItsOwnHandleNotAPendingStepOnTheOldFolder() async throws {
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(folder.path)], to: applet)
    await listed(applet)

    let step = try XCTUnwrap(applet.remote.begin(.step, wanted: "zzz.png"))

    applet.loadingName = "zzz.png"

    let failed = send("show", ["path": .string(path("notes.txt"))], to: applet)
    let handle = try XCTUnwrap(failed.handle)

    let own = await Harness.eventually {
      applet.remote.table.entry(handle)?.outcome != nil
    }

    XCTAssertTrue(own)

    let reply = await state(of: handle, in: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertNil(applet.remote.table.entry(step)?.outcome, "the step on the old folder ended")
    XCTAssertEqual(applet.phase, .showing)
  }

  /// Catches a show handle that settles as shown with the image that was on screen before the show.
  /// The handle waits while the new file decodes, and ends failed once it does not.
  ///
  /// Cost: the handle must stay pending while a real helper decodes, which takes the 1.5 s bound.
  func testAPendingShowHandleNeverSettlesShownWithTheOldImage() async throws {
    try ImageFixtures.fault("spin").write(to: folder.appendingPathComponent("slow.png"))

    let (applet, _) = panes.make(settings: Harness.settings(timeBound: .milliseconds(1500)))

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let started = send("show", ["path": .string(path("slow.png"))], to: applet)
    let handle = try XCTUnwrap(started.handle)

    for _ in 0..<5 {
      let reply = await state(of: handle, in: applet)

      XCTAssertEqual(reply["state"], .string("pending"), "\(reply)")

      try await Task.sleep(for: .milliseconds(50))
    }

    let ended = await Harness.eventually { applet.remote.table.entry(handle)?.outcome != nil }

    XCTAssertTrue(ended)
    let final = await state(of: handle, in: applet)

    XCTAssertEqual(final["state"], .string("failed"))
    XCTAssertEqual(applet.shot?.name, "a.png", "\(applet.phase)")
  }

  /// Catches a second show that leaves the first handle running. The second takes the aside load
  /// of the first, and the first handle reads superseded at once.
  ///
  /// Cost: the first show must really be decoding when the second arrives. Close ends the helper.
  func testASecondShowSettlesTheFirstHandleAsSupersededAtOnce() async throws {
    try ImageFixtures.fault("spin").write(to: folder.appendingPathComponent("slow.png"))

    let (applet, _) = panes.make(settings: Harness.settings(timeBound: .seconds(30)))

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let first = try XCTUnwrap(send("show", ["path": .string(path("slow.png"))], to: applet).handle)
    let second = try XCTUnwrap(send("show", ["path": .string(path("b.png"))], to: applet).handle)

    let earlier = await state(of: first, in: applet)

    XCTAssertEqual(earlier["state"], .string("superseded"))

    let reply = try await runWait(second, on: applet)

    XCTAssertEqual(reply["state"], .string("shown"))
    XCTAssertEqual(reply["path"], .string(path("b.png")))
  }

  private func runWait(_ handle: Int, on applet: ImageTab) async throws -> [String:
    JSONValue]
  {
    let call = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet)

    await settled(call)

    return call.fields
  }

  /// Catches a sent file that fails and still ends a program's wait as superseded. The program's
  /// image stays on screen, so its pending wait stays pending.
  func testAFailedSendNeverSupersedesAProgramsPendingWait() async throws {
    let bad = try ImageFixtures.write(damagedPNG, named: "bad.png", in: folder)
    let (applet, _) = pane()

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let step = try XCTUnwrap(applet.remote.begin(.step, wanted: "zzz.png"))

    applet.loadingName = "zzz.png"

    _ = await (try applet.replaceSource(withSent: bad, startDirectory: folder.path)).result

    XCTAssertNil(applet.remote.table.entry(step)?.outcome, "the failed send ended a program's wait")
    XCTAssertEqual(applet.shot?.name, "a.png")
  }

  /// Catches a failed show redacted against the image on screen instead of the file that failed.
  /// The user's image outside the caller's scope is on screen. The caller's own file in its scope
  /// fails, and the caller is told why, as it would be for an empty pane.
  func testAFailedShowIsRedactedAgainstTheCallersScopeForTheFileThatFailed() async throws {
    let (applet, _) = pane()
    let elsewhere = outside.appendingPathComponent("o.png")

    try applet.replaceSource(with: elsewhere, startDirectory: outside.path)

    let shown = await Harness.eventually { applet.phase == .showing }

    XCTAssertTrue(shown)

    let reply = try await run("show", ["path": .string(path("notes.txt"))], to: applet)

    XCTAssertEqual(reply["state"], .string("failed"))
    XCTAssertEqual(reply["code"], .string("not-an-image"))
    XCTAssertEqual(applet.shot?.name, "o.png")
  }

  // MARK: Handles

  /// Catches a handle that is a number, where every applet's handle is a string that a caller
  /// keeps and passes back. A number is refused before the command runs, and is never read as the
  /// handle it resembles. A string that is no handle, or a handle written another way, is not
  /// found.
  func testAHandleIsAStringAndANumberIsRefused() async throws {
    let (applet, _) = pane()
    let shown = send("show", ["path": .string(path("a.png"))], to: applet)

    XCTAssertEqual(shown.fields["handle"], .string("h1"))

    let waited = send(
      "wait", ["handle": .string("h1"), "timeout-ms": .number(20_000)], to: applet)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("shown"))

    guard case .failure(let refusal)? = send("wait", ["handle": .number(1)], to: applet).result
    else { return XCTFail("a number was taken as a handle") }

    XCTAssertEqual(refusal.code, .badArgument)

    for text in ["h77", "one", "h01", "1", ""] {
      XCTAssertEqual(
        send("wait", ["handle": .string(text)], to: applet).result,
        .failure(AppletCommandError(.notFound, "there is no result under that handle")), text)
    }
  }

  /// Catches a pane that fills with running handles, and a wait that never answers. A newer show
  /// replaces the older one while it still runs, an unknown handle is not found, and a wait that
  /// runs out reads as pending.
  func testANewerShowSupersedesTheOlderAndAnUnfinishedWaitReadsPending() async throws {
    let (applet, _) = pane()
    let first = send("show", ["path": .string(path("a.png"))], to: applet)
    let second = send("show", ["path": .string(path("b.png"))], to: applet)
    let old = try XCTUnwrap(first.handle)
    let new = try XCTUnwrap(second.handle)

    XCTAssertNotEqual(old, new)

    let waited = send("wait", ["handle": .string("h\(old)")], to: applet)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("superseded"))

    XCTAssertEqual(
      send("wait", ["handle": .string("h99")], to: applet).result,
      .failure(AppletCommandError(.notFound, "there is no result under that handle")))

    let held = send("wait", ["handle": .string("h\(new)"), "timeout-ms": .number(0)], to: applet)

    XCTAssertTrue(
      held.fields["state"] == .string("pending") || held.fields["state"] == .string("shown"))
  }

  /// Catches a different major, or a minor the viewer lacks, running before it is refused, and a
  /// schema that moved off 0.0. The driver's show and stepping landed in place at 0.0, and the
  /// schema retired no command, so nothing an older driver sends changes meaning. This pins what
  /// is built.
  func testACommandWrittenForAnotherVersionIsRefusedBeforeAnyEffect() {
    let (applet, _) = pane()

    XCTAssertEqual(ImageViewerApplet.remoteSchema.version, AppletSchemaVersion(0, 0))
    XCTAssertTrue(ImageViewerApplet.remoteSchema.retired.isEmpty)

    for version in [
      AppletSchemaVersion(1, 0), AppletSchemaVersion(0, 1), AppletSchemaVersion(2, 0),
    ] {
      guard
        case .failure(let error)? = send(
          "show", ["path": .string(path("a.png"))], to: applet, version: version
        ).result
      else { return XCTFail("\(version) ran") }

      XCTAssertEqual(error.code, .unsupportedVersion)
    }

    XCTAssertEqual(applet.phase, .empty)
  }

  // MARK: Tabs

  /// Catches an open that replaces the image a pane shows, or one that leaves the opener without
  /// the new tab. A program's open adds a tab beside the shown image, selects it, owns it, and names
  /// it in the reply. The first tab keeps its image.
  func testAProgramsOpenAddsATabBesideTheImageAndOwnsIt() async throws {
    let (applet, _) = pane()
    let pane = applet.applet

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let first = pane.publishedTabs.selected
    let opened = send(
      "open", ["path": .string(path("b.png"))], to: applet, caller: AppletCaller(grant: "7"))

    guard case .success? = opened.result else {
      return XCTFail("open was refused: \(String(describing: opened.result))")
    }

    XCTAssertEqual(pane.tabCount, 2)
    XCTAssertNotEqual(pane.publishedTabs.selected, first, "the new tab was not selected")
    XCTAssertEqual(pane.tabOwner(of: pane.publishedTabs.selected), AppletCaller(grant: "7"))
    XCTAssertNil(pane.tabOwner(of: first))
    XCTAssertEqual(opened.fields["tab"], .string(pane.publishedTabs.selected.replyText))
    XCTAssertEqual(pane.tabByID[first]?.committedName, "a.png", "the first tab lost its image")

    let waited = send(
      "wait",
      ["handle": .string("h\(try XCTUnwrap(opened.handle))"), "timeout-ms": .number(20_000)],
      to: applet)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("shown"))
    XCTAssertEqual(pane.selected.committedName, "b.png")
  }

  /// Catches an open that takes the place of a tab a program's show is still filling. The tab has
  /// no source until the show reaches the helper, so it looked empty, and the open replaced it and
  /// ended the show. The show's tab stays, and the open adds a tab beside it.
  func testAnOpenNeverReplacesATabAShowIsStillFilling() async throws {
    let (applet, _) = pane()
    let pane = applet.applet
    let showing = send("show", ["path": .string(path("a.png"))], to: applet)
    let first = pane.publishedTabs.selected

    guard case .success? = showing.result else {
      return XCTFail("show was refused: \(String(describing: showing.result))")
    }

    let opened = send(
      "open", ["path": .string(path("b.png"))], to: applet, caller: AppletCaller(grant: "7"))

    guard case .success? = opened.result else {
      return XCTFail("open was refused: \(String(describing: opened.result))")
    }

    XCTAssertEqual(pane.tabCount, 2)
    XCTAssertNotNil(pane.tabByID[first], "the open took the show's tab")

    let waited = send(
      "wait",
      ["handle": .string("h\(try XCTUnwrap(showing.handle))"), "timeout-ms": .number(20_000)],
      to: applet, tab: first)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("shown"))
    XCTAssertEqual(pane.tabByID[first]?.committedName, "a.png")
  }

  /// Catches a handle read through another tab. A handle belongs to the tab it was made for, so a
  /// wait that names another tab with it is told there is no such result, in both directions, and
  /// two tabs never hand out the same number.
  func testAHandleBelongsToItsTabAndNumbersAreNeverShared() async throws {
    let (applet, _) = pane()
    let pane = applet.applet
    let started = send("show", ["path": .string(path("a.png"))], to: applet)
    let firstHandle = try XCTUnwrap(started.handle)
    let firstTab = pane.publishedTabs.selected
    let shown = send(
      "wait", ["handle": .string("h\(firstHandle)"), "timeout-ms": .number(20_000)], to: applet,
      tab: firstTab)

    await settled(shown)

    XCTAssertEqual(shown.fields["state"], .string("shown"))
    XCTAssertEqual(applet.committedName, "a.png", "an empty-looking tab would give its place away")

    _ = send("open", ["path": .string(path("b.png"))], to: applet, caller: AppletCaller(grant: "7"))

    let secondTab = pane.publishedTabs.selected
    let second = send("show", ["path": .string(path("c.png"))], to: applet)
    let secondHandle = try XCTUnwrap(second.handle)

    XCTAssertNotEqual(firstHandle, secondHandle, "two tabs handed out the same number")

    for (handle, named) in [(firstHandle, secondTab), (secondHandle, firstTab)] {
      let call = send(
        "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(0)], to: applet,
        tab: named)

      XCTAssertEqual(
        call.result,
        .failure(AppletCommandError(.notFound, "there is no result under that handle")))
    }
  }

  // MARK: Failed opens and hidden tabs

  /// Catches an open that fails and leaves an empty tab behind, one more for each failure. The tab
  /// the open made holds its file's name and shows why it failed, and the handle ends failed.
  func testTwoFailedOpensLeaveNoEmptyTabAndEachFailureShowsInItsTab() async throws {
    let (applet, _) = pane()
    let pane = applet.applet

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    for _ in 0..<2 {
      let opened = send(
        "open", ["path": .string(path("notes.txt"))], to: applet, caller: AppletCaller(grant: "7"))

      guard case .success? = opened.result else {
        return XCTFail("open was refused: \(String(describing: opened.result))")
      }

      let id = pane.publishedTabs.selected
      let tab = try XCTUnwrap(pane.tabByID[id])

      await tab.untilQuiet()

      guard case .problem = tab.phase else { return XCTFail("the tab shows \(tab.phase)") }

      let waited = send(
        "wait",
        ["handle": .string("h\(try XCTUnwrap(opened.handle))"), "timeout-ms": .number(20_000)],
        to: applet, tab: id)

      await settled(waited)

      XCTAssertEqual(waited.fields["state"], .string("failed"))
    }

    XCTAssertEqual(pane.tabCount, 3)

    for tab in pane.tabs {
      XCTAssertNotNil(tab.record.path)
      XCTAssertFalse(tab.holdsNothing, "an empty tab stayed")
    }

    XCTAssertEqual(pane.tabs[0].committedName, "a.png")
  }

  /// Catches a program's zoom into a tab that never had a size, which waits for a layout that does
  /// not come. A tab that loaded hidden answers a zoom, and the selection stays where it was.
  func testAProgramsZoomIntoATabThatNeverShowedAnswersAndSelectsNothing() async throws {
    let (applet, _) = pane()
    let pane = applet.applet

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let first = pane.publishedTabs.selected
    let url = try ImageFixtures.write(
      ImageFixtures.png(width: 1200, height: 800), named: "big.png", in: folder)
    let id = pane.addTab(opening: url, startDirectory: folder.path, for: nil)

    pane.select(try XCTUnwrap(pane.tabByID[first]))

    let big = try XCTUnwrap(pane.tabByID[id])

    await big.untilQuiet()

    XCTAssertTrue(big.isOffScreen)

    let started = send("zoom", ["scale": .number(1)], to: applet, tab: id)
    let handle = try XCTUnwrap(started.handle)
    let waited = send(
      "wait", ["handle": .string("h\(handle)"), "timeout-ms": .number(20_000)], to: applet,
      tab: id)

    await settled(waited)

    XCTAssertEqual(waited.fields["state"], .string("done"))
    XCTAssertEqual(pane.publishedTabs.selected, first)
  }

  /// Catches a program's show that cancels the file a user chose and is still waiting for its start
  /// directory. A tab pane adds a tab for each choice, so the show touches no add.
  func testAShowLeavesAUsersWaitingAddAlone() async throws {
    let (applet, _) = pane()
    let pane = applet.applet

    _ = try await run("show", ["path": .string(path("a.png"))], to: applet)

    let gate = OpenGate()
    let home = folder.path

    pane.sourceAdds.startDirectory = { _ in
      await gate.wait()

      return .directory(home)
    }

    let adding = pane.addTab(chosen: URL(fileURLWithPath: path("b.png")))

    _ = try await run("show", ["path": .string(path("c.png"))], to: applet)

    await gate.release()
    await adding.value

    XCTAssertEqual(pane.tabCount, 2, "the user's add was dropped")
    XCTAssertTrue(pane.tabs.contains { $0.record.path == path("b.png") })
  }
}
