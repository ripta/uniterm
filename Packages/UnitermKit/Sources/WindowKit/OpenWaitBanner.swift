import AppKit
import Theme

/// A window's banner above its panes, for files that take long to open, files that could not be
/// checked, and files ready to be asked about. It never takes the keyboard focus by itself, and its
/// buttons take it like any other button.
///
/// The window gives it space of its own, so it hides no prompt, tab bar, or pane's banner.
@MainActor
final class OpenWaitBanner: NSView {
  private final class Row: NSStackView {
    let icon = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
  }

  private let waitingRow = Row()
  private let uncheckedRow = Row()
  private let readyRow = Row()
  private let chooseButton = NSButton(title: "", target: nil, action: nil)
  private let readyDismissButton = NSButton(title: "", target: nil, action: nil)
  private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
  private let retryButton = NSButton(title: "Try Again", target: nil, action: nil)
  private let dismissButton = NSButton(title: "", target: nil, action: nil)
  private let rows = NSStackView()
  private weak var waits: OpenWaits?
  private var shownWaiting = 0
  private var shownUnchecked = 0
  private var shownReady = 0

  /// Asks VoiceOver to read the banner as it appears. A test reads what would be said.
  var postAnnouncement: (Any, String) -> Void = { element, text in
    NSAccessibility.post(
      element: element, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  init() {
    super.init(frame: .zero)

    wantsLayer = true
    isHidden = true

    cancelButton.target = self
    cancelButton.action = #selector(cancel)
    cancelButton.setAccessibilityIdentifier("open-wait-cancel")
    retryButton.target = self
    retryButton.action = #selector(retry)
    retryButton.setAccessibilityIdentifier("open-wait-retry")
    dress(dismissButton, action: #selector(dismiss), identifier: "open-wait-dismiss")
    dress(
      readyDismissButton, action: #selector(dismissReady), identifier: "open-wait-ready-dismiss")
    chooseButton.target = self
    chooseButton.action = #selector(choose)
    chooseButton.setAccessibilityIdentifier("open-wait-choose")

    fill(waitingRow, symbol: "hourglass", buttons: [cancelButton])
    fill(uncheckedRow, symbol: "exclamationmark.triangle", buttons: [retryButton, dismissButton])
    fill(readyRow, symbol: "doc", buttons: [chooseButton, readyDismissButton])

    rows.orientation = .vertical
    rows.alignment = .leading
    rows.spacing = 6
    rows.addArrangedSubview(waitingRow)
    rows.addArrangedSubview(uncheckedRow)
    rows.addArrangedSubview(readyRow)
    rows.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rows)

    NSLayoutConstraint.activate([
      rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      rows.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      waitingRow.widthAnchor.constraint(equalTo: rows.widthAnchor),
      uncheckedRow.widthAnchor.constraint(equalTo: rows.widthAnchor),
      readyRow.widthAnchor.constraint(equalTo: rows.widthAnchor),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("open-wait-banner")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private func dress(_ button: NSButton, action: Selector, identifier: String) {
    button.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
    button.isBordered = false
    button.toolTip = "Dismiss"
    button.target = self
    button.action = action
    button.setAccessibilityIdentifier(identifier)
  }

  private func fill(_ row: Row, symbol: String, buttons: [NSButton]) {
    row.orientation = .horizontal
    row.alignment = .centerY
    row.distribution = .fill
    row.spacing = 8
    row.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    row.icon.setAccessibilityElement(false)
    row.icon.setContentHuggingPriority(.required, for: .horizontal)
    row.label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    row.label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    row.addArrangedSubview(row.icon)
    row.addArrangedSubview(row.label)

    for button in buttons {
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      row.addArrangedSubview(button)
    }
  }

  func apply(_ palette: ThemePalette) {
    layer?.backgroundColor = palette[.surface0].cgColor

    for row in [waitingRow, uncheckedRow, readyRow] {
      row.icon.contentTintColor = palette[.yellow].nsColor
      row.label.textColor = palette[.text].nsColor
    }

    dismissButton.contentTintColor = palette[.subtext1].nsColor
    readyDismissButton.contentTintColor = palette[.subtext1].nsColor
  }

  /// Brings the banner up to date. A file that joins is announced, and one that leaves is not.
  func show(_ waits: OpenWaits) {
    self.waits = waits

    let waiting = waits.waitingText
    let unchecked = waits.uncheckedText
    let ready = waits.readyText

    waitingRow.isHidden = waiting == nil
    waitingRow.label.stringValue = waiting ?? ""
    uncheckedRow.isHidden = unchecked == nil
    uncheckedRow.label.stringValue = unchecked ?? ""
    readyRow.isHidden = ready == nil
    readyRow.label.stringValue = ready ?? ""
    chooseButton.title = waits.readyButton ?? ""
    isHidden = waits.isEmpty
    setAccessibilityLabel(unchecked == nil ? "Opening files" : "File could not be checked")
    setAccessibilityValue([waiting, unchecked, ready].compactMap { $0 }.joined(separator: " "))

    let joined = [
      waits.waiting.count > shownWaiting ? waiting : nil,
      waits.unchecked.count > shownUnchecked ? unchecked : nil,
      waits.ready.count > shownReady ? ready : nil,
    ].compactMap { $0 }

    shownWaiting = waits.waiting.count
    shownUnchecked = waits.unchecked.count
    shownReady = waits.ready.count

    // The app is reachable from any Space, so VoiceOver hears it wherever the window sits.
    if !joined.isEmpty { postAnnouncement(NSApp as Any, joined.joined(separator: " ")) }
  }

  @objc private func cancel() {
    waits?.cancelAll()
  }

  @objc private func retry() {
    waits?.retryAll()
  }

  @objc private func dismiss() {
    waits?.dismissUnchecked()
  }

  @objc private func choose() {
    waits?.chooseFirst()
  }

  @objc private func dismissReady() {
    waits?.dismissReady()
  }
}
