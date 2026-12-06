import ControllerPackage
import XCTest

@testable import ScriptHost

/// The rules a layout of the drop-down must meet, on the JSON the Janet shim writes. They prove
/// what is refused and what each element reads as. They cannot prove what a drop-down draws.
final class MenuBarLayoutTests: XCTestCase {
  private let commands = [
    DeclaredCommand(name: "rerun", title: "Rerun"),
    DeclaredCommand(name: "mode", title: "Watch Mode"),
    DeclaredCommand(name: "open-build", title: "Recent Builds"),
  ]

  private func parse(_ json: String, symbols: Set<String> = ["bolt", "star"]) throws
    -> [MenuBarRow]
  {
    try MenuBarLayout.parse(json: json, commands: commands, hasSymbol: { symbols.contains($0) })
  }

  private func refusal(
    _ json: String, symbols: Set<String> = ["bolt", "star"], line: UInt = #line
  ) -> String {
    do {
      _ = try parse(json, symbols: symbols)

      XCTFail("the layout was read: \(json)", line: line)

      return ""
    } catch let error as ScriptCallError {
      return error.text
    } catch {
      XCTFail("\(error)", line: line)

      return ""
    }
  }

  /// Catches an element read as another kind, or a field dropped on the way. Every element of the
  /// proposal's build watcher reads as its own row, and an action takes the title the file
  /// declared for the command.
  func testEveryElementKindReadsAsItsOwnRow() throws {
    let rows = try parse(
      """
      [{"title":"Build Watcher","value":"Failing"},{"status":"Last run: 2 minutes ago"},
       "separator",{"action":"rerun"},"separator",{"heading":"Watch Mode"},
       {"choices":"mode","selected":"save","entries":[
         {"title":"On Save","symbol":"bolt","value":"save"},{"title":"On Commit","value":"commit"}]},
       {"heading":"Recent Builds"},
       {"list":"open-build","entries":[{"title":"#41 passed","value":"41"}]}]
      """)

    XCTAssertEqual(
      rows,
      [
        .title("Build Watcher", value: "Failing"),
        .status("Last run: 2 minutes ago"),
        .separator,
        .action(command: "rerun", title: "Rerun"),
        .separator,
        .heading("Watch Mode"),
        .choices(
          command: "mode", selected: "save",
          entries: [
            MenuBarEntry(title: "On Save", symbol: "bolt", value: "save"),
            MenuBarEntry(title: "On Commit", symbol: nil, value: "commit"),
          ]),
        .heading("Recent Builds"),
        .list(command: "open-build", entries: [MenuBarEntry(title: "#41 passed", value: "41")]),
      ])
  }

