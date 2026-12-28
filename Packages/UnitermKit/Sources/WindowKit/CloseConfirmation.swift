import AppKit
import AppletKit

/// A question the window asks before it ends something that undo cannot bring back.
public struct CloseConfirmation: Sendable, Equatable {
  public var title: String
  public var detail: String

  /// What is running and would end, by tab title or by command in program mode.
  public var labels: [String]

  public var confirmTitle: String
  public var cancelTitle: String

  /// How many more items exist past `labels`, which the caller never built. The dialog counts them
  /// in its "and N more" line, so a question about 10,000 tabs holds only the few it lists.
  public var unlisted: Int

  public init(
    title: String, detail: String, labels: [String] = [], confirmTitle: String, cancelTitle: String,
    unlisted: Int = 0
  ) {
    self.title = title
    self.detail = detail
    self.labels = labels
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
    self.unlisted = unlisted
  }
}

/// Shows a confirmation and returns the user's answer. Tests replace it.
public typealias CloseConfirmer =
  @MainActor (_ request: CloseConfirmation, _ window: NSWindow?) async -> Bool

/// How the sheet of a wait for saves ended.
public enum SaveWaitResponse: Sendable, Equatable {
  case stop
  case cancel

  /// The lifetime took the sheet down, with no choice from the user.
  case ended
}

/// Shows the wait for saves under way, and says how its sheet ended. Tests replace it.
public typealias SaveWaitConfirmer =
  @MainActor (_ request: CloseConfirmation, _ window: NSWindow?, _ lifetime: LinkLifetime) async ->
  SaveWaitResponse

public enum CloseDialog {
  /// The most labels the dialog lists before it counts the rest.
  static let visibleLabels = 8

  /// The lines a dialog lists for the labels. A label is untrusted text from a program's title, so
  /// control characters are already gone and the length is capped.
  static func listing(of labels: [String], unlisted: Int = 0) -> String {
    let shown = labels.prefix(visibleLabels).map { "\u{2022} \($0)" }
    var lines = Array(shown)
    let more = max(0, labels.count - visibleLabels) + max(0, unlisted)

    if more > 0 {
      lines.append("and \(more) more")
    }

    return lines.joined(separator: "\n")
  }

  /// Asks in a sheet on the window, or in a modal alert when the window is not on screen. Cancel is
  /// the default button, so a stray Return keeps what is running.
  @MainActor
  public static let present: CloseConfirmer = { request, window in
    await ask(request, window, lifetime: nil)
  }

  /// Asks as `present` does, and ends the question as a cancel when the lifetime ends. A lifetime
  /// that already ended asks nothing.
  @MainActor
  public static let presentEnding: HandoffConfirmer = { request, window, lifetime in
    await ask(request, window, lifetime: lifetime)
  }

  /// Shows the wait for saves under way. It is always a sheet, since a modal alert would hold the
  /// main thread while the save needs it. A window that is not on screen is brought forward first.
  ///
  /// The sheet can end by the user's button or by its lifetime before the caller resumes, so the
  /// two answer with different codes, and a click is never read as the lifetime's end.
  @MainActor
  public static let presentSaveWait: SaveWaitConfirmer = { request, window, lifetime in
    if lifetime.hasEnded { return .ended }

    guard let window else { return .cancel }

    if !window.isVisible || window.isMiniaturized {
      WindowSet.bringForward(window)
      NSApp.activate()
    }

    let alert = alert(for: request, identifier: "save-wait")
    let handler = lifetime.onEnd { [weak window] in
      window?.endSheet(alert.window, returnCode: .abort)
    }

    let response = await alert.beginSheetModal(for: window)

    lifetime.removeHandler(handler)

    switch response {
    case .alertSecondButtonReturn: return .stop
    case .abort: return .ended
    default: return .cancel
    }
  }

  /// The alert a question shows. Cancel comes first, and takes Return and Escape.
  @MainActor
  private static func alert(for request: CloseConfirmation, identifier: String) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = request.title
    alert.informativeText = [
      request.detail, listing(of: request.labels, unlisted: request.unlisted),
    ]
    .filter { !$0.isEmpty }
    .joined(separator: "\n\n")
    alert.addButton(withTitle: request.cancelTitle)
    alert.addButton(withTitle: request.confirmTitle)
    alert.buttons[0].keyEquivalent = "\r"
    alert.buttons[1].keyEquivalent = ""
    alert.window.setAccessibilityIdentifier(identifier)

    // A button has one key, and Return is Cancel's, so a view of its own answers Escape for it.
    alert.layout()
    alert.window.contentView?.addSubview(EscapePresses(alert.buttons[0]))

