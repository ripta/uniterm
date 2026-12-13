/// A power a script call needs, by the name a permission kind carries in a declaration.
///
/// It lists only the powers a call uses on its own. A host launch is checked against the layout a
/// request carries, so no call maps to it here.
public enum ScriptCallPower: String, CaseIterable, Sendable {
  case paneControl = "pane-control"
  case paneZoom = "pane-zoom"
  case windowOpen = "window-open"
  case windowPlacement = "window-placement"
  case menuBar = "menu-bar"
  case clipboardRead = "clipboard-read"
  case clipboardWrite = "clipboard-write"
  case askUser = "ask-user"
  case controllerCommands = "controller-commands"

  /// The path-reading power. Its scope is checked against the path when the call runs, so the call
  /// boundary asks nothing of it, and a run without it is refused by name at the read.
  case pathRead = "path-read"
}

/// One host call a script makes, apart from its arguments.
///
/// The call boundary in the app and the script lint both read this table, so a call's power is
/// written in one place. `ScriptCall.kind` is an exhaustive switch, so a new wire call cannot be
/// added without a row here.
public enum ScriptCallKind: CaseIterable, Sendable {
  case postStatus
  case listWindows
  case zoomPane
  case unzoomPane
  case openWindow
  case placeWindow
  case setMenuBarIcon
  case removeMenuBarIcon
  case setMenuBarMenu
  case adoptGroup
  case listPanes
  case openPane
  case openTab
  case openFile
  case send
  case sendCommand
  case requestLayout
  case readClipboard
  case writeClipboard
  case openForm
  case waitForm
  case discardForm
  case find
  case capture
  case readCapture
  case discardCapture
  case readCommandEvents

  /// The name of the function in the `uniterm` module, without a prefix.
  public var janetName: String {
    switch self {
    case .postStatus: return "post-status"
    case .listWindows: return "list-windows"
    case .zoomPane: return "zoom-pane"
    case .unzoomPane: return "unzoom-pane"
    case .openWindow: return "open-window"
    case .placeWindow: return "place-window"
    case .setMenuBarIcon: return "set-menu-bar-icon"
    case .removeMenuBarIcon: return "remove-menu-bar-icon"
    case .setMenuBarMenu: return "set-menu-bar-menu"
    case .adoptGroup: return "adopt-group"
    case .listPanes: return "list-panes"
    case .openPane: return "open-pane"
    case .openTab: return "open-tab"
    case .openFile: return "open-file"
    case .send: return "send"
    case .sendCommand: return "send-command"
    case .requestLayout: return "request-layout"
    case .readClipboard: return "read-clipboard"
    case .writeClipboard: return "write-clipboard"
    case .openForm: return "open-form"
    case .waitForm: return "wait-form"
    case .discardForm: return "discard-form"
    case .find: return "find-tabs"
    case .capture: return "capture"
    case .readCapture: return "read-capture"
    case .discardCapture: return "discard-capture"
    case .readCommandEvents: return "read-command-events"
    }
  }

  /// The power the call needs, or nil for a call that needs none, such as posting status.
  public var power: ScriptCallPower? {
    switch self {
    case .postStatus: return nil
    case .readClipboard: return .clipboardRead
    case .zoomPane, .unzoomPane: return .paneZoom
    case .openWindow: return .windowOpen
    case .placeWindow: return .windowPlacement
    case .setMenuBarIcon, .removeMenuBarIcon, .setMenuBarMenu: return .menuBar
    case .writeClipboard: return .clipboardWrite
    case .openForm, .waitForm, .discardForm: return .askUser
    case .readCommandEvents: return .controllerCommands
    case .openFile: return .pathRead
    case .listWindows, .listPanes, .openPane, .openTab, .send, .sendCommand, .requestLayout,
      .adoptGroup, .find, .capture, .readCapture, .discardCapture:
      return .paneControl
    }
  }

