import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import XCTest

@testable import TerminalApplet
@testable import TerminalSurface

/// Catches the terminal's ID map, its published entries, and the selection drifting from the tab
/// list. A seeded random sequence of opens, runs of opens, closes, multi-closes, reopens,
/// selections, title and directory events, and a start that drops failed tabs runs against one
/// pane. After each step the map, the store, the positions, and the selection agree with the tabs,
/// and a copy built from the reports alone equals the published list.
@MainActor
final class TerminalTabDriftTests: XCTestCase {
  private struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407

      return state
    }
  }

  private var applet: TerminalApplet!
  private var host: RecordingHost!
  private var replayer: TabReportReplayer!
  private var problems: [String] = []

  /// Every ID the pane ever held, so a closed one is checked against the map too.
  private var issued: Set<AppletTabID> = []

  override func tearDown() async throws {
    applet?.close()
  }

  private func assertAgrees(step: Int, file: StaticString = #filePath, line: UInt = #line) {
    let tabs = applet.tabs

    issued.formUnion(tabs.map(\.id))

    XCTAssertEqual(
      applet.tabStore.entries.map(\.id), tabs.map(\.id), "step \(step)", file: file, line: line)
    XCTAssertEqual(
      Set(tabs.map(\.id)).count, tabs.count, "step \(step): an ID repeats", file: file, line: line)

    for (index, tab) in tabs.enumerated() {
      XCTAssertTrue(applet.tabByID(tab.id) === tab, "step \(step)", file: file, line: line)
      XCTAssertEqual(tab.entry.position, index, "step \(step)", file: file, line: line)
      XCTAssertTrue(
        applet.tabStore.entry(for: tab.id) === tab.entry, "step \(step)", file: file, line: line)
    }

    let live = Set(tabs.map(\.id))

    for gone in issued.subtracting(live) {
      XCTAssertNil(
        applet.tabByID(gone), "step \(step): a closed tab is still mapped", file: file, line: line)
      XCTAssertNil(applet.tabStore.entry(for: gone), "step \(step)", file: file, line: line)
    }

    XCTAssertEqual(
      applet.tabStore.selected, applet.selectedTab?.id, "step \(step)", file: file, line: line)
    XCTAssertEqual(
      applet.publishedTabs.all.map(\.title), tabs.map(\.title), "step \(step)", file: file,
      line: line)
    XCTAssertEqual(
      applet.publishedTabs.all.map(\.details), tabs.map { $0.workingDirectory.map { [$0] } ?? [] },
      "step \(step)", file: file, line: line)
    XCTAssertNil(
      replayer.mismatch(against: applet.publishedTabs), "step \(step)", file: file, line: line)
    XCTAssertTrue(problems.isEmpty, "step \(step): \(problems)", file: file, line: line)
  }

  func testARandomSequenceKeepsTheMapTheStoreAndTheReportsAgreeingWithTheTabs() async throws {
    let engine = RefusingTabEngine(refusing: ["/synthetic/bad"])

    host = RecordingHost()
    host.answer = true

    applet = TerminalApplet(
      engine: engine, start: .resolved(.testing("/tmp")),
      directories: DirectoryResolver.testing(home: "/home-x"))
    applet.host = host
    replayer = TabReportReplayer(applet.publishedTabs)

    host.onTabChange = { [unowned self] applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }

    var random = Generator(state: 20_261_209)
    let startsAt = 60

    for step in 0..<300 {
      if step == startsAt {
        applet.start(origin: .user)
        assertAgrees(step: step)
        continue
      }

      let started = step > startsAt

      switch Int.random(in: 0..<8, using: &random) {
      case 0:
        if applet.tabs.count < 40 {
          let bad = !started && Bool.random(using: &random)

          applet.openResolvedTab(in: bad ? "/synthetic/bad" : "/synthetic/tab/\(step)")
        }

      case 1:
        for number in 0..<Int.random(in: 2...5, using: &random) where applet.tabs.count < 40 {
          applet.openResolvedTab(in: "/synthetic/run/\(step)/\(number)")
        }

      case 2:
        let ids = applet.tabs.map(\.id).shuffled(using: &random).prefix(
          Int.random(in: 1...3, using: &random))

        _ = await applet.closeTabs(ids: Array(ids))

      case 3:
        applet.selectTab(at: Int.random(in: 0..<applet.tabs.count, using: &random))

      case 4:
        if started, let stamp = applet.closedTabStamps.first {
          _ = applet.reopenTab(
            stamp: stamp, startingIn: .resolved(.testing("/synthetic/reopened")),
            select: Bool.random(using: &random))
        }

      case 5:
        let index = Int.random(in: 0..<applet.tabs.count, using: &random)

        if started, let session = applet.tabs[index].session as? FakeSession {
          session.onEvent?(.titleChanged("title \(step)"))
        }

      case 6:
        let index = Int.random(in: 0..<applet.tabs.count, using: &random)

        if started, let session = applet.tabs[index].session as? FakeSession {
          session.onEvent?(.workingDirectoryChanged("/synthetic/cwd/\(step)"))
        }

      default:
        _ = applet.selectTab(
          id: applet.tabs[Int.random(in: 0..<applet.tabs.count, using: &random)].id)
      }

      assertAgrees(step: step)
    }

    XCTAssertGreaterThan(applet.tabs.count, 1)
  }
}
