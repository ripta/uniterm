import AppKit
import AppletKit
import StatusKit
import Theme

/// The bar over the listing: a Back button, then the path as one button for each folder that holds
/// the current one, then the current folder in bold.
///
/// When they do not all fit, the folders nearest the root move into the menu of a "more" button.
/// The current folder always shows, and is cut in the middle only when it does not fit alone.
///
/// No button takes the keyboard. Back and Enclosing Folder are in the File Explorer menu.
@MainActor
final class PathBarView: NSView {
  static let height: CGFloat = 28

  private static let buttonHeight: CGFloat = 24
  private static let margin: CGFloat = 4
  private static let gap: CGFloat = 2
  private static let currentFont = NSFont.boldSystemFont(ofSize: 12)
  private static let crumbFont = NSFont.systemFont(ofSize: 12)

  /// Runs when the user picks a folder of the path.
  var onGo: ((String) -> Void)?

  var onBack: (() -> Void)?

  /// How far in from the trailing edge the host's control badge reaches, while this bar is the
  /// pane's top row. The folders stay clear of it, and the divider still runs under it.
  var trailingReserve: CGFloat = 0 {
    didSet {
      if trailingReserve != oldValue { needsLayout = true }
    }
  }

  let back = NSButton()
  let more = NSButton()
  let current = NSTextField(labelWithString: "")

  /// One button for each folder that holds the current one, the root first.
  private(set) var enclosing: [NSButton] = []

