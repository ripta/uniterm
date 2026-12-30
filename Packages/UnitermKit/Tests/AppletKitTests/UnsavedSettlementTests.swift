import AppletTestSupport
import XCTest

@testable import AppletKit

@MainActor
final class UnsavedSettlementTests: XCTestCase {
  /// Catches a cancel at the wait for a Save answer that goes on to the next entry once the running
  /// save returns, which for an untitled tab opens a save panel.
  func testCancelAtTheWaitAfterASaveStartsNoLaterSave() async {
    let works = ["a", "b"].map { AppletUnsavedWork(label: $0, tab: .make()) }
    let step = HeldStep()
    var saved: [[String]] = []

    let party = UnsavedParty(
      id: ObjectIdentifier(self), unsaved: { works }, saving: { [] }, untilSavesEnd: {},
      stopSaves: { _ in },
      save: { listed in
        saved.append(listed.map(\.label))
        await step.wait()
        return true
      })
    let settlement = UnsavedSettlement(
      parties: { [party] }, waitDetail: { "" }, stopTitle: "Stop", lifetime: LinkLifetime(),
      awaitSaves: { _, _ in .cancel }, ask: { _, _ in .save })

    let went = await settlement.run()
    await step.open()
    await settlement.saveTask?.value

    XCTAssertFalse(went)
    XCTAssertEqual(saved, [["a"]])
  }

  /// A party with one unsaved tab that records what it is told about settling.
  private func settlingParty(
    _ work: AppletUnsavedWork, told: @escaping (Bool) -> Void
  ) -> UnsavedParty {
    UnsavedParty(
      id: ObjectIdentifier(self), unsaved: { [work] }, saving: { [] }, untilSavesEnd: {},
      stopSaves: { _ in }, save: { _ in true }, settling: told)
  }

  /// Catches a settlement that leaves a party open to a program's edits while its question is up,
  /// or that never takes the hold back. The party hears true before the first question, once
  /// however often the question comes, and false once the run ends, whatever the answer.
  func testAPartyIsSettlingFromTheFirstQuestionUntilTheRunEnds() async {
    for answer in [AppletUnsavedAnswer.cancel, .discard] {
      let work = AppletUnsavedWork(label: "a", tab: .make())
      var told: [Bool] = []
      var heldAtQuestion: [Bool] = []
      var questions = 0

      let party = settlingParty(work) { told.append($0) }
      let settlement = UnsavedSettlement(
        parties: { [party] }, waitDetail: { "" }, stopTitle: "Stop", lifetime: LinkLifetime(),
        awaitSaves: { _, _ in .ended },
        ask: { _, _ in
          questions += 1
          heldAtQuestion.append(told == [true])

          // A Save that leaves the work unsaved brings the question back, for a second pass.
          return questions == 1 && answer == .discard ? .save : answer
        })

      _ = await settlement.run()

      XCTAssertEqual(told, [true, false], "\(answer)")
      XCTAssertEqual(heldAtQuestion, Array(repeating: true, count: questions), "\(answer)")
    }
  }

  /// Catches a hold that covers only the parties with unsaved work, where a program's edit to a
  /// clean pane brings the question back. A party with nothing unsaved is told too.
  func testAPartyWithNothingUnsavedIsSettlingToo() async {
    let work = AppletUnsavedWork(label: "a", tab: .make())
    var cleanTold: [Bool] = []

    let dirty = settlingParty(work) { _ in }
    let clean = UnsavedParty(
      id: ObjectIdentifier(UnsavedSettlementTests.self), unsaved: { [] }, saving: { [] },
      untilSavesEnd: {}, stopSaves: { _ in }, save: { _ in true },
      settling: { cleanTold.append($0) })
    let settlement = UnsavedSettlement(
      parties: { [dirty, clean] }, waitDetail: { "" }, stopTitle: "Stop",
      lifetime: LinkLifetime(), awaitSaves: { _, _ in .ended },
      ask: { _, _ in
        XCTAssertEqual(cleanTold, [true])
        return .discard
      })

    let went = await settlement.run()

    XCTAssertTrue(went)
    XCTAssertEqual(cleanTold, [true, false])
  }

  /// Catches a hold that ends before the save a Save answer starts, where an edit that lands during
  /// the write brings the question back. The party is still settling while its save runs.
  func testAPartyIsStillSettlingWhileItsSaveRuns() async {
    let work = AppletUnsavedWork(label: "a", tab: .make())
    var told: [Bool] = []
    var heldAtSave: Bool?
    var saved = false

    let party = UnsavedParty(
      id: ObjectIdentifier(self), unsaved: { saved ? [] : [work] }, saving: { [] },
      untilSavesEnd: {}, stopSaves: { _ in },
      save: { _ in
        heldAtSave = told == [true]
        saved = true
        return true
      }, settling: { told.append($0) })
    let settlement = UnsavedSettlement(
      parties: { [party] }, waitDetail: { "" }, stopTitle: "Stop", lifetime: LinkLifetime(),
      awaitSaves: { _, _ in .ended }, ask: { _, _ in .save })

    let went = await settlement.run()

    XCTAssertTrue(went)
    XCTAssertEqual(heldAtSave, true)
    XCTAssertEqual(told, [true, false])
  }
}
