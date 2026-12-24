import AppKit
import Theme

/// The listing as a table of three columns: Name, Modified, and Size.
///
/// It draws the pick its tab holds and reports the changes the user makes to it. It keeps the pick
/// and the scroll position by entry, so entries merged above them move neither.
@MainActor
final class FolderTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
  /// Each icon's description is the row's kind, which VoiceOver reads after the name.
  static let folderIcon = NSImage(
    systemSymbolName: "folder.fill", accessibilityDescription: "folder")
  static let fileIcon = NSImage(systemSymbolName: "doc", accessibilityDescription: "file")

  private enum Column: String, CaseIterable {
    case name, modified, size

    var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }

    var title: String {
      switch self {
      case .name: "Name"
      case .modified: "Modified"
      case .size: "Size"
      }
    }
  }

  let tableView = KeyboardTableView()
  let scrollView = NSScrollView()

  private(set) var entries: [FolderEntry] = []

  /// Runs when the user changes the picked rows, with the names picked now.
  var onPick: ((Set<[UInt8]>) -> Void)?

  /// Runs when the user asks to open what is picked.
  var onOpen: (() -> Void)?

  /// The folder the rows belong to, as the tab counts its moves.
  private var visit = 0

  /// True while the pick of a new folder has no row to scroll to yet.
  private var revealsPick = false

  /// True while the pick is drawn, so what the table reports then is not taken for the user's.
  private var isDrawingPick = false

  private let times: ExplorerTimes
  private var modifiedText: ModifiedText
  private var timeChanges: AnyObject?
  private let sizes = ByteCountFormatter()
  private var palette = ThemePalette.latte

  init(times: ExplorerTimes, subscribe: TimeChangeObserver.Subscribe) {
    self.times = times
    modifiedText = ModifiedText(times: times)
    sizes.countStyle = .file

    super.init(frame: .zero)

    tableView.dataSource = self
    tableView.delegate = self
    tableView.style = .plain
    tableView.rowHeight = 22
    tableView.allowsColumnReordering = false
    tableView.allowsMultipleSelection = true
    tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    tableView.allowsColumnResizing = false
    tableView.setAccessibilityIdentifier("file-explorer-table")
    tableView.setAccessibilityLabel("Folder contents")
    tableView.target = self
    tableView.doubleAction = #selector(doubleClicked(_:))
    tableView.onOpen = { [weak self] in self?.onOpen?() }

    for column in Column.allCases {
      tableView.addTableColumn(tableColumn(column))
    }

    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.drawsBackground = true
    scrollView.autoresizingMask = [.width, .height]
    addSubview(scrollView)

    timeChanges = subscribe { [weak self] in self?.timesChanged() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// The name column takes what the other two leave, down to its least width. The table's own
  /// autoresizing only passes on a change of width, so a table first laid out in a narrow pane
  /// would keep the name column's starting width.
  override func layout() {
    super.layout()

    scrollView.layoutSubtreeIfNeeded()

    let columns = tableView.tableColumns
    let others = columns.dropFirst().reduce(0) { $0 + $1.width }
    let spacing = tableView.intercellSpacing.width * CGFloat(columns.count)
    let width = max(columns[0].minWidth, scrollView.contentView.bounds.width - others - spacing)

    if columns[0].width != width { columns[0].width = width }
  }

  /// The Modified column is as wide as a date, and the Size column as a long size.
  private func tableColumn(_ column: Column) -> NSTableColumn {
    let tableColumn = NSTableColumn(identifier: column.identifier)
    tableColumn.title = column.title
    tableColumn.resizingMask = []

    func width(_ sample: String) -> CGFloat {
      (sample as NSString).size(withAttributes: [.font: FolderCell.numberFont]).width.rounded(.up)
        + 12
    }

    switch column {
    case .name:
      tableColumn.minWidth = 80
      tableColumn.width = 200
      tableColumn.resizingMask = .autoresizingMask

    case .modified:
      tableColumn.width = width("0000-00-00")
      tableColumn.minWidth = tableColumn.width

    case .size:
      tableColumn.width = width("999.9 MB")
      tableColumn.minWidth = 40
      tableColumn.headerCell.alignment = .right
    }

    return tableColumn
  }

  /// Draws `next` with `picked` picked. A new `visit` is another folder, which starts at the top, or
  /// at its pick once that arrives.
  func show(_ next: [FolderEntry], picked: Set<[UInt8]>, visit: Int) {
    let moved = visit != self.visit

    guard moved || next != entries else { return }

    self.visit = visit

    if moved { revealsPick = !picked.isEmpty }

    // A list at its top stays there, so the first entries of a growing folder stay in view.
    let top = tableView.rows(in: tableView.visibleRect).location
    let anchor: (entry: FolderEntry, y: CGFloat)? =
      !moved && tableView.visibleRect.minY > 0 && entries.indices.contains(top)
      ? (entries[top], tableView.rect(ofRow: top).minY) : nil

    isDrawingPick = true
    defer { isDrawingPick = false }

    entries = next
    tableView.reloadData()

    // The pick is a set of names, since a new listing may move an entry and every row can be
    // picked. A name is compared by its bytes, so two that only look alike stay apart.
    let rows =
      picked.isEmpty
      ? [] : entries.indices.filter { picked.contains(Array(entries[$0].name.utf8)) }
    tableView.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)

    if let anchor {
      guard let row = FolderOrder.index(of: anchor.entry, in: entries) else { return }

      let clip = scrollView.contentView
      var origin = clip.bounds.origin
      origin.y += tableView.rect(ofRow: row).minY - anchor.y

      clip.scroll(to: origin)
      scrollView.reflectScrolledClipView(clip)
    } else if revealsPick, let first = rows.first {
      tableView.scrollRowToVisible(first)
      revealsPick = false
    }
  }

  @objc private func doubleClicked(_ sender: Any?) {
    openClicked(row: tableView.clickedRow, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
  }

  /// Picks the row under the pointer alone and opens it. A click with Command or Shift builds a
  /// pick, so such a double-click opens the pick only when the row is in it. A double-click on the
  /// header or below the last row clicks no row, and opens nothing.
  func openClicked(row: Int, modifiers: NSEvent.ModifierFlags = []) {
    guard entries.indices.contains(row) else { return }

    if modifiers.isDisjoint(with: [.command, .shift]) {
      tableView.selectRowIndexes([row], byExtendingSelection: false)
    } else if !tableView.isRowSelected(row) {
      return
    }

    onOpen?()
  }

  private func timesChanged() {
    modifiedText = ModifiedText(times: times)
    redraw()
  }

  private func redraw() {
    var rows = IndexSet()
    tableView.enumerateAvailableRowViews { _, row in rows.insert(row) }

    tableView.reloadData(
      forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    tableView.backgroundColor = palette[.base].nsColor
    scrollView.backgroundColor = palette[.base].nsColor
    redraw()
  }

  // MARK: Table

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isDrawingPick else { return }

    revealsPick = false
    onPick?(Set(tableView.selectedRowIndexes.map { Array(entries[$0].name.utf8) }))
  }

  /// Typing a name's first letters picks the matching row. A time or a size is no name.
  func tableView(
    _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
  ) -> String? {
    guard entries.indices.contains(row), tableColumn?.identifier == Column.name.identifier else {
      return nil
    }

    return entries[row].name
  }

  func numberOfRows(in tableView: NSTableView) -> Int {
    entries.count
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard entries.indices.contains(row), let tableColumn,
      let column = Column(rawValue: tableColumn.identifier.rawValue)
    else { return nil }

    let cell =
      tableView.makeView(withIdentifier: column.identifier, owner: nil) as? FolderCell
      ?? FolderCell(identifier: column.identifier, hasIcon: column == .name)
    let entry = entries[row]

    cell.restingColor = palette[column == .name ? .text : .subtext1].nsColor

    switch column {
    case .name:
      cell.label.stringValue = entry.name
      cell.icon?.image = entry.isFolder ? Self.folderIcon : Self.fileIcon

    case .modified:
      cell.label.stringValue = entry.modified.map(modifiedText.short) ?? ""
      cell.toolTip = entry.modified.map(modifiedText.full)

    case .size:
      cell.label.stringValue = entry.size.map { sizes.string(fromByteCount: $0) } ?? ""
      cell.label.alignment = .right
    }

    return cell
  }
}

/// A table that tells when it takes the keyboard. A click puts it here without a call to the
/// applet's `focus()`, since AppKit moves the keyboard before the pane's frame sees the press.
///
/// Return and Enter open what is picked. The arrow keys and type-select stay the table's own.
final class KeyboardTableView: NSTableView {
  var onTakeKeyboard: (() -> Void)?
  var onOpen: (() -> Void)?

  private static let openKeyCodes: Set<UInt16> = [36, 76]

  override func keyDown(with event: NSEvent) {
    guard Self.openKeyCodes.contains(event.keyCode),
      event.modifierFlags.isDisjoint(with: [.command, .option, .control])
    else {
      super.keyDown(with: event)
      return
    }

    // A held Return would walk down through folder after folder.
    if !event.isARepeat { onOpen?() }
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }

    onTakeKeyboard?()

    return true
  }
}

