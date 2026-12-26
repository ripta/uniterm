import AppKit
import AppletKit
import AppletTestSupport
import BrowserModel
import BrowserTestSupport
import DirectoryTestSupport
import StatusKit
import XCTest

@testable import BrowserApplet

/// A save panel that shows nothing. It records each request and each dismissal, and the test
/// answers it. A dismissal answers nil, as the system's panel does when its sheet ends.
///
/// The test may answer a panel after it was dismissed. That answer still reaches the browser, as
/// a pick that raced the dismissal would, so a test can prove the browser ignores it.
@MainActor
final class RecordingSavePanel {
  private(set) var requests: [SavePanelRequest] = []
  private(set) var dismissals = 0
  private var completions: [@MainActor (SavePanelChoice?) -> Void] = []

  /// False plays a window that is not on screen, where the panel shows nothing.
  var shows = true

  var present: SavePanelPresenter {
    { [weak self] request, _, completion in
      guard let self, shows else { return nil }

      requests.append(request)
      completions.append(completion)

      return SavePanelSession { [weak self] in
        self?.dismissals += 1
        completion(nil)
      }
    }
  }

  /// Answers the panel shown at `index`, or the newest one.
  func answer(_ choice: SavePanelChoice?, at index: Int? = nil) {
    completions[index ?? completions.count - 1](choice)
  }
}

/// A program's save of a pane's tabs through the browser's command hook, with the panel answered by
/// the test.
///
/// These prove the handle's outcomes, its interruptions, its cap, and its budget at the applet. The
/// window's own tests prove how a revocation and a pane close reach it. Neither sees the system's
/// panel, which the UI test does.
@MainActor
final class BrowserProgramSaveTests: XCTestCase {
  /// One reply that may arrive later.
  private final class Answer {
    var result: Result<AppletReply, AppletCommandError>?

    var error: AppletCommandError? {
      if case .failure(let error)? = result { return error }

      return nil
    }

    var value: JSONValue? {
      if case .success(let reply)? = result { return reply.value }

      return nil
    }
  }

  private func harness(_ panel: RecordingSavePanel) async throws -> (
    BrowserHarness, ControllerDriver
  ) {
    let harness = try await BrowserHarness.make(services: .testing(savePanel: panel.present))

    addTeardownBlock { @MainActor in harness.stop() }

    let driver = ControllerDriver(harness)

    driver.powers = []

    return (harness, driver)
  }

  private func save(_ driver: ControllerDriver) throws -> String {
    let fields = try driver.fields(driver.send("save-tabs"))

    guard case .string(let handle)? = fields["handle"] else {
      XCTFail("save-tabs answered \(fields)")
      throw AppletCommandError(.failed, "no handle")
    }

    return handle
  }

  private func wait(_ driver: ControllerDriver, _ handle: String) -> Answer {
    let answer = Answer()

    driver.send("wait-save", ["handle": .string(handle)], observing: { answer.result = $0 })

    return answer
  }

  private func settled(_ answer: Answer, file: StaticString = #filePath, line: UInt = #line) async {
    await BrowserHarness.eventually("the wait answers", file: file, line: line) {
      answer.result != nil
    }
  }

  private func idle(_ harness: BrowserHarness) async {
    await harness.eventually("the pane's save ends") { harness.applet.canSaveTabs }
  }

  private func choice(_ url: URL, _ format: TabSetFormat = .tabSet) -> SavePanelChoice {
    SavePanelChoice(url: url, contentType: format.contentType)
  }

  private func madeFolder() throws -> URL {
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    return folder
  }

  // MARK: The folder the panel starts in

  private func looking(_ panel: RecordingSavePanel, _ looks: HeldLooks) async throws -> (
    BrowserHarness, ControllerDriver
  ) {
    let harness = try await BrowserHarness.make(
      services: .testing(
        savePanel: panel.present, directories: looks.resolver(),
        panelWait: { try? await Task.sleep(for: .seconds(3600)) }))

    addTeardownBlock { @MainActor in harness.stop() }

    let driver = ControllerDriver(harness)

    driver.powers = []

    return (harness, driver)
  }

