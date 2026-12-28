import AppletFixtures
import AppletTestSupport
import SourceAccess
import XCTest

@testable import AppletKit

/// Holds an answer until a test lets it go, so a test orders two steps without a sleep.
private actor Latch {
  private var continuation: CheckedContinuation<Void, Never>?
  private var isOpen = false

  func wait() async {
    if isOpen { return }

    await withCheckedContinuation { continuation = $0 }
  }

  func open() {
    isOpen = true
    continuation?.resume()
    continuation = nil
  }
}

/// The shared pieces a viewer with several tabs is built from, proved on a fixture that adopts them.
/// The built-in viewers adopt them too, and each has its own tests. These prove the rules on their
/// own.
@MainActor
final class ViewerTabsTests: XCTestCase {
  private let grant = AppletCaller(grant: "connection 1")
  private let other = AppletCaller(grant: "connection 2")

  private func file(_ name: String) -> URL { URL(fileURLWithPath: "/synthetic/\(name)") }

  /// Catches an add that lands before the add made earlier. The first file's start directory
  /// answers last, and the tabs still sit in the order the opens were made, none superseded.
  func testRapidAddsMakeOneTabEachInTheOrderMade() async {
    let adds = SourceAdds()
    let latch = Latch()
    let (answers, answered) = AsyncStream.makeStream(of: Void.self)
    var landed: [String] = []

    let lookup: SourceStartLookup = { url in
      if url.lastPathComponent == "a" {
        await latch.wait()
      } else {
        answered.yield()
      }

      return .directory("/")
    }

    let tasks = ["a", "b", "c"].map { name in
      adds.enqueue(file(name), lookingWith: lookup) { url, _ in
        landed.append(url.lastPathComponent)
      }
    }

    XCTAssertEqual(adds.waiting, 3)

    var seen = 0

    for await _ in answers {
      seen += 1

      if seen == 2 { break }
    }

    XCTAssertEqual(landed, [], "an add landed before the add made earlier")

    await latch.open()

    for task in tasks { await task.value }

    XCTAssertEqual(landed, ["a", "b", "c"])
    XCTAssertEqual(adds.waiting, 0)
  }

  /// Catches a cancel that leaves a waiting add to land in a pane that is closing.
  func testCancelDropsTheAddsStillWaiting() async {
    let adds = SourceAdds()
    var landed: [String] = []

    let latch = Latch()

    let lookup: SourceStartLookup = { _ in
      await latch.wait()

      return .directory("/")
    }

    let task = adds.enqueue(file("a"), lookingWith: lookup) { url, _ in
      landed.append(url.lastPathComponent)
    }

    adds.cancel()
    await latch.open()
    await task.value

    XCTAssertEqual(landed, [])
  }

  /// Catches one tab's load dropping what another tab posted, and a hidden tab's notice that does
  /// not say which file it is about.
  func testNoticesAreKeptPerTabAndAHiddenTabNamesItsFile() {
    var notices = TabNotices()
    let one = AppletTabID.make()
    let two = AppletTabID.make()
    let notice = AppletNotice(.warning, "rows cut")

    XCTAssertEqual(
      notices.unposted([notice], for: one, file: "a.csv", isSelected: true).map(\.text),
      ["rows cut"])
    XCTAssertEqual(
      notices.unposted([notice], for: two, file: "b.csv", isSelected: false).map(\.text),
      ["\u{201C}b.csv\u{201D}: rows cut"])

    XCTAssertTrue(notices.unposted([notice], for: one, file: "a.csv", isSelected: true).isEmpty)

    notices.reset(two)

    XCTAssertTrue(notices.unposted([notice], for: one, file: "a.csv", isSelected: true).isEmpty)
    XCTAssertEqual(
      notices.unposted([notice], for: two, file: "b.csv", isSelected: false).count, 1)

    notices.forget(two)

    XCTAssertEqual(notices.tabCount, 1)
  }

