import AppKit
import TerminalSurface
import Theme

/// The least a terminal applet needs from an engine. It records the sessions it made, so a test
/// can play the shell's reports into them.
@MainActor
final class CatalogFakeEngine: TerminalEngine {
  var sessions: [CatalogFakeSession] = []
  var anySessionRunningSomething: Bool { false }

  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    let session = CatalogFakeSession(clipboardPolicy: clipboardPolicy)
    sessions.append(session)
    return session
  }

  func apply(palette: ThemePalette) throws {}
}

@MainActor
final class CatalogFakeSession: TerminalSession {
  let view = NSView()
  var onEvent: (@MainActor (TerminalEvent) -> Void)?
  var title = ""
  var workingDirectory: String?
  var gridSize = TerminalGridSize(columns: 80, rows: 24)
  var isRunningSomething = false
  var hasExited = false
  var acceptsInput = true
  var clipboardPolicy: TerminalClipboardPolicy

  init(clipboardPolicy: TerminalClipboardPolicy) { self.clipboardPolicy = clipboardPolicy }

  func send(text: String) {}
  func perform(_ action: TerminalAction) {}
  func resize(to size: CGSize) {}
  func setFocused(_ focused: Bool) {}
  func setVisible(_ visible: Bool) {}
  func setClipboardPolicy(_ policy: TerminalClipboardPolicy) { clipboardPolicy = policy }
  func scrollbackText() -> String? { nil }
  func close() {}
}
