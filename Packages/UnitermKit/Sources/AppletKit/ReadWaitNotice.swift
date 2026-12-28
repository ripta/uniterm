import AppKit
import Theme

/// Says over a viewer's content that it waits on a drive, once the wait has lasted long enough to
/// wonder about. It takes no keyboard and no click.
///
/// Each wait is told to it as it starts, and ends through what that gave back. So the words stay
/// while any wait is open, such as a load that replaced one which is still on its way out.
@MainActor
public final class ReadWaitNotice: NSView {
  /// How long a wait lasts before it is said. A test replaces it.
  public var patience: @MainActor () async -> Void = {
    try? await Task.sleep(for: .milliseconds(500))
  }

  /// How the words reach VoiceOver. A test records them.
  public var announce: ((String) -> Void)?

  private let label = NSTextField(wrappingLabelWithString: "")
  private var palette = ThemePalette.latte

  private var drives: [Int: (name: String, isBehindOthers: Bool)] = [:]
  private var waits = 0
  private var patienceRuns: Task<Void, Never>?
  private var patienceIsOver = false
  private var said: String?

  public override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 1
    isHidden = true

    label.font = .systemFont(ofSize: 13)
    label.alignment = .center
    label.setAccessibilityIdentifier("viewer-read-wait")
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)

    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// The words on screen, or nil while nothing is said.
  public var text: String? { isHidden ? nil : label.stringValue }

  /// Starts a wait for a turn on `drive`, a name made to be read out, behind reads of other files.
  /// Call the result once the wait is over.
  public func waiting(for drive: String) -> @MainActor () -> Void {
    begin(drive, isBehindOthers: true)
  }

  /// Starts a wait for `drive` to answer about one file, as with a lookup or a write, where nothing
  /// says that other files hold it up. With no drive to name, nothing is said.
  public func waitingForAnswer(from drive: String?) -> @MainActor () -> Void {
    guard let drive else { return {} }

    return begin(drive, isBehindOthers: false)
  }

  private func begin(_ drive: String, isBehindOthers: Bool) -> @MainActor () -> Void {
    waits += 1
    let wait = waits
    drives[wait] = (drive, isBehindOthers)

    if patienceRuns == nil {
      let patience = patience

      patienceRuns = Task { [weak self] in
        await patience()

        guard let self, !Task.isCancelled else { return }

        patienceIsOver = true
        show()
      }
    } else if patienceIsOver {
      show()
    }

    return { [weak self] in self?.end(wait) }
  }

  private func end(_ wait: Int) {
    drives[wait] = nil

    guard drives.isEmpty else {
      if patienceIsOver { show() }

      return
    }

    patienceRuns?.cancel()
    patienceRuns = nil
    patienceIsOver = false
    said = nil
    isHidden = true
  }

  /// A wait behind other files says more than one for an answer, so it is the one told.
  private func show() {
    let behind = drives.filter(\.value.isBehindOthers).keys.max()

    guard let newest = behind ?? drives.keys.max(), let drive = drives[newest] else { return }

    label.stringValue =
      "Waiting for \(drive.name)."
      + (drive.isBehindOthers ? " Other files on it are still being read." : "")
    isHidden = false
    sayOnce()
  }

  /// Says the words to VoiceOver once, and only where somebody can see them.
  private func sayOnce() {
    guard let text, text != said, window != nil, !isHiddenOrHasHiddenAncestor else { return }

    said = text

    if let announce {
      announce(text)
    } else {
      NSAccessibility.post(
        element: self, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
  }

  public override func viewDidUnhide() {
    super.viewDidUnhide()
    sayOnce()
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sayOnce()
  }

  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette
    label.textColor = palette[.text].nsColor
    needsDisplay = true
  }

  public override var wantsUpdateLayer: Bool { true }

  public override func updateLayer() {
    layer?.backgroundColor = palette[.mantle].cgColor
    layer?.borderColor = palette[.surface1].cgColor
  }
}
