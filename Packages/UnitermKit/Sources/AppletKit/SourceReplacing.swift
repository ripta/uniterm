import AppKit
import DirectoryResolution
import UniformTypeIdentifiers

/// A viewer's load of a file beside the one the pane still shows. The task returns at the load's
/// commit point, once the pane shows the new file. It throws why the file did not load, and the
/// pane then still shows what it did. It throws `CancellationError` when a later swap supersedes
/// it or the pane closes, and the pane has changed nothing.
public typealias AsideLoad = Task<Void, any Error>

/// An applet that shows one source and can swap it for another. A viewer adopts this to get the
/// pane-local Open command.
///
/// `replaceSource` and the applet type's `AppletSourceFactory` are the two faces of one
/// source-taking function. The factory makes an applet that opens the source. `replaceSource` swaps
/// the source of a running one. A viewer implements both through the same code, so the router, a
/// drop, and this command all reach one path.
///
/// A swap must not lose the old source to a file that cannot be loaded. A file the user chooses or
/// drops, a file a program sends, and a file a program shows each go through `beginAsideLoad`.
/// The pane keeps what it shows, and what it saves, until the new file has loaded. A file that
/// fails its load changes nothing and warns, and the file is read once. `replaceSource` itself
/// takes the new source at once, which suits a new pane, a restore, and a retry, where there is no
/// old source to keep.
///
/// The start directory is explicit and absolute. It comes from the chosen file, and the applet
/// never reads it from another pane.
@MainActor
public protocol SourceReplacing: Applet {
  /// Shows `file` in place of the pane's source, at once. The load runs after this returns, so a
  /// file that cannot be read shows its failure in the pane. A pane with a source to keep goes
  /// through `beginAsideLoad`.
  func replaceSource(with file: URL, startDirectory: String) throws

  /// Shows a file that a script sent, in place of what the pane shows. The file lives in uniterm's
  /// own folder for sent content, and the script chose its bytes and its name, never its place.
  /// An applet whose source can name other files must not let this one reach them. By default a
  /// sent file opens like any other.
  ///
  /// The pane loads the file aside, as for a file the user chooses, and answers the load at once.
  /// The swap lands when the load returns. The caller learns how it ended from the task, and the
  /// pane posts the failure's warning itself. A failed or superseded load leaves what the pane
  /// showed, and the file the pane may still go back to stays with the caller.
  @discardableResult
  func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad

  /// Fills the tab the program named with a file it sent, and leaves every other tab as it was.
  /// A replace into a hidden tab does not select it. A program's send never reaches the selected
  /// tab by default, so the tab arrives by name.
  ///
  /// An applet with one tab answers through `replaceSource(withSent:startDirectory:)`, which is
  /// what the default does once it has checked the tab is that one tab. An applet with several
  /// tabs adopts the protocol's contract by overriding it, since the default cannot tell tabs
  /// apart. A default that reaches an applet with several tabs refuses with `UnknownTabError`, so
  /// a viewer that forgot the override changes nothing.
  @discardableResult
  func replaceSource(withSent file: URL, startDirectory: String, intoTab tab: AppletTabID) throws
    -> AsideLoad

  /// Starts loading `file` beside what the pane shows, and returns the load at once. See
  /// `AsideLoad`. A later load supersedes an earlier one, which then throws a cancellation, and a
  /// closing pane cancels the one running.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad

  /// The file types the pane's open panel accepts, or nil for any file. Folders are always
  /// choosable.
  var openPanelContentTypes: [UTType]? { get }

  /// Shows the panel the pane-local Open command asks with. The app gives each viewer the
  /// system's panel. A debug build can give it one that answers without showing.
  var openPicker: OpenPicker { get }

  /// The swap to a file the user picked or dropped, while its start directory is learned.
  var sourceSwap: SourceSwap { get }

  /// The app's resolver, which checks the folder the pane's open panel starts in off the main
  /// thread.
  var directoryResolver: DirectoryResolver { get }

  /// The name of the file the pane shows now, or nil when it shows no file. A failed load of a
  /// chosen file names it, so the user sees what the pane kept.
  var shownSourceName: String? { get }
}

/// A send named a tab the applet does not hold.
public struct UnknownTabError: Error, LocalizedError, Equatable {
  public init() {}

  public var errorDescription: String? { "the tab is not open" }
}