  /// Catches a kind chosen by anything but its key. A struct with two kind keys, with none, or
  /// with a key its kind does not take is refused, and so is every bare string but the separator.
  func testTheKindComesFromTheKeyAndAmbiguousOrUnknownElementsAreRefused() {
    XCTAssertTrue(refusal(#"[{"status":"a","heading":"b"}]"#).contains("more than one kind"))
    XCTAssertTrue(refusal(#"[{"value":"a"}]"#).contains("names no kind"))
    XCTAssertTrue(refusal(#"[{"status":"a","value":"b"}]"#).contains("takes no :value"))
    XCTAssertTrue(refusal(#"[{"action":"rerun","subtitle":"x"}]"#).contains("takes no :subtitle"))
    XCTAssertTrue(refusal(#"["foo"]"#).contains("bare string"))
    XCTAssertTrue(refusal(#"[7]"#).contains("neither a struct"))
    XCTAssertTrue(refusal(#"{"status":"a"}"#).contains("must be a list"))
  }

  /// Catches an action, group, or list that names a command the file did not declare under the
  /// menu bar. A command only the palette declared is not one, so it is refused too.
  func testAnElementMustNameACommandDeclaredUnderTheMenuBar() {
    XCTAssertTrue(refusal(#"[{"action":"go-away"}]"#).contains("did not declare"))
    XCTAssertTrue(
      refusal(#"[{"choices":"next-slide","entries":[]}]"#).contains("did not declare"))
    XCTAssertTrue(refusal(#"[{"list":"nope","entries":[]}]"#).contains("did not declare"))
  }

  /// Catches an entry that carries a subtitle or lacks a value, and a symbol the system lacks.
  func testEntriesTakeATitleAValueAndAKnownSymbolAndNothingElse() {
    XCTAssertTrue(
      refusal(#"[{"list":"open-build","entries":[{"title":"A","value":"1","subtitle":"s"}]}]"#)
        .contains("never has a subtitle"))
    XCTAssertTrue(
      refusal(#"[{"list":"open-build","entries":[{"title":"A"}]}]"#).contains("needs a :value"))
    XCTAssertTrue(
      refusal(#"[{"list":"open-build","entries":[{"title":"A","value":"1","symbol":"no.such"}]}]"#)
        .contains("no SF Symbol named \"no.such\""))
    XCTAssertTrue(refusal(#"[{"list":"open-build"}]"#).contains("needs :entries"))
  }

  /// Catches a layout that holds more than the row cap, and one that miscounts. Each entry counts
  /// as one row in place of its element, and each other element counts as one. A full layout is
  /// read, and one more row is refused.
  func testTheRowCapCountsEachElementAndEachEntry() throws {
    func entries(_ count: Int) -> String {
      (0..<count).map { #"{"title":"E\#($0)","value":"\#($0)"}"# }.joined(separator: ",")
    }

    let cap = MenuBarLayout.maxRows

    XCTAssertNoThrow(
      try parse(#"[{"action":"rerun"},{"list":"open-build","entries":[\#(entries(cap - 1))]}]"#))
    XCTAssertTrue(
      refusal(#"[{"action":"rerun"},{"list":"open-build","entries":[\#(entries(cap))]}]"#)
        .contains("more than \(cap) rows"))
    XCTAssertNoThrow(
      try parse("[" + Array(repeating: #""separator""#, count: cap).joined(separator: ",") + "]"))
    XCTAssertTrue(
      refusal("[" + Array(repeating: #""separator""#, count: cap + 1).joined(separator: ",") + "]")
        .contains("more than"))
  }

  /// Catches a second title that is accepted. A layout holds at most one.
  func testASecondTitleIsRefused() {
    XCTAssertTrue(refusal(#"[{"title":"A"},{"title":"B"}]"#).contains("two titles"))
  }

  /// Catches text cut or let through past its bound, and a value cut. Text and a value of exactly
  /// the bound are read whole, one byte more is refused, and nothing is shortened.
  func testTextAndValuesPastTheirBoundAreRefusedAndNeverCut() throws {
    let text = String(repeating: "a", count: MenuBarLayout.maxTextBytes)
    let value = String(repeating: "v", count: MenuBarLayout.maxValueBytes)

    let rows = try parse(
      #"[{"status":"\#(text)"},{"list":"open-build","entries":[{"title":"A","value":"\#(value)"}]}]"#
    )

    XCTAssertEqual(rows.first, .status(text))
    XCTAssertEqual(
      rows.last, .list(command: "open-build", entries: [MenuBarEntry(title: "A", value: value)]))
    XCTAssertTrue(refusal(#"[{"status":"\#(text)a"}]"#).contains("more than"))
    XCTAssertTrue(
      refusal(#"[{"list":"open-build","entries":[{"title":"A","value":"\#(value)v"}]}]"#)
        .contains("never cut"))
    XCTAssertTrue(refusal(#"[{"heading":"  "}]"#).contains("not empty"))
  }

  /// Catches a group whose selected value must match an entry. It need not: a value that matches
  /// none is kept as set, and the presenter shows no checkmark for it.
  func testASelectedValueThatMatchesNoEntryIsKeptAsSet() throws {
    let rows = try parse(
      #"[{"choices":"mode","selected":"nope","entries":[{"title":"A","value":"a"}]}]"#)

    XCTAssertEqual(
      rows,
      [
        .choices(
          command: "mode", selected: "nope", entries: [MenuBarEntry(title: "A", value: "a")])
      ])
  }

  /// Catches an empty group or list that counts as no row, so a layout of empty ones is unbounded.
  /// Each takes one row, and a layout of only empty ones stops at the cap.
  func testAnEmptyGroupOrListCountsAsOneRow() throws {
    let empty = #"{"list":"open-build","entries":[]}"#
    let cap = MenuBarLayout.maxRows

    XCTAssertEqual(MenuBarRow.list(command: "a", entries: []).weight, 1)
    XCTAssertEqual(MenuBarRow.choices(command: "a", selected: nil, entries: []).weight, 1)
    XCTAssertNoThrow(
      try parse("[" + Array(repeating: empty, count: cap).joined(separator: ",") + "]"))
    XCTAssertTrue(
      refusal("[" + Array(repeating: empty, count: cap + 1).joined(separator: ",") + "]")
        .contains("more than \(cap) rows"))
  }
}
