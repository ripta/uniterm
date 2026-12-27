import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import DataViewerApplet
@testable import ImageViewerApplet
@testable import MapViewerApplet
@testable import TextViewerApplet
@testable import WindowKit

extension FakeApplet: SourceReplacing {
  func replaceSource(with file: URL, startDirectory: String) throws {
    if let replaceFailure { throw replaceFailure }

    replacedSources.append((file, startDirectory))
  }

  /// A fixture applet loads aside the way a viewer does. Its load records the replace at once, and
  /// throws the scripted failure when it settles.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
    if let beginsAside, let load = beginsAside(file, startDirectory) { return load }

    let failure = replaceFailure

    if failure == nil { replacedSources.append((file, startDirectory)) }

    return Task { if let failure { throw failure } }
  }

  func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad {
    if let replaceFailure { throw replaceFailure }

    return warningOnFailure(
      of: beginAsideLoad(of: file, startDirectory: startDirectory), for: file)
  }

  /// The fake holds several tabs and shows one source, so a send into any tab it holds fills it.
  func replaceSource(withSent file: URL, startDirectory: String, intoTab tab: AppletTabID) throws
    -> AsideLoad
  {
    guard publishedTabs.contains(tab) else { throw UnknownTabError() }

    return try replaceSource(withSent: file, startDirectory: startDirectory)
  }

  var shownSourceName: String? { shownName }

  // The tests hand `SourceOpening.open` a scripted picker of their own, and a window test reads the
  // requests the pane's own Open made.
  var openPicker: OpenPicker {
    { [weak self] request, _ in
      self?.pickerRequests.append(request)
      return self?.pickerAnswer ?? []
    }
  }
}

/// A fixture applet that adds a tab for each opened file, as the data viewer does.
@MainActor
final class AddingFakeApplet: FakeApplet, TabAdding {
  let sourceAdds = SourceAdds()
  private(set) var added: [URL] = []

  @discardableResult
  func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    let file = source.url
    added.append(file)

    return publishedTabs.selected
  }

  func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
    addTab(opening: source, startDirectory: startDirectory, for: nil)
  }
}

private struct Unreadable: LocalizedError {
  var errorDescription: String? { "it is not readable" }
}

/// The pane-local Open that a viewer's command set declares, proven on a fixture applet. The fixture
/// isolates the contract from any one viewer, so each test scripts the load and the picker itself.
@MainActor
final class SourceOpeningTests: XCTestCase {
  private func scripted(_ answer: [URL], saw: @escaping (OpenPanelRequest) -> Void = { _ in })
    -> OpenPicker
  {
    { request, _ in
      saw(request)
      return answer
    }
  }

  /// Catches a pane-local Open that opens a key of its own, which would shadow Cmd-O, or one that
  /// the terminal could pick up. The command asks for no key and lives in the File menu.
  func testTheCommandAsksForNoKeyAndNeedsASourceTakingApplet() throws {
    let command = AppletCommand.openSource()

    XCTAssertNil(command.key)
    XCTAssertEqual(command.name, "open")
    XCTAssertEqual(command.title, "Open in This Pane\u{2026}")
    XCTAssertTrue(command.listedInPalette)

    XCTAssertTrue(command.isAvailable(FakeApplet()))
    XCTAssertFalse(command.isAvailable(LauncherApplet(directory: nil)))
  }

  /// Catches a command that registers with a key or a different ID than the applet's namespace.
  func testTheRegistryNamespacesItByTheAppletType() {
    let registry = CommandRegistry()
    registry.register(
      AppletCommandSet(typeID: "fake", menuTitle: "Fake", commands: [.openSource()]))

    let command = registry.command("fake.open")
    XCTAssertNotNil(command)
    XCTAssertNil(command?.key)
    XCTAssertEqual(command?.menu?.home, .file)
  }

  /// Catches a pane-local Open that shares its File menu title with uniterm's Open, which routes by
  /// type. An App Shortcuts remap matches by title, so two items with one title cannot be told
  /// apart.
  func testThePaneLocalOpenReadsApartFromEveryFileMenuItem() {
    let registry = CommandRegistry()
    registry.register(
      AppletCommandSet(typeID: "fake", menuTitle: "Fake", commands: [.openSource()]))

    let titles = registry.commands.filter { $0.menu?.home == .file }.map {
      $0.menu?.title ?? $0.title
    }

    XCTAssertEqual(titles.count, Set(titles).count, "\(titles)")
  }

  /// Catches a source replaced from the wrong place: the file's own folder is the start directory,
  /// and a folder starts in itself. The panel starts in the applet's directory and takes one file.
  func testTheChosenFileReplacesTheSourceAndStartsInItsFolder() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-source-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("a.txt")
    try Data("x".utf8).write(to: file)

