import AppKit
import UniformTypeIdentifiers

/// What a save panel is asked to show.
///
/// The folder is always explicit, so the panel never falls back to the folder AppKit remembers from
/// the last time it ran.
///
/// The message names what is saved, so a panel raised for a tab that is not on screen says which
/// one it is for.
public struct SavePanelRequest {
  public var suggestedName: String
  public var folder: String
  public var message: String

  /// The types the panel offers, in order. The first is the default.
  public var contentTypes: [UTType]

  /// Whether the panel shows its own format control, which lists `contentTypes`.
  public var showsContentTypes: Bool

  /// What the format control calls a type, by identifier. A type left out shows the name the
  /// system gives it.
  public var typeNames: [String: String]

  /// The name the file saves under, from the name the user typed and the format chosen. The panel
  /// asks before it appends a type's own extension and before it asks to replace a file, so the
  /// Replace question names the file this returns. Nil keeps the panel's own naming.
  public var fileName: (@MainActor (_ entered: String, _ type: UTType?) -> String)?

  public init(
    suggestedName: String, folder: String, message: String, contentTypes: [UTType],
    showsContentTypes: Bool = false, typeNames: [String: String] = [:],
    fileName: (@MainActor (_ entered: String, _ type: UTType?) -> String)? = nil
  ) {
    self.suggestedName = suggestedName
    self.folder = folder
    self.message = message
    self.contentTypes = contentTypes
    self.showsContentTypes = showsContentTypes
    self.typeNames = typeNames
    self.fileName = fileName
  }
}

/// The file the user chose, and the format chosen in the panel's control. The type is nil when the
/// panel offered none.
public struct SavePanelChoice: Sendable, Equatable {
  public var url: URL
  public var contentType: UTType?

  public init(url: URL, contentType: UTType?) {
    self.url = url
    self.contentType = contentType
  }
}

/// Shows a save panel and returns what the user chose, or nil when the user cancelled. The window
/// is the one the panel hangs from as a sheet, and nil runs it as a modal.
public typealias SavePicker =
  @MainActor (_ request: SavePanelRequest, _ window: NSWindow?) async -> SavePanelChoice?

/// The system's save panel.
public enum SystemSavePanel {
  @MainActor
  public static func pick(_ request: SavePanelRequest, over window: NSWindow?) async
    -> SavePanelChoice?
  {
    let panel = NSSavePanel()
    let delegate = Delegate(request: request)

    panel.nameFieldStringValue = request.suggestedName
    panel.message = request.message
    panel.canCreateDirectories = true
    panel.directoryURL = URL(fileURLWithPath: request.folder, isDirectory: true)

    // The panel asserts that each type it offers conforms to data or a directory. A type the
    // system has not registered conforms to neither, and offering it would end the app.
    panel.allowedContentTypes = request.contentTypes.filter {
      $0.conforms(to: .data) || $0.conforms(to: .directory)
    }
    panel.showsContentTypes = request.showsContentTypes
    panel.delegate = delegate

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = panel.runModal()
    }

    let choice =
      response == .OK
      ? panel.url.map {
        SavePanelChoice(url: $0, contentType: panel.currentContentType)
      } : nil

    withExtendedLifetime(delegate) {}

    return choice
  }

  /// The panel holds its delegate weakly, so `pick` keeps this alive until the panel ends.
  @MainActor
  private final class Delegate: NSObject, NSOpenSavePanelDelegate {
    let request: SavePanelRequest

    init(request: SavePanelRequest) {
      self.request = request
    }

    func panel(_ sender: Any, displayNameFor type: UTType) -> String? {
      request.typeNames[type.identifier]
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool)
      -> String?
    {
      guard let fileName = request.fileName else { return filename }

      return fileName(filename, (sender as? NSSavePanel)?.currentContentType)
    }
  }
}
