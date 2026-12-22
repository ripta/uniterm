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

/// A save panel that shows now, as a sheet. Dismissing it answers its completion with nil, as a
/// cancel does, and writes nothing. Dismissing a panel that already answered does nothing.
@MainActor
public final class SavePanelSession {
  private var end: (@MainActor () -> Void)?

  public init(dismiss: @escaping @MainActor () -> Void) {
    end = dismiss
  }

  public func dismiss() {
    let ending = end

    end = nil
    ending?()
  }
}

/// Shows a save panel as a sheet on the window, and calls `completion` once with what the user
/// chose, or nil for a cancel or a dismissal. It returns the session once the sheet shows, and nil
/// when it shows nothing, as for a window that is missing or not on screen. It never runs a modal,
/// so a caller that must not block the main thread can use it.
public typealias SavePanelPresenter =
  @MainActor (
    _ request: SavePanelRequest, _ window: NSWindow?,
    _ completion: @escaping @MainActor (SavePanelChoice?) -> Void
  ) -> SavePanelSession?

/// The system's save panel.
public enum SystemSavePanel {
  /// Shows the panel and waits for the user. A window that is missing or not on screen gets an
  /// app-modal panel instead of a sheet. A cancelled task dismisses its sheet and gets nil.
  @MainActor
  public static func pick(_ request: SavePanelRequest, over window: NSWindow?) async
    -> SavePanelChoice?
  {
    guard !Task.isCancelled else { return nil }

    if let window, window.isVisible {
      let shown = ShownPanel()

      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          shown.session = begin(request, over: window) { continuation.resume(returning: $0) }

          if shown.session == nil { continuation.resume(returning: nil) }
        }
      } onCancel: {
        Task { @MainActor in shown.session?.dismiss() }
      }
    }

    let (panel, delegate) = makePanel(for: request)
    let response = panel.runModal()

    withExtendedLifetime(delegate) {}

    return choice(of: panel, response: response)
  }

  /// Shows the panel as a sheet on a window that is on screen, or nothing. See
  /// `SavePanelPresenter`.
  @MainActor
  public static func begin(
    _ request: SavePanelRequest, over window: NSWindow?,
    completion: @escaping @MainActor (SavePanelChoice?) -> Void
  ) -> SavePanelSession? {
    guard let window, window.isVisible else { return nil }

    let (panel, delegate) = makePanel(for: request)
    let state = SheetState()

    panel.beginSheetModal(for: window) { response in
      MainActor.assumeIsolated {
        state.answered = true
        withExtendedLifetime(delegate) {}

        completion(choice(of: panel, response: response))
      }
    }

    // The sheet is attached once `beginSheetModal` returns, before its animation ends, so a
    // dismissal right after the panel shows still ends it.
    return SavePanelSession { [weak window, weak panel] in
      guard !state.answered, let window, let panel else { return }

      window.endSheet(panel, returnCode: .cancel)
    }
  }

  @MainActor
  private final class ShownPanel {
    var session: SavePanelSession?
  }

  @MainActor
  private final class SheetState {
    var answered = false
  }

  @MainActor
  private static func makePanel(for request: SavePanelRequest) -> (NSSavePanel, Delegate) {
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

    return (panel, delegate)
  }

  @MainActor
  private static func choice(of panel: NSSavePanel, response: NSApplication.ModalResponse)
    -> SavePanelChoice?
  {
    guard response == .OK else { return nil }

    return panel.url.map { SavePanelChoice(url: $0, contentType: panel.currentContentType) }
  }

  /// The panel holds its delegate weakly, so whoever shows the panel keeps this alive until the
  /// panel ends.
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
