import AppKit
import AppletKit
import Foundation

/// The Pane Inspector's Copy controls: the full raw value of a field onto a pasteboard.
///
/// The value may be large, such as a browser's undo part, so the text is made off the main thread.
/// Only the last Copy pressed writes. A Copy whose text is made after a later press, or after
/// anything else changed the pasteboard, writes nothing. A copy never overwrites what the user
/// copied after pressing it.
@MainActor
final class InspectorCopier {
  /// Makes the text to copy. It runs off the main actor. Nil means the value could not be encoded.
  typealias Render = @Sendable (InspectorField.Value) async -> String?

  /// The default render. It runs the encode on a background task.
  static let render: Render = { value in
    await Task.detached(priority: .userInitiated) { text(of: value) }.value
  }

  private let pasteboard: NSPasteboard
  private let render: Render
  private var latest = 0

  /// Presses that wrote, and presses that found themselves superseded or stale. Tests read them.
  private(set) var written = 0
  private(set) var dropped = 0

  init(pasteboard: NSPasteboard, render: @escaping Render = InspectorCopier.render) {
    self.pasteboard = pasteboard
    self.render = render
  }

  /// Copies a value. The pasteboard's change count is read at the press, and the write happens only
  /// if it still reads the same when the text is ready.
  @discardableResult
  func copy(_ value: InspectorField.Value) -> Task<Void, Never> {
    latest += 1

    let press = latest
    let changes = pasteboard.changeCount
    let render = render

    return Task { @MainActor [weak self] in
      let text = await render(value)

      guard let self else { return }

      guard press == latest, pasteboard.changeCount == changes, let text else {
        dropped += 1
        return
      }

      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
      written += 1
    }
  }

  /// The full raw value as text. A JSON value copies pretty-printed. Verbatim bytes copy as their
  /// UTF-8 text, or as the hex the panel shows when they are not UTF-8. Nothing is capped.
  nonisolated static func text(of value: InspectorField.Value) -> String? {
    switch value {
    case .text(let text), .note(let text): return text
    case .json(let json): return InspectorText.copyText(of: json)
    case .bytes(let data): return InspectorText.copyText(of: data)

    case .undo(let state):
      guard let json = try? state.json() else { return nil }

      return InspectorText.copyText(of: json)
    }
  }
}
