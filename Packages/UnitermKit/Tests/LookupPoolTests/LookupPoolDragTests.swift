import Darwin
import Foundation
import LookupWire
import XCTest

@testable import LookupPool

/// The pool's rules for a drag's checks, over helpers that do what each test says.
final class LookupPoolDragTests: XCTestCase {
  private let wait = LookupPoolLimits().stuckAfter

  private func drag(
    _ rig: Rig, _ folder: String = "/d", names: [String] = ["a"]
  ) -> Recorder {
    rig.ask(
      .reach(in: LookupPath(folder)!, names: names.map { Data($0.utf8) }), for: .noPane,
      priority: .drag)
  }

  private func link(_ rig: Rig, _ path: String) -> Recorder {
    rig.ask(.info(LookupPath(path)!, followsLink: true), priority: .background)
  }

  /// Catches a drag of many files that sends a lookup for each, and so takes every place.
  func testADragOfManyFilesIsOneMessageAndOneCall() {
    let rig = Rig()
    let dragged = drag(rig, names: (0..<500).map { "f\($0)" })
    let helper = rig.greeted(0)
    let sent = rig.sent(helper)

    XCTAssertEqual(sent.map(\.summary), ["reach /d 500"])
    _ = rig.list("/d")
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["list /d"])

    helper.reply(.reached(request: sent[0].request, elsewhere: [2, 499]))
    rig.pool.settle()
    XCTAssertEqual(dragged.all, ["yes reached /d [2, 499]"])
  }

  /// Catches a drag behind a folder's many links, and drags that take the places a listing needs.
  func testDragsGoAheadOfWaitingLinksAndNeverTakeEveryPlace() {
    let rig = Rig()
    var links = [link(rig, "/l0")]
    let helper = rig.greeted(0)
    links += (1..<5).map { link(rig, "/l\($0)") }
    let first = rig.sent(helper)
    XCTAssertEqual(first.count, 4)

    _ = drag(rig)
    XCTAssertEqual(rig.sent(helper), [], "the drag took a fifth place")
    _ = rig.list("/x")
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["list /x"])

    helper.reply(.info(request: first[0].request, info: .fake()))
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["reach /d 1"])

    for number in 0..<5 { _ = drag(rig, "/e\(number)") }

    XCTAssertEqual(rig.sent(helper), [])
  }

  /// Catches a drag that waits for a place which a stuck check holds, checks of one drive that
  /// refuse a drag from another, link lookups counted as stuck checks, and a refused drag that puts
  /// off the end of the stuck helper.
  func testADragPastTheDrivesPlacesIsRefusedAtOnce() {
    let rig = Rig()
    let stuck = (0..<4).map { drag(rig, "/Volumes/share/s\($0)") }
    let share = rig.greeted(0)
    XCTAssertEqual(rig.sent(share).count, 4)

    for dragged in stuck { rig.withdraw(dragged) }

    XCTAssertEqual(rig.sent(share).map(\.summary), Array(repeating: "withdraw", count: 4))
    rig.advance(wait - .milliseconds(1))

    let refused = drag(rig, "/Volumes/share/fifth")
    XCTAssertEqual(refused.all, ["unchecked placesTaken"])
    XCTAssertEqual(rig.sent(share), [])

    _ = drag(rig, "/Volumes/other/d")
    let other = rig.greeted(1)
    XCTAssertEqual(rig.sent(other).map(\.summary), ["reach /Volumes/other/d 1"])
    XCTAssertFalse(share.isKilled)

    rig.advance(.milliseconds(1))
    XCTAssertTrue(share.isKilled, "the refused drag put off the end of the stuck helper")
  }

  /// Catches a stuck check that returns and keeps its place, which would refuse every later drag.
  func testAStuckCheckThatReturnsGivesItsPlaceBack() throws {
    let rig = Rig()
    let stuck = (0..<4).map { drag(rig, "/s\($0)") }
    let helper = rig.greeted(0)
    let sent = rig.sent(helper)

    for dragged in stuck { rig.withdraw(dragged) }

    _ = rig.sent(helper)
    XCTAssertEqual(drag(rig).all, ["unchecked placesTaken"])

    helper.reply(.withdrawn(request: try XCTUnwrap(sent.first).request))
    rig.pool.settle()

    let next = drag(rig)
    XCTAssertEqual(next.all, [])
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["reach /d 1"])
  }

  func testWithdrawnLinkLookupsDoNotRefuseADrag() {
    let rig = Rig()
    var links = [link(rig, "/l0")]
    let helper = rig.greeted(0)
    links += (1..<4).map { link(rig, "/l\($0)") }
    let sent = rig.sent(helper)

    for looking in links { rig.withdraw(looking) }

    _ = rig.sent(helper)
    let dragged = drag(rig)
    XCTAssertEqual(dragged.all, [])
    XCTAssertEqual(rig.sent(helper), [])

    helper.reply(.withdrawn(request: sent[0].request))
    XCTAssertEqual(rig.sent(helper).map(\.summary), ["reach /d 1"])
  }

  /// Catches a drag that waits for lookups sent again one at a time, which can take seconds, and a
  /// crash beside it laid to the wrong lookup.
  func testADragGoesAtOnceBesideALookupSentAgainAndTakesNoBlame() throws {
    let rig = Rig()
    let first = rig.info("/a")
    let second = rig.info("/b")
    let one = rig.greeted(0)
    XCTAssertEqual(rig.sent(one).count, 2)
    let dragged = drag(rig)
    XCTAssertEqual(rig.sent(one).map(\.summary), ["reach /d 1"])
    one.exit()

    // The drag's check goes to the next helper at once, and not behind the line.
    let two = rig.greeted(1)
    let resent = rig.sent(two)
    XCTAssertEqual(resent.count, 2)

    let again = resent.filter { $0.summary != "reach /d 1" }
    XCTAssertEqual(again.count, 1)

    let reach = try XCTUnwrap(resent.first { $0.summary == "reach /d 1" })
    two.reply(.reached(request: reach.request, elsewhere: []))
    rig.pool.settle()
    XCTAssertEqual(dragged.all, ["yes reached /d []"])

    let beside = drag(rig)
    XCTAssertEqual(rig.sent(two).map(\.summary), ["reach /d 1"])
    two.exit()
    rig.pool.settle()

    // A second crash in a row has a wait, which no drag sits through.
    XCTAssertEqual(first.all + second.all, [], "one of them was blamed")
    XCTAssertEqual(beside.all, ["unchecked restarting"])

    rig.advance(.milliseconds(500))
    let three = rig.greeted(2)
    XCTAssertEqual(rig.sent(three).map(\.summary), [again[0].summary])

    // Alone on its helper now, the one that ends it is found.
    three.exit()
    rig.pool.settle()
    let failed = again[0].summary == "info /a" ? first : second
    XCTAssertEqual(failed.all, ["unchecked crashedAgain"])
    XCTAssertEqual((again[0].summary == "info /a" ? second : first).all, [])
  }

  /// Catches the name a reach could not look at lost on the way to the drag.
  func testAFailedRowReachesTheDrag() throws {
    let rig = Rig()
    let dragged = drag(rig, names: ["a", "b"])
    let helper = rig.greeted(0)
    let request = try XCTUnwrap(rig.sent(helper).first).request

    helper.reply(.unreached(request: request, row: 1, failure: .posix(EIO)))
    rig.pool.settle()

    XCTAssertEqual(dragged.all, ["yes unreached 1 \(EIO)"])
    XCTAssertFalse(helper.isKilled)
  }

  /// Catches a failed row that was not asked about, or one that says something of its file, which
  /// is no failure.
  func testAFailedRowThatDoesNotFitEndsTheHelper() throws {
    let replies: [(UInt16, LookupFailure)] = [
      (2, .posix(EIO)), (0, .posix(ENOENT)), (0, .notRegularFile(.folder)),
    ]

    for (row, failure) in replies {
      let rig = Rig()
      _ = drag(rig, names: ["a", "b"])
      let helper = rig.greeted(0)
      let request = try XCTUnwrap(rig.sent(helper).first).request

      helper.reply(.unreached(request: request, row: row, failure: failure))
      rig.pool.settle()

      XCTAssertTrue(helper.isKilled, "\(row) \(failure)")
    }
  }

  /// Catches a reply that names what was not asked about, which a drag would then look up.
  func testAReplyThatNamesWhatWasNotAskedEndsTheHelper() {
    for elsewhere: [UInt16] in [[2], [1, 0], [0, 0]] {
      let rig = Rig()
      _ = drag(rig, names: ["a", "b"])
      let helper = rig.greeted(0)
      let request = rig.sent(helper)[0].request

      helper.reply(.reached(request: request, elsewhere: elsewhere))
      rig.pool.settle()

      XCTAssertTrue(helper.isKilled, "\(elsewhere)")
    }
  }

  /// Catches a message past its bounds sent, which ends the helper with every lookup it holds.
  func testADragPastTheBoundsIsNotSent() {
    let rig = Rig()
    let many = drag(rig, names: (0...LookupProtocol.maxReachNames).map { "f\($0)" })
    let long = drag(rig, names: [String(repeating: "n", count: LookupProtocol.maxNameBytes + 1)])

    XCTAssertEqual(many.all, ["unchecked failed(\(E2BIG))"])
    XCTAssertEqual(long.all, ["unchecked failed(\(E2BIG))"])
    XCTAssertEqual(rig.helpers.count, 0)
  }

  /// Catches a folder that is now a link looked into by the helper of the drive it left.
  func testAFolderThatIsNowALinkIsFollowedToItsDrive() {
    let rig = Rig()
    let dragged = drag(rig, "/l")
    let local = rig.greeted(0)

    local.reply(.failed(request: rig.sent(local)[0].request, failure: .posix(ELOOP)))
    let step = rig.sent(local)
    XCTAssertEqual(step.map(\.summary), ["info /l"])
    local.reply(
      .info(request: step[0].request, info: .fake(.link, target: "/Volumes/share/t")))

    XCTAssertEqual(rig.sent(local).map(\.summary), [])

    let share = rig.greeted(1)
    let sent = rig.sent(share)

    XCTAssertEqual(sent.map(\.summary), ["reach /Volumes/share/t 1"])
    share.reply(.reached(request: sent[0].request, elsewhere: []))
    rig.pool.settle()
    XCTAssertEqual(dragged.all, ["yes reached /Volumes/share/t []"])
  }
}
