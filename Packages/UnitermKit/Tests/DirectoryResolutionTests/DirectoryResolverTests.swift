import DirectoryTestSupport
import Foundation
import Synchronization
import XCTest

final class DirectoryResolverTests: XCTestCase {
  /// Records the paths a check saw, and answers from a fixed set.
  private final class Recorder: Sendable {
    private let seen = Mutex<[String]>([])

    func record(_ path: String) { seen.withLock { $0.append(path) } }

    var paths: [String] { seen.withLock { $0 } }
  }

  /// A resolver that answers each path from `verdicts`, and "not a folder" for any other.
  private func resolver(_ verdicts: [String: FolderVerdict], seen: Recorder? = nil)
    -> DirectoryResolver
  {
    DirectoryResolver(
      look: { question in
        seen?.record(question.path)

        return verdicts[question.path] ?? .notFolder
      }, home: "/home")
  }

  private func start(_ path: String) -> DirectoryStart {
    .start(ResolvedDirectory.testing(path))
  }

  func testTheReportedDirectoryWinsThenTheStartingOneThenHome() async {
    let resolver = resolver(["/a": .folder, "/b": .folder])

    let reported = await resolver.resolve(DirectoryHint(reported: "/a", starting: "/b"))
    XCTAssertEqual(reported, start("/a"))

    let starting = await resolver.resolve(DirectoryHint(reported: "/gone", starting: "/b"))
    XCTAssertEqual(starting, start("/b"))

    let neither = await resolver.resolve(DirectoryHint(reported: "/gone", starting: "/also-gone"))
    XCTAssertEqual(neither, .start(resolver.home))
    XCTAssertEqual(resolver.home.path, "/home")
  }

  /// A folder that could not be checked must not send a shell to the next folder or to home.
  func testAHintThatCouldNotBeCheckedEndsTheWalk() async {
    let seen = Recorder()
    let resolver = resolver(["/a": .unchecked("Why."), "/b": .folder], seen: seen)

    let first = await resolver.resolve(DirectoryHint(reported: "/a", starting: "/b"))

    XCTAssertEqual(first, .unchecked(path: "/a", reason: "Why."))
    XCTAssertEqual(seen.paths, ["/a"])

    let second = await resolver.resolve(DirectoryHint(reported: "/gone", starting: "/a"))

    XCTAssertEqual(second, .unchecked(path: "/a", reason: "Why."))
  }

  func testAPathThatIsNotAbsoluteIsNeverChecked() async {
    let seen = Recorder()
    let resolver = resolver([:], seen: seen)

    let resolved = await resolver.resolve(DirectoryHint(reported: "me@host:/srv", starting: "rel"))
    XCTAssertEqual(resolved, .start(resolver.home))

    let named = await resolver.check("rel")
    XCTAssertEqual(named, .notFolder)
    XCTAssertEqual(seen.paths, [])
  }

  /// A name that starts with a combining mark makes one character with the slash before it, so a
  /// test by characters would take such a path for a relative one.
  func testAFolderWhoseNameStartsWithACombiningMarkIsAbsolute() async {
    let path = "/\u{301}x"
    let resolver = resolver([path: .folder])

    let checked = await resolver.check(path)
    XCTAssertEqual(checked, .folder(ResolvedDirectory.testing(path)))

    let start = await resolver.panelStart(
      for: path, wait: { try? await Task.sleep(for: .seconds(60)) })
    XCTAssertEqual(start, .folder(ResolvedDirectory.testing(path)))
  }

  func testACheckHasThreeAnswers() async {
    let resolver = resolver(["/here": .folder, "/dead": .unchecked("Why.")])

    let here = await resolver.check("/here")
    XCTAssertEqual(here, .folder(ResolvedDirectory.testing("/here")))

    let gone = await resolver.check("/gone")
    XCTAssertEqual(gone, .notFolder)

    let dead = await resolver.check("/dead")
    XCTAssertEqual(dead, .unchecked("Why."))
  }

  func testAQuestionSaysWhoAsksAndWhetherAUserAskedAgain() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let terminal = Task {
      await resolver.resolve(
        DirectoryHint(reported: "/a"), as: .terminal, again: true)
    }
    await looks.waitForAsked(1)
    looks.answer("/a", .folder)
    _ = await terminal.value

