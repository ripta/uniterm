import Foundation
import SourceAccess

/// The opens of a viewer that adds a tab for every file. It is the source swap's counterpart for an
/// applet with tabs.
///
/// An open to a pane that holds tabs never supersedes another. N rapid opens, or N dropped files,
/// add N tabs, and the tabs sit in the order the opens were made. A start directory needs a lookup
/// in the helper, and the answers may come back in any order. So each add waits for the add
/// before it, and the tab is inserted only then. Nothing here waits for a load. The tab holds its
/// own load, and its failure shows in the tab.
///
/// `cancel()` drops every add still waiting and withdraws its lookup, as a closing pane does.
@MainActor
public final class SourceAdds {
  private var tail: Task<Void, Never>?
  private var generation = 0

  /// How many adds wait for their start directory or for an add before them.
  public private(set) var waiting = 0

  /// Stands in for the caller's lookup. Tests set it to hold the answer.
  var startDirectory: SourceStartLookup?

  /// The adds still waiting, to withdraw their lookups.
  private var adds: [UUID: Task<Void, Never>] = [:]

  public init() {}

  /// Learns `file`'s start directory, then calls `add` with both, after every add made before this
  /// one has called its own. A file that could not be checked goes to `unchecked` in that same order,
  /// with why. A cancel that came first drops it. `known` is the directory when the caller has it
  /// already, so nothing looks at the path.
  @discardableResult
  public func enqueue(
    _ file: URL, startingIn known: String? = nil, lookingWith lookup: @escaping SourceStartLookup,
    unchecked: @escaping @MainActor (URL, String) -> Void = { _, _ in },
    then add: @escaping @MainActor (URL, String) -> Void
  ) -> Task<Void, Never> {
    let resolve: SourceStartLookup =
      if let known { { _ in .directory(known) } } else { startDirectory ?? lookup }
    let previous = tail
    let current = generation
    let id = UUID()

    waiting += 1

    let task = Task { @MainActor [weak self] in
      let start = await resolve(file)

      await previous?.value

      guard let self else { return }

      waiting -= 1
      adds[id] = nil

      guard current == generation else { return }

      switch start {
      case .directory(let directory): add(file, directory)
      case .unchecked(let reason): unchecked(file, reason)
      }
    }

    tail = task
    adds[id] = task

    return task
  }

  /// Drops every add still waiting.
  public func cancel() {
    generation += 1
    tail = nil

    for add in adds.values { add.cancel() }

    adds = [:]
  }
}

/// How many of the things the user opens at once ask first.
public enum BatchOpen {
  /// A batch of more than this asks for a confirmation before anything opens.
  public static let confirmationThreshold = 10
}

/// An applet that holds a tab for each file and adds one for every open the user makes. A viewer
/// that gains tabs adopts it in place of the single-source swap. The File Explorer adopts it with
/// no swap, for a routed folder.
///
/// A viewer's pane-local Open, Cmd-T's panel, and a drop each add a tab and select it. A drop of
/// several files adds one tab per file, in order, and selects the last one. A tab whose file fails
/// to load shows its failure in that tab, and no check runs before the tab opens.
@MainActor
public protocol TabAdding: TabAddressing {
  /// The ordered adds of the user's opens.
  var sourceAdds: SourceAdds { get }

  /// How the applet learns where a picked or dropped file starts.
  var sourceStartLookup: SourceStartLookup { get }

  /// Adds a tab for the file of `source`, selects it, and starts its load. The tab is in the list when this
  /// returns. `caller` owns it, or the user does when it is nil.
  @discardableResult
  func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID

  /// Adds a tab for the user's file without selecting it, and starts its load. The keyboard does
  /// not move. An empty placeholder tab is replaced only when the pane does not hold the keyboard.
  @discardableResult
  func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID
}

extension TabAdding {
  /// `addTab(opening:startDirectory:for:)` for a file read by its path.
  @discardableResult
  public func addTab(opening file: URL, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    addTab(opening: SourceFile(file), startDirectory: startDirectory, for: caller)
  }

  /// `addTab(behind:startDirectory:)` for a file read by its path.
  @discardableResult
  public func addTab(behind file: URL, startDirectory: String) -> AppletTabID {
    addTab(behind: SourceFile(file), startDirectory: startDirectory)
  }

  /// Adds a tab for a file that was looked at already, in the order of the calls. With `behind`,
  /// the tab is not selected.
  @discardableResult
  public func addTab(chosen source: SourceFile, startDirectory: String, behind: Bool = false)
    -> Task<Void, Never>
  {
    sourceAdds.enqueue(source.url, startingIn: startDirectory, lookingWith: sourceStartLookup) {
      [weak self] _, directory in
      if behind {
        self?.addTab(behind: source, startDirectory: directory)
      } else {
        self?.addTab(opening: source, startDirectory: directory, for: nil)
      }
    }
  }
}

extension TabAdding where Self: SourceReplacing {
  public var sourceStartLookup: SourceStartLookup {
    SourceStartDirectory.lookup(in: directoryResolver)
  }

  /// Asks for a file in the pane's open panel and adds a tab for it. This is the work of New Tab,
  /// of the bar's plus button, and of an empty pane's Open button.
  public func openPanelForNewTab() {
    Task { @MainActor [weak self] in
      guard let self else { return }

      await SourceOpening.open(self, picker: openPicker)
    }
  }
}

/// A viewer that asks for its first file as soon as the user makes it, so a new pane behaves as New
/// Tab does.
///
/// Only the window calls `userCreatedPane()`, and only for the user's own pick of the viewer in a
/// new pane's launcher. A pane restored at launch, reopened after its close, routed a file, or made
/// by a program never asks.
@MainActor
public protocol FirstFileAsking: TabAdding, SourceReplacing {
  /// True while the pane holds only its placeholder tab and nothing the user chose for it, so a
  /// file has nothing to stand beside.
  var awaitsFirstFile: Bool { get }
}

extension FirstFileAsking {
  /// The user just made this pane. An empty pane shows the open panel at once, through New Tab's
  /// own path. A cancel leaves the empty pane, and a file that fails shows its failure in the pane,
  /// each as New Tab leaves them.
  public func userCreatedPane() {
    guard awaitsFirstFile else { return }

    openPanelForNewTab()
  }
}

extension TabAdding {
  /// Adds a tab for a file the user picked or dropped, once its start directory is known. Several
  /// calls add several tabs, in the order of the calls. With `behind`, the tab is not selected. A
  /// file that could not be checked opens no tab, and the pane says why.
  @discardableResult
  public func addTab(chosen file: URL, behind: Bool = false) -> Task<Void, Never> {
    sourceAdds.enqueue(
      file, lookingWith: sourceStartLookup,
      unchecked: { [weak self] file, reason in self?.reportUnchecked(file, reason) },
      then: { [weak self] file, directory in
        if behind {
          self?.addTab(behind: file, startDirectory: directory)
        } else {
          self?.addTab(opening: file, startDirectory: directory, for: nil)
        }
      })
  }

  /// Says why a picked or dropped file got no tab.
  private func reportUnchecked(_ file: URL, _ reason: String) {
    host?.applet(
      self, post: .warning,
      text: "\(file.lastPathComponent) was not opened. It could not be checked. \(reason)")
  }

  /// Adds one tab for each file the user dropped or picked, in order. The last file's tab ends up
  /// selected. The host takes the files over when it can have them checked first.
  @discardableResult
  public func addTabs(dropped files: [URL]) -> [Task<Void, Never>] {
    if let taken = host?.applet(self, openInPane: files) { return [taken] }

    return files.map { addTab(chosen: $0) }
  }
}
