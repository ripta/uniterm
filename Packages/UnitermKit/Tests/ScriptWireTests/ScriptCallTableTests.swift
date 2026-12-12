import XCTest

@testable import ScriptWire

/// The table that says which Janet function is which wire call, and which power each needs. The
/// app's call boundary and the script lint both read it.
final class ScriptCallTableTests: XCTestCase {
  /// Catches a call whose name or power is changed in one place. The expected values are written
  /// out by wire code, apart from the table, so a row edited alone fails here.
  func testEveryWireCallHasItsJanetNameAndPower() {
    let expected: [UInt16: (name: String, power: ScriptCallPower?)] = [
      1: ("post-status", nil),
      2: ("list-windows", .paneControl),
      4: ("open-pane", .paneControl),
      5: ("open-tab", .paneControl),
      6: ("send", .paneControl),
      7: ("send-command", .paneControl),
      8: ("request-layout", .paneControl),
      9: ("read-clipboard", .clipboardRead),
      10: ("write-clipboard", .clipboardWrite),
      11: ("open-form", .askUser),
      12: ("wait-form", .askUser),
      13: ("discard-form", .askUser),
      14: ("list-panes", .paneControl),
      15: ("find-tabs", .paneControl),
      16: ("capture", .paneControl),
      17: ("read-capture", .paneControl),
      18: ("discard-capture", .paneControl),
      19: ("read-command-events", .controllerCommands),
      20: ("zoom-pane", .paneZoom),
      21: ("unzoom-pane", .paneZoom),
      22: ("open-window", .windowOpen),
      23: ("place-window", .windowPlacement),
      24: ("set-menu-bar-icon", .menuBar),
      25: ("remove-menu-bar-icon", .menuBar),
      26: ("set-menu-bar-menu", .menuBar),
      27: ("adopt-group", .paneControl),
      28: ("open-file", .pathRead),
    ]
    let samples = ScriptCodecTests.calls + [.postStatus(level: .info, text: "")]
    var seen: Set<UInt16> = []

    for call in samples {
      let row = expected[call.code]

      XCTAssertEqual(call.kind.janetName, row?.name, "\(call)")
      XCTAssertEqual(call.kind.power, row?.power, "\(call)")

      seen.insert(call.code)
    }

    XCTAssertEqual(seen, Set(expected.keys))
    XCTAssertEqual(ScriptCallKind.allCases.count, expected.count)
  }

  /// Catches a call that opens or asks and is filed as taking nothing, or a command-carrying call
  /// that is not routed through the applet's schema. Each call says what it takes, from the table.
  /// Only `send-command` leaves the answer to the applet's schema. The opening and asking calls
  /// are the ones the budget's later kinds take, so this list is what they must gate.
  func testEveryCallSaysWhatItTakesFromTheUser() {
    func names(_ takes: ScriptCallTakes) -> [String] {
      ScriptCallKind.allCases.filter { $0.takes == takes }.map(\.janetName).sorted()
    }

    XCTAssertEqual(names(.byCommand), ["send-command"])
    XCTAssertEqual(
      names(.opening),
      ["open-file", "open-pane", "open-tab", "open-window", "place-window", "request-layout"])
    XCTAssertEqual(names(.selection), ["unzoom-pane", "zoom-pane"])
    XCTAssertEqual(names(.asking), ["open-form"])
    XCTAssertEqual(
      names(.nothing).count + 1 + 6 + 2 + 1, ScriptCallKind.allCases.count,
      "every call is in exactly one group")
  }

  /// Catches a name that finds the wrong call, or one that finds a call it should not.
  func testANameFindsItsCallAndAnUnknownNameFindsNone() {
    for kind in ScriptCallKind.allCases {
      XCTAssertEqual(ScriptCallKind.named(kind.janetName), kind)
    }

    XCTAssertNil(ScriptCallKind.named("api-version"))
    XCTAssertNil(ScriptCallKind.named("uniterm/send"))
  }
}