    XCTAssertEqual(
      looks.asked, [FolderQuestion(path: "/a", asker: .terminal, skipsRestartWait: true)])
  }

  // MARK: Sharing and withdrawal

  func testChecksOfOnePathShareOneLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    // An immediate task runs on this thread up to its first suspension, which is the wait for the
    // answer. So each caller has joined by the time its task is made.
    let first = Task.immediate { await resolver.check("/share") }
    let second = Task.immediate { await resolver.check("/share") }
    let third = Task.immediate { await resolver.check("/share") }

    XCTAssertEqual(resolver.waiterCount, 3)

    await looks.waitForAsked(1)
    looks.answer("/share", .folder)

    let answers = await [first.value, second.value, third.value]
    let found = DirectoryCheck.folder(ResolvedDirectory.testing("/share"))

    XCTAssertEqual(answers, [found, found, found])
    XCTAssertEqual(looks.asked.count, 1)
  }

  /// A terminal's check has places of its own, so it never rides on a script's lookup.
  func testATerminalAndAScriptDoNotShareALookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let script = Task.immediate { await resolver.check("/share") }
    let terminal = Task.immediate { await resolver.check("/share", as: .terminal) }

    await looks.waitForAsked(2)
    looks.answer("/share", .folder)
    looks.answer("/share", .folder)
    _ = await (script.value, terminal.value)

    XCTAssertEqual(looks.asked.map(\.asker).sorted { "\($0)" < "\($1)" }, [.other, .terminal])
  }

  func testACancelledCallerStopsWaitingAndTheLastOneWithdrawsTheLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let first = Task.immediate { await resolver.check("/dead") }
    let second = Task.immediate { await resolver.check("/dead") }
    await looks.waitForAsked(1)

    first.cancel()

    let left = await first.value
    XCTAssertEqual(left, .unchecked(DirectoryResolver.cancelledReason))
    XCTAssertEqual(looks.withdrawn, [])
    XCTAssertEqual(resolver.waiterCount, 1)

    second.cancel()
    _ = await second.value

    await looks.waitForWithdrawn(1)
    XCTAssertEqual(looks.withdrawn, ["/dead"])
    XCTAssertEqual(resolver.waiterCount, 0)
  }

  /// A later caller must get a lookup of its own, not the one that was given up.
  func testACallerAfterAWithdrawalStartsANewLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let first = Task.immediate { await resolver.check("/slow") }
    await looks.waitForAsked(1)
    first.cancel()
    _ = await first.value

    let second = Task.immediate { await resolver.check("/slow") }
    await looks.waitForAsked(2)
    looks.answer("/slow", .folder)

    let found = await second.value
    XCTAssertEqual(found, .folder(ResolvedDirectory.testing("/slow")))
  }

  func testACallerCancelledBeforeItAsksStartsNoLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let answer = await Task {
      withUnsafeCurrentTask { $0?.cancel() }

      return await resolver.check("/withdrawn")
    }.value

    XCTAssertEqual(answer, .unchecked(DirectoryResolver.cancelledReason))
    XCTAssertEqual(looks.asked, [])
  }

  // MARK: Panels

  func testAPanelStartsInTheFolderWhenItAnswersInTime() async {
    let resolver = resolver(["/work": .folder])

    let start = await resolver.panelStart(
      for: "/work", wait: { try? await Task.sleep(for: .seconds(3600)) })

    XCTAssertEqual(start, .folder(ResolvedDirectory.testing("/work")))
  }

  func testAPanelThatStoppedWaitingWithdrawsItsLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver(home: "/home")

    let start = await resolver.panelStart(for: "/dead/share", wait: { await looks.waitForAsked(1) })

    XCTAssertEqual(start, .home(resolver.home, because: .didNotAnswer("/dead/share")))

    await looks.waitForWithdrawn(1)
    XCTAssertEqual(looks.withdrawn, ["/dead/share"])

    // A late answer lands in a finished race, and finds no one.
    looks.answer("/dead/share", .folder)
    XCTAssertEqual(resolver.waiterCount, 0)
  }

  /// Catches a caller that no longer wants a panel and leaves the lookup on a dead drive.
  func testACancelledPanelCallerWithdrawsItsLookup() async {
    let looks = HeldLooks()
    let resolver = looks.resolver()

    let start = Task {
      await resolver.panelStart(
        for: "/dead", wait: { try? await Task.sleep(for: .seconds(3600)) })
    }
    await looks.waitForAsked(1)
    start.cancel()

    await looks.waitForWithdrawn(1)

    let answer = await start.value
    XCTAssertEqual(answer, .home(resolver.home, because: .noFolder))
  }

  func testAPanelOpensAtOnceWithTheReasonOfAFolderThatCouldNotBeChecked() async {
    let resolver = resolver(["/dead": .unchecked("Why.")])

    let start = await resolver.panelStart(
      for: "/dead", wait: { try? await Task.sleep(for: .seconds(3600)) })

    XCTAssertEqual(
      start, .home(resolver.home, because: .unchecked(path: "/dead", reason: "Why.")))
  }

  func testAPanelStartsInHomeWithNoMessageForAMissingFolder() async {
    let resolver = resolver([:])

    let start = await resolver.panelStart(
      for: "/gone", wait: { try? await Task.sleep(for: .seconds(3600)) })

    XCTAssertEqual(start, .home(resolver.home, because: .noFolder))
  }

  func testAPanelWithNoFolderNeverChecksAnything() async {
    let seen = Recorder()
    let resolver = resolver([:], seen: seen)

    let none = await resolver.panelStart(for: nil)
    let relative = await resolver.panelStart(for: "relative")

    XCTAssertEqual(none, .home(resolver.home, because: .noFolder))
    XCTAssertEqual(relative, .home(resolver.home, because: .noFolder))
    XCTAssertEqual(seen.paths, [])
  }

  func testHomeNeedsNoCheck() {
    let seen = Recorder()
    let resolver = resolver([:], seen: seen)

    XCTAssertEqual(resolver.home.path, "/home")
    XCTAssertEqual(seen.paths, [])
  }
}
