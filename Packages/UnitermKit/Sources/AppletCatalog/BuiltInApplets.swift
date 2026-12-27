import AppletKit
import BrowserApplet
import CanvasApplet
import DataViewerApplet
import FileExplorerApplet
import ImageViewerApplet
import MapViewerApplet
import QuestionsApplet
import ReplApplet
import TerminalApplet
import TextViewerApplet

/// The applet types this build ships, with the content types each opens. A new applet type adds
/// its declaration here, beside the code that declares it. Tests read this list, and so does the
/// router.
public enum BuiltInApplets {
  public static let declarations: [AppletTypeDeclaration] = [
    TerminalApplet.typeDeclaration,
    DataViewerApplet.typeDeclaration,
    MapViewerApplet.typeDeclaration,
    BrowserApplet.typeDeclaration,
    ImageViewerApplet.typeDeclaration,
    TextViewerApplet.typeDeclaration,
    ReplApplet.typeDeclaration,
    QuestionsApplet.typeDeclaration,
    CanvasApplet.typeDeclaration,
    FileExplorerApplet.typeDeclaration,
  ]

  /// The applet types that take a routed file or folder as a tab of its own.
  ///
  /// The batch question counts new panes before any applet is made, so it reads this list instead of
  /// asking an applet. A batch's files of one of these types share one new pane. A test holds the
  /// list to the applets' own conformances.
  public static let filesAsTabs: Set<String> = [
    DataViewerApplet.typeDeclaration.typeID,
    MapViewerApplet.typeDeclaration.typeID,
    ImageViewerApplet.typeDeclaration.typeID,
    TextViewerApplet.typeDeclaration.typeID,
    FileExplorerApplet.typeDeclaration.typeID,
  ]

  /// The applet types whose pane loads a page. A program's file open that would make one of these
  /// panes needs browser navigation, whatever the file holds. A test holds the list to the applets
  /// that declare a web scheme.
  public static let pageLoadingTypes: Set<String> = [BrowserApplet.typeDeclaration.typeID]

  /// The commands each built-in applet type registers. The app registers exactly this list, so a
  /// test over it covers every applet the app ships.
  @MainActor
  public static var commandSets: [AppletCommandSet] {
    [
      TerminalApplet.commandSet, DataViewerApplet.commandSet, MapViewerApplet.commandSet,
      BrowserApplet.commandSet, ImageViewerApplet.commandSet, TextViewerApplet.commandSet,
      ReplApplet.commandSet, QuestionsApplet.commandSet, CanvasApplet.commandSet,
      FileExplorerApplet.commandSet,
    ]
  }
}
