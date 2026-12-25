import AppKit
import AppletKit
import StatusKit
import Theme

/// The explorer's pane. It shows no listing yet: the waiting view while the folder is checked, a
/// message when a restored folder cannot be found, and otherwise nothing.
///
/// Its accessibility value is the folder's path, so VoiceOver can say which folder the pane holds.
@MainActor
final class FileExplorerView: NSView {
  static let waitingLabels = DirectoryWaitingView.Labels(
    buttonTitle: "Go to Home Folder", viewIdentifier: "file-explorer-waiting-view",
    folderIdentifier: "file-explorer-waiting-folder",
    buttonIdentifier: "file-explorer-waiting-home-button")

  let waitingView = DirectoryWaitingView(labels: FileExplorerView.waitingLabels)
  let message = NSTextField(wrappingLabelWithString: "")

  override var isFlipped: Bool { true }

  override var acceptsFirstResponder: Bool { true }

  /// Runs each time the view takes the keyboard. A click puts it here without a call to the
  /// applet's `focus()`, since AppKit moves the keyboard before the pane's frame sees the press.
  var onTakeKeyboard: (() -> Void)?

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }

    onTakeKeyboard?()

    return true
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true

    waitingView.autoresizingMask = [.width, .height]
    waitingView.frame = bounds
    waitingView.isHidden = true
    addSubview(waitingView)

    message.font = .preferredFont(forTextStyle: .callout)
    message.alignment = .center
    message.isHidden = true
    message.translatesAutoresizingMaskIntoConstraints = false
    message.setAccessibilityIdentifier("file-explorer-message")
    addSubview(message)

    // The margins yield when the view is narrower than them, as it is before its first layout.
    let leading = message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
    let trailing = message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
    leading.priority = .init(999)
    trailing.priority = .init(999)

    NSLayoutConstraint.activate([
      message.centerYAnchor.constraint(equalTo: centerYAnchor), leading, trailing,
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("File Explorer")
    setAccessibilityIdentifier("file-explorer-view")
    apply(.latte)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Draws the folder's state. The keyboard follows the waiting view in and out, since AppKit
  /// leaves a hidden first responder in place.
  func show(_ folder: FileExplorerFolder) {
    let checking = folder.state == .checking
    let responder = window?.firstResponder
    let movesKeyboard = responder === (checking ? self : waitingView)

    waitingView.folder = folder.path
    waitingView.isHidden = !checking

    let path = StatusText.bounded(
      folder.path, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    message.stringValue = folder.state == .missing ? "\u{201C}\(path)\u{201D} cannot be found." : ""
    message.isHidden = folder.state != .missing
    setAccessibilityValue(path)

    if movesKeyboard { takeKeyboard() }
  }

  /// Takes the keyboard. The waiting view holds it while it shows.
  func takeKeyboard() {
    window?.makeFirstResponder(waitingView.isHidden ? self : waitingView)
  }

  func apply(_ palette: ThemePalette) {
    layer?.backgroundColor = palette[.base].cgColor
    message.textColor = palette[.subtext1].nsColor
    waitingView.apply(palette)
  }
}
