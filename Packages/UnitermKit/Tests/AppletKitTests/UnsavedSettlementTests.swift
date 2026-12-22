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
}
