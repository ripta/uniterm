import AppKit
import Theme

/// A line of text and a button, on a backing that keeps the text readable over any content. It is
/// for something that went wrong while the content stays on screen.
@MainActor
public final class NoticeBar: NSView {
  public let label = NSTextField(wrappingLabelWithString: "")
  public let retryButton: NSButton

  private var palette = ThemePalette.latte

  /// The owner makes the button, since whether it takes the keyboard depends on what is around it.
  public init(identifier: String, retryButton: NSButton) {
    self.retryButton = retryButton

    super.init(frame: .zero)

    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.borderWidth = 1

    label.font = .systemFont(ofSize: 13)
    label.setAccessibilityIdentifier(identifier)
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    retryButton.bezelStyle = .rounded
    retryButton.setAccessibilityIdentifier("\(identifier)-retry")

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
