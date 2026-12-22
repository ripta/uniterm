import AppKit
import AppletKit
import AppletTestSupport
import AtomicFile
import DefaultsTestSupport
import DirectoryTestSupport
import GeoData
import Preferences
import XCTest

@testable import MapViewerApplet
@testable import WindowKit

/// Closing a pane or a window, and quitting, while saves are under way: each waits, offers Cancel
/// and Stop Saving, and asks only about what is still unsaved.
@MainActor
final class SaveWaitTests: XCTestCase {
  private let testDefaults = TestDefaults(prefix: "uniterm-save-wait-test")
  private var windows: WindowSet?
  private var made: [FakeApplet] { log.made }
  private let log = AppletLog()

  /// The waits the windows showed, and the choice made at each. True picks Stop Saving, false
  /// Cancel, and a wait with no choice left lasts until it is taken down.
  private var waits: [CloseConfirmation] = []
  private var choices: [Bool] = []
  private var shown = AsyncStream.makeStream(of: Void.self)

  /// Sees each wait as it is shown.
  private var onWait: (@MainActor (CloseConfirmation) -> Void)?

  /// Runs once, while the next wait is up and before its choice is made.
  private var duringWait: (@MainActor () -> Void)?

  /// The window that showed the last wait.
  private weak var waitWindow: NSWindow?

  private var questions: [UnsavedQuestion] = []
  private var answers: [UnsavedAnswer] = []
  private var duringQuestion: (@MainActor () -> Void)?

  override func tearDown() async throws {
    for controller in windows?.controllers ?? [] { controller.window?.close() }

    windows = nil
    testDefaults.discard()
  }

  private func answer(_ question: UnsavedQuestion) -> UnsavedAnswer {
    questions.append(question)
    duringQuestion?()
    duringQuestion = nil

    return answers.isEmpty ? .cancel : answers.removeFirst()
  }

