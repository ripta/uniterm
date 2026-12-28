import Darwin
import Foundation
import LookupTestSupport
import LookupWire
import XCTest

@testable import LookupPool

/// The pool's rules for folder watches, over helpers that do what each test says, on a clock that
/// the test moves.
final class LookupPoolWatchTests: XCTestCase {
  private let wait = LookupPoolLimits().stuckAfter

  // MARK: Setting up and ending

  /// Catches a change dropped because it came before the listing's folder, and a running watch that
  /// is not told of one.
  func testAChangeIsDeliveredFromTheMomentTheListingIsSent() {
    let rig = Rig()
    let tab = Tab(rig, "/w")
    tab.list()
    let helper = rig.greeted(0)
    let sent = rig.sent(helper)

    XCTAssertEqual(sent.map(\.watch), [tab.number])
    helper.reply(.changed(watch: tab.number))
    rig.pool.settle()
    XCTAssertEqual(tab.heard, ["changed"])

    helper.finish(sent[0], "/w")
    helper.reply(.changed(watch: tab.number))
    rig.pool.settle()
    XCTAssertEqual(tab.heard, ["changed", "changed"])
  }

  /// Catches a running watch that keeps a stuck helper alive, one that does not say it ended, and
  /// one that says so although its own listing is waited for.
  func testAWatchOfAStuckHelperSaysItEndedAndDoesNotHoldTheHelper() {
    let rig = Rig()
    let tab = Tab(rig, "/Volumes/share/w")
    tab.list()
    let share = rig.greeted(0)
    share.finish(rig.sent(share)[0], "/Volumes/share/w")

    let stuck = rig.info("/Volumes/share/stuck")
    rig.withdraw(stuck)
    rig.advance(wait)

    XCTAssertTrue(share.isKilled)
    XCTAssertEqual(tab.heard, ["lost ended"])
  }

  /// Catches a helper left with a watch of a folder that could not be listed or watched, and the
  /// watch of a folder that went away being dropped, which would miss its return.
  func testAListingThatSetsNoWatchUpLeavesNoneInTheHelper() {
    let rig = Rig()
    let tab = Tab(rig, "/w")
    tab.list()
    let helper = rig.greeted(0)

    helper.reply(.failed(request: rig.sent(helper)[0].request, failure: .posix(ENOENT)))
    XCTAssertEqual(rig.sent(helper), [.stop(watch: tab.number)])

    tab.list()
    let unwatched = rig.sent(helper)[0].request
    helper.folder(unwatched, at: "/w", isWatched: false)
    XCTAssertEqual(rig.sent(helper), [.stop(watch: tab.number)])
    helper.reply(.listed(request: unwatched))

    tab.list()
    helper.finish(rig.sent(helper)[0], "/w")
    tab.list()
    helper.reply(.failed(request: rig.sent(helper)[0].request, failure: .posix(ENOENT)))
    XCTAssertEqual(rig.sent(helper), [])
    XCTAssertEqual(tab.heard, [])
  }

  /// Catches a stopped watch left running, and a listing that was still waiting starting it again.
  func testAStoppedWatchEndsAndAWaitingListingNamesNone() {
    let rig = Rig()
    let running = Tab(rig, "/w")
    running.list()
    let helper = rig.greeted(0)
    helper.finish(rig.sent(helper)[0], "/w")

    running.watch.stop()
    XCTAssertEqual(rig.sent(helper), [.stop(watch: running.number)])
    helper.reply(.changed(watch: running.number))

    for index in 0..<6 { _ = rig.info("/w/\(index)") }

    let first = rig.sent(helper)[0].request
    let waiting = Tab(rig, "/x")
    waiting.list()
    waiting.watch.stop()
    helper.reply(.info(request: first, info: .fake()))

    XCTAssertEqual(rig.sent(helper).map(\.watch), [0])
    XCTAssertEqual(running.heard, [])
  }

  /// Catches a link pointed at another drive that leaves the watch on the old one.
  func testAFolderThatMovedToAnotherDriveIsNoLongerWatchedOnTheOldOne() {
    let rig = Rig()
    let tab = Tab(rig, "/w")
    tab.list()
    let local = rig.greeted(0)
    local.finish(rig.sent(local)[0], "/w")

    tab.path = "/Volumes/share/w"
    tab.list()
    let share = rig.greeted(1)
    XCTAssertEqual(rig.sent(local), [])
    share.finish(rig.sent(share)[0], "/Volumes/share/w")

    XCTAssertEqual(rig.sent(local), [.stop(watch: tab.number)])
    XCTAssertEqual(tab.heard, [])
  }

