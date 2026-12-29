import Darwin
import Foundation
import LookupWire
import XCTest

@testable import LookupPool

/// The pool's rules, over helpers that do what each test says, on a clock that the test moves.
final class LookupPoolTests: XCTestCase {
  private let wait = LookupPoolLimits().stuckAfter

  // MARK: One drive does not hold back another

  /// Catches a drive whose calls are all stuck taking places, or a helper, from another.
  func testAStuckDriveDoesNotDelayAnother() {
    let rig = Rig()

    for index in 0..<20 { _ = rig.info("/Volumes/share/\(index)") }

    let share = rig.greeted(0)

    XCTAssertEqual(rig.sent(share).count, 6)

    let found = rig.info("/Users/a")
    let local = rig.greeted(1)
    let asked = rig.sent(local)

    XCTAssertEqual(asked.map(\.summary), ["info /Users/a"])

    local.reply(.info(request: asked[0].request, info: .fake()))
    rig.pool.settle()

    XCTAssertEqual(found.all, ["yes folder /Users/a"])
  }

  /// Catches two volumes of the startup disk that get helpers of their own, or two mounts that
  /// share one.
  func testEachMountHasOneHelperAndTheStartupDiskIsOne() {
    let rig = Rig()

    rig.mounts.table = [
      .root, .data,
      .fake("/System/Volumes/Preboot", identifier: 9, type: "apfs", isLocal: true), .share, .other,
    ]

    for path in [
      "/Users/a", "/System/Volumes/Preboot/b", "/Volumes/share/c", "/Volumes/other/d",
      "/Volumes/share/e",
    ] {
      _ = rig.info(path)
    }

    XCTAssertEqual(rig.helpers.count, 3)
  }

  // MARK: Routing

  /// Catches a path to a network drive that reaches the local helper because its case or its
  /// Unicode form differs from the mount table's, or because it goes through the data volume.
  func testAMountPointMatchesInAnyCaseAndFormAndTheExactBytesAreSent() {
    let rig = Rig()

    rig.mounts.table = [.root, .data, .fake("/Volumes/Caf\u{e9}", identifier: 5)]

    let paths = [
      "/Volumes/Caf\u{e9}/a", "/volumes/CAF\u{c9}/b", "/Volumes/Cafe\u{301}/c",
      "/System/Volumes/Data/volumes/caf\u{e9}/d", "//Volumes//./Caf\u{e9}/e",
    ]

    for path in paths { _ = rig.info(path) }

    XCTAssertEqual(rig.helpers.count, 1)

    let share = rig.greeted(0)
    let sent = rig.sent(share)

    XCTAssertEqual(
      sent.map { Data($0.summary.utf8) }, paths.map { Data("info \($0)".utf8) })
  }

  /// Catches a name that is not UTF-8 repaired on its way through the pool.
  func testAPathThatIsNotTextIsSentAsItIs() {
    let rig = Rig()
    let bytes = Data("/Volumes/share/".utf8) + Data([0xFF, 0xFE])

    _ = rig.ask(.list(LookupPath(bytes: bytes)!, watch: nil))

    let share = rig.greeted(0)

    guard case .list(_, _, let path, _) = rig.sent(share)[0] else { return XCTFail() }

    XCTAssertEqual(path.bytes, bytes)
  }

  /// Catches a link on the local disk followed by the local helper into a drive that no longer
  /// answers. Each step goes to the helper of the volume it leads to.
  func testALinkToAShareIsFollowedOnTheSharesHelper() {
    let rig = Rig()
    let found = rig.info("/Users/a/link")
    let local = rig.greeted(0)
    let asked = rig.sent(local)

    local.reply(
      .info(request: asked[0].request, info: .fake(.link, target: "/Volumes/share/inner")))
    XCTAssertEqual(rig.sent(local), [])

    let share = rig.greeted(1)
    let shared = rig.sent(share)

    XCTAssertEqual(shared.map(\.summary), ["info /Volumes/share/inner"])
    share.reply(.info(request: shared[0].request, info: .fake()))
    rig.pool.settle()

    XCTAssertEqual(rig.sent(local), [])
    XCTAssertEqual(found.all, ["yes folder /Volumes/share/inner"])
  }

  /// Catches a link on the way to a path that fails the lookup, or a relative target joined to the
  /// wrong folder.
  func testALinkOnTheWayIsFollowedFromItsFolder() {
    let rig = Rig()
    let found = rig.list("/a/link/c")
    let local = rig.greeted(0)
    var asked = rig.sent(local)

    local.reply(.failed(request: asked[0].request, failure: .posix(ELOOP)))

    for (path, info) in [
      ("info /a", LookupInfo.fake()), ("info /a/link", .fake(.link, target: "b")),
    ] {
      asked = rig.sent(local)
      XCTAssertEqual(asked.map(\.summary), [path])
      local.reply(.info(request: asked[0].request, info: info))
    }

    asked = rig.sent(local)
    XCTAssertEqual(asked.map(\.summary), ["list /a/b/c"])
    local.folder(asked[0].request)
    local.reply(.listed(request: asked[0].request))
    rig.pool.settle()

    XCTAssertEqual(found.all, ["opened", "yes listed /a/b/c"])
  }

