import Foundation
import ScriptWire
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// The install section of `docs/scripting.md` against the menu title and the installer's line. A
/// rename of the menu item, or a change to the line the installer prints, shows here. They cannot
/// prove the section's sentences are true, which a reviewer reads.
@MainActor
final class CommandLineToolDocsTests: XCTestCase {
  private func installDocs() throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let whole = try String(
      contentsOf: root.appendingPathComponent("docs/scripting.md"), encoding: .utf8)
    let start = try XCTUnwrap(
      whole.range(of: "\n## Running the uniterm Command\n"), "the section is gone")
    let rest = whole[start.upperBound...]

    return String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])
  }

  /// Catches the menu item or the palette entry hard-coding a title again, which would let the
  /// docs and the command's refusal text name an item that the menu no longer has.
  func testTheMenuItemAndThePaletteEntryUseTheTitleTheDocsName() throws {
    let command = try XCTUnwrap(
      StandardCommands.make(app: AppCommandHooks()).first { $0.id == .installCommandLineTool })

    XCTAssertEqual(command.title, CommandLineToolTitle.install)
    XCTAssertEqual(command.menu?.title, CommandLineToolTitle.install + "\u{2026}")
    XCTAssertEqual(CommandTitles.installCommandLineTool, CommandLineToolTitle.install)
    XCTAssertTrue(try installDocs().contains(CommandLineToolTitle.install))
  }

  /// Catches the docs showing a line the installer no longer prints, and a section that drops
  /// the tab, tmux, or `--socket` cases.
  func testTheDocsHoldTheInstallersLineAndTheSocketCases() throws {
    let docs = try installDocs()
    let lines = ScriptCommandInstaller.pathLines(
      folder: "/Users/me/.local/bin", home: "/Users/me", shell: "/bin/zsh")
    let zsh = try XCTUnwrap(lines.first { $0.file == "~/.zshrc" })

    XCTAssertTrue(docs.contains(zsh.text), zsh.text)
    XCTAssertTrue(docs.contains("~/.zshrc"))
    XCTAssertTrue(docs.contains("UNITERM_SOCKET"))
    XCTAssertTrue(docs.contains("--socket"))
    XCTAssertTrue(docs.contains("tmux"))
    XCTAssertTrue(docs.contains("has no integration"), "the no-integration case")
    XCTAssertTrue(docs.contains("Keep `$PATH` in the assignment"), "the startup file advice")
  }
}
