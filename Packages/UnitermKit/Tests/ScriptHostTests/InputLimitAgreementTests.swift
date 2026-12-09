import DocumentWire
import ScriptWire
import XCTest

/// The page index travels on two wires that share no module. The document helper's reply is
/// bounded by `DocumentProtocol`, and the command's index by `ScriptProtocol`. If a pair drifts
/// apart, a page index the app accepts from the helper is refused on the way to the command, or the
/// other way round, and the run fails on a deck inside its stated limits.
final class InputLimitAgreementTests: XCTestCase {
  func testEachLimitHoldsTheSameValueOnBothWires() {
    XCTAssertEqual(ScriptProtocol.maxInputPages, DocumentProtocol.maxIndexPages)
    XCTAssertEqual(ScriptProtocol.maxInputTitleBytes, DocumentProtocol.maxOutlineTitleBytes)
    XCTAssertEqual(ScriptProtocol.maxInputOutlineBytes, DocumentProtocol.maxOutlineBytes)
    XCTAssertEqual(ScriptProtocol.inputTitleOverhead, DocumentProtocol.outlineEntryOverhead)
  }
}
