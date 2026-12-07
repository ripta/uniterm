import AppKit
import Theme

/// Stands in for an applet whose saved description could not be restored: unknown type, newer
/// version, or unreadable bytes.
///
/// It runs nothing. It keeps the exact bytes the layout file held and returns them as its
/// description, so saving the layout writes the pane back unchanged and a build that understands it
/// can still restore it.
@MainActor
public final class PlaceholderApplet: Applet {
  public let typeID = "placeholder"
  public let view: NSView
  public let title = "Unavailable pane"
  public let segments: [AppletSegment] = []
  public let isRunningSomething = false
  public weak var host: (any AppletHost)?

  public let publishedTabs: AppletTabList

  private let kept: AppletDescription
  private let reason: String
  private let panel: PlaceholderView

  /// `kept` carries the file bytes to write back. `reason` says why the pane could not be restored.
  public init(keeping kept: AppletDescription, reason: String) {
    self.kept = kept
    self.reason = reason
    publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Unavailable pane"))

    let panel = PlaceholderView(reason: reason, detail: Self.detail(of: kept))
    self.panel = panel
    view = panel

    // The host closes the pane as it closes any other, so the kept bytes go on the reopen list.
    panel.onClose = { [weak self] in
      guard let self else { return }

      host?.appletDidExit(self)
    }
  }

  public func start(origin: StartOrigin) {}
  public func close() {}

  public func focus() {
    view.window?.makeFirstResponder(view)
  }

  public func describe() -> AppletDescription {
    kept
  }

  public func apply(_ palette: ThemePalette) {
    panel.apply(palette)
  }

  /// Why the pane could not be restored, and what it keeps. The reason is the only place the panel
  /// shows it. The kept bytes are published as a count, since the description's own section
  /// already shows them verbatim.
  public func inspectionSections() -> [AppletInspectionSection] {
    [
      AppletInspectionSection(
        id: "placeholder", heading: "Placeholder",
        fields: [
          .text("reason", "Why it was not restored", reason),
          .text("kept-type", "Kept type", kept.type),
          .number("kept-version", "Kept version", kept.version),
          .number("kept-bytes", "Kept bytes", kept.verbatim?.count),
        ])
    ]
  }

  private static func detail(of description: AppletDescription) -> String {
    description.type.isEmpty ? "" : "Saved as \u{201C}\(description.type)\u{201D}"
  }
}

@MainActor
private final class PlaceholderView: NSView {
  /// The most lines the saved type may take. The type is whatever the layout file held, so a very
  /// long one is cut here and never pushes the rest out of the pane.
  private static let detailLineLimit = 3

  var onClose: (() -> Void)?

  private let heading = NSTextField(wrappingLabelWithString: "This pane could not be restored")
  private let reasonLabel: NSTextField
  private let detailLabel: NSTextField
  private let closeButton = NSButton(title: "Close Pane", target: nil, action: nil)
  private let stack = NSStackView()

  override var isFlipped: Bool { true }

  override var acceptsFirstResponder: Bool { true }

  init(reason: String, detail: String) {
    reasonLabel = NSTextField(wrappingLabelWithString: reason)
    detailLabel = NSTextField(wrappingLabelWithString: detail)

    super.init(frame: .zero)

    wantsLayer = true

    // A wrapping label is selectable as made. The heading and the detail stay unselectable, so a
    // press on them still passes up to the pane and moves the keyboard there.
    heading.isSelectable = false
    detailLabel.isSelectable = false

    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    heading.alignment = .center
    reasonLabel.font = .systemFont(ofSize: 12)
    reasonLabel.alignment = .center
    detailLabel.font = .systemFont(ofSize: 11)
    detailLabel.alignment = .center
    detailLabel.maximumNumberOfLines = Self.detailLineLimit
    detailLabel.cell?.truncatesLastVisibleLine = true
    detailLabel.toolTip = detail.isEmpty ? nil : detail

    closeButton.target = self
    closeButton.action = #selector(closeClicked)
    closeButton.setAccessibilityIdentifier("placeholder-close")

    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(heading)
    stack.addArrangedSubview(reasonLabel)
    stack.addArrangedSubview(detailLabel)
    stack.addArrangedSubview(closeButton)
    stack.setCustomSpacing(14, after: detailLabel)
    addSubview(stack)

    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("placeholder-pane")
    apply(.latte)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  @objc private func closeClicked() {
    onClose?()
  }

  func apply(_ palette: ThemePalette) {
    layer?.backgroundColor = palette[.base].cgColor
    heading.textColor = palette[.text].nsColor
    reasonLabel.textColor = palette[.subtext1].nsColor
    detailLabel.textColor = palette[.subtext0].nsColor
  }
}