  /// Catches `..` dropped from the text, which after a link names another folder, and which can
  /// send a path to a share to the local helper.
  func testDotDotIsResolvedAfterTheNamesBeforeIt() {
    let rig = Rig()
    let found = rig.info("/a/link/../c")
    let local = rig.greeted(0)

    for (path, info) in [
      ("info /a", LookupInfo.fake()), ("info /a/link", .fake(.link, target: "/x/y")),
      ("info /x", .fake()), ("info /x/y", .fake()), ("info /x/c", .fake()),
    ] {
      let asked = rig.sent(local)

      XCTAssertEqual(asked.map(\.summary), [path])
      local.reply(.info(request: asked[0].request, info: info))
    }

    rig.pool.settle()

    XCTAssertEqual(found.all, ["yes folder /x/c"])
  }

  /// Catches a link whose cost grows with the depth of its target. A drag waits half a second, and
  /// may carry hundreds of links to deep targets.
  func testADeepAbsoluteTargetTakesOneCall() throws {
    let rig = Rig()
    let found = rig.info("/Users/a/link")
    let local = rig.greeted(0)
    let target = "/b/c/d/e/f/g/h/i/j/k/l/m"
    var asked = rig.sent(local)

    local.reply(
      .info(request: try XCTUnwrap(asked.first).request, info: .fake(.link, target: target)))
    asked = rig.sent(local)
    XCTAssertEqual(asked.map(\.summary), ["info \(target)"])

    local.reply(.info(request: try XCTUnwrap(asked.first).request, info: .fake(.regularFile)))
    rig.pool.settle()

    XCTAssertEqual(rig.sent(local), [])
    XCTAssertEqual(found.all, ["yes regularFile \(target)"])
  }

  /// Catches a target with a link on its way, such as one under /tmp, walked to its end once that
  /// link is read. The refused first try is not a link followed.
  func testALinkOnTheWayOfATargetCostsNoMoreForADeeperOne() throws {
    var limits = LookupPoolLimits()
    limits.links = 2

    let rig = Rig(limits: limits)
    let found = rig.info("/Users/a/link")
    let local = rig.greeted(0)
    var asked = rig.sent(local)

    local.reply(
      .info(request: try XCTUnwrap(asked.first).request, info: .fake(.link, target: "/tmp/b/c/d")))
    asked = rig.sent(local)
    XCTAssertEqual(asked.map(\.summary), ["info /tmp/b/c/d"])
    local.reply(.failed(request: try XCTUnwrap(asked.first).request, failure: .posix(ELOOP)))

    asked = rig.sent(local)
    XCTAssertEqual(asked.map(\.summary), ["info /tmp"])
    local.reply(
      .info(request: try XCTUnwrap(asked.first).request, info: .fake(.link, target: "private/tmp")))

    asked = rig.sent(local)
    XCTAssertEqual(asked.map(\.summary), ["info /private/tmp/b/c/d"])
    local.reply(.info(request: try XCTUnwrap(asked.first).request, info: .fake()))
    rig.pool.settle()

    XCTAssertEqual(found.all, ["yes folder /private/tmp/b/c/d"])
  }

  /// Catches a target on a share mounted inside another share sent whole, which would take the
  /// inner share's helper through the outer one before the outer one has answered.
  func testATargetInsideAMountInsideAnotherIsWalked() throws {
    let rig = Rig()

    rig.mounts.table = [
      .root, .data, .share, .fake("/Volumes/share/nested", identifier: 7),
    ]

    let found = rig.info("/Users/a/link")
    let local = rig.greeted(0)
    let asked = rig.sent(local)

    local.reply(
      .info(
        request: try XCTUnwrap(asked.first).request,
        info: .fake(.link, target: "/Volumes/share/nested/x")))

    XCTAssertEqual(rig.sent(local).map(\.summary), ["info /Volumes"])
    XCTAssertEqual(rig.helpers.count, 1)
    XCTAssertEqual(found.all, [])
  }

  /// Catches a link's target under an automount sent whole, which would take the automount's helper
  /// into the share it mounts.
  func testATargetUnderAnAutomountIsWalked() throws {
    let rig = Rig()
    rig.mounts.table = [.root, .data, .automount]

    let found = rig.info("/Users/a/link")
    let local = rig.greeted(0)
    let asked = rig.sent(local)

    local.reply(
      .info(
        request: try XCTUnwrap(asked.first).request,
        info: .fake(.link, target: "/home/u/a/b")))

    XCTAssertEqual(rig.sent(local).map(\.summary), [])
    XCTAssertEqual(rig.sent(rig.greeted(1)).map(\.summary), ["info /home"])
    XCTAssertEqual(found.all, [])
  }