  /// Catches a hand-over that gives away tabs the user adds later, a grant end that leaves a
  /// program owning a tab, and a reopened tab that keeps its old owner.
  func testOwnersFollowHandOverGrantEndAndReopen() {
    let viewer = TabbedViewerFixture()
    let first = viewer.publishedTabs.first.id

    XCTAssertNil(viewer.tabOwner(of: first), "a tab the user opened is the user's")

    viewer.handOverTabs(to: grant)

    XCTAssertEqual(viewer.tabOwner(of: first), grant)

    let mine = viewer.addTab(opening: file("mine"), startDirectory: "/", for: nil)
    let theirs = viewer.addTab(opening: file("theirs"), startDirectory: "/", for: grant)

    XCTAssertNil(viewer.tabOwner(of: mine), "a tab the user adds later stays the user's")
    XCTAssertEqual(viewer.tabOwner(of: theirs), grant)

    viewer.closeTab(theirs)

    let back = viewer.reopenClosedTab()

    XCTAssertNotNil(back)
    XCTAssertNil(back.flatMap { viewer.tabOwner(of: $0) }, "a reopened tab is the user's")

    viewer.handOverTabs(to: other)
    viewer.grantDidEnd(grant)

    XCTAssertEqual(viewer.tabOwner(of: first), other, "another grant's tabs stay")

    viewer.grantDidEnd(other)

    XCTAssertNil(viewer.tabOwner(of: first))
  }

  /// Catches a send that falls back to the selected tab, and a send into a hidden tab that selects
  /// it.
  func testASendFillsTheNamedHiddenTabAndLeavesTheSelection() throws {
    let viewer = TabbedViewerFixture()
    let first = viewer.publishedTabs.first.id

    viewer.addTab(opening: file("second"), startDirectory: "/", for: grant)

    let selected = viewer.publishedTabs.selected

    XCTAssertNotEqual(selected, first)

    _ = try viewer.replaceSource(
      withSent: file("sent"), startDirectory: "/", intoTab: first)

    XCTAssertEqual(viewer.files[first], "/synthetic/sent")
    XCTAssertEqual(viewer.files[selected], "/synthetic/second")
    XCTAssertEqual(viewer.publishedTabs.selected, selected)

    XCTAssertThrowsError(
      try viewer.replaceSource(
        withSent: file("x"), startDirectory: "/", intoTab: AppletTabID.make())
    ) { XCTAssertEqual($0 as? UnknownTabError, UnknownTabError()) }
  }

  /// Catches a command that names no tab, or an unknown one, being answered by the selected tab.
  func testACommandMustNameAnOpenTab() throws {
    let viewer = TabbedViewerFixture()
    let none = ValidatedAppletCommand(name: "wait", arguments: [:], tab: nil)
    let gone = ValidatedAppletCommand(name: "wait", arguments: [:], tab: AppletTabID.make())

    XCTAssertThrowsError(try viewer.namedTab(of: none)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .badArgument)
    }

    XCTAssertThrowsError(try viewer.namedTab(of: gone)) {
      XCTAssertEqual(($0 as? AppletCommandError)?.code, .notFound)
    }

    let named = ValidatedAppletCommand(
      name: "wait", arguments: [:], tab: viewer.publishedTabs.first.id)

