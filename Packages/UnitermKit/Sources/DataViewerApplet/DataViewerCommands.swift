import AppletKit
import TableData

extension DataViewerApplet {
  /// The data viewer opens CSV, JSON, and `.xlsx` files and is the default for all three. A GeoJSON
  /// file goes to a map, whose type is more specific. TSV and the other spreadsheet extensions open
  /// through the pane's own Open, and no type here routes to them.
  public nonisolated static let typeDeclaration = AppletTypeDeclaration(
    typeID: DataViewerDescription.typeID, displayName: "Data Viewer", symbolName: "tablecells",
    opens: [
      OpenedType("public.comma-separated-values-text", rank: .owner),
      OpenedType("public.json", rank: .owner),
      OpenedType("org.openxmlformats.spreadsheetml.sheet", rank: .owner),
    ])

  /// The data viewer's own commands. Open has no key, since Cmd-O belongs to the window's File >
  /// Open, which routes by type. New Tab asks for a file and adds a tab for it.
  ///
  /// The find commands sit in Edit > Find, and all four are off until a file is loaded. Focus Filter
  /// has no key. The commands run in the pane whatever has focus, so they work from the filter field.
  public static let commandSet = AppletCommandSet(
    typeID: DataViewerDescription.typeID, menuTitle: "Data Viewer",
    commands: [
      .openSource(section: 1),
      .find(name: "find", title: "Find\u{2026}", key: KeyChord("f")) { $0.showFind() },
      .find(name: "find-next", title: "Find Next", key: KeyChord("g")) {
        $0.stepFind(forward: true)
      },
      .find(
        name: "find-previous", title: "Find Previous", key: KeyChord("g", [.command, .shift])
      ) { $0.stepFind(forward: false) },
      .find(name: "focus-filter", title: "Focus Filter", key: nil, section: 1) {
        $0.focusFilter()
      },
    ] + tabCommands())

  /// The tab commands carry the terminal's titles and keys. All nine Select Tab commands keep their
  /// keys, since the data viewer holds no Cmd-1 to Cmd-9 of its own.
  private static func tabCommands() -> [AppletCommand] {
    var commands = [
      AppletCommand(
        name: "new-tab", title: "New Tab", key: KeyChord("t"), home: .file, section: 1,
        isAvailable: { $0 is DataViewerApplet },
        run: { ($0 as? DataViewerApplet)?.openPanelForNewTab() }),
      AppletCommand(
        name: "next-tab", title: "Select Next Tab", key: KeyChord("\t", .control),
        home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? DataViewerApplet)?.step(by: 1) }),
      AppletCommand(
        name: "previous-tab", title: "Select Previous Tab",
        key: KeyChord("\t", [.control, .shift]), home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? DataViewerApplet)?.step(by: -1) }),
    ]

    for number in 1...9 {
      commands.append(
        AppletCommand(
          name: number == 9 ? "last-tab" : "tab-\(number)",
          title: number == 9 ? "Select Last Tab" : "Select Tab \(number)",
          key: KeyChord(String(number)), home: .window, section: 1, listedInPalette: false,
          isAvailable: hasSeveralTabs,
          run: { ($0 as? DataViewerApplet)?.selectTab(number: number) }))
    }

    return commands
  }

  private static func hasSeveralTabs(_ applet: any Applet) -> Bool {
    ((applet as? DataViewerApplet)?.tabCount ?? 1) > 1
  }
}

extension AppletCommand {
  fileprivate static func find(
    name: String, title: String, key: KeyChord?, section: Int = 0,
    run: @escaping @MainActor (DataViewerApplet) -> Void
  ) -> AppletCommand {
    AppletCommand(
      name: name, title: title, key: key, home: .editFind, section: section,
      isAvailable: { ($0 as? DataViewerApplet)?.hasTable ?? false },
      run: { applet in
        guard let viewer = applet as? DataViewerApplet else { return }

        run(viewer)
      })
  }
}