  /// Catches a path under an automount sent whole before its share is mounted, so that a share that
  /// does not answer holds the automount's helper beyond the one name that mounts it.
  func testAPathUnderAnAutomountMovesToItsSharesHelper() throws {
    let rig = Rig()
    rig.mounts.table = [.root, .data, .automount]

    let found = rig.info("/home/u/a/b")
    let outer = rig.greeted(0)

    for name in ["info /home", "info /home/u"] {
      let asked = rig.sent(outer)
      XCTAssertEqual(asked.map(\.summary), [name])

      if name == "info /home/u" { rig.mounts.table?.append(.automounted) }

      outer.reply(.info(request: try XCTUnwrap(asked.first).request, info: .fake()))
    }

    XCTAssertEqual(rig.sent(outer).map(\.summary), [])

    let share = rig.greeted(1)

    for name in ["info /home/u/a", "info /home/u/a/b"] {
      let asked = rig.sent(share)
      XCTAssertEqual(asked.map(\.summary), [name])
      share.reply(.info(request: try XCTUnwrap(asked.first).request, info: .fake()))
    }

    rig.pool.settle()

    XCTAssertEqual(found.all, ["yes folder /home/u/a/b"])
  }

  /// Catches a share that is already mounted stepped to, only because an automount mounted it.
  func testAPathInAMountedAutomountedShareGoesWhole() {
    let rig = Rig()
    rig.mounts.table = [.root, .data, .automount, .automounted]

    _ = rig.info("/home/u/a/b")

    XCTAssertEqual(rig.sent(rig.greeted(0)).map(\.summary), ["info /home/u/a/b"])
  }

  /// Catches links that lead to each other followed without end.
  func testALinkLoopEnds() {
    let rig = Rig()
    let found = rig.info("/loop")
    let local = rig.greeted(0)
    var turns = 0

    while turns < 100 {
      let asked = rig.sent(local)

      guard !asked.isEmpty else { break }

      turns += 1
      local.reply(.info(request: asked[0].request, info: .fake(.link, target: "/loop")))
    }

    XCTAssertEqual(turns, LookupPoolLimits().links + 1)
    XCTAssertEqual(found.all, ["no \(ELOOP)"])
  }

  /// Catches a server that did not answer reported as a path that is not there.
  func testOnlyAFileSystemsOwnRefusalIsANo() {
    let cases: [(Int32, Bool)] = [
      (ENOENT, true), (ENOTDIR, true), (EACCES, true), (EPERM, true), (ETIMEDOUT, false),
      (EIO, false), (ESTALE, false), (ENXIO, false), (EHOSTUNREACH, false),
    ]

    for (code, isNo) in cases {
      let rig = Rig()
      let found = rig.info("/a")
      let local = rig.greeted(0)

      local.reply(.failed(request: rig.sent(local)[0].request, failure: .posix(code)))
      rig.pool.settle()

      XCTAssertEqual(found.all, [isNo ? "no \(code)" : "unchecked failed(\(code))"], "\(code)")
    }
  }

  func testAnUnreadableMountTableLeavesTheLookupUnchecked() {
    let rig = Rig()

    rig.mounts.table = nil

    XCTAssertEqual(rig.info("/a").all, ["unchecked mountTableUnreadable"])
    XCTAssertEqual(rig.helpers.count, 0)
  }

  /// Catches a share that stopped answering named by nothing, or by its path, and the startup disk
  /// named at all.
  func testAShareThatDoesNotAnswerIsNamedAsFinderNamesIt() {
    let rig = Rig()
    let found = rig.info("/Volumes/share/a")
    let share = rig.greeted(0)

    share.reply(.failed(request: rig.sent(share)[0].request, failure: .posix(EIO)))
    rig.pool.settle()

    XCTAssertEqual(found.all, ["unchecked failed(\(EIO)) on \u{201C}share\u{201D}"])
    XCTAssertEqual(
      LookupUnchecked.onDrive("\u{201C}share\u{201D}", .failed(EIO)).message,
      "The drive \u{201C}share\u{201D} is not answering.")

    let near = rig.info("/a")
    let local = rig.greeted(1)

    local.reply(.failed(request: rig.sent(local)[0].request, failure: .posix(EIO)))
    rig.pool.settle()

    XCTAssertEqual(near.all, ["unchecked failed(\(EIO))"])
  }

  /// Catches a link into a share that names no drive, and a name said for the drive that holds the
  /// link.
  func testALookupStillOutNamesTheDriveItHasReached() {
    let rig = Rig()
    let path = LookupPath("/Users/a/link/file")!

    XCTAssertNil(rig.pool.drive(waitingOn: path))

    let found = rig.info("/Users/a/link/file")
    let local = rig.greeted(0)

    XCTAssertEqual(rig.pool.drive(waitingOn: path), .unnamed)

    local.reply(
      .linked(
        request: rig.sent(local)[0].request,
        link: LookupLink(name: 2, target: Data("/Volumes/share/inner".utf8))))

    XCTAssertEqual(rig.pool.drive(waitingOn: path), .named("share"))

    rig.withdraw(found)

    XCTAssertNil(rig.pool.drive(waitingOn: path))
  }

