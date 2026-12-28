import AppKit
import AppletCatalog
import AppletKit
import XCTest

@testable import WindowKit

/// The explorer's commands, checked against the keys uniterm reserves and the browser's titles.
@MainActor
final class FileExplorerCommandsTests: XCTestCase {
  private func commandSet(_ typeID: String) throws -> AppletCommandSet {
    try XCTUnwrap(BuiltInApplets.commandSets.first { $0.typeID == typeID })
  }

  /// Catches a command key uniterm reserves, which the menu would drop, a Back with a key, a Back
  /// titled apart from the browser's, which one App Shortcuts remap would then miss, and tab
  /// commands whose titles or keys differ from the terminal's.
  func testTheExplorersKeysAreFreeAndBackMatchesTheBrowser() throws {
    var warnings: [String] = []
    let registry = CommandRegistry(app: AppCommandHooks(warn: { warnings.append($0) }))

    for set in BuiltInApplets.commandSets { registry.register(set) }

    let menu = CommandMenu(registry: registry, activeController: { nil })
    let reserved = menu.reservedKeys()

    menu.refreshKeys()

    let explorer = try commandSet("file-explorer")
    XCTAssertEqual(explorer.menuTitle, "File Explorer")
    let tabCommands = Array(explorer.commands.prefix(12))
    let folderCommands = Array(explorer.commands.dropFirst(12))
    let terminal = try commandSet("terminal").commands

    XCTAssertEqual(tabCommands.first?.title, "New Tab")

    for command in tabCommands {
      let matching = try XCTUnwrap(terminal.first { $0.name == command.name }, command.name)
      XCTAssertEqual(command.title, matching.title)
      XCTAssertEqual(command.key, matching.key, command.name)
      XCTAssertEqual(command.home, matching.home, command.name)
      XCTAssertEqual(command.listedInPalette, matching.listedInPalette, command.name)
    }

    XCTAssertEqual(
      folderCommands.map(\.title),
      ["Back", "Enclosing Folder", "Go to Home Folder", "Reload Folder"])
    XCTAssertEqual(folderCommands.map(\.key), [nil, KeyChord("\u{F700}"), nil, KeyChord("r")])
    XCTAssertTrue(folderCommands.allSatisfy(\.listedInPalette))
    XCTAssertEqual(folderCommands.map(\.home), [.applet, .applet, .applet, .view])

    // Reload reads alike wherever it is, and sits in the same menu.
    let reload = try XCTUnwrap(commandSet("browser").commands.first { $0.name == "reload" })
    XCTAssertEqual(folderCommands.last?.key, reload.key)
    XCTAssertEqual(folderCommands.last?.home, reload.home)

    XCTAssertEqual(
      folderCommands.first?.title,
      try commandSet("browser").commands.first { $0.name == "back" }?.title)

    // Return and Enter are the listing's own keys, and Cmd-Up the menu's. None may be uniterm's.
    for chord in [KeyChord("\r", []), KeyChord("\u{3}", []), KeyChord("\u{F700}")] {
      XCTAssertFalse(reserved.contains(chord), chord.key.debugDescription)
    }

    let enclosing = CommandRegistry.commandID(typeID: "file-explorer", name: "enclosing-folder")
    XCTAssertEqual(registry.appletKeys[enclosing], KeyChord("\u{F700}"))
    XCTAssertTrue(warnings.isEmpty, "\(warnings)")
  }
}
