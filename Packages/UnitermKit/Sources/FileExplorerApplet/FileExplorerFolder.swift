import AppletKit

/// Where one tab's folder stands, with no AppKit.
///
/// The generation moves whenever an outstanding check or real-path answer stops being about this
/// folder, so a late answer is told apart and dropped.
struct FileExplorerFolder: Equatable {
  enum State: Equatable {
    /// The pane has not started, so nothing checks the folder yet.
    case requested

    /// The folder's check runs off the main thread. A check that has not answered is what a stalled
    /// mount looks like, so no timer tells the two apart.
    case checking

    /// The folder was found. That does not say it can be read.
    case shown

    /// A restored pane's folder is not a directory now. The pane keeps it.
    case missing
  }

  private(set) var path: String
  private(set) var state: State

  /// The folder with every link in it resolved, or nil until that is known and after it fails.
  private(set) var realPath: String?

  private(set) var generation = 0

  init(path: String, state: State) {
    self.path = path
    self.state = state
  }

  /// The folder's name, or the whole path for a folder with no last component.
  var title: String {
    path.split(separator: "/").last.map(String.init) ?? path
  }

  /// What a program's read scope is checked against. A scope compares paths as text, so the path as
  /// typed would let a link inside the scope show a folder outside it. Only the real path is given,
  /// and until it is known no scope holds the answer.
  var userFileSource: String {
    guard state == .shown, let realPath else { return UnreadableTabSource.path }

    return realPath
  }

  mutating func check() {
    state = .checking
    generation += 1
  }

  /// Shows `folder`. Another folder than before drops the real path held for the old one.
  mutating func show(_ folder: String) {
    if folder != path { realPath = nil }

    path = folder
    state = .shown
    generation += 1
  }

  mutating func markMissing() {
    state = .missing
    generation += 1
  }

  /// Takes a real-path answer. A failed one leaves the folder unreadable. Returns true when what a
  /// scope is checked against changed.
  mutating func setRealPath(_ answer: String?) -> Bool {
    let before = userFileSource

    realPath = answer

    return userFileSource != before
  }
}
