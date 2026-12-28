import AppKit
import SourceAccess
import StatusKit
import Theme

/// What a pane shows while its directory is being checked. The check can wait on a network mount
/// for as long as the mount takes, so the pane says what it waits for and offers a way out. A check
/// that could not be done shows here too, with its reason.
///
/// The view takes the keyboard and drops every key. Keys typed for a share, such as `rm -r build`,
/// must never run in the home folder. Only the button goes to home, and a key never presses it. The
/// button refuses first responder and has no key equivalent, so Space and Return reach the view and
/// are dropped.
@MainActor
public final class DirectoryWaitingView: NSView {
  /// The words one applet shows, and the accessibility identifiers it is found by.
  public struct Labels: Sendable, Equatable {
    public var heading: String
    public var buttonTitle: String
    public var viewIdentifier: String
    public var folderIdentifier: String
    public var buttonIdentifier: String

    public init(
      heading: String = "Waiting for this folder", buttonTitle: String, viewIdentifier: String,
      folderIdentifier: String, buttonIdentifier: String
    ) {
      self.heading = heading
      self.buttonTitle = buttonTitle
      self.viewIdentifier = viewIdentifier
      self.folderIdentifier = folderIdentifier
      self.buttonIdentifier = buttonIdentifier
    }
  }

  /// The longest folder text the label shows. A terminal's path comes from OSC 7, which any program
  /// can set.
  package static let maximumFolderBytes = 200

  /// What the view's heading says of a folder that could not be checked.
  public static let failedHeading = "This folder could not be checked"

  /// What the heading says of a folder that was checked again and is not there.
  public static let goneHeading = "This folder is gone"

  /// What the heading says of a folder that failed a check and passed a later one.
  public static let answeringHeading = "This folder answers again"

  private let waitingHeading: String
  private let heading = NSTextField(labelWithString: "")
  private let folderLabel = NSTextField(labelWithString: "")
  private let failureLabel = NSTextField(wrappingLabelWithString: "")
  private let button = NSButton()
  private let stack = NSStackView()
  private var palette: ThemePalette = .latte

  public var onStartInHome: (() -> Void)?

  /// Adds a way out above the button that goes home. It follows that button's rule, so no key
  /// presses it. The caller keeps the button to enable and disable it.
  public func addAction(
    title: String, identifier: String, action: @escaping () -> Void
  ) -> NSButton {
    let added = PaneActionButton(title: title, identifier: identifier, action: action)

    stack.insertArrangedSubview(added, at: stack.arrangedSubviews.firstIndex(of: button) ?? 0)

    return added
  }

  /// The folder the pane waits on, bounded and cleaned as the status bar cleans program-chosen text.
  public var folder = "" {
    didSet {
      folderLabel.stringValue = StatusText.bounded(folder, maximumBytes: Self.maximumFolderBytes)

      if folder != oldValue { nameDrive() }
    }
  }

  /// The quoted name of the drive that a check of the folder waits on, or nil where none is known.
  package var driveOf: @MainActor (String) -> String? = { DriveReads.shared.driveName(of: $0) }

  /// The wait between two looks for the drive's name. Tests replace it, so no test sleeps.
  package var pause: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

  /// Why the folder could not be checked, or nil while the view waits for an answer.
  public var failure: String? {
    didSet {
      if (failure == nil) != (oldValue == nil) { nameDrive() } else { showHeading() }

      failureLabel.stringValue = failure ?? ""
      failureLabel.isHidden = failure == nil
    }
  }

  /// True when the failure is that the folder is not there.
  public var isFolderGone = false {
    didSet { showHeading() }
  }

  /// Runs when the view takes the keyboard, by the applet's asking or by a click.
  public var onTakeKeyboard: (() -> Void)?

  /// Runs when the view gives the keyboard up.
  public var onGiveUpKeyboard: (() -> Void)?

  /// Runs when the user presses on a blank part of the view. Taking the keyboard does not tell a
  /// press apart from AppKit's own choice of a first responder.
  public var onPress: (() -> Void)?

  public override func mouseDown(with event: NSEvent) {
    onPress?()
    super.mouseDown(with: event)
  }

  /// True when a later check found the folder and started nothing, so the failure says what the
  /// user can do now.
  public var isFolderAnswering = false {
    didSet { showHeading() }
  }

  private func showHeading() {
    let failed =
      isFolderGone
      ? Self.goneHeading : isFolderAnswering ? Self.answeringHeading : Self.failedHeading
    let waiting = waitingHeading + (drive.map { " on \($0)" } ?? "")
    heading.stringValue = failure == nil ? waiting : failed
  }

