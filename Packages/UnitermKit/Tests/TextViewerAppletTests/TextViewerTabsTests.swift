import AppKit
import AppletTestSupport
import DocumentTestSupport
import FileWatching
import SourceAccess
import XCTest

@testable import AppletKit
@testable import TextViewerApplet
@testable import TextViewerModel

/// The text viewer with several tabs. Each test names the regression it catches. Every test asserts
/// counts, IDs, or states, and waits on a tab's own settle signal instead of on a clock.
@MainActor
final class TextViewerTabsTests: XCTestCase {
  private struct Rig {
    let applet: TextViewerApplet
    let host: RecordingHost
    let scratch: Scratch
  }

  private func data(_ name: String) throws -> Data {
    switch (name as NSString).pathExtension {
    case "md": return Data("# \(name)\n\nbody of \(name)\n".utf8)
    case "rtf": return try DocumentFixtures.rtf(body: "Body of \(name).", heading: "Heading")
    default: return DocumentFixtures.pdf(pages: [name, "second page of \(name)"])
    }
  }

  private func rig(files: [String] = ["a.pdf"]) async throws -> Rig {
    let scratch = try Scratch(self)
    let host = RecordingHost()
    let applet = Harness.applet(startDirectory: scratch.url.path, host: host)

    applet.view.frame = NSRect(x: 0, y: 0, width: 480, height: 360)

    for (index, name) in files.enumerated() {
      let file = try scratch.write(name, data(name))

      if index == 0 {
        try applet.replaceSource(with: file, startDirectory: scratch.url.path)
      } else {
        applet.addTab(opening: file, startDirectory: scratch.url.path, for: nil)
      }
    }

    applet.start(origin: .user)
    await settle(applet)

    addTeardownBlock { @MainActor in applet.close() }

    return Rig(applet: applet, host: host, scratch: scratch)
  }

  @discardableResult
  private func add(_ name: String, to rig: Rig, for caller: AppletCaller? = nil) throws
    -> AppletTabID
  {
    let file = try rig.scratch.write(name, data(name))

    return rig.applet.addTab(opening: file, startDirectory: rig.scratch.url.path, for: caller)
  }

  private func settle(_ applet: TextViewerApplet) async {
    for tab in applet.tabs where !tab.restoreWaitsForStart { await tab.untilSettled() }
  }

  private func titles(_ applet: TextViewerApplet) -> [String] {
    applet.publishedTabs.all.map(\.title)
  }

  // MARK: Handles

  /// Catches a load that ends in one tab and settles the handle of the load in another. The pane
  /// kept one load slot, so the end of tab A's load settled tab B's handle and left A's running.
  func testOneTabsLoadEndNeverSettlesAnotherTabsHandle() {
    let remote = TextViewerRemote()
    let tabA = AppletTabID.make()
    let tabB = AppletTabID.make()

    let handleA = remote.begin(.load, tab: tabA)!
    let handleB = remote.begin(.load, tab: tabB)!

    remote.settleLoad(.loaded, tab: tabA)

    XCTAssertEqual(remote.table.entry(handleA)?.outcome, .loaded)
    XCTAssertNil(remote.table.entry(handleB)?.outcome)

    remote.settleLoad(.failed(.processEnded), tab: tabB)

    XCTAssertEqual(remote.table.entry(handleA)?.outcome, .loaded)
    XCTAssertEqual(remote.table.entry(handleB)?.outcome, .failed(.processEnded))
  }

  /// Catches a tab that fills the pane's handle table and starves another. Each tab holds at most 32
  /// running handles, and then it has no room. Another tab still has all of its own, and a settled
  /// handle frees a slot in its own tab only.
  func testEachTabHoldsAtMost32HandlesAndNeverStarvesAnother() {
    let remote = TextViewerRemote()
    let busy = AppletTabID.make()
    let other = AppletTabID.make()

    for _ in 0..<RemoteHandleTable.capacity {
      XCTAssertTrue(remote.hasRoom(for: busy))
      XCTAssertNotNil(remote.begin(.find, tab: busy))
    }

    XCTAssertFalse(remote.hasRoom(for: busy), "a tab went past its room")
    XCTAssertNil(remote.begin(.find, tab: busy))
    XCTAssertTrue(remote.hasRoom(for: other), "a full tab starved another")

    for _ in 0..<RemoteHandleTable.capacity {
      XCTAssertNotNil(remote.begin(.find, tab: other))
    }

    XCTAssertFalse(remote.hasRoom(for: other))

    let first = remote.table.entries.first { $0.tab == busy }!.id

    remote.settle(first, .superseded)

    XCTAssertTrue(remote.hasRoom(for: busy), "a settled handle freed no room")
    XCTAssertFalse(remote.hasRoom(for: other), "one tab's settle freed another tab's room")
  }

