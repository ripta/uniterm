import AppKit
import Theme

/// The popover beside the row the user tried to drag. It says why nothing was dragged. For names
/// that are not their files' own it lists them, and offers to take them out of the pick.
///
/// It announces nothing. The status line carries the same words, and the pane announces those.
///
/// It never takes the keyboard. The menus act on the key window's pane, so the listing keeps the
/// keyboard and answers Escape and Return for the popover.
@MainActor
final class DragRefusalPopover: NSObject, NSPopoverDelegate {
  private static let width: CGFloat = 300
  private static let inset: CGFloat = 14

  let refusal: DragRefusal
  let titleLabel = NSTextField(labelWithString: DragRefusal.title)
  let reasonLabel: NSTextField
  private(set) var nameLabels: [NSTextField] = []
  private(set) var deselectButton: NSButton?

  let popover = NSPopover()
  let content = NSView()

  /// Runs when the popover closes by itself, as on a click elsewhere.
  var onClose: (() -> Void)?

  var onDeselect: (() -> Void)?

  init(_ refusal: DragRefusal) {
    self.refusal = refusal
    reasonLabel = NSTextField(wrappingLabelWithString: refusal.sentence)

    super.init()

    let textWidth = Self.width - 2 * Self.inset

    titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    titleLabel.setAccessibilityIdentifier("file-explorer-drag-refusal-title")

    reasonLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    reasonLabel.preferredMaxLayoutWidth = textWidth
    reasonLabel.isSelectable = false
    reasonLabel.setAccessibilityIdentifier("file-explorer-drag-refusal-reason")

    let more =
      refusal.unlisted > 0 ? ["and \(refusal.unlisted.formatted()) more"] : []

    nameLabels = (refusal.listedNames + more).map { name in
      let label = NSTextField(labelWithString: name)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      label.lineBreakMode = .byTruncatingMiddle
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      label.setAccessibilityIdentifier("file-explorer-drag-refusal-name")

      return label
    }

    var views: [NSView] = [titleLabel, reasonLabel] + nameLabels

    if !refusal.deselects.isEmpty {
      let button = FirstClickButton(
        title: "Deselect Them", target: self, action: #selector(deselect))
      button.bezelStyle = .rounded
      button.controlSize = .small
      button.keyEquivalent = "\r"
      // The popover would take the pane's keyboard for it, and Escape and Return with it.
      button.refusesFirstResponder = true
      button.setAccessibilityIdentifier("file-explorer-drag-refusal-deselect")
      deselectButton = button
      views.append(button)
    }

    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 4
    stack.setCustomSpacing(8, after: reasonLabel)
    if let last = nameLabels.last { stack.setCustomSpacing(10, after: last) }
    stack.edgeInsets = NSEdgeInsets(
      top: 12, left: Self.inset, bottom: 12, right: Self.inset)
    stack.translatesAutoresizingMaskIntoConstraints = false

    content.wantsLayer = true
    content.addSubview(stack)

    NSLayoutConstraint.activate(
      [
        content.widthAnchor.constraint(equalToConstant: Self.width),
        stack.topAnchor.constraint(equalTo: content.topAnchor),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      ] + nameLabels.map { $0.widthAnchor.constraint(lessThanOrEqualToConstant: textWidth) })

    let controller = NSViewController()
    controller.view = content

    popover.contentViewController = controller
    popover.behavior = .transient
    popover.delegate = self
  }

  func present(relativeTo rect: NSRect, of anchor: NSView) {
    popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxX)
  }

  /// Closes it at once, so what it said is not on screen as it fades.
  func close() {
    popover.delegate = nil
    popover.animates = false
    popover.close()
  }

  /// Themes the popover in place, so one that shows follows a change of theme.
  func apply(_ palette: ThemePalette) {
    popover.appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    content.appearance = popover.appearance
    content.layer?.backgroundColor = palette[.base].cgColor
    titleLabel.textColor = palette[.text].nsColor
    reasonLabel.textColor = palette[.subtext0].nsColor

    for label in nameLabels { label.textColor = palette[.text].nsColor }
  }

  func popoverDidClose(_ notification: Notification) {
    onClose?()
  }

  @objc private func deselect() {
    onDeselect?()
  }
}

/// The popover's window is not the key one, so its button must act on the first click it gets.
final class FirstClickButton: NSButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
