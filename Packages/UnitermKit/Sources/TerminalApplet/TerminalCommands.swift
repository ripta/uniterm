import AppKit
import AppletKit
import TerminalSurface

/// The commands the terminal owns: its tabs, its text size, and clearing the screen. The terminal
/// declares their keys, and uniterm only reserves the keys of its own window commands.
///
/// Titles are the ones the menu has always shown, so a user's App Shortcuts remap of an item still
/// matches it.
extension TerminalApplet {
  public static let commandSet = AppletCommandSet(
    typeID: TerminalDescription.typeID, menuTitle: "Terminal",
    commands: tabCommands() + textCommands() + jumpCommands() + copyCommands() + folderCommands())

  /// The waiting view's Try Again. It is off unless the view offers it.
  private static func folderCommands() -> [AppletCommand] {
    [
      AppletCommand(
        name: "reload", title: "Reload Folder", key: KeyChord("r"), home: .view,
        isAvailable: { ($0 as? TerminalApplet)?.canTryAgain ?? false },
        run: { ($0 as? TerminalApplet)?.tryAgain() })
    ]
  }

  private static func tabCommands() -> [AppletCommand] {
    var commands = [
      AppletCommand(
        name: "new-tab", title: "New Tab", key: KeyChord("t"), home: .file, section: 1,
        isAvailable: { ($0 as? TerminalApplet)?.canOpenTab == true },
        run: { ($0 as? TerminalApplet)?.openTab() }),
      AppletCommand(
        name: "next-tab", title: "Select Next Tab", key: KeyChord("\t", .control),
        home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? TerminalApplet)?.step(by: 1) }),
      AppletCommand(
        name: "previous-tab", title: "Select Previous Tab",
        key: KeyChord("\t", [.control, .shift]), home: .window, section: 1,
        isAvailable: hasSeveralTabs,
        run: { ($0 as? TerminalApplet)?.step(by: -1) }),
    ]

    for number in 1...9 {
      commands.append(
        AppletCommand(
          name: number == 9 ? "last-tab" : "tab-\(number)",
          title: number == 9 ? "Select Last Tab" : "Select Tab \(number)",
          key: KeyChord(String(number)), home: .window, section: 1, listedInPalette: false,
          isAvailable: hasSeveralTabs,
          run: { ($0 as? TerminalApplet)?.selectTab(number: number) }))
    }

    return commands
  }

  private static func textCommands() -> [AppletCommand] {
    [
      text("bigger-text", "Bigger Text", KeyChord("+"), .increaseFontSize),
      text("smaller-text", "Smaller Text", KeyChord("-"), .decreaseFontSize),
      text("actual-size", "Actual Size", KeyChord("0"), .resetFontSize),
      AppletCommand(
        name: "clear", title: "Clear Screen", home: .applet,
        isAvailable: hasSession,
        run: { ($0 as? TerminalApplet)?.perform(.clearScreen) }),
    ]
  }

  private static func jumpCommands() -> [AppletCommand] {
    [
      jump("jump-to-previous-prompt", "Jump to Previous Prompt", KeyChord("\u{F700}"), .previous),
      jump("jump-to-next-prompt", "Jump to Next Prompt", KeyChord("\u{F701}"), .next),
    ]
  }

  private static func jump(
    _ name: String, _ title: String, _ key: KeyChord, _ direction: TerminalCommandJump
  ) -> AppletCommand {
    AppletCommand(
      name: name, title: title, key: key, home: .applet, section: 1, isAvailable: hasSession,
      unavailable: jumpUnavailable,
      run: { ($0 as? TerminalApplet)?.jump(direction) })
  }

  static let copyLineTitle = "Copy Command Line"
  static let copyOutputTitle = "Copy Command Output"

  /// Neither copy has a default key, as the screenshot commands have none.
  private static func copyCommands() -> [AppletCommand] {
    [
      copy("copy-command-line", copyLineTitle, .line),
      copy("copy-command-output", copyOutputTitle, .output),
    ]
  }

  private static func copy(
    _ name: String, _ title: String, _ part: TerminalCommandPart
  ) -> AppletCommand {
    AppletCommand(
      name: name, title: title, home: .applet, section: 2, isAvailable: hasSession,
      unavailable: copyUnavailable,
      run: { ($0 as? TerminalApplet)?.copyCommand(part) })
  }

  /// Why the selected tab has no command to copy.
  private static func copyUnavailable(_ applet: any Applet) -> AppletCommandUnavailable? {
    guard let terminal = applet as? TerminalApplet, let commands = terminal.sessionCommands
    else { return nil }

    if let unavailable = unreadable(commands, in: terminal) { return unavailable }

    guard terminal.copyTarget(in: commands) == nil else { return nil }

    return AppletCommandUnavailable(
      reason: "No command has finished in this tab.", key: .consumed)
  }

  /// Why the selected tab has nothing to jump between. It asks the session each time, since a
  /// program takes the alternate screen and gives it back between one key press and the next.
  private static func jumpUnavailable(_ applet: any Applet) -> AppletCommandUnavailable? {
    guard let terminal = applet as? TerminalApplet, let commands = terminal.sessionCommands
    else { return nil }

    return unreadable(commands, in: terminal)
  }

  /// Why no command of the tab can be acted on.
  ///
  /// The alternate screen comes first. The key is the program's there, whether or not the shell
  /// under it marks its prompts.
  private static func unreadable(
    _ commands: TerminalCommands, in terminal: TerminalApplet
  ) -> AppletCommandUnavailable? {
    if commands.isAlternateScreen {
      return AppletCommandUnavailable(
        reason: "A full-screen program is using this tab.", key: .passedOn)
    }

    guard !commands.hasMarks else { return nil }

    // A shell that has not drawn its first prompt reads as one that never will, so the reason
    // says only what has happened.
    let reason =
      terminal.mode == .program
      ? "This tab runs a program, not a shell, and it has marked no prompts."
      : "This shell has sent no prompt marks. zsh, fish, and a bash newer than macOS's own send "
        + "them."

    return AppletCommandUnavailable(reason: reason, key: .consumed)
  }

  private static func text(
    _ name: String, _ title: String, _ key: KeyChord, _ action: TerminalAction
  ) -> AppletCommand {
    AppletCommand(
      name: name, title: title, key: key, home: .view, isAvailable: hasSession,
      run: { ($0 as? TerminalApplet)?.perform(action) })
  }

  private static func hasSeveralTabs(_ applet: any Applet) -> Bool {
    ((applet as? TerminalApplet)?.tabCount ?? 1) > 1
  }

  private static func hasSession(_ applet: any Applet) -> Bool {
    (applet as? TerminalApplet)?.hasSession == true
  }

  /// Selects the tab numbered `number`, counting from 1. Number 9 selects the last tab, as Terminal
  /// does.
  func selectTab(number: Int) {
    selectTab(at: number == 9 ? tabCount - 1 : number - 1)
  }

  func step(by step: Int) {
    guard tabCount > 1 else { return }

    selectTab(at: (selectedTabIndex + step + tabCount) % tabCount)
  }
}