  /// What a call takes from the user, and so which budget it spends. The sweep test reads every
  /// call's answer, so a new call has to say.
  public var takes: ScriptCallTakes {
    switch self {
    case .sendCommand: return .byCommand
    case .openPane, .openTab, .openFile, .requestLayout, .openWindow, .placeWindow: return .opening
    case .zoomPane, .unzoomPane: return .selection
    case .openForm: return .asking
    case .setMenuBarIcon, .removeMenuBarIcon, .setMenuBarMenu:
      return .nothing
    case .postStatus, .listWindows, .listPanes, .send, .adoptGroup,
      .readClipboard, .writeClipboard, .waitForm, .discardForm, .find, .capture, .readCapture,
      .discardCapture, .readCommandEvents:
      return .nothing
    }
  }

  /// The call a `uniterm` module function name stands for, or nil for a name with no wire call.
  public static func named(_ janetName: String) -> ScriptCallKind? {
    allCases.first { $0.janetName == janetName }
  }
}

extension ScriptCall {
  public var kind: ScriptCallKind {
    switch self {
    case .postStatus: return .postStatus
    case .listWindows: return .listWindows
    case .zoomPane: return .zoomPane
    case .unzoomPane: return .unzoomPane
    case .openWindow: return .openWindow
    case .placeWindow: return .placeWindow
    case .setMenuBarIcon: return .setMenuBarIcon
    case .removeMenuBarIcon: return .removeMenuBarIcon
    case .setMenuBarMenu: return .setMenuBarMenu
    case .adoptGroup: return .adoptGroup
    case .listPanes: return .listPanes
    case .openPane: return .openPane
    case .openTab: return .openTab
    case .openFile: return .openFile
    case .send: return .send
    case .sendCommand: return .sendCommand
    case .requestLayout: return .requestLayout
    case .readClipboard: return .readClipboard
    case .writeClipboard: return .writeClipboard
    case .openForm: return .openForm
    case .waitForm: return .waitForm
    case .discardForm: return .discardForm
    case .find: return .find
    case .capture: return .capture
    case .readCapture: return .readCapture
    case .discardCapture: return .discardCapture
    case .readCommandEvents, .cancelCommandEvents: return .readCommandEvents
    }
  }
}

/// What a wire call takes from the user, which decides the budget it spends.
public enum ScriptCallTakes: Sendable, Equatable {
  /// It moves neither the keyboard nor the selection, and it opens and asks nothing. A call that
  /// only reads, or that fills a pane the program holds, is here, as are the calls a permission of
  /// their own already bounds.
  case nothing

  /// The applet's command schema says, command by command, which kind the command spends.
  case byCommand

  /// It adds a tab, a pane, a layout, or a window, or moves the program's own window.
  case opening

  /// It changes which panes the window shows.
  case selection

  /// It asks the user something.
  case asking
}

/// The `uniterm` module's functions that are not wire calls of their own. Each one makes the wire
/// calls of the power named here, so the script lint counts a use of it as a use of that power.
///
/// They are written in Janet over the typed calls above. A form's helpers open the form, wait for
/// it, and discard it, so each needs `ask-user` and nothing else. `find-panes` is the one find call
/// with its other subject, so it needs the power `find-tabs` needs.
public enum ScriptHelperFunctions {
  /// The function names, without a prefix, and the power each needs.
  public static let powers: [String: ScriptCallPower] = [
    "ask": .askUser,
    "ask-confirm": .askUser,
    "ask-text": .askUser,
    "ask-choose": .askUser,
    "ask-number": .askUser,
    "ask-color": .askUser,
    "ask-file": .askUser,
    "find-panes": .paneControl,
    "command-events": .controllerCommands,
    "next-command": .controllerCommands,
    "each-command": .controllerCommands,
  ]

  public static func power(of janetName: String) -> ScriptCallPower? { powers[janetName] }
}

/// The `uniterm` module's functions that return what the command read from the input file. They
/// make no wire call. Each one uses the `input-file` permission of the file's own declaration, so
/// the script lint counts a use of one as a use of it.
public enum ScriptInputFunctions {
  /// The permission kind a use of these functions needs.
  public static let permission = "input-file"

  /// The function names, without a prefix.
  public static let names: Set<String> = [
    "input-text", "input-folder", "input-kind", "input-name", "input-pages", "input-images",
  ]
}