  private var waitConfirmer: HandoffConfirmer {
    { [unowned self] request, window, lifetime in
      waitWindow = window
      waits.append(request)
      shown.continuation.yield()
      duringWait?()
      duringWait = nil
      onWait?(request)

      if !choices.isEmpty { return choices.removeFirst() }

      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        if let lifetime, !lifetime.hasEnded {
          _ = lifetime.onEnd { continuation.resume() }
        } else {
          continuation.resume()
        }
      }

      return false
    }
  }

  private func nextWait() async {
    var iterator = shown.stream.makeAsyncIterator()
    await iterator.next()
  }

  /// A window set whose windows start with a fake applet, or with what `make` builds.
  private func makeWindows(_ make: (@MainActor () -> any Applet)? = nil) -> WindowSet {
    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)
    let log = log

    let set = WindowSet(
      confirmer: { _, _ in true },
      unsavedConfirmer: { [unowned self] question, _ in answer(question) },
      makeController: { identifier, _ in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, directories: .testing()
        ) { _, _ in
          if let make { return make() }

          let applet = FakeApplet()
          log.made.append(applet)
          return applet
        }
      })

    windows = set
    return set
  }

  private func prepare(_ controller: MainWindowController) {
    controller.unsavedConfirmer = { [unowned self] question, _ in answer(question) }
    controller.saveWaitConfirmer = waitConfirmer
    controller.saveWaitDelay = .zero
  }

  /// A window with two panes of fake applets.
  private func twoPanes() throws -> MainWindowController {
    let controller = try makeWindows().open()
    prepare(controller)
    controller.openPane(.terminalShell, axis: .row)

    return controller
  }

  /// Gives a fake a save under way over one unsaved tab.
  @discardableResult
  private func saving(_ applet: FakeApplet, _ label: String) -> AppletUnsavedWork {
    let work = AppletUnsavedWork(label: label, tab: .make())

    applet.unsavedWork = [work]
    applet.savesUnderWay = [work]

    return work
  }

  private func finishSave(_ applet: FakeApplet) {
    applet.unsavedWork = []
    applet.savesUnderWay = []
  }

  /// Catches a pane close that asks about, or closes over, pins a save is writing.
  func testAPaneCloseWaitsAndCancelKeepsThePaneAndTheSave() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")
    choices = [false]

    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(waits.map(\.labels), [["places.geojson"]])
    XCTAssertEqual(waits.first?.confirmTitle, "Close and Stop Saving")
    XCTAssertTrue(waits.first?.detail.contains("Reopen, until uniterm quits") == true)
    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertEqual(made[1].stops, 0)
    XCTAssertTrue(questions.isEmpty)
  }

  /// Catches a close that waits, then asks about a tab whose save ended well.
  func testAPaneCloseGoesOnOnceTheSaveEnds() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")

    controller.dispatch(.close)
    await nextWait()
    finishSave(made[1])
    await controller.pendingGuard?.value

    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertTrue(questions.isEmpty)
  }

  /// Catches a window close that shows a wait for each pane, or names only some of the files, and
  /// text that promises a Reopen a closed window does not keep.
  func testAWindowCloseShowsOneWaitNamingEveryFile() async throws {
    let controller = try twoPanes()
    saving(made[0], "a.geojson")
    saving(made[1], "b.geojson")
    choices = [false]
    let window = try XCTUnwrap(controller.window)

    XCTAssertFalse(controller.windowShouldClose(window))
    await controller.pendingGuard?.value

    XCTAssertEqual(waits.map(\.labels), [["a.geojson", "b.geojson"]])
    XCTAssertEqual(waits.first?.title, "Waiting for 2 files to save")
    XCTAssertTrue(waits.first?.detail.contains("are lost") == true)
    XCTAssertEqual(made[0].stops + made[1].stops, 0)
  }

  /// Catches a tab with no unsaved edit whose save a close walks over, as after an undo.
  func testASaveOverACleanTabStillHoldsTheClose() async throws {
    let controller = try twoPanes()
    made[1].savesUnderWay = [AppletUnsavedWork(label: "places.geojson", tab: .make())]
    choices = [false]

    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(waits.count, 1)
    XCTAssertEqual(controller.paneIDs.count, 2)
  }

  /// Catches a Save answered on a mount that never answers, which leaves no way to close.
  func testASaveAnsweredAtACloseShowsTheSameWait() async throws {
    let controller = try twoPanes()
    let applet = made[1]
    let step = HeldStep()
    applet.holdUnsaved("places.geojson")
    applet.saveHold = { listed in
      applet.savesUnderWay = listed
      await step.wait()
      applet.savesUnderWay = []
    }

    answers = [.save]
    choices = [false]
    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(waits.map(\.confirmTitle), ["Close and Stop Saving"])
    XCTAssertEqual(controller.paneIDs.count, 2)

    // The save still runs, so the next close waits for it, and Stop Saving lets the pane go.
    choices = [true]
    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(applet.stops, 1)
    XCTAssertEqual(controller.paneIDs.count, 1)
    await step.open()
  }

  /// Catches a quit that asks again about a file the user chose to stop, saves it, or does not say
  /// its edits are lost. A Save that writes what it listed lets the quit go on.
  func testQuitAndStopSavingLetsTheStoppedTabGo() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    saving(made[0], "a.geojson")
    made[1].holdUnsaved("b.geojson")
    choices = [true]
    answers = [.save]

    let quits = await set.shouldQuit()

    XCTAssertTrue(quits)
    XCTAssertEqual(waits.map(\.confirmTitle), ["Quit and Stop Saving"])
    XCTAssertEqual(made[0].stops, 1)
    XCTAssertEqual(made[1].stops, 0)
    XCTAssertEqual(questions.map(\.labels), [["b.geojson"]])
    XCTAssertTrue(questions[0].detail.contains("\u{201C}a.geojson\u{201D}"))
    XCTAssertTrue(questions[0].detail.contains("are lost"))
    XCTAssertEqual(made[0].saves, 0)
    XCTAssertEqual(made[1].savedEntries.map { $0.map(\.label) }, [["b.geojson"]])
  }

  /// Catches a stopped tab that a cancelled quit forgets.
  func testAQuitCancelledAfterAStopLeavesTheTabUnsaved() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    saving(made[0], "a.geojson")
    made[1].holdUnsaved("b.geojson")
    choices = [true]

    let quits = await set.shouldQuit()

    XCTAssertFalse(quits)
    XCTAssertEqual(made[0].unsavedWork.map(\.label), ["a.geojson"])

    answers = [.cancel]
    _ = await set.shouldQuit()

    XCTAssertEqual(questions.last?.labels, ["a.geojson", "b.geojson"])
  }

  /// Catches an edit made elsewhere while a question was up, which the answer then drops.
  func testAnEditOnAnUnlistedTabWhileAQuestionIsUpIsAskedAbout() async throws {
    for first in [UnsavedAnswer.save, .discard] {
      let set = makeWindows()
      let start = made.count
      prepare(try set.open())
      prepare(try set.open())
      made[start].holdUnsaved("a.geojson")
      duringQuestion = { [unowned self] in made[start + 1].holdUnsaved("b.geojson") }
      answers = [first, .cancel]
      questions = []

      let quits = await set.shouldQuit()

      XCTAssertFalse(quits)
      XCTAssertEqual(questions.map(\.labels), [["a.geojson"], ["b.geojson"]], "\(first)")

      for controller in set.controllers { controller.window?.close() }
    }
  }

  /// Catches an edit made after Save began, which the close then drops without a word.
  func testAnEditMadeAfterSaveBeganIsAskedAbout() async throws {
    let controller = try twoPanes()
    let applet = made[1]
    let tab = AppletTabID.make()
    applet.unsavedWork = [AppletUnsavedWork(label: "a.geojson", tab: tab, edit: 1)]
    applet.saveHold = { _ in
      applet.saveHold = nil
      applet.unsavedWork.append(AppletUnsavedWork(label: "a.geojson", tab: tab, edit: 2))
    }
    answers = [.save, .save]

    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(questions.count, 2)
    XCTAssertEqual(applet.savedEntries.map { $0.map(\.edit) }, [[1], [2]])
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// What a wait did first: it held back, it showed, or its delay began.
  private enum Sign { case held, shown, delaying }

  private var signs = AsyncStream.makeStream(of: Sign.self)

  private func nextSign() async -> Sign? {
    var iterator = signs.stream.makeAsyncIterator()

    return await iterator.next()
  }

  private func listen(to controller: MainWindowController) {
    controller.onSaveWaitHeld = { [unowned self] in signs.continuation.yield(.held) }
    onWait = { [unowned self] _ in signs.continuation.yield(.shown) }
  }

  /// Catches a wait that shows over a save's own question, or stays up when one comes.
  func testTheWaitStepsAsideWhileTheWindowAsks() async throws {
    let controller = try twoPanes()
    let applet = made[1]
    saving(applet, "places.geojson")
    controller.applet(applet, savePrompting: true)
    listen(to: controller)

    controller.dispatch(.close)
    let held = await nextSign()
    XCTAssertEqual(held, .held, "the wait showed while the save was asking")
    XCTAssertTrue(waits.isEmpty)
    guard held == .held else { return }

    controller.applet(applet, savePrompting: false)
    var sign = await nextSign()
    while sign == .held { sign = await nextSign() }

    // A question of the save takes the wait down, and it comes back after.
    controller.applet(applet, savePrompting: true)
    controller.applet(applet, savePrompting: false)
    sign = await nextSign()
    while sign == .held { sign = await nextSign() }

    XCTAssertEqual(waits.count, 2)
    finishSave(applet)
    await controller.pendingGuard?.value
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches a second sheet on a window that already shows one.
  func testTheWaitHoldsBackWhileASheetIsUp() async throws {
    let controller = try twoPanes()
    let window = try XCTUnwrap(controller.window)
    window.makeKeyAndOrderFront(nil)
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    window.beginSheet(sheet) { _ in }
    listen(to: controller)

    let lifetime = LinkLifetime()
    let asked = Task {
      await controller.awaitSaves(
        AppletSaveWait(
          labels: ["a"], detail: "", stopTitle: "Stop", isOver: { false },
          untilOver: {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
              _ = lifetime.onEnd { done.resume() }
            }
          }), lifetime: lifetime)
    }

    let held = await nextSign()
    XCTAssertEqual(held, .held, "the wait showed beside the sheet")
    XCTAssertTrue(waits.isEmpty)
    guard held == .held else { return }

    window.endSheet(sheet)
    var sign = await nextSign()
    while sign == .held { sign = await nextSign() }

    lifetime.end()
    let answer = await asked.value
    XCTAssertEqual(answer, .cancel)
  }

  /// Gives the window a delay that the test ends, and reports its start.
  private func delayed(_ controller: MainWindowController) -> HeldStep {
    let delay = HeldStep()
    let signs = signs.continuation

    controller.saveWaitDelay = .milliseconds(300)
    controller.saveWaitSleep = { _ in
      signs.yield(.delaying)
      await delay.wait()
    }
    onWait = { _ in signs.yield(.shown) }
    addTeardownBlock { await delay.open() }

    return delay
  }

  /// Catches a sheet that flashes for a save that ends at once.
  func testASaveThatEndsWithinTheDelayShowsNoWait() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")
    _ = delayed(controller)

    controller.dispatch(.close)
    let first = await nextSign()
    XCTAssertEqual(first, .delaying, "the wait showed with no delay")

    finishSave(made[1])
    await controller.pendingGuard?.value

    XCTAssertTrue(waits.isEmpty)
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches a delay that never gives way to the wait.
  func testASaveThatOutlastsTheDelayShowsTheWait() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")
    let delay = delayed(controller)

    controller.dispatch(.close)
    let first = await nextSign()
    XCTAssertEqual(first, .delaying)
    XCTAssertTrue(waits.isEmpty)

    await delay.open()
    let second = await nextSign()
    XCTAssertEqual(second, .shown)
    XCTAssertEqual(waits.map(\.labels), [["places.geojson"]])

    finishSave(made[1])
    await controller.pendingGuard?.value
  }

  // MARK: What a wait names

  /// Gives a fake a save that ends when a test opens its step or the save is stopped.
  private func holdSave(_ applet: FakeApplet, listing: Bool = true) -> HeldStep {
    let step = HeldStep()

    applet.saveHold = { listed in
      if listing { applet.savesUnderWay = listed }
      await step.wait()
      applet.savesUnderWay = []
    }
    applet.onStop = { Task { await step.open() } }
    addTeardownBlock { await step.open() }

    return step
  }

  /// Catches a stop that reaches a save the sheet never named, which the quit then lets go.
  func testAStopReachesOnlyTheSavesTheSheetNamed() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    saving(made[0], "a.geojson")
    made[1].holdUnsaved("b.geojson")
    duringWait = { [unowned self] in made[1].savesUnderWay = made[1].unsavedWork }
    choices = [true, false]

    let quits = await set.shouldQuit()

    XCTAssertFalse(quits)
    XCTAssertEqual(made[0].stops, 1)
    XCTAssertEqual(made[1].stops, 0, "an unnamed save was stopped")
    XCTAssertEqual(waits.last?.labels, ["b.geojson"])
  }

  /// Catches a sheet that goes on naming the saves it started with after another one begins, in a
  /// window other than the one that shows it.
  func testAWaitIsShownAgainWhenAnotherSaveStarts() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    made[0].holdUnsaved("a.geojson")
    made[1].holdUnsaved("b.geojson")
    let asking = try XCTUnwrap(set.activeController)
    let here = asking === set.controllers[0] ? 0 : 1
    let there = 1 - here
    made[here].savesUnderWay = made[here].unsavedWork
    let first = made[here].unsavedWork.map(\.label)

    let quitting = Task { await set.shouldQuit() }
    await nextWait()
    XCTAssertIdentical(waitWindow, asking.window)

    let reshown = expectation(description: "the wait is shown again")
    onWait = { _ in reshown.fulfill() }
    choices = [false]
    made[there].savesUnderWay = made[there].unsavedWork
    await fulfillment(of: [reshown], timeout: 10)
    onWait = nil

    // A wait that was never shown again is taken down by the saves ending, so the test ends.
    finishSave(made[0])
    finishSave(made[1])
    let quits = await quitting.value

    XCTAssertFalse(quits)
    XCTAssertEqual(waits.map(\.labels), [first, ["a.geojson", "b.geojson"]])
    XCTAssertEqual(made[0].stops + made[1].stops, 0)
  }

  /// Catches a wait after a Save answer that counts a file the user stopped, or one whose save
  /// failed.
  func testTheWaitAfterASaveNamesNoStoppedOrFailedFile() async throws {
    let set = makeWindows()
    for _ in 0..<3 { prepare(try set.open()) }

    for (applet, label) in zip(made, ["a.geojson", "b.geojson", "c.geojson"]) {
      applet.holdUnsaved(label)
    }

    _ = holdSave(made[0])
    made[1].saveSucceeds = false
    _ = holdSave(made[2])
    answers = [.save]
    choices = [true]

    let alone = expectation(description: "a wait names only the file still saving")
    alone.assertForOverFulfill = false
    onWait = { if $0.labels == ["c.geojson"] { alone.fulfill() } }

    let quitting = Task { await set.shouldQuit() }
    await fulfillment(of: [alone], timeout: 10)
    onWait = nil

    // Ends every save, so the quit returns.
    made[1].saveSucceeds = true
    for applet in made { applet.onStop?() }
    _ = await quitting.value

    XCTAssertEqual(waits.last?.labels, ["c.geojson"], "\(waits.map(\.labels))")
  }

  /// Catches a wait that becomes false under the user: the pane it waits on turns into the last
  /// one, so a stop keeps nothing to reopen.
  func testAPaneThatBecomesTheLastOneIsWarnedBeforeAStop() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")
    let other = try XCTUnwrap(controller.paneArea.paneID(for: made[0]))
    duringWait = { controller.closePane(other, appletEnded: true) }
    choices = [true, false]

    controller.dispatch(.close)
    await controller.pendingGuard?.value

    XCTAssertEqual(made[1].stops, 0, "stopped under the text that promised a Reopen")
    XCTAssertTrue(waits.last?.detail.contains("are lost") == true, "\(waits.map(\.detail))")
    XCTAssertNotNil(controller.window?.contentView)
    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertFalse(made[1].closed)
  }

  /// Catches a sheet left up with text that stopped being true, as when the pane it waits on
  /// becomes the last one while the user reads it.
  func testASheetThatTurnsFalseIsReplaced() async throws {
    let controller = try twoPanes()
    saving(made[1], "places.geojson")
    let other = try XCTUnwrap(controller.paneArea.paneID(for: made[0]))

    controller.dispatch(.close)
    await nextWait()

    let reshown = expectation(description: "the wait is shown again")
    reshown.assertForOverFulfill = false
    onWait = { _ in reshown.fulfill() }
    choices = [false]
    controller.closePane(other, appletEnded: true)
    await fulfillment(of: [reshown], timeout: 10)
    onWait = nil

    finishSave(made[1])
    await controller.pendingGuard?.value

    XCTAssertEqual(waits.count, 2)
    XCTAssertTrue(waits.last?.detail.contains("are lost") == true, "\(waits.map(\.detail))")
  }

  /// Catches a stop during a Save over several panes that leaves a pane neither saved nor named.
  func testAStopDuringASaveOverSeveralPanesLeavesEveryPaneSavedOrNamed() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    made[0].holdUnsaved("a.geojson")
    made[1].holdUnsaved("b.geojson")
    _ = holdSave(made[0])
    answers = [.save]
    choices = [true]

    let quits = await set.shouldQuit()

    XCTAssertTrue(quits)
    XCTAssertEqual(made[0].stops, 1)
    XCTAssertEqual(made[1].stops, 0)
    XCTAssertEqual(made[1].unsavedWork, [], "the second pane was never saved")
    XCTAssertEqual(made[0].unsavedWork.map(\.label), ["a.geojson"])
    XCTAssertTrue(waits.first?.labels.contains("a.geojson") == true, "stopped without its name")
  }

  /// Catches a stop that lets a quit go on past another pane whose Save failed.
  func testAFailedSaveAfterAStopStillHoldsTheQuit() async throws {
    let set = makeWindows()
    prepare(try set.open())
    prepare(try set.open())
    made[0].holdUnsaved("a.geojson")
    made[1].holdUnsaved("b.geojson")
    made[1].saveSucceeds = false
    _ = holdSave(made[0])
    answers = [.save]
    choices = [true]

    let quits = await set.shouldQuit()

    XCTAssertFalse(quits)
    XCTAssertEqual(questions.count, 1, "the quit asked again instead of stopping at the failure")
    XCTAssertEqual(made[1].unsavedWork.map(\.label), ["b.geojson"])
  }

  /// Catches a quit's own Save that shows no way out on a write that never ends.
  func testASaveAnsweredAtAQuitShowsTheSameWait() async throws {
    let set = makeWindows()
    prepare(try set.open())
    made[0].holdUnsaved("a.geojson")
    _ = holdSave(made[0])
    answers = [.save]
    choices = [false]

    let quits = await set.shouldQuit()

    XCTAssertFalse(quits)
    XCTAssertEqual(waits.map(\.labels), [["a.geojson"]])
    XCTAssertEqual(waits.first?.confirmTitle, "Quit and Stop Saving")
    XCTAssertEqual(made[0].stops, 0)
  }

  // MARK: A map pane

  /// A window of a window set, with two map panes.
  private func mapWindow() throws -> (WindowSet, MainWindowController) {
    let set = makeWindows { MapViewerApplet(startDirectory: nil, directories: .testing()) }
    let controller = try set.open()

    prepare(controller)
    controller.window?.contentView?.layoutSubtreeIfNeeded()
    controller.openPane(.terminalShell, axis: .row)

    return (set, controller)
  }

  /// A map pane with one added pin, and its file.
  private func mapPane(_ controller: MainWindowController) async throws -> (
    MapViewerApplet, URL
  ) {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-save-wait-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("places.geojson")
    try Data(#"{"type":"FeatureCollection","features":[]}"#.utf8).write(to: file)

    let map = try XCTUnwrap(
      controller.paneArea.applet(for: controller.focusedPane) as? MapViewerApplet)

    map.addTab(opening: file, startDirectory: folder.path, for: nil)
    await map.tabs[0].untilSettled()
    map.addPin(at: GeoCoordinate(latitude: 5, longitude: 6))
    await map.editing?.value

    return (map, file)
  }

  /// Catches a map's save that a pane close, a window close, or a quit does not see, at any point
  /// of the save.
  func testEveryCloseWaitsForAMapsSaveInEveryPhase() async throws {
    for phase in ["read-back", "conflict", "write"] {
      for close in ["pane", "window", "quit"] {
        let (set, controller) = try mapWindow()
        let (map, file) = try await mapPane(controller)
        let step = HeldStep()
        let tab = map.tabs[0]

        switch phase {
        case "read-back":
          tab.readOnDisk = { path in
            await step.wait()
            return await MapTab.readSavedFile(at: path)
          }

        case "conflict":
          try Data(#"{"type":"FeatureCollection","features":[],"other":1}"#.utf8).write(to: file)
          map.resolveConflict = { _, _ in
            await step.wait()
            return .overwrite
          }

        default:
          tab.writeFile = { bytes, url, mayReplace in
            await step.wait()
            return await FileReplacement.write(bytes, to: url, replacingIf: mayReplace)
          }
        }

        let saving = Task { await tab.save() }
        await step.entered()
        waits = []
        choices = [false]

        switch close {
        case "pane":
          controller.dispatch(.close)
          await controller.pendingGuard?.value

        case "window":
          XCTAssertFalse(controller.windowShouldClose(try XCTUnwrap(controller.window)))
          await controller.pendingGuard?.value

        default:
          let quits = await set.shouldQuit()
          XCTAssertFalse(quits)
        }

        XCTAssertEqual(waits.map(\.labels), [["places.geojson"]], "\(phase) \(close)")
        XCTAssertEqual(controller.paneIDs.count, 2, "\(phase) \(close)")

        await step.open()
        let saved = await saving.value
        XCTAssertTrue(saved, "\(phase) \(close)")
        controller.window?.close()
      }
    }
  }

  /// Catches an undo of a pane close that calls a file holding the pane's own pins a change on
  /// disk.
  func testUndoOfAPaneCloseWhoseStopCameTooLateShowsTheMapSaved() async throws {
    let (_, controller) = try mapWindow()
    let (map, _) = try await mapPane(controller)
    let step = HeldStep()

    map.tabs[0].writeFile = { bytes, url, mayReplace in
      let allowed = mayReplace()
      await step.wait()

      return await FileReplacement.write(bytes, to: url, replacingIf: { allowed })
    }

    let saving = Task { await map.tabs[0].save() }
    await step.entered()
    let work = map.tabs[0].saveWork
    choices = [true]

    controller.dispatch(.close)
    await controller.pendingGuard?.value
    XCTAssertEqual(controller.paneIDs.count, 1)

    await step.open()
    for task in work { await task.value }
    _ = await saving.value
    await controller.reopenClosed()

    let reopened = try XCTUnwrap(
      controller.paneIDs.compactMap {
        controller.paneArea.applet(for: $0) as? MapViewerApplet
      }.first)
    await reopened.tabs[0].untilSettled()

    XCTAssertFalse(reopened.isDirty)
    XCTAssertFalse(reopened.statusNotices.map(\.text).contains(MapTab.changedOnDiskNotice))
  }

  /// Catches an inspector that does not name a save as soon as it starts, or keeps naming it.
  func testTheInspectorNamesTheSavesUnderWay() throws {
    let controller = try twoPanes()
    let applet = made[1]
    let pane = controller.focusedPane

    func shown() throws -> String {
      let snapshot = try XCTUnwrap(controller.snapshot(of: pane, reading: .all))
      let fields = PaneInspection.build(from: snapshot).sections.flatMap(\.fields)

      return "\(try XCTUnwrap(fields.first { $0.id == "saving" }).value)"
    }

    XCTAssertTrue(try shown().contains("none"))

    applet.savesUnderWay = [AppletUnsavedWork(label: "places.geojson", tab: .make())]
    XCTAssertTrue(try shown().contains("places.geojson"))

    applet.savesUnderWay = []
    XCTAssertTrue(try shown().contains("none"))
  }
}
