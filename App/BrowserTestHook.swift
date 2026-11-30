#if DEBUG
  import AppKit
  import Darwin
  import Foundation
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
  /// The page is the one web view in the active window that is on screen, read through the same
  /// private `_webProcessIdentifier` the browser's hang recovery uses. The signal goes only to an id
  /// above 1 whose executable is a WebKit content process. The browser hears of the stop through its
  /// navigation delegate, as it would for a crash.
  ///
  /// A file named `describe-web-views` asks for the state of every web view in the active window.
  /// The hook writes `describe-web-views.done`, one line per view, so a failed test can attach what
  /// the browser held when an expected load never came.
  @MainActor
  final class BrowserTestHook {
    private let directory: URL
    private let windows: WindowSet
    private var timer: Timer?

    private static let killRequest = "kill-web-content"
    private static let describeRequest = "describe-web-views"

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
      answer(Self.killRequest) { killShownPage() }
      answer(Self.describeRequest) { describeWebViews() }
    }

    private func answer(_ request: String, with outcome: () -> String) {
      let file = directory.appendingPathComponent(request)

      guard FileManager.default.fileExists(atPath: file.path) else { return }

      try? FileManager.default.removeItem(at: file)

      try? Data((outcome() + "\n").utf8).write(
        to: directory.appendingPathComponent(request + ".done"), options: .atomic)
    }

    private func describeWebViews() -> String {
      guard let content = windows.activeController?.window?.contentView else { return "no window" }

      let views = Self.webViews(in: content)

      guard !views.isEmpty else { return "the window shows no web views" }

      return views.enumerated().map { index, view in
        let name = "_webProcessIdentifier"
        let process =
          view.responds(to: NSSelectorFromString(name))
          ? (view.value(forKey: name) as? NSNumber)?.int32Value ?? 0 : 0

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

      let name = "_webProcessIdentifier"

      guard view.responds(to: NSSelectorFromString(name)),
        let number = view.value(forKey: name) as? NSNumber
      else { return "this macOS does not report the content process" }

      let pid = pid_t(number.int32Value)

      guard pid > 1 else { return "the page has no content process" }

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
