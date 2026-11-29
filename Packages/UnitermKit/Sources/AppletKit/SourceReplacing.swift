import AppKit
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
/// A swap the user chooses must not lose the old source to a file that cannot be opened. A viewer
/// that loads aside answers `beginAsideLoad`, and the pane keeps what it shows until the new file
/// has loaded. A viewer that does not yet asks `checkSource` first, and replaces only when the
/// check passes. See `replaceSource(withChosen:)`. `replaceSource` itself takes the new source at
/// once, which suits a new pane that has no old source to keep.
///
/// The start directory is explicit and absolute. It comes from the chosen file, and the applet
/// never reads it from another pane.
@MainActor
public protocol SourceReplacing: Applet {
  /// Shows `file` in place of the pane's source, at once. The load runs after this returns, so a
  /// file that cannot be read shows its failure in the pane. A pane with a source to keep goes
  /// through `beginAsideLoad`, or `checkSource` first when the viewer does not load aside.
  func replaceSource(with file: URL, startDirectory: String) throws

  /// Reads `file` far enough to know the pane can open it, and throws why when it cannot. It
  /// changes nothing the pane shows or saves, and it stops early when its task is cancelled. A
  /// failure that only a full render can find still shows in the pane after the swap. A viewer
  /// that loads aside has nothing to check, and the default does nothing.
  func checkSource(_ file: URL, startDirectory: String) async throws

  /// Shows a file that a script sent, in place of what the pane shows. The file lives in uniterm's
  /// own folder for sent content, and the script chose its bytes and its name, never its place.
  /// An applet whose source can name other files must not let this one reach them. By default a
  /// sent file opens like any other.
  ///
  /// A viewer that loads aside answers the load at once, and the swap lands when it returns. The
  /// caller learns how it ended from the task, and the pane posts the failure's warning itself. A
  /// viewer that replaces at once answers nil.
  @discardableResult
  func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad?

  /// Starts loading `file` beside what the pane shows, and returns the load at once. See
  /// `AsideLoad`. A later load supersedes an earlier one, which then throws a cancellation, and a
  /// closing pane cancels the one running. A viewer that does not load aside yet answers nil, and a
  /// chosen swap then checks the file and swaps at once.
  func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad?

  /// The file types the pane's open panel accepts, or nil for any file. Folders are always
  /// choosable.
  var openPanelContentTypes: [UTType]? { get }

  /// Shows the panel the pane-local Open command asks with. The app gives each viewer the
  /// system's panel. A debug build can give it one that answers without showing.
  var openPicker: OpenPicker { get }

  /// The swap to a file the user picked or dropped, while its start directory is learned and the
  /// file is checked.
  var sourceSwap: SourceSwap { get }
}

extension SourceReplacing {
  public var openPanelContentTypes: [UTType]? { nil }

  public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad? { nil }

  public func checkSource(_ file: URL, startDirectory: String) async throws {}

  @discardableResult
  public func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad? {
    guard let load = beginAsideLoad(of: file, startDirectory: startDirectory) else {
      try replaceSource(with: file, startDirectory: startDirectory)

      return nil
    }

    return warningOnFailure(of: load, for: file)
  }

  /// Wraps a sent file's aside load so its failure posts the pane's warning once, from the pane's
  /// side. A load a later one superseded says nothing, even when it also threw.
  public func warningOnFailure(of load: AsideLoad, for file: URL) -> AsideLoad {
    Task { @MainActor [weak self] in
      do {
        try await load.value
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

  /// Shows a file the user picked, once its start directory is known, and returns when the pane
  /// shows it. It throws why the file did not load, and the pane keeps the source it had. A choice
  /// a later one supersedes, or a cancelled caller, throws a `CancellationError`, and says nothing.
  ///
  /// A viewer that loads aside awaits the load, and the pane swaps when the file has loaded. Any
  /// other viewer checks that the file opens, then replaces at once. The caller owns the warning.
  /// `SourceOpening.open` posts it for the pane's Open, and `replaceSource(withDropped:)` for a
  /// drop.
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
        self?.warnThatLoadFailed(file, error)
      }
    }
  }

  private func startChosenSwap(_ file: URL) -> ChosenSwap {
    let outcome = ChosenSwapOutcome()

    let task = sourceSwap.start(file) { [weak self] file, startDirectory, isCurrent in
      guard let self else { return }

      do {
        if let load = self.beginAsideLoad(of: file, startDirectory: startDirectory) {
          try await withTaskCancellationHandler {
            try await load.value
          } onCancel: {
            load.cancel()
          }
        } else {
          try await self.checkSource(file, startDirectory: startDirectory)

          guard isCurrent() else { return }

          try self.replaceSource(with: file, startDirectory: startDirectory)
        }

        outcome.finish(.success(()))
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
  /// The segment a viewer shows while it loads `file` beside what the pane still shows.
  public static func opening(_ file: URL) -> AppletSegment {
    AppletSegment(symbolName: "arrow.down.circle", text: "Opening \(file.lastPathComponent)")
  }
}

/// Why a pane's `checkSource` found that it cannot open a file, in words the status bar shows.
public struct SourceCheckFailure: LocalizedError, Equatable, Sendable {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var errorDescription: String? { message }
}

extension AppletCommand {
  /// The pane-local "Open in This Pane..." that a viewer's command set declares. It has no key,
  /// since Cmd-O belongs to the window's File > Open, which routes by type. A user can remap a key
  /// to it. Its title reads apart from that Open's, so a remap can name one of the two.
  ///
  /// It replaces the source of the pane the command is aimed at. Choosing the file in the panel is
  /// the user's act. The applet gets that one file and nothing more.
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
  /// Asks for one file or folder and hands it to the applet. A failure goes to the pane's status
  /// bar, and the applet keeps the source it had.
  @MainActor
  public static func open(_ applet: any Applet, picker: OpenPicker) async {
    guard let target = applet as? any SourceReplacing else { return }

    let request = OpenPanelRequest(
      startingIn: applet.currentDirectory, allowsMultipleSelection: false,
      contentTypes: target.openPanelContentTypes)

    guard let file = await picker(request, applet.view.window).first else { return }

    do {
      try await target.replaceSource(withChosen: file)
    } catch is CancellationError {
      return
    } catch {
      target.warnThatLoadFailed(file, error)
    }
  }
}