/// One cell of the listing: a line that ends in an ellipsis, with an icon before a name.
final class FolderCell: NSTableCellView {
  static let font = NSFont.systemFont(ofSize: 12)

  /// Digits of one width, so times and sizes line up by place.
  static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

  let label = NSTextField(labelWithString: "")
  private(set) var icon: NSImageView?

  /// The color on the pane's own background.
  var restingColor = NSColor.labelColor {
    didSet { updateColor() }
  }

  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { updateColor() }
  }

  init(identifier: NSUserInterfaceItemIdentifier, hasIcon: Bool) {
    super.init(frame: .zero)

    self.identifier = identifier

    label.lineBreakMode = .byTruncatingTail
    label.usesSingleLineMode = true
    label.font = hasIcon ? Self.font : Self.numberFont
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    textField = label

    var leading = leadingAnchor

    if hasIcon {
      let icon = NSImageView()
      icon.translatesAutoresizingMaskIntoConstraints = false
      addSubview(icon)
      imageView = icon
      self.icon = icon

      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
        icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        icon.widthAnchor.constraint(equalToConstant: 16),
      ])

      leading = icon.trailingAnchor
    }

    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leading, constant: 4),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private func updateColor() {
    let color =
      backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : restingColor

    label.textColor = color
    icon?.contentTintColor = color
  }
}
