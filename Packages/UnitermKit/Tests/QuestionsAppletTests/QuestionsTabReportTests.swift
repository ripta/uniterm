import AppletTestSupport
import QuestionForm
import XCTest

@testable import AppletKit
@testable import QuestionsApplet

/// What the questions applet tells its host about its tabs. Each test asserts the exact change, and
/// a replayer that keeps a copy from the reports alone must equal the published list after each
/// report. The pane's empty placeholder is a tab with its own ID, so the first open and the last
/// close each swap one tab for another while the count stays one.
@MainActor
final class QuestionsTabReportTests: XCTestCase {
  private let simple = try! FormSpecReader.decode(
    Data(
      """
      {"title": "Settings", "items": [
        {"id": "name", "text": "Name?", "type": "string", "required": true}]}
      """.utf8))

  private var applet: QuestionsApplet!
  private var host: RecordingHost!
  private var replayer: TabReportReplayer!
  private var problems: [String] = []

  private func makeApplet(cap: Int = 3) {
    applet = QuestionsApplet(cap: cap)
    host = RecordingHost()
    applet.host = host

    let clock = FormClock.fixed()

    applet.timeZone = { clock.timeZone }
    applet.calendar = { clock.calendar }
    applet.locale = { clock.locale }
    applet.now = clock.now
    replayer = TabReportReplayer(applet.publishedTabs)
    problems = []

    host.onTabChange = { [unowned self] applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }
  }

  private var reports: [AppletTabChange] { host.tabChangeValues }

  @discardableResult
  private func open(_ key: String) -> AppletTabID? {
    if case .opened(let tab, _) = applet.open(
      simple, for: QuestionsRequester(key: key, name: "Script \(key)"), resolved: { _ in })
    {
      return tab
    }

    return nil
  }

  /// Catches the swap from the empty placeholder to the first question reported as a change to one
  /// tab. The placeholder goes and the question comes in, while the count stays one. The host hears
  /// both halves in one value, and the selection moves.
  func testTheFirstQuestionRemovesThePlaceholderAndInsertsItsTab() throws {
    makeApplet()

    let placeholder = applet.publishedTabs.first.id
    let opened = try XCTUnwrap(open("a"))

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.removed, [placeholder])
    XCTAssertEqual(reports.first?.inserted, [0..<1])
    XCTAssertEqual(reports.first?.selectionMoved, true)
    XCTAssertEqual(applet.publishedTabs.count, 1)
    XCTAssertEqual(applet.publishedTabs.first.id, opened)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches an add among several reported as the whole list. The new tab is appended, and the host
  /// hears its position only.
  func testAnAddAmongSeveralIsOneInsertAtTheEnd() throws {
    makeApplet(cap: 5)
    open("a")
    open("b")
    host.forgetReports()

    let added = try XCTUnwrap(open("c"))

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.inserted, [2..<3])
    XCTAssertEqual(reports.first?.removed, [])
    XCTAssertEqual(applet.publishedTabs.all.last?.id, added)
    XCTAssertEqual(reports.first?.isWholeList, false)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a close among several reported by position, or as the whole list. The host hears the
  /// closed tab's ID.
  func testACloseAmongSeveralNamesTheClosedTab() throws {
    makeApplet(cap: 5)

    let first = try XCTUnwrap(open("a"))

    open("b")
    open("c")
    applet.selectTab(at: 2)
    host.forgetReports()

    applet.closeTab(at: 0)

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.removed, [first])
    XCTAssertEqual(reports.first?.inserted, [])
    XCTAssertEqual(reports.first?.isWholeList, false)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches an eviction at the cap that drops the evicted tab from the host's view or leaves the
  /// new one out. The oldest resolved tab gives way, so the host hears its remove and the new tab's
  /// insert, in one value or across values that together describe it.
  func testAnEvictionAtTheCapNamesTheEvictedTabAndTheNewOne() throws {
    makeApplet(cap: 2)

    let first = try XCTUnwrap(open("a"))

    open("b")

    XCTAssertTrue(applet.discard(tab: first))

    host.forgetReports()

    let added = try XCTUnwrap(open("c"))

    XCTAssertEqual(
      reports.reduce(into: Set<AppletTabID>()) { $0.formUnion($1.removed) }, [first])
    XCTAssertTrue(reports.contains { !$0.inserted.isEmpty })
    XCTAssertEqual(applet.publishedTabs.all.last?.id, added)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches the swap back to the empty placeholder reported as nothing. The last question's tab
  /// goes and the placeholder's tab comes in.
  func testTheLastCloseRemovesTheQuestionAndInsertsThePlaceholder() throws {
    makeApplet()

    let question = try XCTUnwrap(open("a"))

    host.forgetReports()
    applet.end(requester: "a")

    XCTAssertEqual(applet.publishedTabs.count, 1)
    XCTAssertNotEqual(applet.publishedTabs.first.id, question)
    XCTAssertEqual(
      reports.reduce(into: Set<AppletTabID>()) { $0.formUnion($1.removed) }, [question])
    XCTAssertTrue(reports.contains { $0.inserted == [0..<1] })
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a report sent out of order. A host that answers the applet's change callback by
  /// opening another form re-enters the applet. The nested report must not reach the host ahead of
  /// the older one, or a positional insert lands in a list that lacks the tabs before it.
  func testAReportIsNotOvertakenByOneFromAHostCallbackThatReentersTheApplet() throws {
    makeApplet(cap: 5)

    var reentered = false

    host.onChange = { [unowned self] _ in
      guard !reentered else { return }

      reentered = true
      open("b")
    }

    open("a")

    XCTAssertTrue(reentered)
    XCTAssertEqual(applet.publishedTabs.count, 2)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
    XCTAssertNil(replayer.mismatch(against: applet.publishedTabs))
  }
}