  /// Catches drives told apart by their path, so a share mounted again keeps the old helper and its
  /// watch.
  func testAShareMountedAgainIsWatchedByAFreshHelper() {
    let rig = Rig()
    let tab = Tab(rig, "/Volumes/share/w")
    tab.list()
    let old = rig.greeted(0)
    old.finish(rig.sent(old)[0], "/Volumes/share/w")

    rig.mounts.table = [.root, .data, .fake("/Volumes/share", identifier: 30)]
    tab.list()

    XCTAssertTrue(old.isKilled)

    let fresh = rig.greeted(1)
    XCTAssertEqual(rig.sent(fresh).map(\.watch), [tab.number])
  }

  /// Catches a watch of a drive that is gone, which would keep its helper until uniterm quits.
  func testAWatchOfAnUnmountedDriveIsLostAndItsHelperGoes() {
    let rig = Rig()
    let tab = Tab(rig, "/Volumes/share/w")
    tab.list()
    let share = rig.greeted(0)
    share.finish(rig.sent(share)[0], "/Volumes/share/w")

    rig.mounts.table = [.root, .data]
    _ = rig.info("/a")

    XCTAssertTrue(share.isKilled)
    XCTAssertEqual(tab.heard, ["lost ended"])
  }

  // MARK: Crashes

  /// Catches a loss told to a tab whose own listing sets the watch up again, and a running watch
  /// that is told nothing of a crash.
  func testACrashIsToldToTheRunningWatchesOnly() {
    let rig = Rig()
    let running = Tab(rig, "/a")
    running.list()
    let helper = rig.greeted(0)
    helper.finish(rig.sent(helper)[0], "/a")
    let listing = Tab(rig, "/b")
    listing.list()

    helper.exit()
    rig.pool.settle()

    XCTAssertEqual(running.heard, ["lost crashed"])
    XCTAssertEqual(listing.heard, [])
    XCTAssertEqual(rig.sent(rig.greeted(1)).map(\.watch), [listing.number])
  }

  /// Catches watches set up one at a time after a first crash, and at once after a second, so the
  /// one that ends the helper is never told apart.
  func testAllAreSetUpAtOnceAfterOneCrashAndInTurnAfterTwo() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b")]
    let helper = start(rig, tabs)

    helper.exit()
    rig.pool.settle()
    for tab in tabs { tab.list() }

    let second = rig.greeted(1)
    let again = rig.sent(second)
    XCTAssertEqual(again.map(\.watch), tabs.map(\.number))
    for message in again { second.finish(message, "/a") }

    second.exit()
    rig.pool.settle()
    for tab in tabs { tab.list() }

    rig.advance(.milliseconds(500))
    let third = rig.greeted(2)
    let first = rig.sent(third)
    XCTAssertEqual(first.map(\.watch), [tabs[0].number])
    third.finish(first[0], "/a")
    XCTAssertEqual(rig.sent(third), [], "the turn ended with its listing")