  /// Catches a closed tab whose handles stay pending, which would leave a program's wait on them
  /// to time out. The close ends them as superseded and answers the wait.
  func testClosingATabAnswersTheWaitsOnItsHandles() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])
    let remoteRig = RemoteRig(applet: rig.applet)
    let hidden = rig.applet.tabs[1]
    let handle = try XCTUnwrap(rig.applet.remote.begin(.find, tab: hidden.id))

    rig.applet.select(rig.applet.tabs[0])

    let waiting = remoteRig.send(
      "wait", .object(["handle": .number(Double(handle))]), tab: hidden.id)

    XCTAssertNil(waiting.result)

    _ = await rig.applet.closeTabs(ids: [hidden.id])

    guard case .success(.object(let fields))? = await remoteRig.reply(waiting) else {
      return XCTFail("the wait did not answer: \(String(describing: waiting.result))")
    }

    XCTAssertEqual(fields["state"], .string("superseded"))
  }

  // MARK: Settling

  /// Catches a settle signal that returns while a load runs, and one that never returns for a tab
  /// that closes. A tab at rest returns at once. A tab that loads returns once its document shows.
  /// A tab closed mid-load releases the caller.
  func testATabSettlesOnItsOwnSignalAndAClosedTabReleasesItsWaiters() async throws {
    let rig = try await rig()
    let idle = rig.applet.selected

    await idle.untilSettled()

    XCTAssertFalse(idle.loadInFlight)

    let added = try add("b.pdf", to: rig)
    let loading = try XCTUnwrap(rig.applet.tabByID[added])

    XCTAssertTrue(loading.loadInFlight, "a new tab's read had not started")

    await loading.untilSettled()

    XCTAssertFalse(loading.loadInFlight)
    XCTAssertEqual(loading.content.body, .pdf)

    let third = try add("c.pdf", to: rig)
    let closing = try XCTUnwrap(rig.applet.tabByID[third])
    let released = Task { @MainActor in await closing.untilSettled() }

    _ = await rig.applet.closeTabs(ids: [third])
    await released.value

    XCTAssertTrue(closing.closed)
  }

  /// Catches a drop of many files that starts every decoder helper at once, and a freed slot that
  /// goes to an older hidden load while the selected tab waits. The gate runs its limit and no more,
  /// and a freed slot goes to the selected tab's load first, then to the oldest.
  func testTheLoadGateRunsItsLimitAndServesTheSelectedTabFirst() {
    let gate = LoadGate(limit: 2)
    var order: [String] = []
    var selected = "none"

    for name in ["a", "b", "c", "d", "e"] {
      gate.request(isSelected: { selected == name }, admitted: { order.append(name) })
    }

    XCTAssertEqual(order, ["a", "b"])
    XCTAssertEqual(gate.running, 2)
    XCTAssertEqual(gate.waitingCount, 3)

    selected = "e"
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e"], "a freed slot skipped the selected tab")

    selected = "none"
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e", "c"], "a freed slot skipped the oldest waiter")
    XCTAssertEqual(gate.running, 2)

    gate.leave()
    gate.leave()
    gate.leave()

    XCTAssertEqual(order, ["a", "b", "e", "c", "d"])
    XCTAssertEqual(gate.running, 0)
    XCTAssertEqual(gate.waitingCount, 0)
  }

  /// Catches a decoder load that keeps its slot after it ends, which would starve every later load
  /// in the pane. Three Word-processor files load through the gate, and it holds nothing after.
  func testEveryLoadThroughTheGateGivesItsSlotBack() async throws {
    let rig = try await rig(files: ["a.rtf", "b.rtf", "c.rtf"])

    XCTAssertEqual(rig.applet.loadGate.running, 0)
    XCTAssertEqual(rig.applet.loadGate.waitingCount, 0)
    XCTAssertEqual(rig.applet.helperStarts, 3, "a load skipped the helper")
  }

  /// Catches a program's file sent into a tab that decodes with a helper outside the gate, which
  /// would let a pane run more than its limit of helpers at once. With every slot taken, the sent
  /// file's decode waits for a slot, starts no helper, and loads once a slot frees.
  func testAProgramsSentFileDecodesThroughTheLoadGate() async throws {
    let rig = try await rig(files: ["a.pdf"])
    let gate = rig.applet.loadGate
    let tab = rig.applet.tabs[0]

    for _ in 0..<gate.limit { gate.request(isSelected: { false }, admitted: {}) }

    XCTAssertEqual(gate.running, gate.limit)

    let started = tab.helperStarts
    let reached = expectation(description: "the sent file's decode reached the gate")

    gate.onWaiting = { reached.fulfill() }

    let file = try rig.scratch.write("sent.rtf", data("sent.rtf"))
    let load = try XCTUnwrap(
      try rig.applet.replaceSource(
        withSent: file, startDirectory: rig.scratch.url.path, intoTab: tab.id))

    await fulfillment(of: [reached], timeout: 30)

    XCTAssertEqual(gate.waitingCount, 1)
    XCTAssertEqual(tab.helperStarts, started, "a sent file's helper started beyond the limit")

    for _ in 0..<gate.limit { gate.leave() }

    try await load.value

    XCTAssertEqual(tab.helperStarts, started + 1)
    XCTAssertEqual(gate.running, 0)
    XCTAssertEqual(gate.waitingCount, 0)
    XCTAssertEqual(tab.record.path, file.path)
  }

  // MARK: Adding

  /// Catches a program's send that cancels the user's open still waiting for its start directory. A
  /// send fills the tab it names in place. It supersedes no add, so the user's add lands after the
  /// send, and both files show.
  func testAProgramsSendLeavesAUsersWaitingAddAlone() async throws {
    let rig = try await rig(files: ["a.pdf"])
    let (release, answer) = AsyncStream<Void>.makeStream()
    let directory = rig.scratch.url.path

    rig.applet.sourceAdds.startDirectory = { _ in
      for await _ in release { break }

      return directory
    }

    let added = rig.applet.addTab(chosen: try rig.scratch.write("b.pdf", data("b.pdf")))

    XCTAssertEqual(rig.applet.sourceAdds.waiting, 1)

    let sent = try rig.scratch.write("c.pdf", data("c.pdf"))
    let load = try XCTUnwrap(
      try rig.applet.replaceSource(
        withSent: sent, startDirectory: directory, intoTab: rig.applet.tabs[0].id))

    try await load.value

    XCTAssertEqual(rig.applet.sourceAdds.waiting, 1, "the send dropped the user's waiting add")
    XCTAssertEqual(rig.applet.tabs.count, 1)

    answer.yield()
    await added.value
    await settle(rig.applet)

    XCTAssertEqual(titles(rig.applet), ["c.pdf", "b.pdf"])
    XCTAssertEqual(
      rig.applet.selected.record.path, rig.scratch.url.appendingPathComponent("b.pdf").path)
  }

  /// Catches an open that replaces the document, one that loses its owner, and one that does not
  /// select the new tab. A second file adds a tab beside the first and the first keeps its file.
  func testAnAddedTabSitsBesideTheFileIsOwnedByItsOpenerAndIsSelected() async throws {
    let rig = try await rig()
    let first = rig.applet.publishedTabs.first.id
    let caller = AppletCaller(grant: "connection 1")

    let second = try add("b.pdf", to: rig, for: caller)
    await settle(rig.applet)

    XCTAssertEqual(titles(rig.applet), ["a.pdf", "b.pdf"])
    XCTAssertEqual(rig.applet.publishedTabs.selected, second)
    XCTAssertEqual(rig.applet.tabOwner(of: second), caller)
    XCTAssertNil(rig.applet.tabOwner(of: first))
    XCTAssertEqual(
      rig.applet.tabs[0].record.path, rig.scratch.url.appendingPathComponent("a.pdf").path)
    XCTAssertEqual(rig.applet.tabs[0].content.pdfView.document?.pageCount, 2)
  }

  /// Catches a placeholder tab that keeps its ID and its owner when the first file opens. The file
  /// takes the placeholder's place with a new ID, so the opener owns the new tab and never the
  /// placeholder's owner.
  func testTheFirstFileTakesThePlaceholdersPlaceWithANewTab() async throws {
    let scratch = try Scratch(self)
    let applet = Harness.applet(startDirectory: scratch.url.path)
    let placeholder = applet.publishedTabs.first.id
    let previous = AppletCaller(grant: "connection 1")
    let opener = AppletCaller(grant: "connection 2")

    applet.adoptFirstTab(for: previous)

    let file = try scratch.write("a.pdf", data("a.pdf"))
    let made = applet.addTab(opening: file, startDirectory: scratch.url.path, for: opener)

    defer { applet.close() }

    XCTAssertNotEqual(made, placeholder)
    XCTAssertEqual(applet.publishedTabs.all.map(\.id), [made])
    XCTAssertEqual(applet.tabOwner(of: made), opener)
    XCTAssertNil(applet.tabOwner(of: placeholder))
  }

  /// Catches a new tab that inherits the sidebar of the tab before it, or any other hidden state. A
  /// new tab starts with its own record: the sidebar hidden, no find, no position.
  func testANewTabInheritsNothingFromTheTabBeforeIt() async throws {
    let rig = try await rig(files: ["a.md"])

    XCTAssertTrue(rig.applet.canShowContents)

    rig.applet.toggleContents()

    XCTAssertTrue(rig.applet.sidebarShown)

    try add("b.md", to: rig)
    await settle(rig.applet)

    XCTAssertFalse(rig.applet.sidebarShown, "the new tab opened with the old tab's sidebar")
    XCTAssertTrue(rig.applet.tabs[0].sidebarShown)
  }

  // MARK: Reports

  /// Catches an operation that reports the whole tab list when it changed a few tabs. The host
  /// replays every report against its own copy. Only a change of authority names the whole list.
  func testNoOperationReportsTheWholeListExceptAnAuthorityChange() async throws {
    let rig = try await rig()
    var wholeList: [String] = []
    var operation = "start"

    TabReportReplayer.attach(
      to: rig.host, for: rig.applet,
      onChange: { change in
        if change.isWholeList { wholeList.append(operation) }
      },
      onProblem: { XCTFail("\(operation) left the host stale: \($0)") })

    let applet = rig.applet

    operation = "add"
    try add("b.pdf", to: rig)
    operation = "drop"
    for task in applet.addTabs(dropped: [
      try rig.scratch.write("c.pdf", data("c.pdf")), try rig.scratch.write("d.pdf", data("d.pdf")),
    ]) { await task.value }

    await settle(applet)

    operation = "select"
    applet.select(applet.tabs[0])
    operation = "retitle"
    let sent = try rig.scratch.write("sent.pdf", data("sent.pdf"))
    let load = try applet.replaceSource(
      withSent: sent, startDirectory: rig.scratch.url.path, intoTab: applet.tabs[2].id)
    try await load.value
    operation = "close"
    applet.select(applet.tabs[3])
    _ = await applet.closeCurrentTab()
    operation = "close others"
    _ = await applet.closeTabs(ids: [applet.tabs[1].id, applet.tabs[2].id])
    operation = "reopen"
    let stamp = try XCTUnwrap(applet.closedTabStamps.first)
    _ = applet.reopenTab(stamp: stamp, startingIn: nil, select: true)
    operation = "reopen hidden"
    let hidden = try XCTUnwrap(applet.closedTabStamps.first)
    _ = applet.reopenTab(stamp: hidden, startingIn: nil, select: false)

    XCTAssertEqual(wholeList, [], "an operation reported the whole list")

    operation = "authority"
    applet.authorityDidChange(PaneAuthority(owners: [AppletCaller(grant: "connection 1")]))

    XCTAssertEqual(wholeList, ["authority"])
  }

  // MARK: Selection

  /// Catches a step that stops at an end, a number that selects the wrong tab, and 9 that selects
  /// the ninth tab instead of the last. Stepping wraps both ways, a number counts from 1, and 9 is
  /// the last tab.
  func testStepNumberAndLastTabSelectTheRightTab() async throws {
    let rig = try await rig()

    for name in ["b.pdf", "c.pdf", "d.pdf"] { try add(name, to: rig) }

    let applet = rig.applet
    let ids = applet.publishedTabs.all.map(\.id)

    applet.select(applet.tabs[0])
    applet.step(by: -1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[3])
    applet.step(by: 1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[0])
    applet.step(by: 1)
    XCTAssertEqual(applet.publishedTabs.selected, ids[1])

    applet.selectTab(number: 3)
    XCTAssertEqual(applet.publishedTabs.selected, ids[2])
    applet.selectTab(number: 9)
    XCTAssertEqual(applet.publishedTabs.selected, ids[3])
    applet.selectTab(number: 7)
    XCTAssertEqual(applet.publishedTabs.selected, ids[3], "a number past the tabs moved it")
  }

  // MARK: Closing

  /// Catches a close that keeps a closed tab's document in memory, and a reopen that brings the tab
  /// back anywhere but its place. The tab's page, watcher, and document go on close. The reopened
  /// tab sits where the closed one did and reads its file again.
  func testAClosedTabReleasesItsWorkAndReopensAtItsPlace() async throws {
    let rig = try await rig(files: ["a.pdf", "b.md", "c.pdf"])
    let middle = rig.applet.tabs[1]

    XCTAssertTrue(middle.isWatching)
    XCTAssertNotNil(middle.content.markdownView)

    rig.applet.select(middle)
    _ = await rig.applet.closeCurrentTab()

    XCTAssertTrue(middle.closed)
    XCTAssertFalse(middle.isWatching)
    XCTAssertNil(middle.content.markdownView)
    XCTAssertEqual(titles(rig.applet), ["a.pdf", "c.pdf"])

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)
    let reopened = rig.applet.reopenTab(stamp: stamp, startingIn: nil, select: true)

    XCTAssertEqual(reopened, .reopened(title: "b.md"))
    XCTAssertEqual(titles(rig.applet), ["a.pdf", "b.md", "c.pdf"])
    XCTAssertEqual(rig.applet.selected.title, "b.md")

    await rig.applet.selected.untilSettled()

    XCTAssertEqual(rig.applet.selected.content.body, .markdown)
  }

  /// Catches Markdown a program sent that is lost when its tab closes and reopens. The text rides
  /// with the closed tab, so the reopened tab shows it again.
  func testAClosedTabOfSentMarkdownReopensWithItsText() async throws {
    let rig = try await rig()
    let remoteRig = RemoteRig(applet: rig.applet)
    let added = try add("b.pdf", to: rig)

    await settle(rig.applet)

    let handle = try await remoteRig.requireHandle(
      remoteRig.send("show-markdown", .object(["text": .string("# Kept ZEBRA\n")]), tab: added))
    let state = await remoteRig.state(handle, tab: added)

    XCTAssertEqual(state, "loaded")

    _ = await rig.applet.closeCurrentTab()

    let stamp = try XCTUnwrap(rig.applet.closedTabStamps.first)

    _ = rig.applet.reopenTab(stamp: stamp, startingIn: nil, select: true)
    await rig.applet.selected.untilSettled()

    XCTAssertEqual(rig.applet.selected.inlineText, "# Kept ZEBRA\n")
    XCTAssertEqual(rig.applet.selected.content.body, .markdown)
  }

  // MARK: Saved state

  /// Catches a single tab that writes the next version, which an older build would refuse, and
  /// several tabs that write the old one. One tab is the record itself, at version 1 or 2. Several
  /// are a tab list and a selection, at version 3.
  func testTheSavedFormIsTheRecordForOneTabAndTheListForSeveral() async throws {
    let rig = try await rig()

    XCTAssertEqual(rig.applet.describe().version, 1)

    try add("b.pdf", to: rig)

    let saved = rig.applet.describe()

    XCTAssertEqual(saved.version, 3)

    guard case .object(let fields) = saved.payload else { return XCTFail("not an object") }

    XCTAssertEqual(Set(fields.keys), ["tabs", "selected"])
    XCTAssertEqual(fields["selected"], .number(1))

    _ = await rig.applet.closeCurrentTab()

    XCTAssertEqual(rig.applet.describe().version, 1)
  }

  /// Catches a one-tab pane with inline content that writes version 3, which an older build
  /// refuses. The inline marker keeps its own version.
  func testOneTabOfSentMarkdownKeepsVersionTwo() async throws {
    let scratch = try Scratch(self)
    let applet = Harness.applet(startDirectory: scratch.url.path)
    let remoteRig = RemoteRig(applet: applet)

    defer { applet.close() }

    await remoteRig.show("# Notes\n")

    XCTAssertEqual(applet.describe().version, 2)
  }

  /// Catches a restore that loads every tab, or one that builds a view, a watcher, or a helper for
  /// a tab nobody selected. Only the selected tab reads its file at the start. A hidden one builds
  /// no page, watch, helper, or web view until it is first selected, and reads once.
  func testARestoredPaneBuildsOnlyTheSelectedTab() async throws {
    let rig = try await rig(files: ["a.md", "b.md", "c.pdf"])

    rig.applet.select(rig.applet.tabs[0])

    let description = rig.applet.describe()
    let restored = try Harness.restoredDescription(description)

    defer { restored.close() }

    restored.start(origin: .restore)
    await restored.selected.untilSettled()

    XCTAssertEqual(titles(restored), ["a.md", "b.md", "c.pdf"])
    XCTAssertNotNil(restored.tabs[0].content.markdownView)
    XCTAssertTrue(restored.tabs[0].isWatching)

    for hidden in restored.tabs.dropFirst() {
      XCTAssertTrue(hidden.restoreWaitsForStart)
      XCTAssertNil(hidden.content.markdownView, "a hidden tab built a web view")
      XCTAssertNil(hidden.standby)
      XCTAssertFalse(hidden.isWatching, "a hidden tab started a watch")
      XCTAssertEqual(hidden.helperStarts, 0)
      XCTAssertFalse(hidden.loadInFlight)
    }

    restored.select(restored.tabs[1])
    await restored.tabs[1].untilSettled()

    XCTAssertNotNil(restored.tabs[1].content.markdownView)
    XCTAssertTrue(restored.tabs[1].isWatching)
    XCTAssertTrue(restored.tabs[2].restoreWaitsForStart, "a second selection read another tab")
  }

  /// Catches a failed program send into a restored tab nobody has selected that leaves the tab on
  /// its opening state. The failed send drops the tab's pending read, so the first selection reads
  /// nothing and the saved file never shows. Only a send that commits drops the read.
  func testAFailedSendIntoAnUnreadRestoredTabKeepsItsSavedFile() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])

    rig.applet.select(rig.applet.tabs[0])

    let restored = try Harness.restoredDescription(rig.applet.describe())

    defer { restored.close() }

    restored.start(origin: .restore)
    await restored.selected.untilSettled()

    let hidden = restored.tabs[1]

    XCTAssertTrue(hidden.restoreWaitsForStart)

    let missing = rig.scratch.url.appendingPathComponent("missing.md")
    let load = try XCTUnwrap(
      try restored.replaceSource(
        withSent: missing, startDirectory: rig.scratch.url.path, intoTab: hidden.id))

    _ = try? await load.value

    XCTAssertTrue(hidden.restoreWaitsForStart, "a failed send dropped the tab's saved read")

    restored.select(hidden)
    await hidden.untilSettled()

    XCTAssertEqual(hidden.content.pdfView.document?.pageCount, 2)
  }

  /// Catches a restored tab that was never selected and saves back changed, which would lose what an
  /// older or newer build wrote in its record. The saved tree is the one the tab was read from,
  /// with its unknown fields, until the tab changes.
  func testARestoredTabThatWasNeverSelectedSavesBackUnchanged() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])

    rig.applet.select(rig.applet.tabs[0])

    var description = rig.applet.savedDescription()

    guard case .object(var fields) = description.payload,
      case .array(var trees)? = fields["tabs"], case .object(var second) = trees[1]
    else { return XCTFail("not a tab list: \(description.payload)") }

    second["futureField"] = .string("kept")
    trees[1] = .object(second)
    fields["tabs"] = .array(trees)
    description = AppletDescription(
      type: description.type, version: description.version, payload: .object(fields))

    let restored = try Harness.restoredDescription(description)

    defer { restored.close() }

    restored.start(origin: .restore)
    await restored.selected.untilSettled()

    XCTAssertEqual(restored.savedDescription().payload, description.payload)
  }

  /// Catches a payload with one bad entry that restores the others, which drops a file the user
  /// opened. One bad entry refuses the whole pane, and so does a newer version and a selection past
  /// the list. The single-record decoder refuses a tab list, and the pane reads versions 1 and 2.
  func testOneBadEntryRefusesTheWholePaneAndTheDecodersKeepTheirForms() throws {
    let good = try JSONValue(
      encoding: TextViewerDescription(startDirectory: "/d", path: "/d/a.pdf"))
    let bad = JSONValue.object(["path": .string("rel.pdf")])

    for payload in [
      JSONValue.object(["tabs": .array([good, bad]), "selected": .number(0)]),
      .object(["tabs": .array([]), "selected": .number(0)]),
      .object(["tabs": .array([good]), "selected": .number(1)]),
      .object(["selected": .number(0)]),
    ] {
      let description = AppletDescription(type: "text-viewer", version: 3, payload: payload)

      XCTAssertThrowsError(try TextViewerPane(description), "\(payload)") {
        guard case .corrupt? = $0 as? AppletRestoreError else {
          return XCTFail("expected corrupt for \(payload)")
        }
      }
    }

    let newer = AppletDescription(type: "text-viewer", version: 4, payload: .object([:]))

    XCTAssertThrowsError(try TextViewerPane(newer)) {
      XCTAssertEqual($0 as? AppletRestoreError, .newerVersion(found: 4, supported: 3))
    }

    let several = AppletDescription(
      type: "text-viewer", version: 3,
      payload: .object(["tabs": .array([good, good]), "selected": .number(1)]))

    XCTAssertThrowsError(try TextViewerDescription.decode(several))
    XCTAssertEqual(try TextViewerPane(several).tabs.count, 2)
    XCTAssertEqual(try TextViewerPane(several).selected, 1)

    for version in [1, 2] {
      let one = AppletDescription(type: "text-viewer", version: version, payload: good)

      XCTAssertEqual(try TextViewerPane(one).tabs.count, 1)
    }
  }

  /// Catches a saved description that encodes every tab on each check, and a revision that misses a
  /// change. A change check builds no description. A refresh with no change moves nothing. Select,
  /// add, and close each move the revision.
  func testTheRevisionMovesOnEachSavedChangeAndACheckBuildsNothing() async throws {
    let rig = try await rig()
    let applet = rig.applet

    try add("b.pdf", to: rig)
    await settle(applet)

    let builds = applet.payloadBuilds
    let revision = applet.savedStateRevision

    for _ in 0..<50 { _ = applet.savedStateRevision }

    XCTAssertEqual(applet.payloadBuilds, builds)

    applet.selected.refresh()

    XCTAssertEqual(applet.savedStateRevision, revision, "a refresh with no change moved it")

    applet.select(applet.tabs[0])

    XCTAssertNotEqual(applet.savedStateRevision, revision)

    let afterSelect = applet.savedStateRevision

    try add("c.pdf", to: rig)

    XCTAssertNotEqual(applet.savedStateRevision, afterSelect)

    let afterAdd = applet.savedStateRevision
    _ = await applet.closeCurrentTab()

    XCTAssertNotEqual(applet.savedStateRevision, afterAdd)

    _ = applet.savedDescription()

    XCTAssertEqual(applet.undoPartBuilds, 0, "a save built the undo part")
  }

  /// Catches a layout that is not told a tab's own record changed. The revision moves at the report
  /// that follows a change to the selected tab, such as its sidebar, and holds still when the tab
  /// reports with nothing new.
  func testAChangeToTheSelectedTabsRecordMovesTheRevisionAtTheNextReport() async throws {
    let rig = try await rig(files: ["a.md", "b.md"])
    let applet = rig.applet

    applet.selected.refresh()

    let before = applet.savedStateRevision

    applet.selected.refresh()

    XCTAssertEqual(applet.savedStateRevision, before, "a report with nothing new moved it")

    applet.toggleContents()

    XCTAssertNotEqual(applet.savedStateRevision, before, "a saved change moved nothing")
  }

  /// Catches the undo part dropped from a description, and a layout file that carries it. The closed
  /// tabs ride in the undo state only.
  func testTheClosedTabsRideInTheUndoStateAndNeverInThePayload() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])

    _ = await rig.applet.closeCurrentTab()

    let pane = try TextViewerPane(rig.applet.describe())

    XCTAssertEqual(pane.closed.map(\.title), ["b.pdf"])
    XCTAssertNil(rig.applet.savedDescription().undoState)

    let data = try JSONEncoder().encode(rig.applet.savedDescription())

    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("closedTabs"))
  }

  // MARK: Per tab

  /// Catches a notice from a hidden tab that does not say which file it is about. A hidden tab's file
  /// that goes away posts at once and names the file, and its content change waits for the tab's
  /// return.
  func testAHiddenTabsDeletedFilePostsAtOnceAndNamesItsFile() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])
    let hidden = rig.applet.tabs[1]

    rig.applet.select(rig.applet.tabs[0])
    rig.host.forgetSent()

    hidden.fileChanged(
      FileSignature.of(path: rig.scratch.url.appendingPathComponent("gone.pdf").path))

    XCTAssertTrue(
      rig.host.sent.contains { $0.text.contains("\u{201C}b.pdf\u{201D}") }, "\(rig.host.sent)")
  }

  // MARK: Read scope

  /// Catches a read scope checked against the selected tab's file when a caller asks about another
  /// tab. Each tab answers its own file, so two folders give two answers. The pane's own file follows
  /// the selected tab.
  func testEachTabAnswersItsOwnFileForTheReadScope() async throws {
    let rig = try await rig()
    let folder = try Scratch(self)
    let file = try folder.write("z.pdf", data("z.pdf"))
    let first = rig.applet.publishedTabs.first.id
    let second = rig.applet.addTab(opening: file, startDirectory: folder.url.path, for: nil)

    XCTAssertEqual(
      rig.applet.userFileSource(of: first), rig.scratch.url.appendingPathComponent("a.pdf").path)
    XCTAssertEqual(rig.applet.userFileSource(of: second), file.path)
    XCTAssertEqual(rig.applet.userFileSource, file.path)
    XCTAssertNil(rig.applet.userFileSource(of: AppletTabID.make()))
  }

  /// Catches a wait judged by the wrong tab's file, and a handle that one tab's wait reads through
  /// another tab. A wait is judged by the tab its handle belongs to, so the result of a tab outside
  /// the caller's scope loses its landing. A wait that names one tab with the other tab's handle is
  /// told there is no such result, in both directions.
  func testAWaitIsJudgedByItsHandlesOwnTabInBothDirections() async throws {
    let rig = try await rig()
    let elsewhere = try Scratch(self)
    let outside = try elsewhere.write("out.pdf", data("out.pdf"))
    let insideID = rig.applet.publishedTabs.first.id
    let outsideID = rig.applet.addTab(
      opening: outside, startDirectory: elsewhere.url.path, for: nil)

    await settle(rig.applet)

    let remoteRig = RemoteRig(applet: rig.applet)
    let scope = try ReadScope(directories: [rig.scratch.url.path])

    remoteRig.access = ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())

    let remote = rig.applet.remote
    let inHandle = try XCTUnwrap(remote.begin(.find, tab: insideID))
    let outHandle = try XCTUnwrap(remote.begin(.find, tab: outsideID))

    remote.settle(inHandle, .done(RemoteLanding(count: 3)))
    remote.settle(outHandle, .done(RemoteLanding(count: 3)))

    let inFields = await remoteRig.waited(inHandle, tab: insideID)
    let outFields = await remoteRig.waited(outHandle, tab: outsideID)

    XCTAssertEqual(inFields?["count"], .number(3))
    XCTAssertEqual(outFields?["state"], .string("done"))
    XCTAssertNil(outFields?["count"], "a tab outside the scope told its result")

    for (handle, named) in [(inHandle, outsideID), (outHandle, insideID)] {
      let box = remoteRig.send("wait", .object(["handle": .number(Double(handle))]), tab: named)
      let error = await remoteRig.failure(box)

      XCTAssertEqual(error?.code, .notFound)
    }
  }

  /// Catches a capture that shows a title the program's read scope withholds, and one that refuses
  /// the whole pane for it. Tabs in two folders and a caller that reads one: the pane capture
  /// succeeds, the other folder's title is drawn blank and the readable one is not, and a tab
  /// capture that names the other folder's tab is refused.
  func testACaptureBlanksTheTitleOfATabOutsideTheCallersScope() async throws {
    let rig = try await rig()
    let elsewhere = try Scratch(self)
    let outside = try elsewhere.write("out.pdf", data("out.pdf"))
    let insideID = rig.applet.publishedTabs.first.id
    let outsideID = rig.applet.addTab(
      opening: outside, startDirectory: elsewhere.url.path, for: nil)

    await settle(rig.applet)
    rig.applet.select(rig.applet.tabs[0])
    rig.applet.view.layoutSubtreeIfNeeded()

    let grant = AppletCaller(grant: "connection 1")
    let held = try ReadScope(directories: [rig.scratch.url.path])

    func caller(_ scope: ReadScope) -> CaptureCaller {
      CaptureCaller(
        identity: grant,
        access: ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories()))
    }

    let narrow = CaptureRequest(target: .pane, caller: caller(held), scale: 2)
    let wide = CaptureRequest(
      target: .pane,
      caller: caller(try ReadScope(directories: [rig.scratch.url.path, elsewhere.url.path])),
      scale: 2)

    XCTAssertEqual(rig.applet.titlesToBlank(for: narrow), [outsideID])
    XCTAssertFalse(rig.applet.titlesToBlank(for: narrow).contains(insideID))
    XCTAssertTrue(rig.applet.titlesToBlank(for: wide).isEmpty)

    let blanked = try XCTUnwrap(captureNow(rig.applet, narrow)).get()
    let whole = try XCTUnwrap(captureNow(rig.applet, wide)).get()
    let users = try XCTUnwrap(captureNow(rig.applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(
      CapturePixels(whole.image).differences(from: CapturePixels(users.image)), 0,
      "a scope that holds every file changed the image")
    XCTAssertGreaterThan(
      CapturePixels(blanked.image).differences(from: CapturePixels(users.image)), 0,
      "the withheld title was drawn")

    rig.applet.select(rig.applet.tabs[1])

    let tabRequest = CaptureRequest(target: .tab, caller: caller(held), tab: outsideID, scale: 2)

    XCTAssertEqual(captureNow(rig.applet, tabRequest)?.errorValue?.reason, .outsideReadScope)
  }

  // MARK: Commands on a hidden tab

  /// Catches a command that selects the tab it names, and a scroll that reads another tab's
  /// document. A scroll on a hidden tab lands in that tab and never selects it. A tab that shows no
  /// document yet is refused by name.
  func testACommandOnAHiddenTabActsOnThatTabAndNeverSelectsIt() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])
    let remoteRig = RemoteRig(applet: rig.applet)
    let hidden = rig.applet.tabs[1].id

    rig.applet.select(rig.applet.tabs[0])

    let anchor = JSONValue.object([
      "anchor": .object(["kind": .string("page"), "page": .number(1)])
    ])
    let handle = try await remoteRig.requireHandle(remoteRig.send("scroll", anchor, tab: hidden))
    let state = await remoteRig.state(handle, tab: hidden)

    XCTAssertEqual(state, "done")
    XCTAssertEqual(rig.applet.publishedTabs.selected, rig.applet.tabs[0].id)

    let restored = try Harness.restoredDescription(rig.applet.describe())

    defer { restored.close() }

    restored.start(origin: .restore)

    let restoredRig = RemoteRig(applet: restored)
    let refused = await restoredRig.failure(
      restoredRig.send("scroll", anchor, tab: restored.tabs[1].id))

    XCTAssertEqual(refused?.code, .refused)
    XCTAssertEqual(refused?.message, "the tab shows no document")
  }

  /// Catches a pane that keeps one scroll position and one find for all its tabs. A scroll in one
  /// tab and a find in another leave each tab with its own, and a switch between them changes
  /// neither.
  func testEachTabKeepsItsOwnScrollPositionAndFindState() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])
    let remoteRig = RemoteRig(applet: rig.applet)
    let first = rig.applet.tabs[0]
    let second = rig.applet.tabs[1]

    XCTAssertNotNil(remoteRig.window.contentView)

    rig.applet.select(first)
    rig.applet.view.layoutSubtreeIfNeeded()

    let page = JSONValue.object([
      "anchor": .object(["kind": .string("page"), "page": .number(1)])
    ])
    let scroll = try await remoteRig.requireHandle(remoteRig.send("scroll", page, tab: first.id))
    let scrolled = await remoteRig.state(scroll, tab: first.id)

    XCTAssertEqual(scrolled, "done")

    rig.applet.select(second)
    rig.applet.view.layoutSubtreeIfNeeded()

    let find = try await remoteRig.requireHandle(
      remoteRig.send("find", .object(["query": .string("b.pdf")]), tab: second.id))
    let found = await remoteRig.state(find, tab: second.id)

    XCTAssertEqual(found, "done")

    rig.applet.select(first)

    XCTAssertEqual(first.savedRecord.anchor?.page, 1, "the scroll was lost in the switch")
    XCTAssertNotEqual(second.savedRecord.anchor?.page, 1, "the scroll reached another tab")
    XCTAssertEqual(first.finder.state.matchCount, 0, "a find reached another tab")
    XCTAssertGreaterThan(second.finder.state.matchCount, 0)
  }

  // MARK: Failures

  /// Catches a helper that exits in one tab and shows its failure in the pane or in another tab. The
  /// tab whose helper crashed shows the message and no other tab changes. A file decoded in a new
  /// tab afterward decodes again.
  func testAHelperExitInOneTabFailsThatTabOnlyAndOtherTabsDecodeAgain() async throws {
    let rig = try await rig(files: ["a.rtf"])
    let first = rig.applet.tabs[0]
    let crashing = try rig.scratch.write("bad.rtf", DocumentFixtures.fault("crash"))
    let badID = rig.applet.addTab(
      opening: crashing, startDirectory: rig.scratch.url.path, for: nil)
    let failed = try XCTUnwrap(rig.applet.tabByID[badID])

    await failed.untilSettled()

    guard case .message(let text, _, _) = failed.content.body else {
      return XCTFail("the tab whose helper exited shows \(failed.content.body)")
    }

    XCTAssertTrue(text.contains("stopped while reading"), text)
    XCTAssertEqual(first.content.body, .text, "another tab took the failure")
    XCTAssertTrue(first.content.textView.string.contains("Body of a.rtf."))

    let good = try add("c.rtf", to: rig)
    let decoded = try XCTUnwrap(rig.applet.tabByID[good])

    await decoded.untilSettled()

    XCTAssertEqual(decoded.content.body, .text)
    XCTAssertTrue(decoded.content.textView.string.contains("Body of c.rtf."))
    XCTAssertEqual(rig.applet.loadGate.running, 0, "a crashed decode kept its slot")
  }

  /// Catches a web content process that ends in a hidden tab and reports to the selected tab or the
  /// pane. The hidden tab shows the stopped page with Reload, and the selected tab keeps its page.
  func testAWebContentProcessEndReportsToItsOwnTab() async throws {
    let rig = try await rig(files: ["a.md", "b.md"])
    let hidden = rig.applet.tabs[0]
    let shown = rig.applet.tabs[1]

    rig.applet.select(rig.applet.tabs[1])

    XCTAssertEqual(rig.applet.selected.id, shown.id)

    let view = try XCTUnwrap(hidden.content.markdownView)

    view.webViewWebContentProcessDidTerminate(view.webView)

    guard case .message(let text, _, _) = hidden.content.body else {
      return XCTFail("the hidden tab shows \(hidden.content.body)")
    }

    XCTAssertTrue(text.contains("The page for this document stopped"), text)
    XCTAssertEqual(shown.content.body, .markdown, "the selected tab took the end")
    XCTAssertEqual(shown.content.markdownView?.isRendered, true)
  }

  // MARK: Hidden Markdown

  /// Catches a scroll or a find on a rendered Markdown page in a hidden tab that never ends because
  /// its web view sits outside any window. Both run JavaScript in the tab's own page and end with
  /// their handles done, with the selection unchanged.
  func testAScrollAndAFindOnAHiddenRenderedMarkdownTabSettle() async throws {
    let rig = try await rig(files: ["a.pdf", "b.md"])
    let remoteRig = RemoteRig(applet: rig.applet)
    let hidden = try XCTUnwrap(rig.applet.tabs[1])

    rig.applet.select(rig.applet.tabs[0])

    XCTAssertEqual(hidden.content.markdownView?.isRendered, true)
    XCTAssertTrue(hidden.isOffScreen)

    let anchor = JSONValue.object([
      "anchor": .object(["kind": .string("line"), "line": .number(0)])
    ])
    let scroll = try await remoteRig.requireHandle(remoteRig.send("scroll", anchor, tab: hidden.id))
    let scrolled = await remoteRig.state(scroll, tab: hidden.id)

    XCTAssertEqual(scrolled, "done")

    let find = try await remoteRig.requireHandle(
      remoteRig.send("find", .object(["query": .string("body")]), tab: hidden.id))
    let found = await remoteRig.waited(find, tab: hidden.id)

    XCTAssertEqual(found?["state"], .string("done"))
    XCTAssertEqual(rig.applet.publishedTabs.selected, rig.applet.tabs[0].id)
  }

  /// Catches a Markdown render in a hidden tab that never finishes. A web view outside a window may
  /// be throttled, so the hidden tab's page renders parked in the window, in standby mode: under the
  /// body, drawing nothing, taking no hit, no keys, and not an accessibility element. The parked
  /// count equals the renders in flight, and the page comes back to its tab when it settles.
  func testAMarkdownRenderInAHiddenTabSettlesWhileItsPageIsParked() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])
    let remoteRig = RemoteRig(applet: rig.applet)
    let window = remoteRig.window
    let hidden = try XCTUnwrap(rig.applet.tabs[1])

    rig.applet.select(rig.applet.tabs[0])
    hidden.asideRenderBound = .seconds(5)

    XCTAssertEqual(rig.applet.parkingLayer.count, 0)
    XCTAssertNotNil(window.contentView)

    var inFlight: (layer: Int, parked: Int, alpha: CGFloat, hit: NSView?, keys: Bool, ax: Bool)?

    let didPark = expectation(description: "the render parked its page")

    rig.applet.parkingLayer.onParked = { page in
      inFlight = (
        rig.applet.parkingLayer.count, hidden.parkedCount, page.alphaValue,
        page.hitTest(NSPoint(x: 5, y: 5)), page.webView.acceptsFirstResponder,
        page.webView.isAccessibilityElement()
      )

      didPark.fulfill()
    }

    let handle = try await remoteRig.requireHandle(
      remoteRig.send("show-markdown", .object(["text": .string("# Hidden\n")]), tab: hidden.id))

    await fulfillment(of: [didPark], timeout: 30)

    XCTAssertNotNil(inFlight, "the render never parked its page")
    XCTAssertEqual(inFlight?.layer, 1)
    XCTAssertEqual(inFlight?.parked, 1)
    XCTAssertEqual(inFlight?.alpha, 0)
    XCTAssertNil(inFlight?.hit)
    XCTAssertEqual(inFlight?.keys, false)
    XCTAssertEqual(inFlight?.ax, false)

    let state = await remoteRig.state(handle, tab: hidden.id)

    XCTAssertEqual(state, "loaded")
    XCTAssertEqual(hidden.parkedCount, 0)
    XCTAssertEqual(rig.applet.parkingLayer.count, 0)
    XCTAssertEqual(rig.applet.publishedTabs.selected, rig.applet.tabs[0].id)
    XCTAssertTrue(hidden.record.inlineContent)
  }

  /// Catches a restored tab that was never selected and is not off screen, so a program's
  /// `show-markdown` into it renders in a web view outside any window with no park, and the render
  /// may never finish. Off screen follows from the selection, so no call has to mark it.
  func testARestoredTabNobodySelectedParksItsMarkdownRenderAndSettles() async throws {
    let rig = try await rig(files: ["a.pdf", "b.pdf"])

    rig.applet.select(rig.applet.tabs[0])

    let restored = try Harness.restoredDescription(rig.applet.describe())

    defer { restored.close() }

    restored.start(origin: .restore)
    await restored.selected.untilSettled()

    let hidden = restored.tabs[1]
    let remoteRig = RemoteRig(applet: restored)

    XCTAssertTrue(hidden.restoreWaitsForStart)
    XCTAssertTrue(hidden.isOffScreen)
    XCTAssertFalse(restored.selected.isOffScreen)

    var parkedCount: Int?
    let didPark = expectation(description: "the render parked its page")

    restored.parkingLayer.onParked = { _ in
      parkedCount = hidden.parkedCount
      didPark.fulfill()
    }

    hidden.asideRenderBound = .seconds(5)

    let handle = try await remoteRig.requireHandle(
      remoteRig.send("show-markdown", .object(["text": .string("# Hidden\n")]), tab: hidden.id))

    await fulfillment(of: [didPark], timeout: 30)

    guard parkedCount != nil else { return XCTFail("the hidden restored tab never parked") }

    XCTAssertEqual(parkedCount, 1)

    let state = await remoteRig.state(handle, tab: hidden.id)

    XCTAssertEqual(state, "loaded")
    XCTAssertEqual(hidden.parkedCount, 0)
  }

  /// Catches a file that loads Markdown in a tab that went hidden while it loaded. The tab's own
  /// page renders while parked and shows when the tab returns.
  func testAMarkdownFileThatLoadsInAHiddenTabSettlesAndShowsOnReturn() async throws {
    let rig = try await rig()
    let added = try add("b.md", to: rig)
    let hidden = try XCTUnwrap(rig.applet.tabByID[added])

    rig.applet.select(rig.applet.tabs[0])

    await hidden.untilSettled()

    XCTAssertEqual(hidden.content.body, .markdown)
    XCTAssertEqual(hidden.content.markdownView?.isRendered, true)
    XCTAssertEqual(hidden.parkedCount, 0)
    XCTAssertEqual(rig.applet.parkingLayer.count, 0)

    rig.applet.select(hidden)

    XCTAssertEqual(rig.applet.selected.id, added)
    XCTAssertEqual(hidden.content.markdownView?.isStandby, false)
  }
}