  private func save(_ driver: ControllerDriver, into answer: Answer) {
    driver.send("save-tabs", observing: { answer.result = $0 })
  }

  /// Catches a folder checked on the main thread, a panel that shows before its folder answers, and
  /// a second save that starts while the first waits.
  func testAProgramsSaveAnswersOnceItsFolderDoes() async throws {
    let panel = RecordingSavePanel()
    let looks = HeldLooks()
    let (harness, driver) = try await looking(panel, looks)
    let downloads = try XCTUnwrap(harness.downloadsDirectory)
    let first = Answer()
    let second = Answer()

    save(driver, into: first)
    await looks.waitForAsked(1)
    save(driver, into: second)
    await settled(second)

    XCTAssertEqual(second.error?.code, .busy)
    XCTAssertNil(first.result)
    XCTAssertTrue(panel.requests.isEmpty)

    looks.answer(downloads.path, .folder)
    await settled(first)

    XCTAssertEqual(first.value, .object(["handle": .string("s1")]))
    XCTAssertEqual(panel.requests.map(\.folder), [downloads.path])

    panel.answer(nil)
  }

  /// Catches a lookup that goes on, and a panel that shows, for a program whose authority ended
  /// or a pane that closed while the folder was looked up.
  func testAProgramsSaveThatEndsWhileItsFolderIsLookedUpShowsNoPanel() async throws {
    for closes in [false, true] {
      let panel = RecordingSavePanel()
      let looks = HeldLooks()
      let (harness, driver) = try await looking(panel, looks)
      let answer = Answer()

      save(driver, into: answer)
      await looks.waitForAsked(1)

      if closes { harness.applet.close() } else { harness.applet.endSaves(of: driver.grant) }

      await settled(answer)
      await looks.waitForWithdrawn(1)

      XCTAssertNotNil(answer.error, "closes \(closes)")
      XCTAssertTrue(panel.requests.isEmpty, "closes \(closes)")
    }
  }

  // MARK: The panel and the file

  /// Catches a program's save that shows another panel than the user's, that waits for the pick
  /// before it answers, or that writes other bytes than the user's own save of the same pane. The
  /// handle comes while the panel is still up. The program's file and the user's file are equal.
  func testSaveTabsShowsTheUsersPanelAndWritesWhatTheUsersSaveWrites() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let folder = try madeFolder()
    let mine = folder.appending(path: "user.uniterm-tabs")
    let theirs = folder.appending(path: "program.uniterm-tabs")

    driver.powers = ControllerDriver.scriptOnlyPowers

    let (_, opened) = try driver.open("/")

    driver.powers = []

    // The title can arrive after the load ends. Both saves record it, so a save before it arrives
    // would write a different file.
    await harness.host.until("the page loads and its title arrives") {
      opened.record.url != nil && opened.record.title != nil && !opened.isLoading
    }

    let handle = try save(driver)
    let request = try XCTUnwrap(panel.requests.first)
    let start = await harness.applet.tabSaveStart()
    let expected = BrowserApplet.tabSaveRequest(folder: start.folder)

    XCTAssertEqual(handle, "s1")
    XCTAssertEqual(request.message, expected.message)
    XCTAssertEqual(request.suggestedName, expected.suggestedName)
    XCTAssertEqual(request.folder, expected.folder)
    XCTAssertEqual(request.contentTypes, expected.contentTypes)
    XCTAssertEqual(request.typeNames, expected.typeNames)
    XCTAssertTrue(request.showsContentTypes)

    let waiting = wait(driver, handle)

    XCTAssertNil(waiting.result, "the wait answered before the user picked")

    panel.answer(choice(theirs))
    await settled(waiting)
    await idle(harness)