  // MARK: Stuck helpers

  /// Catches a helper ended while somebody still waits on it, however long, or ended at once, or
  /// never.
  func testAHelperIsEndedOnlyOnceNobodyWaitsAndItsLookupStaysOut() {
    let rig = Rig()
    let first = rig.info("/Volumes/share/a")
    let second = rig.info("/Volumes/share/b")
    let share = rig.greeted(0)

    XCTAssertEqual(rig.sent(share).count, 2)

    rig.withdraw(first)
    XCTAssertEqual(rig.sent(share).map(\.summary), ["withdraw"])
    rig.advance(.seconds(600))
    XCTAssertFalse(share.isKilled)

    rig.withdraw(second)
    rig.advance(wait - .milliseconds(1))
    XCTAssertFalse(share.isKilled)

    rig.advance(.milliseconds(1))
    XCTAssertTrue(share.isKilled)
    XCTAssertEqual(first.all, [])
    XCTAssertEqual(second.all, [])
  }

  /// Catches a helper ended although its withdrawn lookup came back, or for having no work.
  func testAHelperWhoseWithdrawnLookupReturnsStaysAndSoDoesAnIdleOne() {
    let rig = Rig()
    let found = rig.info("/Volumes/share/a")
    let share = rig.greeted(0)
    let request = rig.sent(share)[0].request

    rig.withdraw(found)
    rig.advance(wait - .milliseconds(100))
    share.reply(.withdrawn(request: request))
    rig.advance(.seconds(600))

    XCTAssertFalse(share.isKilled)
    XCTAssertEqual(rig.helpers.count, 1)
  }

  /// Catches a wait that runs on while a new lookup waits on the drive.
  func testANewLookupStopsTheWaitAndItStartsAgainWhenThatOneLeaves() {
    let rig = Rig()
    let first = rig.info("/Volumes/share/a")
    let share = rig.greeted(0)

    rig.withdraw(first)
    rig.advance(.seconds(1))

    let second = rig.info("/Volumes/share/b")

    rig.advance(.seconds(60))
    XCTAssertFalse(share.isKilled)

    rig.withdraw(second)
    rig.advance(wait - .milliseconds(1))
    XCTAssertFalse(share.isKilled)
    rig.advance(.milliseconds(1))
    XCTAssertTrue(share.isKilled)
  }

  /// Catches a helper stuck in its own start: never ended, or ended while somebody waits.
  func testAHelperThatNeverSaysHelloIsEndedOnlyOnceNobodyWaits() {
    let rig = Rig()
    let found = rig.info("/Volumes/share/a")
    let share = rig.helpers[0]

    rig.advance(.seconds(600))
    XCTAssertFalse(share.isKilled)

    rig.withdraw(found)
    rig.advance(wait)
    XCTAssertTrue(share.isKilled)
  }

  // MARK: An ended helper that does not exit

  /// Ends the share's helper for being stuck, and leaves it not exited.
  private func endStuckHelper(_ rig: Rig, of path: String = "/Volumes/share/stuck") -> FakeHelper {
    let found = rig.info(path)
    let index = rig.helpers.count - 1
    let helper = rig.greeted(index)

    rig.withdraw(found)
    rig.advance(wait)
    XCTAssertTrue(helper.isKilled)
    helper.emit(.closed)

    return helper
  }

  /// Catches a second helper for a drive whose ended one remains, a pane answered or forgotten
  /// while it waits, and a request with no pane kept waiting.
  func testWhileAnEndedHelperRemainsAPaneWaitsAndARequestWithNoPaneIsRefused() {
    let rig = Rig()
    let ended = endStuckHelper(rig)
    let pane = rig.info("/Volumes/share/a")
    let early = rig.info("/Volumes/share/b", for: .noPane)

    // An exit can take a moment, so nothing is refused yet.
    XCTAssertEqual(early.all, [])

    ended.emit(.exitDelayed)
    rig.pool.settle()

    let late = rig.info("/Volumes/share/c", for: .noPane)

    XCTAssertEqual(early.all, ["unchecked driveNotAnswering on \u{201C}share\u{201D}"])
    XCTAssertEqual(late.all, ["unchecked driveNotAnswering on \u{201C}share\u{201D}"])
    XCTAssertEqual(pane.all, [])
    XCTAssertEqual(rig.helpers.count, 1)

    ended.emit(.exited(SIGKILL))

    let fresh = rig.greeted(1)

    XCTAssertEqual(rig.sent(fresh).map(\.summary), ["info /Volumes/share/a"])
  }