  private var separators: [NSImageView] = []
  private var crumbs: [FolderPath.Crumb] = []
  private let divider = NSView()
  private var palette = ThemePalette.latte

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)

    style(back, identifier: "file-explorer-back-button")
    back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
    back.imagePosition = .imageOnly
    back.toolTip = "Back"
    back.setAccessibilityLabel("Back")
    back.action = #selector(backPressed(_:))
    back.isEnabled = false

    style(more, identifier: "file-explorer-more-folders")
    more.title = "\u{2026}"
    more.toolTip = "More folders"
    more.setAccessibilityLabel("More folders")
    more.action = #selector(morePressed(_:))
    more.isHidden = true

    current.font = Self.currentFont
    current.lineBreakMode = .byTruncatingMiddle
    current.usesSingleLineMode = true
    current.setAccessibilityIdentifier("file-explorer-current-folder")
    current.setAccessibilityLabel("Current folder")
    addSubview(current)

    divider.wantsLayer = true
    addSubview(divider)

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Path")
    setAccessibilityIdentifier("file-explorer-path-bar")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private func style(_ button: NSButton, identifier: String) {
    button.isBordered = false
    button.refusesFirstResponder = true
    button.target = self
    button.font = Self.crumbFont
    button.lineBreakMode = .byTruncatingMiddle
    button.setAccessibilityIdentifier(identifier)
    addSubview(button)
  }

  private static func bounded(_ text: String) -> String {
    StatusText.bounded(text, maximumBytes: DirectoryWaitingView.maximumFolderBytes)
  }

  /// Shows `next`, the root first and the current folder last.
  func show(_ next: [FolderPath.Crumb], canGoBack: Bool) {
    back.isEnabled = canGoBack

    guard next != crumbs else { return }

    crumbs = next

    for button in enclosing { button.removeFromSuperview() }
    for separator in separators { separator.removeFromSuperview() }

    enclosing = next.dropLast().enumerated().map { index, crumb in
      let button = NSButton()
      style(button, identifier: "file-explorer-crumb")
      button.title = Self.bounded(crumb.name)
      button.toolTip = Self.bounded(crumb.path)
      button.tag = index
      button.action = #selector(crumbPressed(_:))

      return button
    }

    separators = enclosing.map { _ in
      let separator = NSImageView()
      separator.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
      separator.symbolConfiguration = .init(pointSize: 9, weight: .regular)
      separator.cell?.setAccessibilityElement(false)
      addSubview(separator)

      return separator
    }

    // VoiceOver reads the subviews in order, so the current folder goes after the ones that hold it.
    addSubview(current)

    current.stringValue = next.last.map { Self.bounded($0.name) } ?? ""
    current.toolTip = next.last.map { Self.bounded($0.path) }

    recolor()
    needsLayout = true
  }

  /// How many of the leading folders move into the menu for the rest to fit in `available`. Each
  /// folder shown is followed by a separator, and so is the menu's button.
  static func collapsed(
    widths: [CGFloat], current: CGFloat, more: CGFloat, separator: CGFloat, available: CGFloat
  ) -> Int {
    for count in 0..<widths.count {
      let menu = count == 0 ? 0 : more + separator
      let shown = widths[count...].reduce(0) { $0 + $1 + separator }

      if menu + shown + current <= available { return count }
    }

    return widths.count
  }

  private static func width(of button: NSButton) -> CGFloat {
    max(buttonHeight, button.intrinsicContentSize.width.rounded(.up) + 6)
  }

  override func layout() {
    super.layout()

    let top = (bounds.height - Self.buttonHeight) / 2
    let separatorWidth: CGFloat = 12
    var x = Self.margin

    func place(_ view: NSView, width: CGFloat) {
      view.frame = NSRect(x: x, y: top, width: width, height: Self.buttonHeight)
      x += width + Self.gap
    }

    place(back, width: Self.buttonHeight)
    x += Self.margin

    let widths = enclosing.map(Self.width)
    // A label reports its width without the insets its frame needs, so its cell is asked.
    let currentWidth = (current.cell?.cellSize.width ?? 0).rounded(.up)
    let moreWidth = Self.width(of: more)
    let trailing = Self.margin + trailingReserve
    let available = max(0, bounds.width - x - trailing)
    let hidden = Self.collapsed(
      widths: widths.map { $0 + Self.gap }, current: currentWidth, more: moreWidth + Self.gap,
      separator: separatorWidth + Self.gap, available: available)

    more.isHidden = hidden == 0

    func placeSeparator(_ separator: NSView) {
      separator.isHidden = false
      place(separator, width: separatorWidth)
    }

    for separator in separators { separator.isHidden = true }

    if hidden > 0 {
      place(more, width: moreWidth)
      placeSeparator(separators[hidden - 1])
    }

    for (index, button) in enclosing.enumerated() {
      button.isHidden = index < hidden

      if index >= hidden {
        place(button, width: widths[index])
        placeSeparator(separators[index])
      }
    }

    let height = current.intrinsicContentSize.height
    current.frame = NSRect(
      x: x, y: (bounds.height - height) / 2,
      width: max(0, min(currentWidth, bounds.width - x - trailing)), height: height)

    divider.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
  }

  /// The folders the bar has no room for, as the "more" button lists them.
  func moreMenu() -> NSMenu {
    let menu = NSMenu()

    for (button, crumb) in zip(enclosing, crumbs) where button.isHidden {
      let item = NSMenuItem(
        title: button.title, action: #selector(menuPicked(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = crumb.path
      item.toolTip = button.toolTip
      menu.addItem(item)
    }

    return menu
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    recolor()
  }

  private func recolor() {
    let quiet = palette[.subtext1].nsColor

    for button in enclosing + [more] {
      button.attributedTitle = NSAttributedString(
        string: button.title,
        attributes: [.foregroundColor: quiet, .font: Self.crumbFont])
    }

    for separator in separators { separator.contentTintColor = quiet }

    back.contentTintColor = quiet
    current.textColor = palette[.text].nsColor
    divider.layer?.backgroundColor = palette[.surface0].cgColor
  }

  @objc private func backPressed(_ sender: Any?) {
    onBack?()
  }

  @objc private func crumbPressed(_ sender: NSButton) {
    if crumbs.indices.contains(sender.tag) { onGo?(crumbs[sender.tag].path) }
  }

  @objc private func morePressed(_ sender: NSButton) {
    moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
  }

  @objc private func menuPicked(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { onGo?(path) }
  }
}
