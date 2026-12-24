import AppKit
import AppletKit
import StatusKit
import Theme

/// The explorer's pane: the listing over a status line. The waiting view stands in for both until
/// the folder answers, and a message when it cannot be found or read.
///
/// Its accessibility value is the folder's path, so VoiceOver can say which folder the pane holds.
@MainActor
final class FileExplorerView: NSView {
  static let waitingLabels = DirectoryWaitingView.Labels(
    buttonTitle: "Go to Home Folder", viewIdentifier: "file-explorer-waiting-view",
    folderIdentifier: "file-explorer-waiting-folder",
    buttonIdentifier: "file-explorer-waiting-home-button")

  private static let statusHeight: CGFloat = 22

  let waitingView = DirectoryWaitingView(labels: FileExplorerView.waitingLabels)
  let message = NSTextField(wrappingLabelWithString: "")
  let listing: FolderTableView
  let status = NSTextField(labelWithString: "")

  override var isFlipped: Bool { true }

  override var acceptsFirstResponder: Bool { true }

  /// Runs each time the user or the applet puts the keyboard here, in the table or in the pane.
  var onTakeKeyboard: (() -> Void)?

  /// True while the pane moves the keyboard it holds from one of its views to another.
  private var isMovingKeyboard = false

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }

    tookKeyboard()

    return true
  }

  private func tookKeyboard() {
    if !isMovingKeyboard { onTakeKeyboard?() }
  }

  init(times: ExplorerTimes, subscribe: TimeChangeObserver.Subscribe) {
    listing = FolderTableView(times: times, subscribe: subscribe)

    super.init(frame: .zero)

    wantsLayer = true

    listing.isHidden = true
    listing.tableView.onTakeKeyboard = { [weak self] in self?.tookKeyboard() }
    listing.translatesAutoresizingMaskIntoConstraints = false
    addSubview(listing)

    status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    status.lineBreakMode = .byTruncatingMiddle
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    status.isHidden = true
    status.translatesAutoresizingMaskIntoConstraints = false
    status.setAccessibilityIdentifier("file-explorer-status")
    addSubview(status)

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

    // The margins and the status line's height yield when the view is smaller than them, as it is
    // before its first layout.
    let yielding = [
      message.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      message.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      listing.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.statusHeight),
    ]

    for constraint in yielding { constraint.priority = .init(999) }

    NSLayoutConstraint.activate(
      yielding + [
        message.centerYAnchor.constraint(equalTo: centerYAnchor),
        listing.topAnchor.constraint(equalTo: topAnchor),
        listing.leadingAnchor.constraint(equalTo: leadingAnchor),
        listing.trailingAnchor.constraint(equalTo: trailingAnchor),
        status.centerYAnchor.constraint(
          equalTo: bottomAnchor, constant: -Self.statusHeight / 2),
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

  /// Draws the tab. The keyboard follows what shows, since AppKit leaves a hidden first responder
  /// in place.
  func show(_ tab: ExplorerTab) {
    let held = holdsKeyboard
    let folder = tab.folder
    let path = StatusText.bounded(
      folder.path, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    let failure: String? =
      switch (folder.state, tab.listing?.state) {
      case (.missing, _): "\u{201C}\(path)\u{201D} cannot be found."
      case (.shown, .failed(let code)):
        "\u{201C}\(path)\u{201D} could not be read: \(String(cString: strerror(code)))."
      default: nil
      }

    let waiting = tab.isWaiting
    let listed = folder.state == .shown && !waiting && failure == nil ? tab.listing : nil

    waitingView.folder = folder.path
    waitingView.isHidden = !waiting

    message.stringValue = failure ?? ""
    message.isHidden = failure == nil

    listing.show(listed?.entries ?? [])
    listing.isHidden = listed == nil

    let line = Self.statusLine(listed, in: folder.title, isReadingAgain: tab.isReadingAgain)

    status.stringValue = line ?? ""
    status.isHidden = line == nil

    setAccessibilityValue(path)

    if held, window?.firstResponder !== keyboardTarget {
      isMovingKeyboard = true
      takeKeyboard()
      isMovingKeyboard = false
    }
  }

  /// What the status line reads, or nil when it has nothing to say. A folder read again after a
  /// failure has no rows to count.
  private static func statusLine(
    _ listed: FolderSnapshot?, in folder: String, isReadingAgain: Bool
  ) -> String? {
    let name = StatusText.bounded(folder, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    guard let listed else { return isReadingAgain ? "Reading \(name) again" : nil }

    let line = count(listed, in: name)

    return isReadingAgain ? "\(line), reading again" : line
  }

  private static func count(_ snapshot: FolderSnapshot, in name: String) -> String {
    let noun = snapshot.entries.count == 1 ? "item" : "items"
    let line = "\(snapshot.entries.count.formatted()) \(noun) in \(name)"

    return snapshot.state == .reading ? "\(line) so far" : line
  }

  private var holdsKeyboard: Bool {
    let responder = window?.firstResponder

    return responder === self || responder === waitingView || responder === listing.tableView
  }

  private var keyboardTarget: NSView {
    if !waitingView.isHidden { return waitingView }

    return listing.isHidden ? self : listing.tableView
  }

  /// Takes the keyboard. The waiting view holds it while it shows, and the table while it does.
  func takeKeyboard() {
    window?.makeFirstResponder(keyboardTarget)
  }

  func apply(_ palette: ThemePalette) {
    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    layer?.backgroundColor = palette[.base].cgColor
    message.textColor = palette[.subtext1].nsColor
    status.textColor = palette[.subtext1].nsColor
    waitingView.apply(palette)
    listing.apply(palette)
  }
}