  /// Catches the local disk held back by a helper of its own that does not exit.
  func testTheStartupDiskIsNeverHeldBack() {
    let rig = Rig()
    let ended = endStuckHelper(rig, of: "/Users/stuck")

    ended.emit(.exitDelayed)

    let found = rig.info("/Users/a", for: .noPane)
    let fresh = rig.greeted(1)

    XCTAssertEqual(rig.sent(fresh).map(\.summary), ["info /Users/a"])
    XCTAssertEqual(found.all, [])
  }

  /// Catches a share that was mounted again held back by the old mount's helper.
  func testAShareMountedAgainStartsFresh() {
    let rig = Rig()
    let ended = endStuckHelper(rig)

    ended.emit(.exitDelayed)
    rig.mounts.table = [.root, .data, .fake("/Volumes/share", identifier: 30)]

    let found = rig.info("/Volumes/share/a", for: .noPane)

    XCTAssertEqual(rig.helpers.count, 2)
    XCTAssertEqual(found.all, [])
  }

  /// Catches a helper of a drive that is gone kept for good.
  func testAnIdleHelperOfAnUnmountedDriveIsEnded() {
    let rig = Rig()
    let found = rig.info("/Volumes/share/a")
    let share = rig.greeted(0)

    share.reply(.info(request: rig.sent(share)[0].request, info: .fake()))
    rig.mounts.table = [.root, .data]
    _ = rig.info("/Users/a")

    XCTAssertEqual(found.all, ["yes folder /Volumes/share/a"])
    XCTAssertTrue(share.isKilled)
  }

  /// Catches a quit that waits for an exit, leaves a helper running, or starts one afterwards.
  func testQuitEndsEveryHelperAndAnswersWhatWaits() {
    let rig = Rig()
    let ended = endStuckHelper(rig)
    let local = rig.info("/Users/a")
    let helper = rig.greeted(1)
    let waiting = rig.info("/Volumes/share/a")

    rig.pool.endAll()
    rig.pool.settle()

    XCTAssertTrue(ended.isKilled)
    XCTAssertTrue(helper.isKilled)
    XCTAssertEqual(local.all, ["unchecked quitting"])
    XCTAssertEqual(waiting.all, ["unchecked quitting"])
    XCTAssertEqual(rig.info("/Users/b").all, ["unchecked quitting"])
    XCTAssertEqual(rig.helpers.count, 2)
  }

  // MARK: Places

  /// Catches listings, drags, or opens that take the places kept for a terminal's folder check,
  /// withdrawn ones included, and a terminal's check that waits behind them.
  func testPlacesAreKeptForATerminalsFolderCheck() {
    let rig = Rig()
    var others: [Recorder] = []

    for index in 0..<10 {
      others.append(rig.list("/Volumes/share/list\(index)"))
      others.append(rig.info("/Volumes/share/open\(index)", for: .noPane))
    }

    let share = rig.greeted(0)
    let sent = rig.sent(share)

    XCTAssertEqual(sent.count, 6)

    for recorder in others.prefix(6) { rig.withdraw(recorder) }

    XCTAssertEqual(rig.sent(share).map(\.summary), Array(repeating: "withdraw", count: 6))

    for name in ["a", "b", "c"] { _ = rig.info("/Volumes/share/\(name)", for: .terminalCheck) }

    XCTAssertEqual(
      rig.sent(share).map(\.summary), ["info /Volumes/share/a", "info /Volumes/share/b"])

    share.reply(.withdrawn(request: sent[0].request))

    XCTAssertEqual(rig.sent(share).map(\.summary), ["info /Volumes/share/c"])
  }

  /// Catches a lookup withdrawn before it was sent being sent, or holding a place.
  func testAWithdrawnLookupThatWasNeverSentIsDropped() {
    let rig = Rig()
    let all = (0..<8).map { rig.info("/Volumes/share/\($0)") }
    let share = rig.greeted(0)
    let sent = rig.sent(share)

    rig.withdraw(all[6])
    share.reply(.info(request: sent[0].request, info: .fake()))

    XCTAssertEqual(rig.sent(share).map(\.summary), ["info /Volumes/share/7"])
  }

  /// Catches a lookup withdrawn before it was sent still counted as one somebody waits on, which
  /// would keep a stuck helper for good.
  func testLookupsWithdrawnBeforeTheyWereSentNoLongerKeepAStuckHelper() {
    let rig = Rig()
    let all = (0..<200).map { rig.info("/Volumes/share/\($0)") }
    let share = rig.greeted(0)

    XCTAssertEqual(rig.sent(share).count, 6)

    for recorder in all.reversed() { rig.withdraw(recorder) }

    rig.advance(wait)
    XCTAssertTrue(share.isKilled)
  }

  // MARK: Crashes

  private struct Scripted {
    enum End { case answers, crashes, sticks }

    var name: String
    var end = End.answers
    var asker = LookupAsker.pane

    /// How long after it is sent it answers or ends the helper.
    var takes = Duration.zero

    /// When it is asked.
    var at = Duration.zero
  }

