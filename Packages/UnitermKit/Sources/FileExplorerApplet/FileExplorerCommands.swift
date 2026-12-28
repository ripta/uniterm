import AppletKit

extension FileExplorerApplet {
  public nonisolated static let typeDeclaration = AppletTypeDeclaration(
    typeID: FileExplorerDescription.typeID, displayName: "File Explorer", symbolName: "folder",
    opens: [OpenedType("public.folder", rank: .alternate)],
    controlSupport: [.disconnected, .remoteControlled])

  /// The tab commands, with the terminal's titles and keys, then the explorer's own. Back has no
  /// key, as in the browser, since Cmd-[ and Cmd-] are uniterm's pane keys. Return is the listing's
  /// own key and no command, so it opens only while the listing holds the keyboard.
  public static let commandSet = AppletCommandSet(
    typeID: FileExplorerDescription.typeID, menuTitle: "File Explorer",
    commands: [
      AppletCommand.newTabCommand(
        isAvailable: { $0 is FileExplorerApplet },
        run: { ($0 as? FileExplorerApplet)?.openTab(startingIn: nil) })
    ] + AppletCommand.tabSelectionCommands() + [
      AppletCommand(
        name: "back", title: "Back", home: .applet,
        isAvailable: { ($0 as? FileExplorerApplet)?.tab.canGoBack ?? false },
        run: { ($0 as? FileExplorerApplet)?.tab.goBack() }),
      AppletCommand(
        name: "enclosing-folder", title: "Enclosing Folder", key: KeyChord("\u{F700}"),
        home: .applet,
        isAvailable: { ($0 as? FileExplorerApplet)?.tab.enclosingPath != nil },
        run: { ($0 as? FileExplorerApplet)?.tab.goToEnclosing() }),
      AppletCommand(
        name: "go-home", title: "Go to Home Folder", home: .applet,
        isAvailable: { $0 is FileExplorerApplet },
        run: { ($0 as? FileExplorerApplet)?.tab.goHome() }),
      AppletCommand(
        name: "reload", title: "Reload Folder", key: KeyChord("r"), home: .view,
        isAvailable: { ($0 as? FileExplorerApplet)?.folder.state == .shown },
        run: { ($0 as? FileExplorerApplet)?.tab.reload() }),
    ])
}