    rig.advance(LookupPoolLimits().resendStep)
    XCTAssertEqual(rig.sent(third).map(\.watch), [tabs[1].number])
  }

  /// Catches a watch that ends its helper each time with nothing else on it, set up without end.
  func testAWatchThatEndsItsHelperAloneIsGivenUp() {
    let rig = Rig()
    let tab = Tab(rig, "/a")
    let helper = start(rig, [tab])

    helper.exit()
    rig.pool.settle()
    tab.list()
    let second = rig.greeted(1)
    second.finish(rig.sent(second)[0], "/a")
    second.exit()
    rig.pool.settle()

    XCTAssertEqual(tab.heard, ["lost crashed", "lost crashedAgain"])
    XCTAssertEqual(rig.helpers.count, 2)
  }

  /// Catches a listing that crashes its helper twice alone and is not failed, or fails its watch
  /// too.
  func testAListingThatEndsItsHelperAgainFailsAlone() {
    let rig = Rig()
    let tab = Tab(rig, "/a")
    tab.list()

    let first = rig.greeted(0)
    _ = rig.sent(first)
    first.exit()
    let second = rig.greeted(1)
    _ = rig.sent(second)
    second.exit()
    rig.pool.settle()

    XCTAssertEqual(tab.listing?.all, ["unchecked crashedAgain"])
    XCTAssertEqual(tab.heard, [])
  }

  /// Catches crashes counted against a watch for ever, although it ran well between them, and
  /// against one the user asked for again.
  func testTheTrialAndTheUsersRequestForgetCrashes() {
    for renews in [false, true] {
      let rig = Rig()
      let tab = Tab(rig, "/a")
      var helper = start(rig, [tab])

      for round in 1...3 {
        if renews { tab.watch.renew() } else { rig.advance(LookupPoolLimits().watchTrial) }

        helper.exit()
        rig.pool.settle()
        tab.list()
        // Past the longest wait these crashes reach, when they are in a row.
        rig.advance(.seconds(1))
        helper = rig.greeted(round)
        helper.finish(rig.sent(helper)[0], "/a")
      }

      XCTAssertEqual(tab.heard, Array(repeating: "lost crashed", count: 3), "renews: \(renews)")
    }
  }

  /// Catches crashes days apart adding up until a healthy watch is given up, and a count that fades
  /// so soon that a watch crashing its helper now and then is set up without end.
  func testCrashesFarApartNeverGiveAWatchUpAndCloseOnesDo() {
    let limits = LookupPoolLimits()

    for (apart, isGivenUp) in [
      (limits.watchQuiet, false), (limits.watchQuiet - .seconds(1), true),
    ] {
      let rig = Rig()
      let tab = Tab(rig, "/a")
      var helper = start(rig, [tab])

      for round in 1...limits.crashesBeside {
        rig.advance(apart)
        helper.exit()
        rig.pool.settle()

        guard tab.heard.last == "lost crashed" else { break }

        tab.list()
        helper = rig.greeted(round)
        helper.finish(rig.sent(helper)[0], "/a")
      }

      XCTAssertEqual(tab.heard.count, limits.crashesBeside, "\(apart)")
      XCTAssertEqual(tab.heard.last, isGivenUp ? "lost crashedAgain" : "lost crashed", "\(apart)")
    }
  }

  // MARK: Turns

  /// Catches a lookup the user asked for waiting behind every watch's turn, a turn that starts beside
  /// it, so the watch that ends the helper is not alone, and a terminal's check that waits at all.
  func testWhatTheUserAskedForGoesAheadOfTheNextWatchsTurn() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b"), Tab(rig, "/c")]
    let helper = turns(rig, tabs)
    let first = rig.sent(helper)
    XCTAssertEqual(first.map(\.watch), [tabs[0].number])

    _ = rig.info("/user")
    _ = rig.info("/terminal", for: .terminalCheck)
    let terminal = rig.sent(helper)
    XCTAssertEqual(terminal.map(\.summary), ["info /terminal"])
    helper.reply(.info(request: terminal[0].request, info: .fake()))
    helper.finish(first[0], "/a")
    XCTAssertEqual(rig.sent(helper), [], "the turn keeps its step")

    rig.advance(LookupPoolLimits().resendStep)
    let user = rig.sent(helper)
    XCTAssertEqual(user.map(\.summary), ["info /user"])

    helper.reply(.info(request: user[0].request, info: .fake()))
    let second = rig.sent(helper)
    XCTAssertEqual(second.map(\.watch), [tabs[1].number])

    // The turn's watch ends the helper with nothing else on it but the watches set up before it.
    helper.finish(second[0], "/b")
    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(tabs[1].heard.last, "lost crashed")
  }

  /// Catches a drag that waits for a watch's turn, which can take seconds, or for the step the turn
  /// keeps once its listing is done.
  func testADragDoesNotWaitForAWatchsTurn() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b")]
    let helper = turns(rig, tabs)
    let first = rig.sent(helper)
    XCTAssertEqual(first.map(\.watch), [tabs[0].number])

    func drag(_ path: String) -> [String] {
      _ = rig.ask(
        .reach(in: LookupPath(path)!, names: []), for: .noPane, priority: .drag)
      let sent = rig.sent(helper)

      for message in sent {
        helper.reply(.reached(request: message.request, elsewhere: []))
      }

      return sent.map(\.summary)
    }

    XCTAssertEqual(drag("/while-listing"), ["reach /while-listing 0"])
    helper.finish(first[0], "/a")
    XCTAssertEqual(rig.sent(helper), [], "the turn keeps its step")
    XCTAssertEqual(drag("/while-held"), ["reach /while-held 0"])

    // The turn's watch is still found when it ends the helper with no drag out.
    rig.advance(LookupPoolLimits().resendStep)
    let second = rig.sent(helper)
    XCTAssertEqual(second.map(\.watch), [tabs[1].number])
    helper.finish(second[0], "/b")
    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(tabs[1].heard.last, "lost crashed")
  }

  /// Catches a lookup that went ahead and never returns holding the watches' turns without end.
  func testALookupThatNeverReturnsHoldsATurnForOneStepOnly() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b")]
    let helper = turns(rig, tabs)
    helper.finish(rig.sent(helper)[0], "/a")
    _ = rig.info("/user")

    rig.advance(LookupPoolLimits().resendStep)
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["info /user"])

    rig.advance(LookupPoolLimits().resendStep)
    XCTAssertEqual(rig.sent(helper).map(\.watch), [tabs[1].number])
  }

  /// Catches a tab the user asked for that still waits for its own turn.
  func testATabTheUserAsksForDoesNotWaitForItsTurn() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b"), Tab(rig, "/c")]
    let helper = turns(rig, tabs)
    helper.finish(rig.sent(helper)[0], "/a")

    tabs[2].watch.renew()
    rig.advance(LookupPoolLimits().resendStep)

    XCTAssertEqual(rig.sent(helper).map(\.watch), [tabs[2].number])
  }

  /// Catches a lookup that was out at a crash, or a terminal's check, being sent again behind the
  /// watches' turns.
  func testALookupSentAgainGoesAheadOfTheWatchsTurns() {
    let rig = Rig()
    let tabs = [Tab(rig, "/a"), Tab(rig, "/b")]
    let helper = turns(rig, tabs)
    helper.finish(rig.sent(helper)[0], "/a")
    _ = rig.info("/terminal", for: .terminalCheck)
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["info /terminal"])

    helper.exit()
    rig.pool.settle()
    for tab in tabs { tab.list() }

    rig.advance(.seconds(1))
    XCTAssertEqual(rig.sent(rig.greeted(3)).map(\.summary), ["info /terminal"])
  }

  /// Catches the watch that ends its helper being found late, or never, when it was listed last, so
  /// every healthy watch is set up before its turn comes.
  func testABadWatchListedLastIsFoundBeforeTheLimit() {
    let run = Run(badAfter: .milliseconds(7_900), healthy: 3, badLast: true)

    XCTAssertEqual(run.bad.heard.last, "lost crashedAgain")
    // Its eighth crash finds it alone, which is the last before the healthy ones reach the limit too.
    XCTAssertEqual(run.bad.heard.count, LookupPoolLimits().crashesBeside)

    for tab in run.healthy {
      XCTAssertFalse(tab.heard.contains("lost crashedAgain"), tab.path)
      XCTAssertTrue(run.isWatched(tab), tab.path)
    }
  }

  /// Catches a watch that ends its helper long after each setup, which the trial never counts, set
  /// up without end.
  func testAWatchThatEndsItsHelperLongAfterEachSetupIsGivenUpAfterEightCrashes() {
    let run = Run(badAfter: .seconds(12), healthy: 0)

    XCTAssertEqual(run.bad.heard.last, "lost crashedAgain")
    XCTAssertEqual(run.bad.heard.count, LookupPoolLimits().crashesBeside)
    XCTAssertEqual(run.rig.helpers.count, LookupPoolLimits().crashesBeside)
  }

  /// Catches a watch that crashes its helper failing the healthy ones beside it, or never being
  /// told apart from them, whether it crashes at once or within the longest turn.
  func testTheWatchThatEndsItsHelperIsFoundAmongHealthyOnes() {
    for delay: Duration in [.zero, .milliseconds(700), .seconds(3), .seconds(7)] {
      let run = Run(badAfter: delay, healthy: 3)

      XCTAssertEqual(run.bad.heard.last, "lost crashedAgain", "\(delay)")

      for tab in run.healthy {
        XCTAssertFalse(tab.heard.contains("lost crashedAgain"), "\(delay) \(tab.path)")
        XCTAssertTrue(run.isWatched(tab), "\(delay) \(tab.path)")
      }
    }
  }

  /// A watch that ends its helper later than the longest turn is never told apart, so the healthy
  /// ones beside it are given up with it. Catches them going round without end instead.
  func testAWatchSlowerThanTheLongestTurnIsGivenUpWithThoseBesideIt() {
    let run = Run(badAfter: .seconds(12), healthy: 2)

    for tab in [run.bad] + run.healthy {
      XCTAssertEqual(tab.heard.last, "lost crashedAgain", tab.path)
    }

    XCTAssertEqual(run.rig.helpers.count, LookupPoolLimits().crashesBeside)
  }

  // MARK: Lookups beside watches

  /// Catches a healthy lookup slower than a step failed in a bad watch's place, because the watch is
  /// set up again beside it and ends the helper a second time.
  func testAHealthyLookupIsNotFailedForAWatchThatEndsItsHelper() {
    let rig = Rig()
    let tab = Tab(rig, "/a")
    var helper = start(rig, [tab])
    let slow = rig.info("/slow")
    _ = rig.sent(helper)

    helper.exit()
    rig.pool.settle()
    tab.list()

    helper = rig.greeted(1)
    let again = rig.sent(helper)
    XCTAssertEqual(again.map(\.summary), ["info /slow"])
    rig.advance(LookupPoolLimits().resendStep * 2)

    // The watch ends its helper only once it is set up, so it does that only if it was sent.
    for message in rig.sent(helper) {
      helper.finish(message, "/a")
      helper.exit()
    }
    rig.pool.settle()
    XCTAssertEqual(slow.all, [])

    helper.reply(.info(request: again[0].request, info: .fake()))
    XCTAssertEqual(rig.sent(helper).map(\.watch), [tab.number])
    XCTAssertEqual(slow.all, ["yes folder /slow"])
  }

  /// Catches a crash laid to the one lookup out although a watch ran beside it.
  func testACrashBesideARunningWatchIsLaidToNoLookup() {
    let rig = Rig()
    let tab = Tab(rig, "/a")
    var helper = start(rig, [tab])
    let slow = rig.info("/slow")
    _ = rig.sent(helper)

    helper.exit()
    rig.pool.settle()
    tab.list()

    helper = rig.greeted(1)
    _ = rig.sent(helper)

    // Past the bound, the watch is set up although the lookup has not answered.
    rig.advance(LookupPoolLimits().longestResendStep)
    let listing = rig.sent(helper)
    XCTAssertEqual(listing.map(\.watch), [tab.number])
    helper.finish(listing[0], "/a")
    helper.exit()
    rig.pool.settle()

    XCTAssertEqual(slow.all, [])
  }

  /// Catches a lookup that ends its helper going on to the limit of 8 because healthy watches are
  /// set up beside it each time, and those watches given up in its place.
  func testALookupThatEndsItsHelperBesideHealthyWatchesFailsAtItsSecondCrash() {
    for delay: Duration in [.zero, .seconds(3), .seconds(7)] {
      let rig = Rig()
      let tabs = [Tab(rig, "/a"), Tab(rig, "/b")]
      var helper = start(rig, tabs)
      let bad = rig.info("/bad")
      _ = rig.sent(helper)

      helper.exit()
      rig.pool.settle()
      for tab in tabs { tab.list() }

      helper = rig.greeted(1)
      XCTAssertEqual(rig.sent(helper).map(\.summary), ["info /bad"], "\(delay)")
      let late = Tab(rig, "/late")
      late.list()
      rig.advance(delay)
      for message in rig.sent(helper) { helper.finish(message, "/a") }
      helper.exit()
      rig.pool.settle()

      XCTAssertEqual(bad.all, ["unchecked crashedAgain"], "\(delay)")

      rig.advance(.milliseconds(500))
      helper = rig.greeted(2)
      XCTAssertEqual(
        rig.sent(helper).map(\.watch), (tabs + [late]).map(\.number), "\(delay)")

      for tab in tabs { XCTAssertEqual(tab.heard, ["lost crashed"], "\(delay)") }
    }
  }

  /// Catches a lookup that ends its helper never failed because it was sent again after a listing
  /// whose watch then ran beside it.
  func testALookupSentAfterAListingsWatchFailsOneCrashLater() {
    let rig = Rig()
    let running = Tab(rig, "/a")
    var helper = start(rig, [running])
    let pending = Tab(rig, "/b")
    pending.list()
    let bad = rig.info("/bad")
    _ = rig.sent(helper)

    helper.exit()
    rig.pool.settle()
    running.list()

    helper = rig.greeted(1)
    let listing = rig.sent(helper)
    XCTAssertEqual(listing.map(\.watch), [pending.number])
    helper.finish(listing[0], "/b")
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["info /bad"])
    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(bad.all, [])
    for tab in [running, pending] { tab.list() }

    rig.advance(.milliseconds(500))
    helper = rig.greeted(2)
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["info /bad"])
    helper.exit()
    rig.pool.settle()

    XCTAssertEqual(bad.all, ["unchecked crashedAgain"])
    for tab in [running, pending] { XCTAssertFalse(tab.heard.contains("lost crashedAgain")) }
  }

  /// Catches a crash laid to the one lookup out although the watch of a name ran beside it.
  func testACrashBesideARunningNameWatchIsLaidToNoLookup() {
    let rig = Rig()
    let file = NameTab(rig, "/f")
    var helper = startName(rig, file)
    let slow = rig.info("/slow")
    _ = rig.sent(helper)

    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(file.heard, ["lost crashed"])
    helper = rig.greeted(1)
    _ = rig.sent(helper)
    file.watchAgain()
    XCTAssertEqual(rig.sent(helper), [], "a new watch joined the lookup sent again")

    rig.advance(LookupPoolLimits().longestResendStep)
    helper.finish(rig.sent(helper))
    helper.exit()
    rig.pool.settle()

    XCTAssertEqual(slow.all, [])
  }

  // MARK: Watches of names

  /// Catches a request that is not answered once the watch is up, or says more than that, and a
  /// change that is not delivered, also one that came before the reply.
  func testAWatchOfANameAnswersOnceAndThenReportsChanges() {
    let rig = Rig()
    let tab = NameTab(rig, "/w/f")
    tab.watchAgain()
    let helper = rig.greeted(0)
    let sent = rig.sent(helper)

    XCTAssertEqual(sent, [.watch(request: sent[0].request, watch: tab.number, path: path("/w/f"))])
    helper.reply(.changed(watch: tab.number))
    helper.reply(.watching(request: sent[0].request))
    helper.reply(.changed(watch: tab.number))
    rig.pool.settle()

    XCTAssertEqual(tab.answers, ["yes watching /w/f"])
    XCTAssertEqual(tab.heard, ["changed", "changed"])
  }

  /// Catches a watch that is stopped and left running in its helper, and a waiting request that is
  /// never answered or starts the watch again.
  func testStoppingAWatchOfANameEndsItAndAnswersWhatWaits() {
    let rig = Rig()
    let running = NameTab(rig, "/w/f")
    let helper = startName(rig, running)

    running.watch.stop()
    XCTAssertEqual(rig.sent(helper), [.stop(watch: running.number)])

    let out = NameTab(rig, "/w/g")
    out.watchAgain()
    let request = rig.sent(helper)[0].request

    out.watch.stop()
    XCTAssertEqual(
      rig.sent(helper), [.withdraw(request: request), .stop(watch: out.number)])
    XCTAssertEqual(out.answers, ["unchecked withdrawn"])

    helper.reply(.watching(request: request))
    XCTAssertEqual(rig.sent(helper), [])

    running.watchAgain()
    rig.pool.settle()
    XCTAssertEqual(rig.sent(helper), [])
    XCTAssertEqual(running.answers, ["yes watching /w/f", "unchecked withdrawn"])
  }

  /// Catches a withdrawn request that leaves its watch in the helper, whether its reply or its
  /// withdrawal comes back, and a refused one that leaves the watch it replaced counted as up.
  func testAWatchOfANameThatNobodyWantsOrThatFailsIsDropped() {
    let rig = Rig()
    let tab = NameTab(rig, "/w/f")
    let helper = startName(rig, tab)

    for reply in [false, true] {
      tab.watchAgain()
      let request = rig.sent(helper)[0].request

      rig.withdraw(tab.listing!)
      XCTAssertEqual(rig.sent(helper), [.withdraw(request: request)])
      helper.reply(reply ? .watching(request: request) : .withdrawn(request: request))
      XCTAssertEqual(rig.sent(helper), [.stop(watch: tab.number)])
    }

    tab.watchAgain()
    helper.reply(.failed(request: rig.sent(helper)[0].request, failure: .posix(ENOENT)))
    XCTAssertEqual(rig.sent(helper), [.stop(watch: tab.number)])
    XCTAssertEqual(tab.answers.last, "no 2")

    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(tab.heard, [])
  }

  /// Catches the failure of a request that another has replaced ending the newer watch.
  func testAReplacedRequestLeavesTheNewerWatchUp() {
    let rig = Rig()
    let tab = NameTab(rig, "/w/f")
    tab.watchAgain()
    let helper = rig.greeted(0)
    let first = rig.sent(helper)[0].request
    let older = tab.listing!
    tab.watchAgain()
    let second = rig.sent(helper)[0].request

    rig.withdraw(older)
    helper.reply(.watching(request: second))
    helper.reply(.withdrawn(request: first))

    XCTAssertEqual(rig.sent(helper), [.withdraw(request: first)])
    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(tab.heard, ["lost crashed"])
  }

  /// Catches a watch whose folder went that says nothing, one that stays counted against its
  /// helper, a request answered as watching although the watch was already gone, and a watch left
  /// running in a helper that the pool no longer counts.
  func testAWatchThatItsHelperCannotKeepIsReportedLost() {
    let rig = Rig()
    let tab = NameTab(rig, "/w/f")
    let helper = startName(rig, tab)

    helper.reply(.unwatched(watch: tab.number))
    rig.pool.settle()
    XCTAssertEqual(tab.heard, ["lost unwatched"])
    XCTAssertEqual(rig.sent(helper), [])

    helper.exit()
    rig.pool.settle()
    XCTAssertEqual(tab.heard, ["lost unwatched"])

    tab.watchAgain()
    let fresh = rig.greeted(1)
    let request = rig.sent(fresh)[0].request
    fresh.reply(.unwatched(watch: tab.number))
    fresh.reply(.watching(request: request))
    rig.pool.settle()

    XCTAssertEqual(tab.answers.last, "unchecked failed(\(EAGAIN))")
    XCTAssertEqual(tab.heard, ["lost unwatched"])
    // The old watch may have said it, and then the helper holds the new one.
    XCTAssertEqual(rig.sent(fresh), [.stop(watch: tab.number)])
  }

  /// The same for a watch that is asked again while it is up, whose old folder went before its
  /// helper read the request, and for one whose request is withdrawn by then.
  func testAWatchAskedAgainAsItIsLostLeavesNoneInTheHelper() {
    for isWithdrawn in [false, true] {
      let rig = Rig()
      let tab = NameTab(rig, "/w/f")
      let helper = startName(rig, tab)

      tab.watchAgain()
      let request = rig.sent(helper)[0].request

      if isWithdrawn {
        rig.withdraw(tab.listing!)
        XCTAssertEqual(rig.sent(helper), [.withdraw(request: request)])
      }

      helper.reply(.unwatched(watch: tab.number))
      helper.reply(.watching(request: request))
      rig.pool.settle()

      XCTAssertEqual(rig.sent(helper), [.stop(watch: tab.number)], "\(isWithdrawn)")
      // With no request left to answer, the watch that was up says that it is gone.
      XCTAssertEqual(tab.heard, isWithdrawn ? ["lost unwatched"] : [], "\(isWithdrawn)")
    }
  }

  /// Catches an end by uniterm told as a crash, and a watch of a name that holds a stuck helper.
  func testAWatchOfANameSaysItWasEndedAndDoesNotHoldItsHelper() {
    let rig = Rig()
    let tab = NameTab(rig, "/Volumes/share/f")
    let share = startName(rig, tab)
    let stuck = rig.info("/Volumes/share/stuck")

    rig.withdraw(stuck)
    rig.advance(wait)

    XCTAssertTrue(share.isKilled)
    XCTAssertEqual(tab.heard, ["lost ended"])
  }

  /// Catches a link at the watched name that is followed, so another name is watched.
  func testALinkAtTheWatchedNameIsNotFollowed() {
    let rig = Rig()
    let tab = NameTab(rig, "/w/link")
    tab.watchAgain()
    let helper = rig.greeted(0)
    let request = rig.sent(helper)[0].request

    helper.reply(.watching(request: request))
    rig.pool.settle()

    XCTAssertEqual(rig.sent(helper), [])
    XCTAssertEqual(tab.answers, ["yes watching /w/link"])
  }

  /// Catches the watch of a name that ends its helper alone set up without end, which had no count.
  func testAWatchOfANameThatEndsItsHelperAloneIsGivenUp() {
    let rig = Rig()
    let tab = NameTab(rig, "/a/f")
    let first = startName(rig, tab)

    first.exit()
    rig.pool.settle()
    tab.watchAgain()
    let second = rig.greeted(1)
    second.finish(rig.sent(second))
    second.exit()
    rig.pool.settle()

    XCTAssertEqual(tab.heard, ["lost crashed", "lost crashedAgain"])
    XCTAssertEqual(rig.helpers.count, 2)
  }

  /// Catches a folder watch given up for a crash that the watch of a name ran beside, and the other
  /// way around.
  func testNeitherKindOfWatchIsBlamedAsAloneBesideTheOther() {
    let rig = Rig()
    let folder = Tab(rig, "/a")
    let name = NameTab(rig, "/a/f")

    for round in 0..<2 {
      folder.list()
      name.watchAgain()
      rig.advance(.seconds(1))

      let helper = rig.greeted(round)
      helper.finish(rig.sent(helper))
      // A turn keeps its step, and the next one follows it.
      rig.advance(LookupPoolLimits().longestResendStep)
      helper.finish(rig.sent(helper))
      helper.exit()
      rig.pool.settle()
    }

    XCTAssertEqual(folder.heard, ["lost crashed", "lost crashed"])
    XCTAssertEqual(name.heard, ["lost crashed", "lost crashed"])
  }

  /// Catches a bad watch of one kind never told apart from healthy ones of the other, so they are
  /// given up with it.
  func testTheBadWatchIsFoundAmongHealthyOnesOfTheOtherKind() {
    for badIsName in [false, true] {
      for delay: Duration in [.zero, .seconds(3)] {
        let run = Run(badAfter: delay, healthy: 3, badIsName: badIsName)

        XCTAssertEqual(run.bad.heard.last, "lost crashedAgain", "\(badIsName) \(delay)")

        for tab in run.healthy {
          XCTAssertFalse(
            tab.heard.contains("lost crashedAgain"), "\(badIsName) \(delay) \(tab.path)")
          XCTAssertTrue(run.isWatched(tab), "\(badIsName) \(delay) \(tab.path)")
        }
      }
    }
  }

  // MARK: Support

  private func path(_ text: String) -> LookupPath {
    LookupPath(text)!
  }

  /// Sets the watch of a name up on a first helper.
  private func startName(_ rig: Rig, _ tab: NameTab) -> FakeHelper {
    tab.watchAgain()

    let helper = rig.greeted(0)
    helper.finish(rig.sent(helper))
    rig.pool.settle()

    return helper
  }

  /// Takes each tab through two crashes, so that the third helper sets them up in turns.
  private func turns(_ rig: Rig, _ tabs: [Tab]) -> FakeHelper {
    let first = start(rig, tabs)
    first.exit()
    rig.pool.settle()
    for tab in tabs { tab.list() }

    let second = rig.greeted(1)
    for message in rig.sent(second) { second.finish(message, "/a") }

    second.exit()
    rig.pool.settle()
    for tab in tabs { tab.list() }
    rig.advance(.milliseconds(500))

    return rig.greeted(2)
  }

  /// Lists each tab's folder on a first helper, and lets every listing finish.
  private func start(_ rig: Rig, _ tabs: [Tab]) -> FakeHelper {
    for tab in tabs { tab.list() }

    let helper = rig.greeted(0)

    for message in rig.sent(helper) { helper.finish(message, "/a") }

    rig.pool.settle()

    return helper
  }
}

