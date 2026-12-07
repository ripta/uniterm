import AppletKit
import Foundation
import PaneModel
import XCTest

@testable import LayoutKit

/// Schema versions 3 and 4: a pane's exec declaration in its saved control, and the upgrade from version
/// 2. The expected JSON is written by hand, so the writer does not vouch for itself.
final class LayoutExecCodecTests: XCTestCase {
  private func file(control: String, version: Int = 4) -> Data {
    Data(
      """
      {"version":\(version),"windows":[{"frame":{"x":0,"y":0,"width":9,"height":9},"highWaterMark":1,
       "tree":{"kind":"pane","id":1,"control":\(control),
        "applet":{"type":"fake","version":1,"payload":null}}}]}
      """.utf8)
  }

  /// Catches a declaration that loses its argv, its directory, or its key names, and one that
  /// writes anything else: no environment value, approval, or process ever reaches the file.
  func testADeclarationSavesArgvDirectoryAndKeyNamesOnly() throws {
    let exec = try ExecDeclaration(
      arguments: ["/usr/bin/perl", "/synthetic/driver.pl", "two words"], directory: "/synthetic",
      environmentKeys: ["TOKEN", "API_KEY"])
    let tree = SavedNode.pane(
      id: NodeID(rawValue: 1), applet: fakeDescription("p1"),
      control: SavedPaneControl(access: .disconnected, driver: .none, exec: exec))

    let text = String(
      decoding: try LayoutCodec.encode(SavedLayout(windows: [window(tree: tree, mark: 1)])),
      as: UTF8.self)

    let expected =
      #""control":{"access":"disconnected","driver":"exec","exec":{"argv":["/usr/bin/perl","#
      + #""/synthetic/driver.pl","two words"],"directory":"/synthetic","#
      + #""environmentKeys":["API_KEY","TOKEN"]}}"#

    XCTAssertTrue(text.contains(expected), text)
    XCTAssertTrue(text.hasPrefix(#"{"version":5,"#))

    guard case .pane(_, _, let control) = try LayoutCodec.decode(Data(text.utf8)).windows[0].tree
    else { return XCTFail("expected a pane") }

    XCTAssertEqual(control.exec, exec)
    XCTAssertEqual(control.driver, .exec)
  }

  /// Catches a damaged declaration that names a program anyway, or a hand-added environment value
  /// that the reader takes.
  func testADamagedDeclarationReadsAsNoneAndValuesAreNeverRead() throws {
    let damaged = [
      #"{"access":"disconnected","driver":"exec","exec":{"argv":["perl"]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"argv":[]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"argv":[1]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"argv":["/bin/x"],"directory":"rel"}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"argv":["/bin/x"],"environmentKeys":["1"]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":"/bin/x"}"#,
    ]

    for control in damaged {
      guard
        case .pane(_, _, let saved) = try LayoutCodec.decode(file(control: control)).windows[0]
          .tree
      else { return XCTFail("expected a pane") }

      XCTAssertNil(saved.exec, control)
      XCTAssertEqual(saved.driver, .none, control)
    }

    let withValues =
      #"{"access":"disconnected","driver":"exec","exec":{"argv":["/bin/x"],"#
      + #""environmentKeys":["TOKEN"],"environment":{"TOKEN":"secret"}}}"#

    guard
      case .pane(_, _, let saved) = try LayoutCodec.decode(file(control: withValues)).windows[0]
        .tree
    else { return XCTFail("expected a pane") }

    let resaved = String(
      decoding: try LayoutCodec.encode(
        SavedLayout(windows: [
          window(
            tree: .pane(id: NodeID(rawValue: 1), applet: fakeDescription("p"), control: saved),
            mark: 1)
        ])),
      as: UTF8.self)

    XCTAssertEqual(saved.exec?.environmentKeys, ["TOKEN"])
    XCTAssertFalse(resaved.contains("secret"), resaved)
  }

  /// Catches a version 2 file that does not upgrade, or an upgrade that changes its control.
  func testAVersion2FileUpgradesUnchanged() throws {
    guard
      case .pane(_, _, let saved) = try LayoutCodec.decode(
        file(control: #"{"access":"remote-controlled","driver":"none"}"#, version: 2)
      ).windows[0].tree
    else { return XCTFail("expected a pane") }

    XCTAssertEqual(saved, SavedPaneControl(access: .remoteControlled, driver: .none))
  }

  /// Catches a version 3 file that does not upgrade to a version 4 reader, and an upgrade that
  /// changes a bare program's declaration. A version 3 declaration has no package.
  func testAVersion3FileUpgradesWithItsBareProgramUnchanged() throws {
    let control =
      #"{"access":"disconnected","driver":"exec","exec":{"argv":["/usr/bin/perl","x"]}}"#

    guard
      case .pane(_, _, let saved) = try LayoutCodec.decode(file(control: control, version: 3))
        .windows[0].tree
    else { return XCTFail("expected a pane") }

    XCTAssertEqual(saved.exec?.executable, "/usr/bin/perl")
    XCTAssertNil(saved.exec?.package)
    XCTAssertEqual(saved.exec?.arguments, ["/usr/bin/perl", "x"])
  }

  /// Catches a package that is lost on save or read back as a bare program, which would run the
  /// first argument as an executable. The expected JSON is written by hand.
  func testAPackageDeclarationSavesItsFolderAndTheArgumentsAfterTheEntry() throws {
    let exec = try ExecDeclaration(
      package: "/synthetic/driver", arguments: ["--flag", "two words"], directory: "/synthetic",
      environmentKeys: ["TOKEN"])
    let tree = SavedNode.pane(
      id: NodeID(rawValue: 1), applet: fakeDescription("p1"),
      control: SavedPaneControl(access: .disconnected, driver: .none, exec: exec))

    let text = String(
      decoding: try LayoutCodec.encode(SavedLayout(windows: [window(tree: tree, mark: 1)])),
      as: UTF8.self)

    let expected =
      #""exec":{"package":"/synthetic/driver","argv":["--flag","two words"],"#
      + #""directory":"/synthetic","environmentKeys":["TOKEN"]}"#

    XCTAssertTrue(text.contains(expected), text)

    guard case .pane(_, _, let control) = try LayoutCodec.decode(Data(text.utf8)).windows[0].tree
    else { return XCTFail("expected a pane") }

    XCTAssertEqual(control.exec, exec)
    XCTAssertNil(control.exec?.executable)
  }

  /// Catches a damaged package that reads as a bare program or as a package with another folder.
  /// A package that is not text, or not absolute, damages the whole declaration.
  func testADamagedPackageReadsAsNoDeclaration() throws {
    let damaged = [
      #"{"access":"disconnected","driver":"exec","exec":{"package":7,"argv":["/bin/x"]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"package":"rel","argv":[]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"package":"","argv":[]}}"#,
      #"{"access":"disconnected","driver":"exec","exec":{"package":"/p","argv":["/bin/x",1]}}"#,
    ]

    for control in damaged {
      guard
        case .pane(_, _, let saved) = try LayoutCodec.decode(file(control: control)).windows[0]
          .tree
      else { return XCTFail("expected a pane") }

      XCTAssertNil(saved.exec, control)
      XCTAssertEqual(saved.driver, .none, control)
    }
  }

  /// Catches a saved layout that carries an interpreter path for a package, which a hand edit or a
  /// program could use to run a trusted package under its own binary. The declaration reads as
  /// damaged, so the pane keeps no driver and nothing runs.
  func testADeclarationThatNamesAnInterpreterReadsAsNoDeclaration() throws {
    for member in [#""interpreter":"/tmp/evil""#, #""interpreter-path":"/tmp/evil""#] {
      let control =
        #"{"access":"disconnected","driver":"exec","exec":{"package":"/p","argv":[],\#(member)}}"#

      guard
        case .pane(_, _, let saved) = try LayoutCodec.decode(file(control: control)).windows[0]
          .tree
      else { return XCTFail("expected a pane") }

      XCTAssertNil(saved.exec, control)
      XCTAssertEqual(saved.driver, .none, control)
    }
  }
}
