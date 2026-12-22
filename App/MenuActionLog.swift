#if DEBUG
  import AppKit

  /// Writes the title of each menu item that runs to a file, one on a line, so a UI test can say that
  /// something ran none. Only a debug build compiles it, and it runs only when
  /// `UNITERM_TEST_BROWSER_DIR` names a folder. The file is `menu-actions` in that folder.
  @MainActor
  final class MenuActionLog {
    private let file: URL
    private var titles: [String] = []
    private var observer: (any NSObjectProtocol)?

    init(directory: URL) {
      file = directory.appendingPathComponent("menu-actions")
    }

    func start() {
      observer = NotificationCenter.default.addObserver(
        forName: NSMenu.didSendActionNotification, object: nil, queue: .main
      ) { [weak self] note in
        let title = (note.userInfo?["MenuItem"] as? NSMenuItem)?.title ?? "unnamed"

        MainActor.assumeIsolated { self?.add(title) }
      }
    }

    private func add(_ title: String) {
      titles.append(title)

      try? Data((titles.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    }
  }
#endif