/// One tab of the explorer: its watch, and what the watch told it.
private class Tab: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [String] = []
  fileprivate let rig: Rig
  private(set) var watch: LookupWatchHandle!
  var path: String
  var listing: Recorder?

  init(_ rig: Rig, _ path: String) {
    self.rig = rig
    self.path = path
    watch = rig.pool.makeWatch { [weak self] event in
      self?.lock.withLock {
        switch event {
        case .changed: self?.events.append("changed")
        case .lost(let loss): self?.events.append("lost \(loss)")
        }
      }
    }
  }

  var heard: [String] { lock.withLock { events } }

  /// The number the watch goes by in messages.
  var number: UInt64 {
    watch.number
  }

  func list() {
    listing = rig.list(path, watch: watch)
  }

  /// Asks for what the tab watches again, as its owner does after a loss.
  func watchAgain() {
    list()
  }
}

/// A viewer's tab, which watches the name of its file.
private final class NameTab: Tab, @unchecked Sendable {
  private var asked: [Recorder] = []

  /// What each request for the watch was answered.
  var answers: [String] { asked.flatMap(\.all) }

  override func watchAgain() {
    listing = rig.ask(.watch(LookupPath(path)!, watch: watch))
    asked.append(listing!)
  }
}

/// Tabs whose listings finish as soon as they are sent, over helpers that the bad tab's watch ends
/// a set time after it is set up. It runs until that watch is given up.
private final class Run {
  let rig = Rig()
  let bad: Tab
  let healthy: [Tab]
  private var armed: Set<UInt64> = []

