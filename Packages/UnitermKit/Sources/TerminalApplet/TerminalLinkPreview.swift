import AppKit
import Theme

/// Shows where a link under the pointer goes. It sits at the bottom left of the terminal, as
/// Ghostty's own app shows a link's address, and it never takes a click.
///
/// The text is the target the click would open, never the link's own text. It shows a target whole
/// when the pane is wide enough, and cuts the middle when it is not. Showing it touches no file.
///
/// A web address has a prefix that is never cut: its scheme and the authority that holds its host.
/// A middle cut there could join the start of a long host to text from its path, so
/// `accounts.example.com.attacker.example` would read as `accounts.example.com`. Only the part
/// after the host is cut. When the prefix alone does not fit, the label wraps to more lines.
///
/// A notice may sit on a second line below the target, such as that a web address from remote
/// output resolves on this Mac. The target keeps its own label, so the notice never changes what
/// the target reads.
@MainActor
final class TerminalLinkPreview: NSView {
  /// The target label's accessibility identifier. A UI test reads the target from it.
  static let labelIdentifier = "terminal-link-preview"

  /// The notice label's accessibility identifier.
  static let noticeIdentifier = "terminal-link-notice"

  private static let margin: CGFloat = 8
  private static let padding = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 8)
  private static let lineGap: CGFloat = 2

  private let label = NSTextField(labelWithString: "")
  private let noticeLabel = NSTextField(labelWithString: "")
  private var palette: ThemePalette = .latte

  override var isFlipped: Bool { true }

  /// The target shown, or nil while nothing is.
  var text: String? {
    didSet {
      label.stringValue = text ?? ""
      isHidden = text == nil
      needsLayout = true
    }
  }

  /// The start of the target that is never cut, or nil to cut the middle of the whole target. It
  /// must be a prefix of `text`.
  var uncutPrefix: String? {
    didSet { needsLayout = true }
  }

  /// A sentence shown below the target, or nil for none. It shows only with a target.
  var notice: String? {
    didSet {
      noticeLabel.stringValue = notice ?? ""
      noticeLabel.isHidden = notice == nil
      needsLayout = true
    }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    layer?.cornerRadius = 4
    layer?.borderWidth = 1

    label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    label.lineBreakMode = .byTruncatingMiddle
    label.maximumNumberOfLines = 1
    label.setAccessibilityIdentifier(Self.labelIdentifier)
    addSubview(label)

    noticeLabel.font = .systemFont(ofSize: 11, weight: .medium)
    noticeLabel.lineBreakMode = .byTruncatingTail
    noticeLabel.maximumNumberOfLines = 1
    noticeLabel.setAccessibilityIdentifier(Self.noticeIdentifier)
    noticeLabel.isHidden = true
    addSubview(noticeLabel)

    isHidden = true
    apply(palette)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Lets every click through to the terminal below.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    layer?.backgroundColor = palette[.mantle].cgColor
    layer?.borderColor = palette[.overlay0].cgColor
    label.textColor = palette[.text].nsColor
    noticeLabel.textColor = palette[.text].nsColor
  }

  /// Puts the preview at the bottom left of the area, no wider than the area.
  func place(in area: NSRect) {
    guard !isHidden else { return }

    let widest = max(0, area.width - 2 * Self.margin)
    let roomiest = max(0, widest - Self.padding.left - Self.padding.right)

    fitTarget(to: roomiest)

    let target =
      label.maximumNumberOfLines == 1
      ? Self.neededSize(of: label) : Self.neededSize(of: label, wrappingAt: roomiest)
    let notice = noticeLabel.isHidden ? NSSize.zero : Self.neededSize(of: noticeLabel)
    let noticeHeight = noticeLabel.isHidden ? 0 : notice.height + Self.lineGap

    let width = min(
      max(target.width, notice.width) + Self.padding.left + Self.padding.right, widest)
    let height = target.height + noticeHeight + Self.padding.top + Self.padding.bottom
    let inner = max(0, width - Self.padding.left - Self.padding.right)

    frame = NSRect(
      x: area.minX + Self.margin, y: area.maxY - Self.margin - height, width: width, height: height)
    label.frame = NSRect(
      x: Self.padding.left, y: Self.padding.top, width: inner, height: target.height)
    noticeLabel.frame = NSRect(
      x: Self.padding.left, y: Self.padding.top + target.height + Self.lineGap, width: inner,
      height: notice.height)
  }

  /// Gives the target label text that fits `width` on one line, or else wraps it. A target with no
  /// uncut prefix keeps one line and lets the cell cut its middle.
  ///
  /// With a prefix, the label is given text it never has to cut itself. The prefix stays whole,
  /// and so does the character after it, so the end of the host shows. The rest loses its middle
  /// to an ellipsis. When even that does not fit, the label shows the prefix and an ellipsis and
  /// wraps them to as many lines as they need.
  private func fitTarget(to width: CGFloat) {
    let full = text ?? ""

    setWrapping(false)
    label.stringValue = full

    guard let prefix = uncutPrefix, full.hasPrefix(prefix), !fits(full, width) else { return }

    let rest = Array(full.dropFirst(prefix.count))

    guard let first = rest.first else {
      setWrapping(true)
      return
    }

    func cut(keeping count: Int) -> String {
      let front = max(1, (count + 1) / 2)
      let back = max(0, count - front)

      return prefix + String(rest.prefix(front)) + "\u{2026}" + String(rest.suffix(back))
    }

    guard rest.count > 1, fits(cut(keeping: 1), width) else {
      label.stringValue = prefix + String(first) + (rest.count > 1 ? "\u{2026}" : "")
      setWrapping(true)
      return
    }

    var low = 1
    var high = rest.count - 1

    while low < high {
      let middle = (low + high + 1) / 2

      if fits(cut(keeping: middle), width) { low = middle } else { high = middle - 1 }
    }

    label.stringValue = cut(keeping: low)
  }

  private func fits(_ candidate: String, _ width: CGFloat) -> Bool {
    label.stringValue = candidate

    return Self.neededSize(of: label).width <= width
  }

  private func setWrapping(_ wraps: Bool) {
    label.maximumNumberOfLines = wraps ? 0 : 1
    label.lineBreakMode = wraps ? .byCharWrapping : .byTruncatingMiddle
    label.usesSingleLineMode = !wraps
    label.cell?.wraps = wraps
  }

  /// What the cell needs to draw the label's text without cutting it. The cell adds its own
  /// insets, so neither the intrinsic size nor the bare string width is enough.
  private static func neededSize(of field: NSTextField) -> NSSize {
    let needed =
      field.cell?.cellSize(
        forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 100))
      ?? field.intrinsicContentSize

    return NSSize(width: ceil(needed.width), height: ceil(needed.height))
  }

  /// What the cell needs to draw the label's text wrapped at `width`.
  private static func neededSize(of field: NSTextField, wrappingAt width: CGFloat) -> NSSize {
    let needed =
      field.cell?.cellSize(
        forBounds: NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude))
      ?? field.intrinsicContentSize

    return NSSize(width: ceil(min(needed.width, width)), height: ceil(needed.height))
  }
}