  /// Plays a drive with `lookups` against the fake clock until nothing more can happen. A helper ends
  /// when a crasher has been out for its time, whatever is out beside it.
  private func play(_ lookups: [Scripted]) -> (answers: [[String]], helpers: Int) {
    let rig = Rig()
    let tick = Duration.milliseconds(100)
    var asked: [String: Recorder] = [:]
    var helper: FakeHelper?
    var greeted = 0
    var held: [(lookup: Scripted, request: UInt64, since: Duration)] = []
    var now = Duration.zero

    while now < .seconds(600) {
      for lookup in lookups where lookup.at <= now && asked[lookup.name] == nil {
        asked[lookup.name] = rig.info("/Volumes/share/\(lookup.name)", for: lookup.asker)
      }

      if rig.helpers.count > greeted {
        helper = rig.greeted(greeted)
        greeted += 1
      }

      if let running = helper {
        for message in rig.sent(running) {
          let name = String(message.summary.split(separator: "/").last!)

          if let lookup = lookups.first(where: { $0.name == name }) {
            held.append((lookup, message.request, now))
          }
        }

        if held.contains(where: { $0.lookup.end == .crashes && now - $0.since >= $0.lookup.takes })
        {
          running.exit()
          held = []
          helper = nil
          continue
        }

        let due = held.filter { $0.lookup.end == .answers && now - $0.since >= $0.lookup.takes }

        if !due.isEmpty {
          for call in due { running.reply(.info(request: call.request, info: .fake())) }

          held.removeAll { call in due.contains { $0.request == call.request } }
          continue
        }
      }

      rig.advance(tick)
      now += tick
    }

    return (lookups.map { asked[$0.name]?.all ?? [] }, rig.helpers.count)
  }

  private func play(
    _ names: [String], crashers: Set<String>, stuck: Set<String> = []
  ) -> (answers: [[String]], helpers: Int) {
    play(
      names.map { name in
        Scripted(
          name: name,
          end: crashers.contains(name) ? .crashes : stuck.contains(name) ? .sticks : .answers)
      })
  }

  private func yes(_ name: String) -> [String] { ["yes folder /Volumes/share/\(name)"] }
  private let crashed = ["unchecked crashedAgain"]

  /// Catches a lookup that crashes its helper every time sent again without end, or taking healthy
  /// ones down with it, wherever it stands among them.
  func testALookupThatCrashesItsHelperTwiceFailsAlone() {
    for guilty in ["a", "c", "e"] {
      let names = ["a", "b", "c", "d", "e"]
      let played = play(names, crashers: [guilty])

      XCTAssertEqual(
        played.answers, names.map { $0 == guilty ? crashed : yes($0) }, "guilty \(guilty)")
      // One for the first crash, one for the second, and one for what was still waiting.
      XCTAssertEqual(played.helpers, guilty == "e" ? 2 : 3, "guilty \(guilty)")
    }

    XCTAssertEqual(play(["a"], crashers: ["a"]).helpers, 2)
  }

  /// Catches one stuck lookup holding back the others that are sent again, before and after the one
  /// that crashes.
  func testALookupThatSticksWhileSentAgainHoldsBackNone() {
    for (stuck, guilty) in [("a", "b"), ("c", "b")] {
      let names = ["a", "b", "c", "d"]
      let played = play(names, crashers: [guilty], stuck: [stuck])

      XCTAssertEqual(
        played.answers, names.map { $0 == guilty ? crashed : $0 == stuck ? [] : yes($0) },
        "stuck \(stuck), guilty \(guilty)")
    }
  }

  /// Catches a healthy lookup failing because a crasher slower than the resend step is out beside it
  /// each time it crashes the helper, with and without a stuck lookup beside them.
  func testASlowCrasherNeverTakesAHealthyLookupWithIt() {
    let healthy = Scripted(name: "a", takes: .seconds(3))
    let crasher = Scripted(name: "c", end: .crashes, takes: .seconds(1))
    let stuck = Scripted(name: "s", end: .sticks)

    XCTAssertEqual(play([healthy, crasher]).answers, [yes("a"), crashed])
    XCTAssertEqual(play([healthy, crasher, stuck]).answers, [yes("a"), crashed, []])
    XCTAssertEqual(play([stuck, healthy, crasher]).answers, [[], yes("a"), crashed])

    for seconds in [2, 4, 7] {
      let slower = Scripted(name: "c", end: .crashes, takes: .seconds(seconds))

      XCTAssertEqual(
        play([stuck, healthy, slower]).answers, [[], yes("a"), crashed], "\(seconds) s")
      XCTAssertEqual(
        play([healthy, slower, stuck]).answers, [yes("a"), crashed, []], "\(seconds) s")
    }

    let other = Scripted(name: "d", end: .crashes, takes: .seconds(3))

    XCTAssertEqual(play([healthy, crasher, other]).answers, [yes("a"), crashed, crashed])
  }

