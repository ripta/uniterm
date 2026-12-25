import Foundation
import LookupWire
import XCTest

@testable import LookupPool

/// Which lookup of a drive goes first, and how a listing is held until its watch is set up, over
/// fake helpers.
final class LookupPoolListingTests: XCTestCase {
  private func answerInfo(_ helper: FakeHelper, _ request: UInt64) {
    helper.reply(.info(request: request, info: .fake()))
  }

  /// Catches a selected tab's listing that waits behind hidden ones or behind what links lead to,
  /// and a terminal's check that waits behind any of them.
  func testWaitingLookupsGoByPriorityAndThenByAge() {
    var limits = LookupPoolLimits()
    limits.callsPerDrive = 1
    limits.keptForTerminals = 0

    let rig = Rig(limits: limits)

    _ = rig.info("/Volumes/share/running")

    let share = rig.greeted(0)
    let running = rig.sent(share)

    _ = rig.list("/Volumes/share/kinds", priority: .background)
    _ = rig.list("/Volumes/share/hidden")
    _ = rig.list("/Volumes/share/shown", priority: .first)
    _ = rig.info("/Volumes/share/terminal", for: .terminalCheck)

    var order: [String] = []

    answerInfo(share, running[0].request)

    for _ in 0..<4 {
      guard let sent = rig.sent(share).first else { break }

      order.append(sent.summary)

      if case .list = sent {
        share.folder(sent.request)
        share.reply(.listed(request: sent.request))
      } else {
        answerInfo(share, sent.request)
      }
    }

    XCTAssertEqual(
      order,
      [
        "info /Volumes/share/terminal", "list /Volumes/share/shown",
        "list /Volumes/share/hidden", "list /Volumes/share/kinds",
      ])
  }

  /// Catches a newly selected tab whose listing keeps its place behind those that wait.
  func testAPriorityRaisedWhileALookupWaitsMovesIt() {
    var limits = LookupPoolLimits()
    limits.callsPerDrive = 1
    limits.keptForTerminals = 0

    let rig = Rig(limits: limits)

    _ = rig.info("/Volumes/share/running")

    let share = rig.greeted(0)
    let running = rig.sent(share)

    _ = rig.info("/Volumes/share/a")
    let selected = rig.info("/Volumes/share/b")

    selected.ticket?.setPriority(.first)
    answerInfo(share, running[0].request)
    XCTAssertEqual(rig.sent(share).map(\.summary), ["info /Volumes/share/b"])
  }

  /// Catches lookups sent out of order, or a withdrawn one sent, once many that waited were
  /// withdrawn.
  func testTheLookupsThatStayKeepTheirOrderWhenOthersAreWithdrawn() {
    var limits = LookupPoolLimits()
    limits.callsPerDrive = 1
    limits.keptForTerminals = 0

    let rig = Rig(limits: limits)

    _ = rig.info("/Volumes/share/running")

    let share = rig.greeted(0)
    let running = rig.sent(share)
    let waiting = (0..<200).map { rig.info("/Volumes/share/\($0)") }

    for (index, recorder) in waiting.enumerated() where index % 50 != 7 { rig.withdraw(recorder) }

    waiting[157].ticket?.setPriority(.first)
    answerInfo(share, running[0].request)

    var order: [String] = []

    while let sent = rig.sent(share).first(where: { if case .info = $0 { true } else { false } }) {
      order.append(sent.summary)
      answerInfo(share, sent.request)
    }

    XCTAssertEqual(order, [157, 7, 57, 107].map { "info /Volumes/share/\($0)" })
  }

  /// Catches the lookups of many links taking every place of their drive, so a folder there waits
  /// for all of them before it lists.
  func testBackgroundLookupsLeaveRoomForAListing() {
    let rig = Rig()

    for index in 0..<20 {
      _ = rig.ask(
        .info(LookupPath("/Volumes/share/link\(index)")!, followsLink: true),
        priority: .background)
    }

    let share = rig.greeted(0)

    XCTAssertEqual(rig.sent(share).count, LookupPoolLimits().backgroundCalls)

    _ = rig.list("/Volumes/share/folder")
    XCTAssertEqual(rig.sent(share).map(\.summary), ["list /Volumes/share/folder"])
  }

  /// Catches links that lead to a drive that no longer answers holding back a listing of another.
  func testEightStuckLookupsOnOneDriveDoNotDelayAListingOnAnother() {
    let rig = Rig()

    for index in 0..<8 { _ = rig.info("/Volumes/share/stuck\(index)") }

    _ = rig.sent(rig.greeted(0))

    let listing = rig.list("/Users/a")
    let local = rig.greeted(1)
    let sent = rig.sent(local)

    local.folder(sent[0].request)
    local.reply(.listed(request: sent[0].request))
    rig.pool.settle()

    XCTAssertEqual(listing.all.last, "yes listed /Users/a")
  }

  /// Catches a held listing told to go on before its watch is set up, and one never told.
  func testAHeldListingGoesOnOnlyWhenItIsReleased() {
    let rig = Rig()
    let listing = rig.list("/Users/a", .held)
    let local = rig.greeted(0)
    let sent = rig.sent(local)

    local.folder(sent[0].request)
    rig.pool.settle()

    XCTAssertEqual(listing.all, ["opened"])
    XCTAssertEqual(rig.sent(local), [])

    listing.holds[0].release()
    XCTAssertEqual(rig.sent(local), [.proceed(request: sent[0].request)])
  }

  /// Catches the hold of a listing lost to a crash letting its second send go on before the watch
  /// of that one is set up.
  func testTheHoldOfAnEarlierSendDoesNothing() {
    let rig = Rig()
    let listing = rig.list("/Users/a", .held)
    let first = rig.greeted(0)

    first.folder(rig.sent(first)[0].request)
    rig.pool.settle()
    first.exit()

    let second = rig.greeted(1)
    let again = rig.sent(second)

    second.folder(again[0].request)
    rig.pool.settle()

    XCTAssertEqual(listing.all, ["opened", "opened"])

    listing.holds[0].release()
    XCTAssertEqual(rig.sent(second), [])

    listing.holds[1].release()
    XCTAssertEqual(rig.sent(second), [.proceed(request: again[0].request)])
  }

  /// Catches entries taken before the folder they were read from is known, whose real path a read
  /// scope is checked against, and a folder that is named twice.
  func testEntriesWithNoFolderAndASecondFolderDoNotFit() {
    for named in [false, true] {
      let rig = Rig()
      let listing = rig.list("/Users/a")
      let local = rig.greeted(0)
      let request = rig.sent(local)[0].request

      if named {
        local.folder(request)
        local.folder(request)
      } else {
        local.reply(.listed(request: request))
      }

      rig.pool.settle()

      XCTAssertTrue(local.isKilled, "named: \(named)")
      XCTAssertFalse(listing.all.contains { $0.hasPrefix("yes") })
    }
  }
}