    harness.applet.tabSaving.choose = { [self] _, _ in choice(mine) }
    await harness.applet.saveTabsAs()

    XCTAssertEqual(
      waiting.value, .object(["outcome": .string("saved"), "path": .string(theirs.path)]))
    XCTAssertEqual(try Data(contentsOf: theirs), try Data(contentsOf: mine))
  }

  /// Catches an outcome that reads differently on a second wait, a cancel reported as a failure,
  /// or a refusal for nothing storable that the program never hears. Each outcome is read twice.
  func testWaitSaveAnswersEachOutcomeAndASecondWaitAnswersTheSame() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let folder = try madeFolder()
    let saved = folder.appending(path: "saved.uniterm-tabs")

    let first = try save(driver)

    panel.answer(choice(saved))
    await settled(wait(driver, first))
    await idle(harness)

    let second = try save(driver)

    panel.answer(nil)

    let third = try save(driver)

    harness.applet.tabSaving.limit = 1
    panel.answer(choice(folder.appending(path: "large.uniterm-tabs")))

    let thirdWait = wait(driver, third)

    await settled(thirdWait)

    guard case .object(let fields)? = thirdWait.value, case .string(let text)? = fields["message"]
    else { return XCTFail("the third wait answered \(String(describing: thirdWait.result))") }

    XCTAssertEqual(fields["outcome"], .string("failed"), "a file past the limit is refused")
    XCTAssertEqual(text, harness.posts.last?.text, "the program reads what the user read")
    XCTAssertTrue(text.contains("larger than"), text)

    for (handle, outcome) in [
      (first, JSONValue.object(["outcome": .string("saved"), "path": .string(saved.path)])),
      (second, .object(["outcome": .string("cancelled")])),
    ] {
      for _ in 0..<2 {
        let answer = wait(driver, handle)

        XCTAssertEqual(answer.value, outcome, handle)
      }
    }

    XCTAssertEqual(wait(driver, third).value, thirdWait.value)
  }

  /// Catches a failed write that the program reads as saved, or that the user no longer hears. The
  /// folder is read-only, so the real write fails. The wait answers failed with the message the
  /// user's error names the file in.
  func testAFailedWriteFailsTheOutcomeAndTheUsersAlertStillShows() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let folder = try madeFolder()
    let url = folder.appending(path: "kept.uniterm-tabs")

    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    addTeardownBlock {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    let handle = try save(driver)
    let answer = wait(driver, handle)

    panel.answer(choice(url))
    await settled(answer)

    let alert = try XCTUnwrap(harness.posts.last)

    XCTAssertEqual(alert.level, .error)
    XCTAssertTrue(alert.text.contains("\u{201C}kept.uniterm-tabs\u{201D} could not be saved"))
    XCTAssertEqual(
      answer.value, .object(["outcome": .string("failed"), "message": .string(alert.text)]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  // MARK: Interruptions

  /// Catches a panel that outlives its run, a pane's control, or its pane, or a wait that reads such
  /// an end as not found or as refused. For each end, the panel is dismissed, the waiting call
  /// fails as ended, and the handle is freed. A pick that arrives after the end writes nothing.
  func testAnEndWhileThePanelIsUpDismissesItAndFailsTheWaitAsEnded() async throws {
    let ends: [(String, @MainActor (BrowserApplet, AppletCaller) -> Void)] = [
      ("run end", { applet, caller in applet.grantDidEnd(caller) }),
      (
        "control change",
        { applet, _ in
          applet.controlDidChange(
            PaneControl(access: .remoteControlled, driver: .none, generation: 99))
        }
      ),
      ("pane close", { applet, _ in applet.paneWillClose() }),
    ]

    for (name, end) in ends {
      let panel = RecordingSavePanel()
      let (harness, driver) = try await harness(panel)
      let url = try madeFolder().appending(path: "never.uniterm-tabs")

      harness.applet.controlDidChange(
        PaneControl(access: .remoteControlled, driver: .none, generation: 1))

      let handle = try save(driver)
      let answer = wait(driver, handle)

      end(harness.applet, driver.grant)

      XCTAssertEqual(answer.error?.code, .ended, name)
      XCTAssertEqual(answer.error?.message, TabSaveHandles.endedText, name)
      XCTAssertEqual(panel.dismissals, 1, name)
      XCTAssertTrue(harness.applet.canSaveTabs, name)
      XCTAssertEqual(driver.error(wait(driver, handle).result)?.code, .notFound, name)
      XCTAssertFalse(TabSaveHandles.endedText.contains("undone"))

      panel.answer(choice(url))

      XCTAssertTrue(harness.applet.canSaveTabs, "\(name): a late answer started a write")

      await idle(harness)

      XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), name)
    }
  }

  /// Catches a revocation during the write that stops the write, reports the save as undone, or
  /// leaves the wait hanging. The write is held, the grant ends, and the wait fails as ended. Then
  /// the write goes on, the file stands, and the user hears it was saved.
  func testARevocationDuringTheWriteLetsTheFileBeWrittenAndFailsTheWaitAsEnded() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let url = try madeFolder().appending(path: "held.uniterm-tabs")
    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)

    harness.applet.tabSaving.write = { data, url, _ in
      startedSignal.yield()

      for await _ in release { break }

      return Result { try data.write(to: url, options: .atomic) }
    }

    let handle = try save(driver)
    let answer = wait(driver, handle)

    panel.answer(choice(url))

    for await _ in started { break }

    harness.applet.grantDidEnd(driver.grant)

    XCTAssertEqual(answer.error?.code, .ended)
    XCTAssertFalse(harness.applet.canSaveTabs, "the write stopped with the grant")

    releaseSignal.yield()
    await idle(harness)

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertEqual(harness.posts.last?.text, "Saved the tabs as \u{201C}held.uniterm-tabs\u{201D}.")
    XCTAssertEqual(panel.dismissals, 0, "a panel that answered was dismissed")
  }

  /// Catches a discard that leaves the panel up or writes anyway, and a freed handle that still
  /// answers. The panel is dismissed, a waiting call fails as ended, a late answer writes nothing,
  /// and the handle is not found from then on.
  func testDiscardSaveDismissesAnOpenPanelAndAFreedHandleIsNotFound() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let url = try madeFolder().appending(path: "discarded.uniterm-tabs")
    let handle = try save(driver)
    let answer = wait(driver, handle)

    XCTAssertEqual(try driver.fields(driver.send("discard-save", ["handle": .string(handle)])), [:])
    XCTAssertEqual(panel.dismissals, 1)
    XCTAssertEqual(answer.error?.code, .ended)

    panel.answer(choice(url), at: 0)

    XCTAssertTrue(harness.applet.canSaveTabs, "a late answer to a discarded panel started a write")

    await idle(harness)

    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

    for command in ["wait-save", "discard-save"] {
      XCTAssertEqual(
        driver.error(driver.send(command, ["handle": .string(handle)]))?.code, .notFound, command)
    }

    XCTAssertEqual(
      driver.error(driver.send("wait-save", ["handle": .string("s999")]))?.code, .notFound)
    XCTAssertEqual(
      driver.error(
        driver.send("wait-save", ["handle": .string(handle)], as: AppletCaller(grant: "other")))?
        .code, .notFound)
  }

  // MARK: Bounds

  /// Catches a connection that holds more than 32 handles, or that loses a handle still open. Each
  /// of 33 saves is cancelled, so it settles. The 33rd drops the first, and every other handle
  /// still answers.
  func testA33rdHandleDropsTheOldestSettledOne() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    var now: TimeInterval = 1_000
    var handles: [String] = []

    harness.host.recording.budgets.clock = { now }

    for _ in 0..<33 {
      now += 1_000
      handles.append(try save(driver))
      panel.answer(nil)
    }

    XCTAssertEqual(harness.applet.services.saveHandles.count(of: driver.grant), 32)
    XCTAssertEqual(driver.error(wait(driver, handles[0]).result)?.code, .notFound)

    for handle in handles.dropFirst() {
      XCTAssertEqual(wait(driver, handle).value, .object(["outcome": .string("cancelled")]), handle)
    }
  }

  /// Catches a cap counted per pane, which lets one connection hold 32 handles in each, and a
  /// connection at the cap whose open handles are dropped. Two panes share the table. With 32 open
  /// handles across them, the connection has no room, and another connection does.
  func testTheCapCountsAcrossPanesAndOpenHandlesAreNeverDropped() async throws {
    let services = BrowserServices.testing()
    let first = BrowserApplet(dataStore: .nonPersistent(), services: services)
    let second = BrowserApplet(dataStore: .nonPersistent(), services: services)
    let caller = AppletCaller(grant: "connection 1")
    let table = services.saveHandles

    defer {
      first.close()
      second.close()
    }

    for index in 0..<TabSaveHandles.perConnection {
      table.admit(
        table.reserve(for: caller, in: index.isMultiple(of: 2) ? first : second, window: nil),
        session: SavePanelSession {})
    }

    XCTAssertFalse(table.hasRoom(for: caller))
    XCTAssertTrue(table.hasRoom(for: AppletCaller(grant: "connection 2")))
    XCTAssertEqual(table.count(of: caller), 32)

    table.settle("s5", .cancelled)

    XCTAssertTrue(table.hasRoom(for: caller))

    table.admit(table.reserve(for: caller, in: first, window: nil), session: SavePanelSession {})

    XCTAssertNil(table.entry("s5"), "the settled handle stayed past the cap")
    XCTAssertNotNil(table.entry("s1"), "an open handle was dropped")
  }

  /// Catches a second save while a panel is up. The same pane refuses as busy and shows no second
  /// panel, and spends nothing for the refusal.
  func testASecondSaveWhileThePanelIsUpIsRefused() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let budgets = harness.host.recording.budgets

    budgets.clock = { 1_000 }

    _ = try save(driver)

    XCTAssertEqual(driver.error(driver.send("save-tabs"))?.code, .busy)
    XCTAssertEqual(panel.requests.count, 1)
    XCTAssertFalse(harness.applet.canSaveTabs, "the user's command stayed on")

    for _ in 0..<(ProgramBudgetKind.questions.size.turns - 2) {
      budgets.spend(.questions, for: "test-controller")
    }

    XCTAssertTrue(budgets.canSpend(.questions, for: "test-controller"), "the refusal spent a turn")
  }

  // MARK: Budget

  /// Catches a panel shown past the questions budget, a refusal before the panel that spends a
  /// turn, and a panel that never showed that spends one. Each panel spends exactly one turn, and
  /// once the turns are gone the command is rate-limited and shows nothing.
  func testEachPanelSpendsOneQuestionsTurnAndAPanelPastTheBudgetIsRateLimited() async throws {
    let panel = RecordingSavePanel()
    let (harness, driver) = try await harness(panel)
    let budgets = harness.host.recording.budgets
    let turns = ProgramBudgetKind.questions.size.turns

    budgets.clock = { 1_000 }

    panel.shows = false

    XCTAssertEqual(driver.error(driver.send("save-tabs"))?.code, .failed)

    panel.shows = true

    for _ in 0..<turns {
      _ = try save(driver)
      panel.answer(nil)
    }

    XCTAssertFalse(budgets.canSpend(.questions, for: "test-controller"))

    let refused = driver.error(driver.send("save-tabs"))

    XCTAssertEqual(refused?.code, .rateLimited)
    XCTAssertEqual(panel.requests.count, turns, "a panel showed past the budget")
    XCTAssertEqual(budgets.canSpend(.keyboard, for: "test-controller"), true)
  }
}