  /// Catches a terminal's stuck check sent again ahead of the one that crashes, so that one is
  /// never alone.
  func testAStuckTerminalCheckDoesNotKeepACrasherFromBeingAlone() {
    for takes in [Duration.zero, .seconds(1), .seconds(3)] {
      let played = play([
        Scripted(name: "t", end: .sticks, asker: .terminalCheck),
        Scripted(name: "c", end: .crashes, takes: takes),
        Scripted(name: "a", takes: .seconds(3)),
      ])

      XCTAssertEqual(played.answers, [[], crashed, yes("a")], "takes \(takes)")
    }
  }

  /// Catches a long lookup failing because one crasher after another was out beside it.
  func testCrashersThatFollowOneAnotherDoNotAddUpAgainstALongLookup() {
    let long = Scripted(name: "a", takes: .seconds(60))
    let crashers = (0..<4).map { index in
      Scripted(
        name: "c\(index)", end: .crashes, takes: .seconds(1), at: .seconds(20 * index))
    }

    XCTAssertEqual(
      play([long] + crashers).answers, [yes("a")] + crashers.map { _ in crashed })
  }

  /// Catches a crasher so slow that it is never alone beside a stuck lookup going round for good.
  func testACrasherSlowerThanTheLongestStepStillEnds() {
    let played = play([
      Scripted(name: "s", end: .sticks),
      Scripted(name: "c", end: .crashes, takes: .seconds(10)),
    ])

    XCTAssertEqual(played.answers, [crashed, crashed])
    XCTAssertLessThanOrEqual(played.helpers, 9)
  }

  /// Catches a listing left part way ending the helper, or disturbing another pane on its drive.
  func testAListingLeftPartWayKeepsItsHelper() {
    let rig = Rig()
    let listing = rig.list("/Volumes/share/list")
    let other = rig.info("/Volumes/share/other")
    let share = rig.greeted(0)
    let sent = rig.sent(share)

    share.folder(sent[0].request)
    share.reply(
      .entries(
        request: sent[0].request, entries: [LookupEntry(name: Data("x".utf8), kind: .folder)]))
    rig.withdraw(listing)
    share.reply(.info(request: sent[1].request, info: .fake()))
    rig.pool.settle()

    // Nobody waits from here on, so the wait for the listing to return has started.
    rig.advance(.seconds(1))
    share.reply(.withdrawn(request: sent[0].request))
    rig.pool.settle()
    rig.advance(.seconds(60))

    XCTAssertFalse(share.isKilled)
    XCTAssertEqual(rig.helpers.count, 1)
    XCTAssertEqual(other.all, yes("other"))
  }

  /// Catches a bookmark sent to the startup disk's helper when its hint leads through a link to
  /// another drive, or when a name in the hint is missing there.
  func testABookmarkGoesToTheDriveItsHintLeadsTo() {
    for missing in [false, true] {
      let rig = Rig()
      let hint = LookupPath("/link/dir/file")!

      _ = rig.ask(.resolveBookmark(Data([1]), hint: hint))

      let startup = rig.greeted(0)
      let link = rig.sent(startup)

      XCTAssertEqual(link.map(\.summary), ["info /link"])
      startup.reply(
        .info(request: link.first?.request ?? 0, info: .fake(.link, target: "/Volumes/share")))

      let volumes = rig.sent(startup)

      XCTAssertEqual(volumes.map(\.summary), ["info /Volumes"])
      startup.reply(.info(request: volumes.first?.request ?? 0, info: .fake()))

      guard rig.helpers.count == 2 else { return XCTFail("no share helper") }

      let share = rig.greeted(1)
      var step = rig.sent(share)

      for name in ["/Volumes/share", "/Volumes/share/dir"] {
        XCTAssertEqual(step.map(\.summary), ["info \(name)"])

        if missing && name.hasSuffix("dir") {
          share.reply(.failed(request: step.first?.request ?? 0, failure: .posix(ENOENT)))
        } else {
          share.reply(.info(request: step.first?.request ?? 0, info: .fake()))
        }

        step = rig.sent(share)
      }

      if !missing {
        XCTAssertEqual(step.map(\.summary), ["info /Volumes/share/dir/file"])
        share.reply(.info(request: step.first?.request ?? 0, info: .fake(.regularFile)))
        step = rig.sent(share)
      }

      XCTAssertEqual(step.map(\.summary), ["resolveBookmark"], "missing \(missing)")
      XCTAssertEqual(rig.sent(startup), [])
    }
  }