    XCTAssertEqual(try viewer.namedTab(of: named), viewer.publishedTabs.first.id)
  }

  /// Catches an owner kept for a tab that closed, and a reopened tab that gets its old owner back.
  /// The tab comes back under its old ID, so only the shared prune on the close report keeps the
  /// old owner from returning.
  func testAClosedTabsOwnerIsForgottenAndAReopenedTabIsTheUsers() throws {
    let viewer = TabbedViewerFixture()
    let host = RecordingHost()

    viewer.host = host

    let theirs = viewer.addTab(opening: file("theirs"), startDirectory: "/", for: grant)

    XCTAssertEqual(viewer.tabOwner(of: theirs), grant)

    viewer.closeTab(theirs)

    XCTAssertNil(viewer.tabOwner(of: theirs), "a closed tab kept its owner")

    let back = try XCTUnwrap(viewer.reopenClosedTab())

    XCTAssertEqual(back, theirs, "the fixture brings the tab back under its old ID")
    XCTAssertNil(viewer.tabOwner(of: back), "a reopened tab is the user's")
  }

  /// Catches a report that names a tab by position and drifts from the list. Every change goes
  /// through the store's drained report. A host that applies the reports to its own copy ends with
  /// the published list after an add, a select, a send's retitle, a close, and a reopen.
  func testEveryChangeReachesTheHostAsTheStoresOwnReport() throws {
    let viewer = TabbedViewerFixture()
    let host = RecordingHost()
    let replayer = TabReportReplayer(viewer.publishedTabs)
    var problems: [String] = []

    viewer.host = host
    host.onTabChange = { applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }

    let first = viewer.publishedTabs.first.id
    let second = viewer.addTab(opening: file("second"), startDirectory: "/", for: grant)
    let third = viewer.addTab(opening: file("third"), startDirectory: "/", for: grant)

    viewer.select(first)
    _ = try viewer.replaceSource(withSent: file("sent"), startDirectory: "/", intoTab: second)
    viewer.closeTab(third)
    viewer.reopenClosedTab()

    XCTAssertEqual(host.tabChanges, 6)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
    XCTAssertEqual(replayer.tabs.map(\.id), viewer.publishedTabs.all.map(\.id))
    XCTAssertEqual(replayer.tabs.map(\.title), viewer.publishedTabs.all.map(\.title))
    XCTAssertEqual(replayer.selected, viewer.publishedTabs.selected)
    XCTAssertFalse(
      host.tabChangeValues.contains { $0.isWholeList }, "a report named the whole list")
  }

  /// Catches a viewer that gained tabs and kept the single-tab defaults. The read check answers
  /// as for a file outside every scope, and a send into any tab changes nothing.
  func testTheSingleTabDefaultsFailClosedForAViewerWithSeveralTabs() throws {
    let scope = try ReadScope(directories: ["/synthetic"])
    let access = ReadAccess(scope: scope)
    let viewer = ForgetfulViewerFixture()
    let first = viewer.publishedTabs.first.id

    viewer.userFileSource = "/synthetic/a.txt"

    XCTAssertTrue(viewer.mayShow(access, tab: first), "one tab answers with its file")

    _ = try viewer.replaceSource(withSent: file("x"), startDirectory: "/", intoTab: first)

    XCTAssertEqual(viewer.replaced, 1)

    viewer.addTab(title: "Second")

    XCTAssertFalse(viewer.mayShow(access, tab: first), "the default vouched for a tab of several")
    XCTAssertFalse(viewer.mayShow(access, tab: viewer.publishedTabs.selected))

    XCTAssertThrowsError(
      try viewer.replaceSource(withSent: file("y"), startDirectory: "/", intoTab: first)
    ) { XCTAssertEqual($0 as? UnknownTabError, UnknownTabError()) }

    XCTAssertEqual(
      viewer.replaced, 1, "the default replaced a document of a pane with several tabs")
  }

  /// Catches a capture that draws the title of a tab the program may not read, and a capture that
  /// is refused for it. The pane capture runs the fixture's production capture path. The bar draws
  /// the outside tab's title blank inside the render. The user's own capture draws every title.
  func testACaptureDrawsABlankTitleForATabOutsideTheReadScope() throws {
    let scope = try ReadScope(directories: ["/synthetic"])
    let viewer = TabbedViewerFixture()

    viewer.show(file: "/synthetic/inside.md")

    let outside = viewer.addTab(
      opening: URL(fileURLWithPath: "/private/secret.md"), startDirectory: "/", for: grant)
    let inside = viewer.publishedTabs.first.id

    viewer.select(inside)

    var result: CaptureResult?
    let program = CaptureCaller(identity: grant, access: ReadAccess(scope: scope))

    viewer.capture(CaptureRequest(target: .pane, caller: program)) { result = $0 }

    guard case .success? = result else {
      return XCTFail("the capture was refused: \(String(describing: result))")
    }

    XCTAssertEqual(viewer.capturedTitles[inside], "inside.md")
    XCTAssertEqual(
      viewer.capturedTitles[outside], "", "the image carries a title outside the scope")

    viewer.capture(CaptureRequest(target: .pane)) { result = $0 }

    XCTAssertEqual(viewer.capturedTitles[outside], "secret.md", "the user's capture was blanked")
  }

  /// Catches a program-facing summary that does not promise a tab beside a file. The summary says
  /// `open` adds a tab, and says what changes a tab's file instead.
  func testTheOpenSchemaStatesTheAddBesideRule() {
    let summary = ViewerOpen.schema(opening: "a file", example: "/a").summary

    XCTAssertTrue(summary.contains("Adds the file as a new tab beside"), summary)
    XCTAssertTrue(summary.contains("Use send"), summary)
  }
}