extension SourceReplacing {
  public var openPanelContentTypes: [UTType]? { nil }

  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String, intoTab tab: AppletTabID)
    throws -> AsideLoad
  {
    guard publishedTabs.count == 1, publishedTabs.first.id == tab else { throw UnknownTabError() }

    return try replaceSource(withSent: file, startDirectory: startDirectory)
  }

  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad {
    warningOnFailure(
      of: beginAsideLoad(of: file, startDirectory: startDirectory), for: file)
  }

  /// Wraps a sent file's aside load so its failure posts the pane's warning once, from the pane's
  /// side. A load a later one superseded says nothing, even when it also threw.
  public func warningOnFailure(of load: AsideLoad, for file: URL) -> AsideLoad {
    Task { @MainActor [weak self] in
      do {
        try await load.value
        self?.clearLoadFailure()
      } catch let error as CancellationError {
        throw error
      } catch {
        // A viewer cancels the load it superseded, even one that already failed. A failure after
        // that cancel is not the pane's to report.
        if !load.isCancelled { self?.warnThatLoadFailed(file, error) }

        throw error
      }
    }
  }

  /// Posts the warning for a file that did not load. The pane keeps what it showed.
  public func warnThatLoadFailed(_ file: URL, _ error: any Error) {
    host?.applet(
      self, post: .warning,
      text:
        "\u{201C}\(file.lastPathComponent)\u{201D} could not be opened: "
        + error.localizedDescription)
  }

  /// Posts the warning for a chosen file that did not load, and raises the pane's banner for it.
  /// A file a program sent never reaches this. Its warning stays on the status bar alone, since
  /// the user did not ask for it and may not be watching.
  public func reportChosenLoadFailure(_ file: URL, _ error: any Error) {
    let keptName = shownSourceName

    warnThatLoadFailed(file, error)

    host?.applet(
      self,
      loadFailure: LoadFailureNotice(
        fileName: file.lastPathComponent, reason: error.localizedDescription, keptName: keptName))
  }

  /// Raises the pane's banner for a drop the pane refused whole, in the words of its warning. The
  /// caller posts the warning. The user is looking at the pane they dropped on, so the pane says
  /// it too. The banner comes down with the next file that loads.
  public func raiseRefusedDropBanner(_ text: String) {
    host?.applet(
      self, loadFailure: LoadFailureNotice(refusing: text, keptName: shownSourceName))
  }

  /// Takes the pane's banner down, since the pane has loaded a file since it failed.
  public func clearLoadFailure() {
    host?.applet(self, loadFailure: nil)
  }

  /// Shows a file the user picked, once its start directory is known, and returns when the pane
  /// shows it. It throws why the file did not load, and the pane keeps the source it had. A choice
  /// a later one supersedes, or a cancelled caller, throws a `CancellationError`, and says nothing.
  ///
  /// The chosen swap awaits the viewer's aside load, and the pane swaps when the file has loaded.
  /// The caller owns the warning. `SourceOpening.open` posts it for the pane's Open, and
  /// `replaceSource(withDropped:)` for a drop.
  public func replaceSource(withChosen file: URL) async throws {
    let swap = startChosenSwap(file)

    await withTaskCancellationHandler {
      await swap.task.value
    } onCancel: {
      swap.task.cancel()
    }

    try swap.outcome.throwIfNotShown()
  }

  /// Shows a file the user dropped, as `replaceSource(withChosen:)` does, and posts the warning
  /// itself when the file does not load. The swap starts before this returns.
  @discardableResult
  public func replaceSource(withDropped file: URL) -> Task<Void, Never> {
    let swap = startChosenSwap(file)

    return Task { @MainActor [weak self] in
      await swap.task.value

      do {
        try swap.outcome.throwIfNotShown()
      } catch is CancellationError {
        return
      } catch {
        self?.reportChosenLoadFailure(file, error)
      }
    }
  }

  private func startChosenSwap(_ file: URL) -> ChosenSwap {
    let outcome = ChosenSwapOutcome()

    let task = sourceSwap.start(
      file, lookingWith: SourceStartDirectory.lookup(in: directoryResolver)
    ) { [weak self] file, start, isCurrent in
      guard let self else { return }

      let startDirectory: String

      switch start {
      case .directory(let directory):
        startDirectory = directory
      case .unchecked(let reason):
        outcome.finish(.failure(UncheckedSourceStart(reason: reason)))
        return
      }

      let load = self.beginAsideLoad(of: file, startDirectory: startDirectory)

      do {
        try await withTaskCancellationHandler {
          try await load.value
        } onCancel: {
          load.cancel()
        }

        outcome.finish(.success(()))
        self.clearLoadFailure()
      } catch is CancellationError {
        return
      } catch {
        guard isCurrent() else { return }

        outcome.finish(.failure(error))
      }
    }

    return ChosenSwap(task: task, outcome: outcome)
  }
}

