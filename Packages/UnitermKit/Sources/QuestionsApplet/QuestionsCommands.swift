import AppKit
import AppletKit

extension QuestionsApplet {
  /// The Questions pane opens no file, and the user cannot open one by hand, since a program
  /// opens it. It takes no remote control.
  public nonisolated static let typeDeclaration = AppletTypeDeclaration(
    typeID: QuestionsDescription.typeID, displayName: "Questions",
    symbolName: "questionmark.bubble",
    opens: [])

  /// The tab commands are the shared ones, so a user's App Shortcuts remap of an item matches every
  /// tabbed applet. There is no New Tab, since only a program's form opens a tab.
  public static let commandSet = AppletCommandSet(
    typeID: QuestionsDescription.typeID, menuTitle: "Questions",
    commands: AppletCommand.tabSelectionCommands())
}
