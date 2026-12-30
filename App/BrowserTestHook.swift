#if DEBUG
  import AppKit
  import BrowserApplet
  import Darwin
  import Foundation
  import PathNames
  import WebKit
  import WindowKit

  /// Ends the content process of the browser page on show, from a file, so a UI test can make the
  /// stop the user sees when WebKit's process dies. Only a debug build compiles it, and it runs only
  /// when `UNITERM_TEST_BROWSER_DIR` names a folder. The sandboxed test runner cannot signal the
  /// app's processes, and a kill by process name could reach another app's pages.
  ///
  /// A request is a file named `kill-web-content` that the test writes into the folder. The hook
  /// takes it and writes `kill-web-content.done`, which holds `killed <pid>` or the reason it sent
  /// nothing.
  ///
  /// The page is the one web view in the active window that is on screen, read through the
  /// browser's content process read. The signal goes only to an id above 1 whose executable is a
  /// WebKit content process. The browser hears of the stop through its navigation delegate, as it
  /// would for a crash.
  ///
  /// A file named `describe-fullscreen` asks for what a fullscreen test reads: whether WebKit's
  /// fullscreen window is on screen, whether the panel that asks about a page that does not leave is,
  /// and each web view's fullscreen state, window, and place. A `seen-view` line follows for each web
  /// view the hook has seen in a window and that is still alive, also one that is in no window now,
  /// such as a tab's page after a switch. A `banner` line gives the text of the pane banner on show, or
  /// `none`. The hook writes `describe-fullscreen.done`. It reads the app's own windows and never asks
  /// accessibility, so a page that never answers cannot hold it.
  ///
  /// A file named `describe-web-views` asks for the state of every web view in the active window.
  /// The hook writes `describe-web-views.done`, one line per view, so a failed test can attach what
  /// the browser held when an expected load never came.
  @MainActor
  final class BrowserTestHook {
    private let directory: URL
    private let windows: WindowSet
    private var timer: Timer?

    /// The content processes whose page a description found in fullscreen, so a later one can say
    /// whether each still runs once its page is closed.
    private var fullscreenProcesses: Set<pid_t> = []

    /// Every web view the hook has seen in a window. It holds them weakly, so it keeps no closed
    /// view alive, and a description can still read the state of a page that left every window.
    private let seenViews = NSHashTable<WKWebView>.weakObjects()

    private static let killRequest = "kill-web-content"
    private static let describeRequest = "describe-web-views"
    private static let fullscreenRequest = "describe-fullscreen"
    private static let fullscreenDoRequest = "fullscreen-do"

    init(directory: URL, windows: WindowSet) {
      self.directory = directory
      self.windows = windows
    }

    func start() {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

      timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.poll() }
      }
    }

    private func poll() {
      for window in NSApp.windows {
        guard let content = window.contentView else { continue }

        for view in Self.webViews(in: content) { seenViews.add(view) }
      }

      answer(Self.killRequest) { _ in killShownPage() }
      answer(Self.describeRequest) { _ in describeWebViews() }
      answer(Self.fullscreenRequest) { _ in describeFullscreen() }
      answer(Self.fullscreenDoRequest) { doFullscreen($0) }
    }

    /// Does one thing a fullscreen test needs while a busy page makes every accessibility query hang.
    /// The request's text is one command, and the answer is `done` or what the hook could not find.
    /// Each command goes through the app's own event path, not around it.
    ///
    /// - `key escape` goes to the key window, as the user's key press would.
    /// - `pane-key escape` goes to the window the fullscreen page came from.
    /// - `panel-key escape`, `panel-key tab`, and `panel-key space` go to the question's panel.
    /// - `panel-click replace` and `panel-click keep` press the panel's buttons.
    /// - `click IDENTIFIER` presses the button with that accessibility identifier in any window on
    ///   screen, such as a page dialog's `browser-dialog-ok`.
    /// - `menu w` presses Command-W in the window the fullscreen page came from, which WebKit's
    ///   window covers. `menu t` presses Command-T there.
    /// - `close-window` presses the close button of the window the fullscreen page came from.
    /// - `hide` hides the app, and `unhide` shows it again.
    /// - `kill` ends the content process of the page in fullscreen.
    private func doFullscreen(_ command: String) -> String {
      let words = command.split(separator: " ").map(String.init)

      guard let verb = words.first else { return "no command" }

      let panel = NSApp.windows.first { $0.accessibilityIdentifier() == "fullscreen-panel" }

      switch (verb, words.dropFirst().first) {
      case ("key", let name?):
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return "no key window" }

        return postKey(name, to: window, through: nil)

      case ("pane-key", let name?):
        guard let window = windowUnderThePage() else { return "no window" }

        return postKey(name, to: window, through: nil)

      case ("panel-key", let name?):
        guard let panel else { return "no panel" }

        return postKey(name, to: panel, through: panel)

      case ("panel-click", let name?):
        guard let panel, let content = panel.contentView else { return "no panel" }

        guard let button = Self.button(named: "fullscreen-panel-" + name, in: content) else {
          return "no button \(name)"
        }

        button.performClick(nil)

        return "done"

      case ("menu", let key?):
        guard let window = windowUnderThePage() else { return "no window" }

        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
            keyCode: ["w": 13, "t": 17][key] ?? 0)
        else { return "no event" }

        // The user reaches the window by swiping to its Space, which makes it the key window.
        window.makeKeyAndOrderFront(nil)

        return window.performKeyEquivalent(with: event) ? "done" : "nothing took \(key)"

      case ("close-window", _):
        guard let window = windowUnderThePage() else { return "no window" }

        window.performClose(nil)

        return "done"

      case ("hide", _):
        NSApp.hide(nil)

        return "done"

      case ("unhide", _):
        NSApp.unhide(nil)

        return "done"

      case ("kill", _):
        for window in NSApp.windows {
          guard let content = window.contentView else { continue }

          for view in Self.webViews(in: content) where view.fullscreenState != .notInFullscreen {
            return Self.endContentProcess(of: view)
          }
        }

        return "no page is in fullscreen"

      case ("click", let identifier?):
        for window in NSApp.windows where window.isVisible {
          if let content = window.contentView,
            let button = Self.button(named: identifier, in: content)
          {
            button.performClick(nil)

            return "done"
          }
        }

        return "no button \(identifier)"

      default:
        return "unknown command \(command)"
      }
    }

    /// The window the fullscreen page came from, which holds WebKit's placeholder, or the active one
    /// when no page is in fullscreen.
    private func windowUnderThePage() -> NSWindow? {
      func holdsPlaceholder(_ view: NSView) -> Bool {
        String(describing: type(of: view)).contains("FullScreenPlaceholderView")
          || view.subviews.contains(where: holdsPlaceholder)
      }

      return NSApp.windows.first { $0.contentView.map(holdsPlaceholder) == true }
        ?? windows.activeController?.window
    }

    private func postKey(_ name: String, to window: NSWindow, through target: NSWindow?) -> String {
      let keys: [String: (UInt16, String)] = [
        "escape": (53, "\u{1B}"), "tab": (48, "\t"), "space": (49, " "),
      ]

      guard let (code, characters) = keys[name] else { return "unknown key \(name)" }

      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: code)
      else { return "no event" }

      if let target {
        target.sendEvent(event)
      } else {
        NSApp.sendEvent(event)
      }

      return "done"
    }

    /// Whether `view` holds a view with this identifier that is on screen.
    private static func holdsShownView(named identifier: String, in view: NSView?) -> Bool {
      guard let view else { return false }

      if view.accessibilityIdentifier() == identifier, !view.isHiddenOrHasHiddenAncestor {
        return true
      }

      return view.subviews.contains { holdsShownView(named: identifier, in: $0) }
    }

    /// The text of the first label on screen whose identifier starts with `prefix`.
    private static func shownText(prefixed prefix: String, in view: NSView?) -> String? {
      guard let view, !view.isHiddenOrHasHiddenAncestor else { return nil }

      if let field = view as? NSTextField, field.accessibilityIdentifier().hasPrefix(prefix) {
        return field.stringValue
      }

      for child in view.subviews {
        if let found = shownText(prefixed: prefix, in: child) { return found }
      }

      return nil
    }

    private static func button(named identifier: String, in view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.accessibilityIdentifier() == identifier {
        return button
      }

      for child in view.subviews {
        if let found = button(named: identifier, in: child) { return found }
      }

      return nil
    }

    private func describeFullscreen() -> String {
      let visible = NSApp.windows.filter(\.isVisible)
      let screenWindow = visible.first {
        String(describing: type(of: $0)).contains("WebCoreFullScreenWindow")
      }
      let panel = visible.first { $0.accessibilityIdentifier() == "fullscreen-panel" }

      var lines = [
        "webkit-window: \(screenWindow != nil)",
        "webkit-window-on-active-space: \(screenWindow?.isOnActiveSpace == true)",
        "panel: \(panel != nil)",
        "panel-key: \(panel?.isKeyWindow == true)",
        "card: \(visible.contains { Self.holdsShownView(named: "browser-dialog", in: $0.contentView) })",
        "key-window: \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none")",
        "first-responder: \(NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none")",
        "app-active: \(NSApp.isActive)",
        "main-window-fullscreen: \(windows.activeController?.window?.styleMask.contains(.fullScreen) == true)",
        "closed-pages-watched: \(BrowserContentProcess.closedPagesWatched)",
        "closed-views: \(BrowserContentProcess.closedViewsAlive)",
        "screens: \(NSScreen.screens.count)",
        "screens-have-separate-spaces: \(NSScreen.screensHaveSeparateSpaces)",
        "main-window-on-screen: \(windows.activeController?.window?.screen != nil)",
        "main-window-on-active-space: \(windows.activeController?.window?.isOnActiveSpace == true)",
        "display-asleep: \(CGDisplayIsAsleep(CGMainDisplayID()) != 0)",
        Self.describeSession(),
        "webkit-gpu-processes: \(Self.webKitGPUProcessCount())",
        "banner: \(visible.lazy.compactMap { Self.shownText(prefixed: "pane-load-failure-text-", in: $0.contentView) }.first ?? "none")",
      ]

      for pid in fullscreenProcesses.sorted() {
        lines.append("fullscreen-process: \(kill(pid, 0) == 0 ? "alive" : "gone")")
      }

      for window in NSApp.windows {
        guard let content = window.contentView else { continue }

        let kind = String(describing: type(of: window))

        for view in Self.webViews(in: content) {
          if view.fullscreenState != .notInFullscreen,
            let pid = BrowserContentProcess.identifier(of: view)
          {
            fullscreenProcesses.insert(pid)
          }

          let frame = view.convert(view.bounds, to: nil)

          lines.append(
            "view: state=\(view.fullscreenState.rawValue) window=\(kind) "
              + "visible=\(window.isVisible) "
              + "frame=\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
          )
        }
      }

      for view in seenViews.allObjects {
        let kind = view.window.map { String(describing: type(of: $0)) } ?? "none"

        lines.append(
          "seen-view: state=\(view.fullscreenState.rawValue) window=\(kind) "
            + "path=\(view.url?.path ?? "none")")
      }

      return lines.joined(separator: "\n")
    }

    private func answer(_ request: String, with outcome: (String) -> String) {
      let file = directory.appendingPathComponent(request)

      guard FileManager.default.fileExists(atPath: file.path) else { return }

      let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""

      try? FileManager.default.removeItem(at: file)

      try? Data((outcome(text.trimmingCharacters(in: .whitespacesAndNewlines)) + "\n").utf8).write(
        to: directory.appendingPathComponent(request + ".done"), options: .atomic)
    }

    /// Whether the login session holds the console and whether its screen is locked. A page cannot
    /// fill a screen the session does not hold, so a failed entry reads these first.
    private static func describeSession() -> String {
      let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
      let onConsole = session[kCGSessionOnConsoleKey] as? Bool
      let locked = session["CGSSessionScreenIsLocked"] as? Bool

      return "session: on-console=\(onConsole.map(String.init) ?? "unknown") "
        + "screen-locked=\(locked.map(String.init) ?? "no key")"
    }

    /// How many WebKit GPU processes run on the machine. WebKit's fullscreen window controller
    /// refuses an entry, with no log, while no GPU process exists.
    private static func webKitGPUProcessCount() -> Int {
      let capacity = proc_listallpids(nil, 0)

      guard capacity > 0 else { return -1 }

      var pids = [pid_t](repeating: 0, count: Int(capacity) * 2)
      let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))

      guard count > 0 else { return -1 }

      var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))

      return pids.prefix(Int(count)).filter { pid in
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }

        return PathNames.droppingEmpty(String(cString: path)).last == "com.apple.WebKit.GPU"
      }.count
    }

    private func describeWebViews() -> String {
      guard let content = windows.activeController?.window?.contentView else { return "no window" }

      let views = Self.webViews(in: content)

      guard !views.isEmpty else { return "the window shows no web views" }

      return views.enumerated().map { index, view in
        let process = BrowserContentProcess.identifier(of: view) ?? 0

        return "view \(index): hidden=\(view.isHiddenOrHasHiddenAncestor) "
          + "url=\(view.url?.absoluteString ?? "none") loading=\(view.isLoading) "
          + "progress=\(view.estimatedProgress) process=\(process) "
          + "history=\(view.backForwardList.backList.count)+\(view.backForwardList.forwardList.count)"
      }.joined(separator: "\n")
    }

    private func killShownPage() -> String {
      guard let content = windows.activeController?.window?.contentView else { return "no window" }

      let shown = Self.webViews(in: content).filter { !$0.isHiddenOrHasHiddenAncestor }

      guard shown.count == 1, let view = shown.first else {
        return "the window shows \(shown.count) web views, not one"
      }

      return Self.endContentProcess(of: view)
    }

    private static func endContentProcess(of view: WKWebView) -> String {
      guard let pid = BrowserContentProcess.identifier(of: view) else {
        return "this macOS does not report the content process, or the page has none"
      }

      var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

      guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
        String(cString: buffer).contains("com.apple.WebKit.WebContent")
      else { return "process \(pid) is not a WebKit content process" }

      guard kill(pid, SIGKILL) == 0 else {
        return "kill failed: \(String(cString: strerror(errno)))"
      }

      return "killed \(pid)"
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
      if let web = view as? WKWebView { return [web] }

      return view.subviews.flatMap(webViews(in:))
    }
  }
#endif