  /// With `badLast`, the bad tab is made and listed after the healthy ones. With `badIsName`, the
  /// bad tab watches a name and the healthy ones folders, and the other way around without it.
  init(
    badAfter delay: Duration, healthy count: Int, badLast: Bool = false, badIsName: Bool? = nil
  ) {
    func tab(_ rig: Rig, _ path: String, isName: Bool) -> Tab {
      isName ? NameTab(rig, path) : Tab(rig, path)
    }

    let early = badLast ? nil : tab(rig, "/bad", isName: badIsName == true)
    healthy = (0..<count).map { [rig] in tab(rig, "/ok\($0)", isName: badIsName == false) }
    bad = early ?? tab(rig, "/bad", isName: badIsName == true)

    let tabs = badLast ? healthy + [bad] : [bad] + healthy
    let tick = Duration.milliseconds(100)
    var heard = tabs.map { _ in 0 }
    var sinceArmed: Duration?
    var index = 0

    for tab in tabs { tab.watchAgain() }

    var helper = rig.greeted(0)

    // Far past what eight crashes and their turns take.
    for _ in 0..<2_000 {
      for message in rig.sent(helper) {
        let watch = message.watch

        guard watch != 0 else {
          if case .stop(let watch) = message { armed.remove(watch) }

          continue
        }

        helper.finish(message, "/synthetic/\(message.request)")
        armed.insert(watch)

        if watch == bad.number { sinceArmed = .zero }
      }

      rig.pool.settle()

      if let elapsed = sinceArmed, elapsed >= delay {
        sinceArmed = nil
        armed = []
        helper.exit()
        rig.pool.settle()
      }

      var relisted = false

      for (place, tab) in tabs.enumerated() {
        let events = tab.heard

        if events.count > heard[place] {
          heard[place] = events.count

          if events.last == "lost crashed" {
            tab.watchAgain()
            relisted = true
          }
        }
      }

      if helper.isKilled, rig.helpers.count > index + 1 {
        index += 1
        helper = rig.greeted(index)
        continue
      }

      if relisted { continue }

      // Once the bad one is given up, the turns that are left run out and the rest are set up.
      if bad.heard.last == "lost crashedAgain", healthy.allSatisfy(isWatched) { break }

      rig.advance(tick)

      if let elapsed = sinceArmed { sinceArmed = elapsed + tick }
    }
  }

  func isWatched(_ tab: Tab) -> Bool { armed.contains(tab.number) }
}

extension FakeHelper {
  /// Answers a listing whole, with its watch set up, or a watch of a name.
  fileprivate func finish(_ message: LookupAppMessage, _ path: String) {
    if case .watch = message {
      reply(.watching(request: message.request))
    } else {
      folder(message.request, at: path, isWatched: true)
      reply(.listed(request: message.request))
    }
  }

  fileprivate func finish(_ messages: [LookupAppMessage]) {
    for message in messages where message.watch != 0 { finish(message, "/a") }
  }
}

extension LookupAppMessage {
  /// The watch a listing or a watch request names, or 0.
  fileprivate var watch: UInt64 {
    switch self {
    case .list(_, let watch, _, _), .watch(_, let watch, _): return watch
    default: return 0
    }
  }
}
