import ControllerTestSupport
import Foundation
import XCTest

@testable import ControllerPackage

/// The `controller-commands` kind: what a declaration may hold, where it may appear, and how an
/// approval of it covers a later request.
final class ControllerCommandsTests: XCTestCase {
  private let paneControl = #"{"kind":"pane-control"}"#

  private func commands(_ list: String) -> String {
    #"{"kind":"controller-commands","commands":[\#(list)]}"#
  }

  private func parse(_ permissions: String) throws -> FileDeclaration {
    try FileDeclaration.parse(#"{"permissions":[\#(permissions)]}"#)
  }

  private func refusal(_ permissions: String, file: StaticString = #filePath, line: UInt = #line)
    -> String
  {
    do {
      _ = try parse(permissions)

      XCTFail("the declaration was read", file: file, line: line)

      return ""
    } catch {
      return "\(error)"
    }
  }

  private let next = #"{"name":"next-slide","title":"Next Slide","keys":["right","page-down"]}"#

  // MARK: Reading

  /// Catches a declaration that loses a command, its title, or a key, or keeps a key's written
  /// spelling instead of the canonical one.
  func testADeclarationKeepsEachCommandItsTitleAndItsKeysInCanonicalForm() throws {
    let declaration = try parse(
      paneControl + ","
        + commands(
          next
            + #",{"name":"jump","title":"Jump","keys":["shift-cmd-g"]},{"name":"palette-only","title":"Only"}"#
        ))
    let set = try XCTUnwrap(
      declaration.permissions.compactMap(\.commandSet).first, "no commands were read")

    XCTAssertEqual(set.commands.map(\.name), ["next-slide", "jump", "palette-only"])
    XCTAssertEqual(set.commands.map(\.title), ["Next Slide", "Jump", "Only"])
    XCTAssertEqual(set.commands[1].keys.map(\.spelling), ["cmd-shift-g"])
    XCTAssertEqual(set.commands[2].keys, [])
    XCTAssertEqual(set.keys.map(\.spelling).sorted(), ["cmd-shift-g", "page-down", "right"])
    XCTAssertTrue(declaration.declaresCommands)
  }

  /// Catches a declaration of the kind that the app would take without the pane control its
  /// commands act on.
  func testCommandsWithoutPaneControlAreRefusedAndTheErrorSaysToAddIt() {
    let text = refusal(commands(next))

    XCTAssertTrue(text.contains("needs pane-control"), text)
    XCTAssertTrue(text.contains(#"{:kind :pane-control}"#), text)
  }

  /// Catches a package that can declare commands. The placement rule refuses the kind in
  /// `controller.json`, and the error says why.
  func testAControllerJSONThatNamesTheKindIsRefusedAndTheErrorSaysAPackageCannotDeclareCommands()
    throws
  {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#
    let body =
      #"{"format": 0, "id": "dev.uniterm.fixture.two", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "pane-control"}, {"kind": "controller-commands", "commands": [\#(next)]}]}"#

    XCTAssertThrowsError(try ControllerDescriptor.parse(Data(body.utf8))) { error in
      XCTAssertTrue("\(error)".contains("package cannot declare commands"), "\(error)")
    }

    XCTAssertEqual(
      ControllerPermissionPlacement.places(of: "controller-commands"), [.file, .store])
  }

  /// Catches a command name repeated, which would make two events read as one command.
  func testADeclarationThatRepeatsACommandNameIsRefused() {
    let text = refusal(
      paneControl + "," + commands(next + "," + #"{"name":"next-slide","title":"Again"}"#))

    XCTAssertTrue(text.contains("declared twice"), text)
  }

  /// Catches a key bound twice under two spellings. One chord cannot run two commands.
  func testAKeyBoundTwiceIsRefusedWhateverItsSpelling() {
    let text = refusal(
      paneControl + ","
        + commands(
          #"{"name":"a","title":"A","keys":["cmd-shift-g"]},{"name":"b","title":"B","keys":["shift-command-G"]}"#
        ))

    XCTAssertTrue(text.contains("bound twice"), text)
  }

  /// Catches a bound that is missing. One more command, key, or key on one command than the bound
  /// is refused, and the bound itself is accepted.
  func testMoreCommandsOrKeysThanTheBoundAreRefused() throws {
    func command(_ index: Int, keys: [String] = []) -> String {
      #"{"name":"c\#(index)","title":"C","keys":[\#(keys.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    }

    let most = (0..<ControllerCommandSet.maxCommands).map { command($0) }

    XCTAssertNoThrow(try parse(paneControl + "," + commands(most.joined(separator: ","))))
    XCTAssertTrue(
      refusal(paneControl + "," + commands((most + [command(99)]).joined(separator: ",")))
        .contains("the most it takes is"))

    let letters = "abcdefghijklmnopqrstuvwxyz".map { String($0) }
    let perCommand = Array(letters[0..<ControllerCommandSet.maxKeysPerCommand])

    XCTAssertNoThrow(try parse(paneControl + "," + commands(command(0, keys: perCommand))))
    XCTAssertTrue(
      refusal(paneControl + "," + commands(command(0, keys: perCommand + ["z"])))
        .contains("the most one command takes"))

    let modifiers = [
      "cmd-", "ctrl-", "opt-", "cmd-ctrl-", "cmd-opt-", "ctrl-opt-", "cmd-shift-", "ctrl-shift-",
      "opt-shift-",
    ]
    let spread = modifiers.enumerated().map { index, modifier in
      command(index, keys: letters[0..<8].map { modifier + $0 })
    }

    let text = refusal(paneControl + "," + commands(spread.joined(separator: ",")))

    XCTAssertTrue(text.contains("binds 72 keys"), text)
  }

  /// Catches a bound on keys per command that is too small for one command to take the digit row.
  /// Go to Slide binds all ten digits, so ten keys on one command are taken and eleven are refused.
  func testOneCommandTakesTheTenDigitKeysAndNoMore() throws {
    func command(_ keys: [String]) -> String {
      #"{"name":"go-to-slide","title":"Go","keys":[\#(keys.map { "\"\($0)\"" }.joined(separator: ","))]}"#
    }

    let digits = (0...9).map { String($0) }
    let declaration = try parse(paneControl + "," + commands(command(digits)))
    let set = try XCTUnwrap(declaration.permissions.compactMap(\.commandSet).first)

    XCTAssertEqual(set.commands[0].keys.map(\.spelling), digits)
    XCTAssertTrue(
      refusal(paneControl + "," + commands(command(digits + ["a"])))
        .contains("the most one command takes is 10"))
  }

  /// Catches a command name or a title that is not plain, and a command field that is missing or
  /// unknown.
  func testNamesTitlesAndFieldsAreChecked() {
    let bad = [
      #"{"name":"Next","title":"T"}"#, #"{"name":"-x","title":"T"}"#,
      #"{"name":"","title":"T"}"#, #"{"name":"a b","title":"T"}"#,
      #"{"name":"a","title":""}"#, #"{"name":"a","title":"  "}"#,
      #"{"name":"a","title":"line\nbreak"}"#,
      #"{"name":"a","title":"\#(String(repeating: "t", count: 81))"}"#,
      #"{"name":"a"}"#, #"{"title":"T"}"#, #"{"name":"a","title":"T","extra":1}"#,
      #"{"name":"a","title":"T","keys":["nope-key"]}"#, #"{"name":"a","title":"T","keys":[1]}"#,
    ]

    for command in bad {
      _ = refusal(paneControl + "," + commands(command))
    }

    XCTAssertTrue(refusal(paneControl + "," + commands("")).contains("at least one command"))
    XCTAssertTrue(
      refusal(paneControl + "," + #"{"kind":"controller-commands"}"#).contains("list of commands"))
    XCTAssertTrue(
      refusal(#"{"kind":"pane-control","commands":[]}"#).contains("only controller-commands"))
    XCTAssertTrue(
      refusal(
        paneControl + "," + commands(next) + "," + commands(next)
      ).contains("listed twice"))
  }
}
