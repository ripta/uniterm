import AppKit
import AppletKit
import PaneModel

/// The commands that uniterm itself owns: the ones that act on the app, a window, or the pane tree.
/// An applet's commands are registered by the applet type.
///
/// The standard edit actions are not here. Cut, copy, paste, select all, undo, and redo stay
/// responder-chain menu items, since a command would act on the pane and not on a text field
/// inside it.
@MainActor
enum StandardCommands {
  private static let commandShift: NSEvent.ModifierFlags = [.command, .shift]
  private static let commandOption: NSEvent.ModifierFlags = [.command, .option]

  static func make(app: AppCommandHooks) -> [Command] {
    appCommands(app) + paneCommands() + windowCommands(app)
  }

  private static func appCommands(_ app: AppCommandHooks) -> [Command] {
    [
      Command(
        .showSettings, "Settings", scope: .app, key: KeyChord(","),
        menu: MenuPlacement(.app, section: 0, title: "Settings\u{2026}")
      ) { _ in app.showSettings() },
      Command(
        .installCommandLineTool, CommandTitles.installCommandLineTool, scope: .app,
        menu: MenuPlacement(
          .app, section: 0, title: CommandTitles.installCommandLineTool + "\u{2026}")
      ) { _ in app.installCommandLineTool() },
      Command(
        .suspendAllControllers, "Suspend All Controllers", scope: .app,
        menu: MenuPlacement(.file, section: 3)
      ) { _ in app.suspendAllControllers() },
      Command(
        .resumeAllControllers, "Resume All Controllers", scope: .app,
        menu: MenuPlacement(.file, section: 3)
      ) { _ in app.resumeAllControllers() },
      Command(
        .showSuspendedControllers, "Show Suspended Controllers", scope: .app,
        listedInPalette: false
      ) { _ in app.showSuspendedControllers() },
      Command(
        .hideApp, "Hide uniterm", scope: .app, key: KeyChord("h"),
        menu: MenuPlacement(.app, section: 1)
      ) { _ in NSApp.hide(nil) },
      Command(
        .quit, "Quit uniterm", scope: .app, key: KeyChord("q"),
        menu: MenuPlacement(.app, section: 2),
        isAvailable: { _ in app.canQuit() },
        run: { _ in app.quitApp() }
      ),
      Command(
        .newWindow, "New Window", scope: .app, key: KeyChord("n"),
        menu: MenuPlacement(.file, section: 0)
      ) { _ in app.newWindow() },
      Command(
        .openFile, "Open File or Folder", scope: .app, key: KeyChord("o"),
        menu: MenuPlacement(.file, section: 0, title: "Open\u{2026}"),
        isAvailable: canOpen
      ) { context in app.openFile(context.anchor) },
      Command(
        .openFileWith, "Open File or Folder With", scope: .app,
        menu: MenuPlacement(.file, section: 0, title: "Open With\u{2026}"),
        isAvailable: canOpen
      ) { context in app.openFileWith(context.anchor) },
    ]
  }

  /// Opening works with no window, and waits while a sheet holds the window's attention.
  private static func canOpen(_ context: CommandContext) -> Bool {
    context.controller == nil || context.actionsEnabled
  }

