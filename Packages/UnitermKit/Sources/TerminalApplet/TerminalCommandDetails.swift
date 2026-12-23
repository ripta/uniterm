import AppKit
import TerminalSurface
import Theme

/// The exit codes and durations drawn over the grid, after the text on each command's first row.
/// It takes no click, and draws nothing itself, so it costs no backing store the size of the pane.
///
/// VoiceOver skips the labels, since each command's stripe says the same.
@MainActor
final class TerminalCommandDetails: NSView {
  private(set) var details: [CommandDetail] = []
  private(set) var labels: [TerminalCommandDetailLabel] = []
  private var palette: ThemePalette = .latte

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The font for rows of this height. It shrinks with the terminal's text, so a label never spills
  /// into the rows beside it.
  static func font(forRowHeight height: CGFloat) -> NSFont {
    .monospacedSystemFont(ofSize: min(11, (height * 0.7).rounded(.down)), weight: .regular)
  }

  static func width(of text: String, rowHeight: CGFloat) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font(forRowHeight: rowHeight)]).width)
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette

    for label in labels { label.needsDisplay = true }
  }

  func show(_ details: [CommandDetail]) {
    guard details != self.details else { return }

    self.details = details

    while labels.count < details.count {
      let label = TerminalCommandDetailLabel()
      labels.append(label)
      addSubview(label)
    }

    for (index, label) in labels.enumerated() {
      let detail = index < details.count ? details[index] : nil

      label.isHidden = detail == nil

      guard let detail else { continue }

      label.frame = detail.frame
      label.text = attributed(detail)
      label.needsDisplay = true
    }
  }

  private func attributed(_ detail: CommandDetail) -> NSAttributedString {
    let font = Self.font(forRowHeight: detail.frame.height)
    let result = NSMutableAttributedString(
      string: detail.text,
      attributes: [.font: font, .foregroundColor: palette.secondaryText.nsColor])

    if let failure = detail.failure {
      result.addAttribute(
        .foregroundColor, value: palette[.red].nsColor,
        range: NSRange(location: 0, length: failure.utf16.count))
    }

    return result
  }
}

@MainActor
final class TerminalCommandDetailLabel: NSView {
  var text = NSAttributedString()

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func draw(_ dirtyRect: NSRect) {
    let size = text.size()

    text.draw(at: NSPoint(x: 0, y: (bounds.height - size.height) / 2))
  }
}
