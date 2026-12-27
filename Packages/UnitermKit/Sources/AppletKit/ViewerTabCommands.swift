import Foundation

/// An applet with tabs the user moves between with the shared tab commands.
@MainActor
public protocol TabSelecting: Applet {
  var tabCount: Int { get }

  /// Selects the tab `step` places from the selected one, wrapping at the ends.
  func step(by step: Int)

  /// Selects the tab numbered `number`, counting from 1. Number 9 selects the last tab.
  func selectTab(number: Int)
}

/// A viewer that opens a tab for each file and lets the user move between them.
@MainActor
public protocol TabNavigating: TabAdding, SourceReplacing, TabSelecting {}

extension AppletCommand {
  /// The commands every viewer with tabs holds: New Tab, Select Next Tab, Select Previous Tab, and
  /// Select Tab 1 to 9. They carry the terminal's titles and keys.
  ///
  /// A viewer that uses a Cmd-number key for something of its own passes those numbers in
  /// `keysOff`. Its Select Tab command for that number stays in the menu without the key, and the
  /// palette lists it, since the palette is then the only quick way to that command.
  public static func viewerTabCommands(keysOff: Set<Int> = []) -> [AppletCommand] {
    let newTab = newTabCommand(
      isAvailable: { $0 is any TabNavigating },
      run: { ($0 as? any TabNavigating)?.openPanelForNewTab() })

    return [newTab] + tabSelectionCommands(keysOff: keysOff)
  }

  /// New Tab with the terminal's title and key, for an applet that says what a new tab is.
  public static func newTabCommand(
    isAvailable: @escaping @MainActor (any Applet) -> Bool,
    run: @escaping @MainActor (any Applet) -> Void
  ) -> AppletCommand {
    AppletCommand(
      name: "new-tab", title: "New Tab", key: KeyChord("t"), home: .file, section: 1,
      isAvailable: isAvailable, run: run)
  }

  /// Select Next Tab, Select Previous Tab, and Select Tab 1 to 9, for an applet that is
  /// `TabSelecting`. `keysOff` is as in `viewerTabCommands`.
  public static func tabSelectionCommands(keysOff: Set<Int> = []) -> [AppletCommand] {
    var commands = [
      AppletCommand(
        name: "next-tab", title: "Select Next Tab", key: KeyChord("\t", .control),
        home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? any TabSelecting)?.step(by: 1) }),
      AppletCommand(
        name: "previous-tab", title: "Select Previous Tab",
        key: KeyChord("\t", [.control, .shift]), home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? any TabSelecting)?.step(by: -1) }),
    ]

    for number in 1...9 {
      commands.append(
        AppletCommand(
          name: number == 9 ? "last-tab" : "tab-\(number)",
          title: number == 9 ? "Select Last Tab" : "Select Tab \(number)",
          key: keysOff.contains(number) ? nil : KeyChord(String(number)), home: .window,
          section: 1, listedInPalette: keysOff.contains(number),
          isAvailable: hasSeveralTabs,
          run: { ($0 as? any TabSelecting)?.selectTab(number: number) }))
    }

    return commands
  }

  private static func hasSeveralTabs(_ applet: any Applet) -> Bool {
    ((applet as? any TabSelecting)?.tabCount ?? 1) > 1
  }
}