  private static func paneCommands() -> [Command] {
    [
      pane(.splitRight, "Split Right", KeyChord("d"), .file, 1) { context in
        context.controller?.requestSplit(.row, from: context.pane)
      },
      pane(.splitDown, "Split Down", KeyChord("d", commandShift), .file, 1) { context in
        context.controller?.requestSplit(.column, from: context.pane)
      },
      Command(
        .close, "Close Tab or Pane", scope: .pane, key: KeyChord("w"),
        menu: MenuPlacement(.file, section: 2, title: "Close"),
        isAvailable: { $0.actionsEnabled },
        run: { context in
          context.controller?.closeTabOrPane(context.pane)
        }
      ),
      tabCommand(
        .closeOtherTabs, "Close Other Tabs",
        isAvailable: { $0.controller?.canCloseOtherTabs($0.pane) == true },
        run: { $0.controller?.closeOtherTabs($0.pane) }),
      tabCommand(
        .closeTabsToTheRight, "Close Tabs to the Right",
        isAvailable: { $0.controller?.canCloseTabsToTheRight($0.pane) == true },
        run: { $0.controller?.closeTabsToTheRight($0.pane) }),
      tabCommand(
        .rebuildTab, "Rebuild Tab",
        isAvailable: { $0.controller?.canRebuildSelectedTab($0.pane) == true },
        run: { $0.controller?.rebuildSelectedTab($0.pane) }),
      Command(
        .reopenClosed, "Reopen Closed Tab or Pane", scope: .window,
        key: KeyChord("t", commandShift), menu: MenuPlacement(.file, section: 2),
        isAvailable: { context in
          context.actionsEnabled && context.controller?.hasReopenableClose == true
        },
        run: { context in
          context.controller?.startReopenClosed()
        }
      ),
      control(
        .enableRemoteControl, "Enable Remote Control",
        isAvailable: { $0.controller?.canEnableRemoteControl($0.pane) == true },
        run: { $0.controller?.enableRemoteControl($0.pane) }),
      control(
        .disconnectPane, "Disconnect Pane",
        isAvailable: { $0.controller?.canDisconnect($0.pane) == true },
        run: { $0.controller?.disconnect($0.pane) }),
      control(
        .revokeController, "Revoke All Controllers",
        isAvailable: { $0.controller?.canRevokeController($0.pane) == true },
        run: { $0.controller?.revokeController($0.pane) }),
      control(
        .suspendControllers, "Suspend Controller",
        isAvailable: { $0.controller?.canSuspendControllers(of: $0.pane) == true },
        run: { $0.controller?.suspendControllers(of: $0.pane) }),
      control(
        .resumeControllers, "Resume Controller",
        isAvailable: { $0.controller?.canResumeControllers(of: $0.pane) == true },
        run: { $0.controller?.resumeControllers(of: $0.pane) }),
      screenshot(.copyScreenshot, "Copy Screenshot", .tab, .copy),
      screenshot(.saveScreenshot, "Save Screenshot As\u{2026}", .tab, .save),
      screenshot(.copyPaneScreenshot, "Copy Pane Screenshot", .pane, .copy),
      screenshot(.savePaneScreenshot, "Save Pane Screenshot As\u{2026}", .pane, .save),
      screenshot(.copyFullPageScreenshot, "Copy Full Page Screenshot", .fullPage, .copy),
      screenshot(.saveFullPageScreenshot, "Save Full Page Screenshot As\u{2026}", .fullPage, .save),
      Command(
        .zoomPane, "Zoom Pane", scope: .window,
        menu: MenuPlacement(.view, section: 2),
        isAvailable: { $0.actionsEnabled && $0.controller?.canTogglePaneZoom == true },
        run: { $0.controller?.togglePaneZoom() }),
      Command(
        .popOutPane, "Pop Out Pane", scope: .pane,
        menu: MenuPlacement(.view, section: 2),
        isAvailable: { $0.actionsEnabled && $0.controller?.canPopOutPane($0.pane) == true },
        run: { $0.controller?.popOutPane($0.pane) }),
      focus(.focusNextPane, "Focus Next Pane", KeyChord("]"), .next, 2),
      focus(.focusPreviousPane, "Focus Previous Pane", KeyChord("["), .previous, 2),
      focus(.focusPaneLeft, "Focus Pane Left", arrow(NSLeftArrowFunctionKey), .toward(.left), 3),
      focus(
        .focusPaneRight, "Focus Pane Right", arrow(NSRightArrowFunctionKey), .toward(.right), 3),
      focus(.focusPaneUp, "Focus Pane Up", arrow(NSUpArrowFunctionKey), .toward(.up), 3),
      focus(.focusPaneDown, "Focus Pane Down", arrow(NSDownArrowFunctionKey), .toward(.down), 3),
    ]
  }

  /// An action on the target pane's selected tab. It is a palette command only: it has no key and
  /// no menu item, since the tab's own menu is the mouse's way to it.
  private static func tabCommand(
    _ id: CommandID, _ title: String, isAvailable: @escaping @MainActor (CommandContext) -> Bool,
    run: @escaping @MainActor (CommandContext) -> Void
  ) -> Command {
    Command(
      id, title, scope: .pane, isAvailable: { $0.actionsEnabled && isAvailable($0) }, run: run)
  }

