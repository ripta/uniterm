import AppKit
import DirectoryResolution
import StatusKit
import UniformTypeIdentifiers

/// What an open panel is asked to show. The start directory is always explicit, so the panel never
/// falls back to the folder AppKit remembers from the last time it ran.
public struct OpenPanelRequest: Sendable, Equatable {
  public var directory: URL
  public var allowsMultipleSelection: Bool

  /// The file types the panel lets the user pick. Folders stay choosable whatever this says. Nil
  /// lets every file be picked.
  public var contentTypes: [UTType]?

  public init(directory: URL, allowsMultipleSelection: Bool, contentTypes: [UTType]? = nil) {
    self.directory = directory
    self.allowsMultipleSelection = allowsMultipleSelection
    self.contentTypes = contentTypes
  }

  /// The request for a pane that reports `currentDirectory`. The folder is resolved off the main
  /// thread, and the panel starts in home when the folder is missing or does not answer in time.
  /// `didNotAnswer` names a folder that did not answer, so the caller can say so.
  @MainActor
  public static func resolving(
    startingIn currentDirectory: String?, allowsMultipleSelection: Bool,
    contentTypes: [UTType]? = nil, resolver: DirectoryResolver,
    wait: @escaping PanelWait = DirectoryResolver.twoSeconds
  ) async -> (request: OpenPanelRequest, didNotAnswer: String?) {
    let start = await resolver.panelStart(for: currentDirectory, wait: wait)

    switch start {
    case .folder(let directory):
      return (
        OpenPanelRequest(
          directory: URL(fileURLWithPath: directory.path, isDirectory: true),
          allowsMultipleSelection: allowsMultipleSelection, contentTypes: contentTypes), nil
      )

    case .home(let home, let folder):
      return (
        OpenPanelRequest(
          directory: URL(fileURLWithPath: home.path, isDirectory: true),
          allowsMultipleSelection: allowsMultipleSelection, contentTypes: contentTypes), folder
      )
    }
  }

  /// What the status bar says when a panel opened in home because its folder did not answer. The
  /// folder came from a program or a file, so it is cleaned as the status bar cleans such text.
  public static func didNotAnswerNotice(_ folder: String) -> String {
    let shown = StatusText.bounded(folder, maximumBytes: 120)

    return "The folder \u{201C}\(shown)\u{201D} did not answer in 2 seconds. "
      + "The panel opened in the home folder."
  }
}

/// Shows an open panel and returns what the user chose, in order. An empty list means the user
/// cancelled. The window is the one the panel hangs from as a sheet, and nil runs it as a modal.
public typealias OpenPicker =
  @MainActor (_ request: OpenPanelRequest, _ window: NSWindow?) async -> [URL]

/// The system's open panel. It chooses files and folders, and it treats a package as one file.
public enum SystemOpenPanel {
  @MainActor
  public static func pick(_ request: OpenPanelRequest, over window: NSWindow?) async -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = request.allowsMultipleSelection
    panel.treatsFilePackagesAsDirectories = false
    panel.directoryURL = request.directory

    if let types = request.contentTypes { panel.allowedContentTypes = types }

    let response: NSApplication.ModalResponse

    if let window {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = panel.runModal()
    }

    return response == .OK ? panel.urls : []
  }
}
