import AppKit

/// The panel that asks whether to replace a page that does not leave fullscreen. It floats over
/// WebKit's fullscreen window and over uniterm's own full-screen windows, and it never brings the
/// app forward, so it cannot appear over an app the user moved to.
///
/// It takes the keyboard only when the question says to, which is when WebKit's window still covers
/// the screen. Esc is Keep Waiting. Neither button answers Return, since the panel can appear while
/// the user types. Tab and Shift-Tab move between the buttons and Space presses one, whether or not
/// the system's full keyboard access is on.
@MainActor
final class FullscreenPanel: NSObject, FullscreenPanelHandle {
  static let identifier = "fullscreen-panel"
  static let replaceIdentifier = "fullscreen-panel-replace"
  static let keepIdentifier = "fullscreen-panel-keep"
  static let statusIdentifier = "fullscreen-panel-status"

  private let window: Window
  private let keepButton: NSButton
  private let replaceButton: NSButton
  private let statusLabel: NSTextField
  private let answer: @MainActor (FullscreenAnswer) -> Void

  init(question: FullscreenQuestion, answer: @escaping @MainActor (FullscreenAnswer) -> Void) {
    self.answer = answer

    let window = Window(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
      styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)

    self.window = window
    keepButton = NSButton(title: question.keepTitle, target: nil, action: nil)
    replaceButton = NSButton(title: question.replaceTitle, target: nil, action: nil)
    statusLabel = NSTextField(wrappingLabelWithString: "")

    super.init()

    build(question)
    show(takingKeyboard: question.takesKeyboard)
  }

  private func build(_ question: FullscreenQuestion) {
    window.title = "Page Not Answering"
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.becomesKeyOnlyIfNeeded = !question.takesKeyboard
    window.setAccessibilityIdentifier(Self.identifier)
    window.setAccessibilityLabel(question.title)
    window.setAccessibilitySubrole(.dialog)
    window.buttons = [keepButton, replaceButton]
    window.onEscape = { [weak self] in self?.answer(.keepWaiting) }

    let title = NSTextField(wrappingLabelWithString: question.title)
    title.font = NSFont.preferredFont(forTextStyle: .headline)
    title.setAccessibilityIdentifier("fullscreen-panel-title")

    let detail = NSTextField(wrappingLabelWithString: question.detail)
    detail.font = NSFont.preferredFont(forTextStyle: .body)
    detail.textColor = .secondaryLabelColor
    detail.setAccessibilityIdentifier("fullscreen-panel-detail")

    statusLabel.font = NSFont.preferredFont(forTextStyle: .body)
    statusLabel.isHidden = true
    statusLabel.setAccessibilityIdentifier(Self.statusIdentifier)

    for button in [keepButton, replaceButton] {
      button.bezelStyle = .rounded
      button.target = self
      button.refusesFirstResponder = false
    }

    keepButton.action = #selector(keepWaiting)
    keepButton.setAccessibilityIdentifier(Self.keepIdentifier)
    replaceButton.action = #selector(replacePage)
    replaceButton.hasDestructiveAction = true
    replaceButton.setAccessibilityIdentifier(Self.replaceIdentifier)

    let buttons = NSStackView(views: [keepButton, replaceButton])
    buttons.orientation = .horizontal
    buttons.spacing = 12

    let stack = NSStackView(views: [title, detail, statusLabel, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
    stack.translatesAutoresizingMaskIntoConstraints = false

    let content = NSView()

    content.addSubview(stack)
    window.contentView = content

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      stack.topAnchor.constraint(equalTo: content.topAnchor),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      content.widthAnchor.constraint(equalToConstant: 420),
    ])

    for label in [title, detail, statusLabel] {
      label.preferredMaxLayoutWidth = 380
    }

    window.initialFirstResponder = keepButton
    window.layoutIfNeeded()
    window.center()
  }

  private func show(takingKeyboard: Bool) {
    if takingKeyboard {
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(keepButton)
    } else {
      window.orderFrontRegardless()
    }

    NSAccessibility.post(
      element: window, notification: .created)
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [
        .announcement: window.accessibilityLabel() ?? "A page is not answering",
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  @objc private func keepWaiting() { answer(.keepWaiting) }
  @objc private func replacePage() { answer(.replace) }

  func setStatus(_ text: String?) {
    statusLabel.stringValue = text ?? ""
    statusLabel.isHidden = text == nil

    if let text {
      NSAccessibility.post(
        element: NSApp as Any, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
  }

  func dismiss() {
    window.orderOut(nil)
    window.contentView = nil
  }

  private final class Window: NSPanel {
    var buttons: [NSButton] = []
    var onEscape: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
      onEscape?()
    }

    override func keyDown(with event: NSEvent) {
      guard event.keyCode == 48, !buttons.isEmpty else {
        super.keyDown(with: event)
        return
      }

      let current = buttons.firstIndex { $0 === firstResponder } ?? -1
      let step = event.modifierFlags.contains(.shift) ? -1 : 1
      let next = (current + step + buttons.count) % buttons.count

      makeFirstResponder(buttons[next])
    }
  }
}