    return alert
  }

  @MainActor
  private static func ask(
    _ request: CloseConfirmation, _ window: NSWindow?, lifetime: LinkLifetime?
  ) async -> Bool {
    if lifetime?.hasEnded == true { return false }

    let alert = alert(for: request, identifier: "close-confirmation")

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      let handler = lifetime?.onEnd { [weak window] in
        window?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
      }

      response = await alert.beginSheetModal(for: window)
      lifetime?.removeHandler(handler)
    } else {
      let handler = lifetime?.onEnd { NSApp.abortModal() }

      response = alert.runModal()
      lifetime?.removeHandler(handler)
    }

    return response == .alertSecondButtonReturn
  }
}

/// An unseen view that presses a button when Escape reaches its window.
private final class EscapePresses: NSView {
  private static let escapeKeyCode: UInt16 = 53

  private let button: NSButton

  init(_ button: NSButton) {
    self.button = button

    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])

    guard event.type == .keyDown, event.keyCode == Self.escapeKeyCode, isPlain else {
      return super.performKeyEquivalent(with: event)
    }

    button.performClick(nil)

    return true
  }
}

/// The answer to a question about unsaved work.
public enum UnsavedAnswer: Sendable, Equatable {
  case save
  case discard
  case cancel
}

/// A question the window asks before a close would lose unsaved work.
public struct UnsavedQuestion: Sendable, Equatable {
  public var title: String
  public var detail: String

  /// What would be lost, such as each file with unsaved edits.
  public var labels: [String]

  /// The button that closes without saving, such as "Don't Save".
  public var discardTitle: String

  public init(
    title: String, detail: String, labels: [String], discardTitle: String = "Don\u{2019}t Save"
  ) {
    self.title = title
    self.detail = detail
    self.labels = labels
    self.discardTitle = discardTitle
  }
}

extension UnsavedQuestion {
  /// What a question adds once a stopped save's edits have nowhere to be kept. Empty when the user
  /// stopped none.
  static func lostEdits(of stopped: [String]) -> String {
    switch stopped.count {
    case 0: return ""
    case 1: return " The edits to \u{201C}\(stopped[0])\u{201D}, whose save you stopped, are lost."
    default:
      return " The edits to the \(stopped.count) files whose saves you stopped are lost."
    }
  }
}

/// Asks about unsaved work and returns the user's answer. Tests replace it.
public typealias UnsavedConfirmer =
  @MainActor (_ question: UnsavedQuestion, _ window: NSWindow?) async -> UnsavedAnswer

/// Asks about unsaved work, and ends as a cancel when the lifetime does. Tests replace it.
public typealias UnsavedHandoffConfirmer =
  @MainActor (_ question: UnsavedQuestion, _ window: NSWindow?, _ lifetime: LinkLifetime) async ->
  UnsavedAnswer

public enum UnsavedDialog {
  /// Asks in a sheet on the window, or in a modal alert when the window is not on screen. Save is
  /// the default button, as in every Mac document app, and Escape cancels.
  @MainActor
  public static let present: UnsavedConfirmer = { question, window in
    await ask(question, window, lifetime: nil)
  }

  /// Asks as `present` does, and takes the question down as a cancel when the lifetime ends. A
  /// lifetime that already ended asks nothing.
  @MainActor
  public static let presentEnding: UnsavedHandoffConfirmer = { question, window, lifetime in
    await ask(question, window, lifetime: lifetime)
  }

  @MainActor
  private static func ask(
    _ question: UnsavedQuestion, _ window: NSWindow?, lifetime: LinkLifetime?
  ) async -> UnsavedAnswer {
    if lifetime?.hasEnded == true { return .cancel }

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = question.title
    alert.informativeText = [question.detail, CloseDialog.listing(of: question.labels)]
      .filter { !$0.isEmpty }
      .joined(separator: "\n\n")
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: question.discardTitle)
    alert.buttons[1].keyEquivalent = "\u{1B}"
    alert.buttons[2].keyEquivalent = "d"
    alert.buttons[2].keyEquivalentModifierMask = .command
    alert.window.setAccessibilityIdentifier("unsaved-confirmation")

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      let handler = lifetime?.onEnd { [weak window] in
        window?.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
      }

      response = await alert.beginSheetModal(for: window)
      lifetime?.removeHandler(handler)
    } else {
      let handler = lifetime?.onEnd { NSApp.abortModal() }

      response = alert.runModal()
      lifetime?.removeHandler(handler)
    }

    switch response {
    case .alertFirstButtonReturn: return .save
    case .alertThirdButtonReturn: return .discard
    default: return .cancel
    }
  }
}