/// How a chosen swap ended. It stays empty when a later choice or a cancel took the swap's place.
@MainActor
final class ChosenSwapOutcome {
  private var result: Result<Void, any Error>?

  func finish(_ result: Result<Void, any Error>) {
    self.result = result
  }

  func throwIfNotShown() throws {
    switch result {
    case .success: return
    case .failure(let error): throw error
    case nil: throw CancellationError()
    }
  }
}

@MainActor
struct ChosenSwap {
  let task: Task<Void, Never>
  let outcome: ChosenSwapOutcome
}

extension AppletSegment {
  /// The segment a viewer shows while it loads `file` beside what the pane still shows. `drive` is
  /// the quoted name of the file's drive, where it has one.
  public static func opening(_ file: URL, drive: String? = nil) -> AppletSegment {
    let on = drive.map { " on \($0)" } ?? ""

    return AppletSegment(
      symbolName: "arrow.down.circle", text: "Opening \(file.lastPathComponent)\(on)")
  }
}

extension AppletCommand {
  /// The pane-local "Open in This Pane..." that a viewer's command set declares. It has no key,
  /// since Cmd-O belongs to the window's File > Open, which routes by type. A user can remap a key
  /// to it. Its title reads apart from that Open's, so a remap can name one of the two.
  ///
  /// It adds a tab for the chosen file when the pane's applet holds a tab for each file, and
  /// replaces the source of the pane the command is aimed at otherwise. Choosing the file in the
  /// panel is the user's act. The applet gets that one file and nothing more.
  public static func openSource(section: Int = 0) -> AppletCommand {
    AppletCommand(
      name: openSourceName, title: "Open in This Pane\u{2026}", home: .file, section: section,
      isAvailable: { $0 is any SourceReplacing },
      run: { applet in
        Task { @MainActor [weak applet] in
          guard let target = applet as? any SourceReplacing else { return }

          await SourceOpening.open(target, picker: target.openPicker)
        }
      })
  }

  /// The command's name within its applet type.
  public static let openSourceName = "open"
}

/// The work behind the pane-local Open command.
public enum SourceOpening {
  /// The panes whose Open waits for its start folder. A second Open on one of them starts nothing,
  /// so a repeated Cmd-O during the wait opens no second panel.
  @MainActor private static var waiting: Set<ObjectIdentifier> = []

  /// True while the pane's Open waits for its start folder.
  @MainActor
  public static func isWaiting(_ applet: any Applet) -> Bool {
    waiting.contains(ObjectIdentifier(applet))
  }

  /// Asks for one file or folder and hands it to the applet. An applet that holds a tab for each
  /// file adds one, and the tab shows its own failure. Any other applet replaces its source. A
  /// failure then goes to the pane's status bar and in a banner across the pane, and the applet
  /// keeps the source it had.
  ///
  /// The panel's start folder is checked off the main thread first. It waits at most two seconds,
  /// then the panel opens in home and the status bar names the folder. A pane or window that
  /// closed during the wait gets no panel and loses no source.
  ///
  /// It returns the task of the tab add, so a caller can wait for the tab to be in the list. It
  /// returns nil when nothing was added.
  @MainActor
  @discardableResult
  public static func open(
    _ applet: any Applet, picker: OpenPicker,
    wait: @escaping PanelWait = DirectoryResolver.twoSeconds
  ) async -> Task<Void, Never>? {
    guard let target = applet as? any SourceReplacing else { return nil }

    let key = ObjectIdentifier(applet)

    guard waiting.insert(key).inserted else { return nil }

    let hadHost = applet.host != nil
    let hadWindow = applet.view.window != nil

    let (request, notice) = await OpenPanelRequest.resolving(
      startingIn: applet.currentDirectory, allowsMultipleSelection: false,
      contentTypes: target.openPanelContentTypes, resolver: target.directoryResolver, wait: wait)

    waiting.remove(key)

    if hadHost, applet.host == nil { return nil }

    if hadWindow, applet.view.window == nil { return nil }

    if let notice {
      applet.host?.applet(applet, post: .info, text: notice)
    }

    guard let file = await picker(request, applet.view.window).first else { return nil }

    if let adding = applet as? any TabAdding {
      return adding.addTabs(dropped: [file]).first
    }

    do {
      try await target.replaceSource(withChosen: file)
    } catch is CancellationError {
      return nil
    } catch {
      target.reportChosenLoadFailure(file, error)
    }

    return nil
  }
}
