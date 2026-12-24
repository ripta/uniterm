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

  /// Catches a command key uniterm reserves, which the menu would drop, a Back with a key, and a
  /// Back titled apart from the browser's, which one App Shortcuts remap would then miss.
  func testTheExplorersKeysAreFreeAndBackMatchesTheBrowser() throws {
    var warnings: [String] = []
    let registry = CommandRegistry(app: AppCommandHooks(warn: { warnings.append($0) }))

    for set in BuiltInApplets.commandSets { registry.register(set) }

    let menu = CommandMenu(registry: registry, activeController: { nil })
    let reserved = menu.reservedKeys()

    menu.refreshKeys()

    let explorer = try commandSet("file-explorer")
    XCTAssertEqual(explorer.menuTitle, "File Explorer")
    XCTAssertEqual(
      explorer.commands.map(\.title), ["Back", "Enclosing Folder", "Go to Home Folder"])
    XCTAssertEqual(explorer.commands.map(\.key), [nil, KeyChord("\u{F700}"), nil])
    XCTAssertTrue(explorer.commands.allSatisfy { $0.listedInPalette && $0.home == .applet })

    XCTAssertEqual(
      explorer.commands.first?.title,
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