  /// The control actions have no key, so no input an applet takes can trigger them. They stay
  /// available while a sheet shows, since none of them changes the pane tree.
  private static func control(
    _ id: CommandID, _ title: String, isAvailable: @escaping @MainActor (CommandContext) -> Bool,
    run: @escaping @MainActor (CommandContext) -> Void
  ) -> Command {
    Command(
      id, title, scope: .pane, menu: MenuPlacement(.file, section: 3), isAvailable: isAvailable,
      run: run)
  }

  /// A screenshot command has a fixed title and no default key. It is available whenever the
  /// pane's applet can capture, whatever its tab count or chrome, so a remap by title stays
  /// valid. The full page pair is available only where the applet takes a full page.
  private static func screenshot(
    _ id: CommandID, _ title: String, _ target: CaptureTarget, _ action: ScreenshotAction
  ) -> Command {
    Command(
      id, title, scope: .pane, menu: MenuPlacement(.file, section: 1),
      isAvailable: {
        $0.actionsEnabled && (target == .fullPage ? $0.paneCapturesFullPage : $0.paneCaptures)
      },
      run: { context in
        guard let pane = context.pane else { return }

        context.controller?.takeScreenshot(of: pane, target: target, action: action)
      })
  }

  private static func arrow(_ code: Int) -> KeyChord {
    KeyChord(String(UnicodeScalar(UInt32(code)).map(Character.init) ?? " "), commandOption)
  }

  private static func pane(
    _ id: CommandID, _ title: String, _ key: KeyChord, _ home: MenuHome, _ section: Int,
    run: @escaping @MainActor (CommandContext) -> Void
  ) -> Command {
    Command(
      id, title, scope: .pane, key: key, menu: MenuPlacement(home, section: section),
      isAvailable: { $0.actionsEnabled }, run: run)
  }

  private static func focus(
    _ id: CommandID, _ title: String, _ key: KeyChord, _ move: PaneFocusMove, _ section: Int
  ) -> Command {
    pane(id, title, key, .window, section) { context in
      context.controller?.moveFocus(move, from: context.pane)
    }
  }

  private static func windowCommands(_ app: AppCommandHooks) -> [Command] {
    [
      Command(
        .minimizeWindow, "Minimize", scope: .window, key: KeyChord("m"),
        menu: MenuPlacement(.window, section: 0)
      ) { context in
        context.controller?.window?.performMiniaturize(nil)
      },
      Command(
        .showPendingRequests, "Pending Requests", scope: .app,
        menu: MenuPlacement(.window, section: 0, title: "Pending Requests\u{2026}")
      ) { _ in app.showPendingRequests() },
      Command(
        .showControllers, "Controllers & Permissions", scope: .app,
        menu: MenuPlacement(.window, section: 0, title: "Controllers & Permissions\u{2026}")
      ) { _ in app.showControllers() },
      Command(
        .showContentBlocking, "Content Blocking Lists", scope: .app,
        menu: MenuPlacement(.window, section: 0, title: "Content Blocking Lists\u{2026}")
      ) { _ in app.showContentBlocking() },
      Command(
        .showPaneInspector, "Pane Inspector", scope: .app,
        menu: MenuPlacement(.window, section: 0)
      ) { _ in app.showPaneInspector() },
      Command(
        .showCommandPalette, "Show Command Palette", scope: .window,
        key: KeyChord("k"), menu: MenuPlacement(.view, section: 1),
        listedInPalette: false,
        isAvailable: { $0.actionsEnabled },
        run: { context in
          context.controller?.showCommandPalette()
        }
      ),
      Command(
        .toggleMessageHistory, "Toggle Message History", scope: .window,
        key: KeyChord("m", commandShift),
        menu: MenuPlacement(.view, section: 1, title: "Show Message History")
      ) { context in
        context.controller?.toggleHistory()
      },
      Command(
        .focusMessageHistory, "Focus Message History", scope: .window,
        menu: MenuPlacement(.view, section: 1)
      ) { context in
        context.controller?.focusHistory()
      },
      Command(
        .dismissMessage, "Dismiss Message", scope: .window,
        key: KeyChord("\u{8}", commandOption), menu: MenuPlacement(.view, section: 1),
        isAvailable: { $0.controller?.statusCenter.display?.message.level == .error },
        run: { context in
          context.controller?.statusCenter.dismissCurrent()
        }
      ),
    ]
  }
}

extension CommandContext {
  /// False while a sheet holds the window's attention. Pane actions wait until it is answered.
  var actionsEnabled: Bool {
    controller?.paneActionsEnabled ?? false
  }
}