    let applet = FakeApplet()
    applet.currentDirectory = folder.path
    applet.directoryResolver = .onThisDisk()

    var requests: [OpenPanelRequest] = []

    await SourceOpening.open(applet, picker: scripted([file], saw: { requests.append($0) }))
    await SourceOpening.open(applet, picker: scripted([folder]))

    XCTAssertEqual(
      requests, [OpenPanelRequest(directory: folder, allowsMultipleSelection: false)])
    XCTAssertEqual(applet.replacedSources.map(\.file), [file, folder])
    XCTAssertEqual(applet.replacedSources.map(\.start), [folder.path, folder.path])
  }

  /// Catches a pane-local Open that replaces the shown file in a viewer that holds tabs. The data,
  /// text, image, and map viewers add a tab beside the file they show. An applet that adopts the
  /// tab add gets it, and a fixture applet that does not gets the replace.
  func testTheChosenFileAddsATabInTheTabbedViewersAndReplacesInOtherApplets() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-open-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let first = folder.appendingPathComponent("a.csv")
    let second = folder.appendingPathComponent("b.csv")
    try Data("x\n1\n".utf8).write(to: first)
    try Data("x\n2\n".utf8).write(to: second)

    let directories = DirectoryResolver.testing()

    let data = DataViewerApplet(
      startDirectory: folder.path, directories: directories, sources: .testing())
    try data.replaceSource(with: first, startDirectory: folder.path)

    let add = await SourceOpening.open(data, picker: scripted([second]))

    await add?.value

    XCTAssertEqual(data.publishedTabs.all.map(\.title), ["a.csv", "b.csv"])

    let pictureOne = folder.appendingPathComponent("a.png")
    let pictureTwo = folder.appendingPathComponent("b.png")
    try Data("not an image".utf8).write(to: pictureOne)
    try Data("not an image".utf8).write(to: pictureTwo)

    let image = ImageViewerApplet(
      startDirectory: folder.path, directories: directories, sources: .testing())

    await SourceOpening.open(image, picker: scripted([pictureOne]))?.value
    await SourceOpening.open(image, picker: scripted([pictureTwo]))?.value

    XCTAssertEqual(
      image.publishedTabs.all.map { image.userFileSource(of: $0.id) },
      [pictureOne.path, pictureTwo.path])

    let noteOne = folder.appendingPathComponent("a.md")
    let noteTwo = folder.appendingPathComponent("b.md")
    try Data("# one".utf8).write(to: noteOne)
    try Data("# two".utf8).write(to: noteTwo)

    let text = TextViewerApplet(
      startDirectory: folder.path, directories: directories, sources: .testing())

    await SourceOpening.open(text, picker: scripted([noteOne]))?.value
    await SourceOpening.open(text, picker: scripted([noteTwo]))?.value

    XCTAssertEqual(text.publishedTabs.all.count, 2)

    let map = MapViewerApplet(
      startDirectory: folder.path, directories: directories, sources: .testing())

    let geo = folder.appendingPathComponent("a.geojson")
    let geoTwo = folder.appendingPathComponent("b.geojson")
    let collection = Data(#"{"type":"FeatureCollection","features":[]}"#.utf8)
    try collection.write(to: geo)
    try collection.write(to: geoTwo)

    await SourceOpening.open(map, picker: scripted([geo]))?.value
    await SourceOpening.open(map, picker: scripted([geoTwo]))?.value

    XCTAssertEqual(map.publishedTabs.all.count, 2, "the map did not add a tab for each open")

    let fixture = FakeApplet()

    await SourceOpening.open(fixture, picker: scripted([second]))

    XCTAssertEqual(fixture.replacedSources.map(\.file), [second])

    let adding = AddingFakeApplet()

    let addTask = await SourceOpening.open(adding, picker: scripted([second]))

    XCTAssertNotNil(addTask)
    await addTask?.value
    XCTAssertEqual(adding.added, [second])
    XCTAssertTrue(adding.replacedSources.isEmpty, "the add also replaced the source")
  }

  /// Catches a cancelled panel that replaces the source.
  func testCancellingReplacesNothing() async {
    let applet = FakeApplet()

    await SourceOpening.open(applet, picker: scripted([]))

    XCTAssertTrue(applet.replacedSources.isEmpty)
  }

  /// Catches a failed replace that is silent, or one that loses the source the pane had. The
  /// applet's check throws, the pane says why, and nothing was replaced.
  func testAFailedReplaceIsReportedOnThePaneAndKeepsTheOldSource() async throws {
    let fixture = try WindowFixture()
    defer { fixture.cleanUp() }

    let applet = try XCTUnwrap(fixture.log.made.first)
    applet.replaceFailure = Unreadable()

    let file = URL(fileURLWithPath: "/tmp/notes.txt")

    await SourceOpening.open(applet, picker: scripted([file]))

    XCTAssertTrue(applet.replacedSources.isEmpty)

    let last = try XCTUnwrap(fixture.controller.statusCenter.history.last)
    XCTAssertEqual(last.level, .warning, "a file that did not open is content not shown")

    let text = last.text
    XCTAssertTrue(text.contains("notes.txt"))
    XCTAssertTrue(text.contains("it is not readable"))
  }

  /// Catches a pane-local Open that starts a linked folder in its target, or classifies a link by
  /// the link and not its target. The start directory keeps the path as named, and a linked file
  /// starts in the link's own folder, as the router does.
  func testASymlinkKeepsItsPathAndTakesItsKindFromTheTarget() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-links-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    let folder = root.appendingPathComponent("real", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }

    let file = folder.appendingPathComponent("a.txt")
    try Data("x".utf8).write(to: file)

    let folderLink = root.appendingPathComponent("folder-link")
    let fileLink = root.appendingPathComponent("file-link.txt")
    try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: folder)
    try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: file)

    let applet = FakeApplet()
    applet.directoryResolver = .onThisDisk()

    await SourceOpening.open(applet, picker: scripted([folderLink]))
    await SourceOpening.open(applet, picker: scripted([fileLink]))

    XCTAssertEqual(applet.replacedSources.map(\.start), [folderLink.path, root.path])
    let start = await SourceStartDirectory.lookup(in: .onThisDisk())(folderLink)
    XCTAssertEqual(start, .directory(folderLink.path))
  }

  // MARK: A dropped file's start folder

  /// Catches a dropped file whose start folder is looked at in the app's own process, a tab opened
  /// on a guess of it, and a drop that is lost without a word.
  func testADroppedFileThatCouldNotBeCheckedOpensNoTabAndSaysWhy() async throws {
    let looks = HeldLooks()
    let host = RecordingHost()
    let applet = AddingFakeApplet()
    applet.host = host
    applet.directoryResolver = looks.resolver()

    let add = applet.addTab(chosen: URL(fileURLWithPath: "/synthetic/drop/a.txt"))
    await looks.waitForAsked(1)
    looks.answer("/synthetic/drop/a.txt", .unchecked("The drive is not answering."))
    await add.value

    XCTAssertEqual(applet.added, [])

    let message = try XCTUnwrap(host.posts.last?.text)
    XCTAssertTrue(message.contains("a.txt"), message)
    XCTAssertTrue(message.contains("The drive is not answering."), message)
  }

  /// Catches a drop that replaces what a pane shows on a guess of its start folder.
  func testAnUncheckedDropKeepsWhatThePaneShows() async throws {
    let looks = HeldLooks()
    let host = RecordingHost()
    let applet = FakeApplet()
    applet.host = host
    applet.directoryResolver = looks.resolver()

    let drop = applet.replaceSource(withDropped: URL(fileURLWithPath: "/synthetic/drop/a.txt"))
    await looks.waitForAsked(1)
    looks.answer("/synthetic/drop/a.txt", .unchecked("The drive is not answering."))
    await drop.value

    XCTAssertTrue(applet.replacedSources.isEmpty)

    let message = try XCTUnwrap(host.posts.last?.text)
    XCTAssertTrue(message.contains("The drive is not answering."), message)
  }

  /// Catches adds that are dropped while their lookups go on.
  func testAPaneThatClosesWithdrawsTheLookupOfADroppedFile() async {
    let looks = HeldLooks()
    let applet = AddingFakeApplet()
    applet.directoryResolver = looks.resolver()

    let add = applet.addTab(chosen: URL(fileURLWithPath: "/synthetic/drop/a.txt"))
    await looks.waitForAsked(1)
    applet.sourceAdds.cancel()

    await looks.waitForWithdrawn(1)
    await add.value

    XCTAssertEqual(applet.added, [])
  }

  // MARK: Aside loads

  /// Catches a chosen swap that replaces the pane's source before the new file has loaded, or one
  /// that swallows the load's failure. The applet's aside load throws, the pane says why, and the
  /// applet is never asked to replace its source.
  func testAChosenSwapAwaitsTheAsideLoadAndWarnsWhenItThrows() async throws {
    let fixture = try WindowFixture()
    defer { fixture.cleanUp() }

    let applet = try XCTUnwrap(fixture.log.made.first)
    let held = HeldAside(URL(fileURLWithPath: "/tmp/notes.txt"))
    let baseline = fixture.controller.statusCenter.history.count
    applet.beginsAside = { _, _ in held.task }

    let swap = applet.replaceSource(withDropped: held.file)

    for _ in 0..<20 { await Task.yield() }

    XCTAssertEqual(
      fixture.controller.statusCenter.history.count, baseline, "nothing is said before it ends")

    held.fail(Unreadable())
    await swap.value

    XCTAssertTrue(applet.replacedSources.isEmpty)

    let last = try XCTUnwrap(fixture.controller.statusCenter.history.last)
    XCTAssertEqual(last.level, .warning)
    XCTAssertTrue(last.text.contains("notes.txt"))
    XCTAssertTrue(last.text.contains("it is not readable"))
  }

  /// Catches a later choice that leaves the earlier aside load running, or one that reports the
  /// earlier file as failed. The earlier load is cancelled and says nothing.
  func testALaterChoiceSupersedesAnAsideLoadInSilence() async throws {
    let fixture = try WindowFixture()
    defer { fixture.cleanUp() }

    let applet = try XCTUnwrap(fixture.log.made.first)
    let first = HeldAside(URL(fileURLWithPath: "/tmp/first.txt"))
    let second = HeldAside(URL(fileURLWithPath: "/tmp/second.txt"))
    let baseline = fixture.controller.statusCenter.history.count
    var begun: [URL] = []

    applet.beginsAside = { file, _ in
      begun.append(file)
      return file == first.file ? first.task : second.task
    }

    let earlier = applet.replaceSource(withDropped: first.file)

    for _ in 0..<50 where begun.isEmpty { await Task.yield() }

    let later = applet.replaceSource(withDropped: second.file)

    await earlier.value

    XCTAssertEqual(first.task?.isCancelled, true, "the superseded load still runs")
    XCTAssertEqual(
      fixture.controller.statusCenter.history.count, baseline, "a superseded choice spoke")

    for _ in 0..<50 where begun.count < 2 { await Task.yield() }

    second.commit()
    await later.value

    XCTAssertEqual(fixture.controller.statusCenter.history.count, baseline)
    XCTAssertTrue(applet.replacedSources.isEmpty)
  }

  /// Catches a chosen swap that swallows the load's failure, or one that posts the warning itself
  /// and so posts it twice for the pane's Open. The swap throws the load's own error and says
  /// nothing. A swap that a later choice supersedes throws a cancellation.
  func testAChosenSwapThrowsTheLoadsFailureAndASupersededOneThrowsACancellation() async throws {
    let fixture = try WindowFixture()
    defer { fixture.cleanUp() }

    let applet = try XCTUnwrap(fixture.log.made.first)
    let first = HeldAside(URL(fileURLWithPath: "/tmp/first.txt"))
    let second = HeldAside(URL(fileURLWithPath: "/tmp/second.txt"))
    let baseline = fixture.controller.statusCenter.history.count

    applet.beginsAside = { file, _ in file == first.file ? first.task : second.task }

    let earlier = Task { @MainActor in try await applet.replaceSource(withChosen: first.file) }

    for _ in 0..<50 { await Task.yield() }

    let later = Task { @MainActor in try await applet.replaceSource(withChosen: second.file) }

    do {
      try await earlier.value
      XCTFail("a superseded choice returned")
    } catch is CancellationError {
    } catch {
      XCTFail("a superseded choice threw \(error)")
    }

    for _ in 0..<50 { await Task.yield() }

    second.fail(Unreadable())

    do {
      try await later.value
      XCTFail("a failed load returned")
    } catch let error as Unreadable {
      XCTAssertEqual(error.errorDescription, "it is not readable")
    }

    XCTAssertEqual(fixture.controller.statusCenter.history.count, baseline, "the swap warned")
  }

  /// Catches a failed load that speaks after a later choice took its place. The load fails, and a
  /// later choice starts before the earlier swap resumes. The earlier choice throws a
  /// cancellation, and says nothing.
  func testAFailureThatLandsAfterALaterChoiceStaysSilent() async throws {
    let fixture = try WindowFixture()
    defer { fixture.cleanUp() }

    let applet = try XCTUnwrap(fixture.log.made.first)
    let first = HeldAside(URL(fileURLWithPath: "/tmp/first.txt"))
    let second = URL(fileURLWithPath: "/tmp/second.txt")

    applet.beginsAside = { file, _ in file == first.file ? first.task : nil }

    let earlier = Task { @MainActor in try await applet.replaceSource(withChosen: first.file) }

    for _ in 0..<50 { await Task.yield() }

    first.fail(Unreadable())

    let later = Task { @MainActor in try await applet.replaceSource(withChosen: second) }

    do {
      try await earlier.value
      XCTFail("a superseded choice returned")
    } catch is CancellationError {
    } catch {
      XCTFail("a superseded choice threw \(error)")
    }

    try await later.value
  }

  /// Catches a cancelled choice that says its file could not be checked, since the withdrawn lookup
  /// answers that way. The caller learns of the cancellation alone, and the pane changes nothing.
  func testACancelledChoiceDuringItsLookupThrowsACancellation() async throws {
    let looks = HeldLooks()
    let applet = FakeApplet()
    applet.directoryResolver = looks.resolver()

    let call = Task { @MainActor in
      try await applet.replaceSource(withChosen: URL(fileURLWithPath: "/synthetic/a.txt"))
    }

    await looks.waitForAsked(1)
    call.cancel()

    do {
      try await call.value
      XCTFail("a cancelled choice returned")
    } catch is CancellationError {
    } catch {
      XCTFail("a cancelled choice threw \(error)")
    }

    XCTAssertTrue(applet.replacedSources.isEmpty)
    XCTAssertNil(applet.sourceSwap.pending)
  }

  // MARK: Start folder

  /// Catches a panel whose start folder is checked on the main thread, or that waits without bound.
  /// The check parks, the wait ends, and the panel opens in the home folder with a status message
  /// that names the folder, cleaned. The late answer starts no second panel.
  func testAFolderThatDoesNotAnswerOpensThePanelInHomeAndSaysSo() async throws {
    let gate = DirectoryGate()
    let host = RecordingHost()
    let applet = FakeApplet()
    applet.host = host
    applet.currentDirectory = "/synthetic/dead\u{1B}[31m"
    applet.directoryResolver = gate.resolver(home: "/synthetic/home")

    var requests: [OpenPanelRequest] = []

    await SourceOpening.open(
      applet, picker: scripted([], saw: { requests.append($0) }), wait: {})

    XCTAssertEqual(requests.map(\.directory.path), ["/synthetic/home"])

    let message = try XCTUnwrap(host.posts.last?.text)
    XCTAssertTrue(message.contains("/synthetic/dead"), message)
    XCTAssertFalse(message.contains("\u{1B}"), "the message kept a control character")

    gate.openAll()

    XCTAssertEqual(requests.count, 1, "a late answer opened a second panel")
    XCTAssertFalse(gate.checkedOnMainThread)
  }

  /// Catches a pane that closed during the check and still gets a panel, or loses its source to a
  /// file chosen for a pane that is gone. No panel opens, and no source is replaced.
  func testAPaneThatClosedDuringTheCheckGetsNoPanelAndLosesNoSource() async throws {
    let gate = DirectoryGate()
    let host = RecordingHost()
    let applet = FakeApplet()
    applet.host = host
    applet.currentDirectory = "/synthetic/slow"
    applet.directoryResolver = gate.resolver()

    var asked = 0
    let file = URL(fileURLWithPath: "/tmp/a.txt")

    let call = Task { @MainActor in
      await SourceOpening.open(
        applet,
        picker: { _, _ in
          asked += 1
          return [file]
        })
    }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)

    applet.host = nil
    gate.openAll()
    _ = await call.value

    XCTAssertEqual(asked, 0, "a panel opened for a pane that closed")
    XCTAssertTrue(applet.replacedSources.isEmpty)
  }

  /// Catches a second Open during the wait that starts a second wait and a second panel. One wait
  /// runs per pane, and the second request starts nothing.
  func testASecondOpenDuringTheWaitStartsNothing() async throws {
    let gate = DirectoryGate()
    let applet = FakeApplet()
    applet.currentDirectory = "/synthetic/slow"
    applet.directoryResolver = gate.resolver()

    var asked = 0

    let picker: OpenPicker = { _, _ in
      asked += 1
      return []
    }

    let first = Task { @MainActor in await SourceOpening.open(applet, picker: picker) }

    let parked = await gate.waitForCheck()
    XCTAssertTrue(parked)
    XCTAssertTrue(SourceOpening.isWaiting(applet))

    await SourceOpening.open(applet, picker: picker)

    XCTAssertEqual(asked, 0, "the second request opened a panel")
    XCTAssertEqual(gate.checkedPaths, ["/synthetic/slow"], "the second request started a check")

    gate.openAll()
    _ = await first.value

    XCTAssertEqual(asked, 1)
    XCTAssertFalse(SourceOpening.isWaiting(applet))
  }
}
