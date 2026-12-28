import AppKit
import Theme

/// A line of text and a button over the image, on a backing that keeps the text readable on any
/// picture.
@MainActor
final class ImageNoticeBar: NSView {
  let label = NSTextField(wrappingLabelWithString: "")
  let retryButton = NSButton(title: "Try Again", target: nil, action: nil)

  private var palette = ThemePalette.latte

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 1

    label.font = .systemFont(ofSize: 13)
    label.setAccessibilityIdentifier("image-viewer-notice")
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    retryButton.bezelStyle = .rounded
    retryButton.setAccessibilityIdentifier("image-viewer-notice-retry")

    let row = NSStackView(views: [label, retryButton])
    row.spacing = 12
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    label.textColor = palette[.text].nsColor
    needsDisplay = true
  }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = palette[.mantle].cgColor
    layer?.borderColor = palette[.surface1].cgColor
  }
}
