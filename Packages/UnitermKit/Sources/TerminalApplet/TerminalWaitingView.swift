import AppKit
import StatusKit
import Theme

/// What a new terminal tab shows while its directory is being checked. The check can wait on a
/// network mount for as long as the mount takes, so the tab says what it waits for and offers a
/// way out.
///
/// The view takes the keyboard and drops every key. Keys typed for a share, such as `rm -r build`,
/// must never run in the home folder. Only the button starts the shell in home, and a key never
/// presses it. The button refuses first responder and has no key equivalent, so Space and Return
/// reach the view and are dropped.
@MainActor
final class TerminalWaitingView: NSView {
  /// The longest folder text the label shows. The path comes from OSC 7, which any program can set.
  static let maximumFolderBytes = 200

  private let heading = NSTextField(labelWithString: "Waiting for this folder")
  private let folderLabel = NSTextField(labelWithString: "")
  private let button = NSButton()
  private let stack = NSStackView()
  private var palette: ThemePalette = .latte

  var onStartInHome: (() -> Void)?

  /// The folder the tab waits on, bounded and cleaned as the status bar cleans program-chosen text.
  var folder = "" {
    didSet {
      folderLabel.stringValue = StatusText.bounded(folder, maximumBytes: Self.maximumFolderBytes)
    }
  }

  /// The text the label shows, so a test can read what the user reads.
  var shownFolder: String { folderLabel.stringValue }

  override var isFlipped: Bool { true }

  override var acceptsFirstResponder: Bool { true }

  /// The view takes the keyboard only when the applet asks for it or the user clicks it. It stays out
  /// of the window's key loop, so AppKit never picks it as the first responder of a window that
  /// opens. A pane that has not asked for the keyboard then keeps what it had.
  override var canBecomeKeyView: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true

    heading.font = .systemFont(ofSize: 12)
    heading.alignment = .center

    folderLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    folderLabel.alignment = .center
    folderLabel.lineBreakMode = .byTruncatingMiddle
    folderLabel.maximumNumberOfLines = 3
    folderLabel.setAccessibilityIdentifier("terminal-waiting-folder")

    button.title = "Start in Home Folder"
    button.bezelStyle = .rounded
    button.refusesFirstResponder = true
    button.target = self
    button.action = #selector(startPressed(_:))
    button.setAccessibilityIdentifier("terminal-waiting-home-button")

    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(heading)
    stack.addArrangedSubview(folderLabel)
    stack.addArrangedSubview(button)
    addSubview(stack)

    // The margins yield when the view is narrower than them. It is zero wide until its pane's first
    // layout, and a required margin would conflict with that and log on every launch.
    let leading = stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16)
    let trailing = stack.trailingAnchor.constraint(
      lessThanOrEqualTo: trailingAnchor, constant: -16)
    leading.priority = .init(999)
    trailing.priority = .init(999)

    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      leading,
      trailing,
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("terminal-waiting-view")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    layer?.backgroundColor = palette[.base].cgColor
    heading.textColor = palette[.subtext1].nsColor
    folderLabel.textColor = palette[.text].nsColor
  }

  /// Drops the key. It reaches no shell, and it does not press the button.
  override func keyDown(with event: NSEvent) {}

  /// Presses the button as the user would.
  func pressStartInHome() {
    onStartInHome?()
  }

  /// The button, so a test can check that it never takes the keyboard.
  var startButton: NSButton { button }

  @objc private func startPressed(_ sender: Any?) {
    pressStartInHome()
  }
}