  private var drive: String?
  private var naming: Task<Void, Never>?

  /// Names the drive of the folder the view waits on. A check reaches a drive behind a link only
  /// after it has read the link, so a folder with no name yet is asked about again, a few times.
  private func nameDrive() {
    naming?.cancel()
    naming = nil
    drive = failure == nil && !folder.isEmpty ? driveOf(folder) : nil
    showHeading()

    guard failure == nil, !folder.isEmpty, drive == nil else { return }

    let pause = pause

    naming = Task { [weak self] in
      for wait in Self.namingWaits {
        do { try await pause(wait) } catch { return }

        guard !Task.isCancelled, let self else { return }

        if let found = driveOf(folder) {
          drive = found
          showHeading()
          return
        }
      }
    }
  }

  private static let namingWaits: [Duration] = [
    .milliseconds(500), .seconds(1), .seconds(2), .seconds(4),
  ]

  /// The text the label shows, so a test can read what the user reads.
  package var shownFolder: String { folderLabel.stringValue }

  package var shownHeading: String { heading.stringValue }

  public override var isFlipped: Bool { true }

  public override var acceptsFirstResponder: Bool { true }

  public override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }

    onTakeKeyboard?()

    return true
  }

  public override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }

    onGiveUpKeyboard?()

    return true
  }

  /// A view that comes into sight asks after the drive again, since its check may have reached one
  /// meanwhile.
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window != nil { nameDrive() }
  }

  public override func viewDidUnhide() {
    super.viewDidUnhide()
    nameDrive()
  }

  /// The view takes the keyboard only when the applet asks for it or the user clicks it. It stays out
  /// of the window's key loop, so AppKit never picks it as the first responder of a window that
  /// opens. A pane that has not asked for the keyboard then keeps what it had.
  public override var canBecomeKeyView: Bool { false }

  public init(labels: Labels) {
    waitingHeading = labels.heading
    super.init(frame: .zero)

    wantsLayer = true

    heading.stringValue = labels.heading

    heading.font = .systemFont(ofSize: 12)
    heading.alignment = .center

    folderLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    folderLabel.alignment = .center
    folderLabel.lineBreakMode = .byTruncatingMiddle
    folderLabel.maximumNumberOfLines = 3
    folderLabel.setAccessibilityIdentifier(labels.folderIdentifier)

    failureLabel.font = .systemFont(ofSize: 12)
    failureLabel.alignment = .center
    failureLabel.isSelectable = false
    failureLabel.isHidden = true
    failureLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    failureLabel.setAccessibilityIdentifier("\(labels.folderIdentifier)-reason")

    button.title = labels.buttonTitle
    button.bezelStyle = .rounded
    button.refusesFirstResponder = true
    button.target = self
    button.action = #selector(startPressed(_:))
    button.setAccessibilityIdentifier(labels.buttonIdentifier)

    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(heading)
    stack.addArrangedSubview(folderLabel)
    stack.addArrangedSubview(failureLabel)
    stack.addArrangedSubview(button)
    addSubview(stack)

    // The margins yield when the view is narrower than them. It is zero wide until its pane's first
    // layout, and a required margin would conflict with that and log on every launch.
    let leading = stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16)
    let trailing = stack.trailingAnchor.constraint(
      lessThanOrEqualTo: trailingAnchor, constant: -16)
    leading.priority = .init(999)
    trailing.priority = .init(999)

    // A host that scrolls the view grows it by these to the stack's height. One that sizes it by its
    // frame keeps that size, and they yield.
    let top = stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8)
    let bottom = stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
    top.priority = .init(999)
    bottom.priority = .init(999)

    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      leading,
      trailing,
      top,
      bottom,
      failureLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier(labels.viewIdentifier)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette
    layer?.backgroundColor = palette[.base].cgColor
    heading.textColor = palette[.subtext1].nsColor
    folderLabel.textColor = palette[.text].nsColor
    failureLabel.textColor = palette[.text].nsColor
  }

  /// Drops the key. It reaches no shell, and it does not press the button.
  public override func keyDown(with event: NSEvent) {}

  /// Presses the button as the user would.
  public func pressStartInHome() {
    onStartInHome?()
  }

  /// The button, so a test can check that it never takes the keyboard.
  package var startButton: NSButton { button }

  @objc private func startPressed(_ sender: Any?) {
    pressStartInHome()
  }
}