  /// Catches a resend that sends everything at once, a terminal's check left behind the others,
  /// a new lookup that jumps the line, and a listing whose rows are not dropped before it is sent
  /// again.
  func testAfterACrashLookupsGoOneAtATimeAndATerminalsCheckFirst() {
    let rig = Rig()
    let listing = rig.list("/Volumes/share/list")

    _ = rig.info("/Volumes/share/terminal", for: .terminalCheck)

    let first = rig.greeted(0)
    let sent = rig.sent(first)
    let list = sent.first { $0.summary.hasPrefix("list") }!

    first.folder(list.request)
    first.reply(
      .entries(
        request: list.request, entries: [LookupEntry(name: Data("x".utf8), kind: .folder)]))
    first.exit()

    let second = rig.greeted(1)
    let again = rig.sent(second)

    XCTAssertEqual(again.map(\.summary), ["info /Volumes/share/terminal"])

    _ = rig.info("/Volumes/share/new")
    XCTAssertEqual(rig.sent(second), [])

    second.reply(.info(request: again[0].request, info: .fake()))

    let next = rig.sent(second)

    XCTAssertEqual(next.map(\.summary), ["list /Volumes/share/list"])
    second.folder(next[0].request)
    second.reply(.listed(request: next[0].request))
    XCTAssertEqual(rig.sent(second).map(\.summary), ["info /Volumes/share/new"])
    XCTAssertEqual(
      listing.all,
      ["opened", "entries x", "restarted", "opened", "yes listed /Volumes/share/list"])
  }

  /// Catches a terminal's check, sent again or new, waiting behind the others that are sent again
  /// while the places kept for it are free.
  func testATerminalsCheckNeverWaitsBehindTheOthersSentAgain() {
    let rig = Rig()

    _ = rig.info("/Volumes/share/terminal", for: .terminalCheck)
    _ = rig.info("/Volumes/share/a")
    _ = rig.info("/Volumes/share/b")

    let first = rig.greeted(0)
    _ = rig.sent(first)
    first.exit()

    let second = rig.greeted(1)
    XCTAssertEqual(rig.sent(second).map(\.summary), ["info /Volumes/share/terminal"])
    rig.advance(LookupPoolLimits().resendStep)
    XCTAssertEqual(rig.sent(second).map(\.summary), ["info /Volumes/share/a"])

    _ = rig.info("/Volumes/share/new", for: .terminalCheck)
    XCTAssertEqual(rig.sent(second).map(\.summary), ["info /Volumes/share/new"])

    second.exit()
    rig.advance(.milliseconds(500))

    // The one sent last still goes first, and the terminal's check right after it.
    let third = rig.greeted(2)
    XCTAssertEqual(rig.sent(third).map(\.summary), ["info /Volumes/share/a"])
    rig.advance(LookupPoolLimits().resendStep * 2)
    XCTAssertEqual(rig.sent(third).map(\.summary), ["info /Volumes/share/terminal"])
  }

  /// Catches lookups left unanswered when a helper never serves, or retried without end.
  func testAHelperThatCannotStartAnswersEachLookupOnce() {
    let rig = Rig()

    rig.starter.refuses = true
    XCTAssertEqual(rig.info("/a").all, ["unchecked cannotStart"])

    rig.starter.refuses = false

    let found = rig.info("/b")

    rig.helpers[0].exit()
    rig.pool.settle()

    XCTAssertEqual(found.all, ["unchecked cannotStart"])
    XCTAssertEqual(rig.helpers.count, 1)

    _ = rig.info("/c")
    XCTAssertEqual(rig.helpers.count, 2)
  }

  func testAHelperOfAnotherVersionAnswersEveryLookupWithTheMismatch() {
    for reply in [
      LookupHelperMessage.hello(version: LookupProtocol.version + 1), .refused(text: "no"),
    ] {
      let rig = Rig()
      let found = rig.info("/a")
      let helper = rig.helpers[0]

      helper.reply(reply)
      rig.pool.settle()

      XCTAssertEqual(found.all, ["unchecked versionMismatch"])
      XCTAssertTrue(helper.isKilled)
    }
  }

  /// Catches a reply nobody asked for, or one of the wrong kind, taken as an answer.
  func testAReplyThatDoesNotFitEndsTheHelperAndTheLookupIsSentAgain() {
    let rig = Rig()
    let found = rig.info("/a")
    let helper = rig.greeted(0)

    helper.reply(.listed(request: rig.sent(helper)[0].request))
    rig.pool.settle()

    XCTAssertTrue(helper.isKilled)

    let fresh = rig.greeted(1)

    XCTAssertEqual(rig.sent(fresh).map(\.summary), ["info /a"])
    XCTAssertEqual(found.all, [])
  }

  // MARK: One answer

  /// Catches a cancelled task that leaves its lookup waiting on the drive.
  func testCancellingATaskWithdrawsItsLookup() async {
    let rig = Rig()
    let pool = rig.pool
    let task = Task {
      await pool.answer(.info(LookupPath("/a")!, followsLink: true), for: .pane)
    }

    while rig.starter.helpers.isEmpty { await Task.yield() }

    task.cancel()

    let answer = await task.value

    XCTAssertEqual(Recorder.describe(answer), "unchecked withdrawn")

    rig.advance(wait)
    XCTAssertTrue(rig.starter.helpers[0].isKilled)
  }
}
