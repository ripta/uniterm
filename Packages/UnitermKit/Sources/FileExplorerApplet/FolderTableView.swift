import AppKit
import Theme

/// The listing as a table of three columns: Name, Modified, and Size.
///
/// It draws the pick its tab holds and reports the changes the user makes to it. It keeps the pick
/// and the scroll position by entry, so entries merged above them move neither.
///
/// The folder can be listed again at any time, so a press never acts on another row than the one
/// it was made on: new rows wait until the button is up. They wait for a drag to end too.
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

  /// The path a drag of an entry carries, or nil for an entry that stays behind.
  var pathForDrag: ((FolderEntry) -> String?)?

  /// Runs before the table tracks a press on a row, with what a drag from it would carry.
  var onPressCarrying: (([FolderEntry]) -> Void)?

  /// Asked once as a drag starts, with every row it would carry. Unset, every drag may start.
  var allowsDrag: (([FolderEntry]) -> Bool)?

  /// What `allowsDrag` said of the rows of the drag that starts, by those rows.
  private var allowed: (rows: IndexSet, answer: Bool)?

  /// True from a drag refused until the next press or its release. AppKit takes the rest of such a
  /// press for a sweep over the rows, which would change the pick.
  private var refusedDrag = false

  /// The row a plain click picks alone at its release, unless the press becomes a drag.
  private var narrowsTo: Int?

  /// True while the pick of a new folder has no row to scroll to yet.
  private var revealsPick = false

  /// True while the pick is drawn, so what the table reports then is not taken for the user's.
  private var isDrawingPick = false

  /// Why new rows wait.
  enum RowHold {
    case press, drag
  }

  /// Runs when the first hold on the rows is taken, and again when the last is released.
  var onHoldChange: ((_ held: Bool) -> Void)?

  /// Each hold, with the visit whose rows it was taken on. It holds back no other visit's rows.
  private var holds: [RowHold: Int] = [:]

  /// The rows that arrived while the visit's rows were held.
  private var heldEntries: [FolderEntry]?

  /// The name under the first press of a click or a double-click, empty when it was on no row.
  private var firstPressed: [UInt8]?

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
    tableView.onPressBegan = { [weak self] row, clicks, modifiers in
      self?.pressBegan(row: row, clicks: clicks, modifiers: modifiers)
    }
    tableView.onPressEnded = { [weak self] in self?.pressEnded() }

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

    // Rows of another folder are never held back, since a double-click that entered it is still
    // being tracked.
    if holds.values.contains(visit) {
      heldEntries = next == entries ? nil : next
      return
    }

    heldEntries = nil

    guard moved || next != entries else { return }

    self.visit = visit

    if moved { revealsPick = !picked.isEmpty }

    // Rows that keep their names and places are drawn over. The pick, the focus of VoiceOver, and
    // the start of a Shift selection then stay as they are.
    if !moved, !revealsPick, Self.namesMatch(entries, next) {
      let changed = IndexSet(next.indices.filter { next[$0] != entries[$0] })
      entries = next
      tableView.reloadData(
        forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
      return
    }

    // A list at its top stays there, so the first entries of a growing folder stay in view. A list
    // scrolled down stays by the first row in view that the new rows still hold.
    let visible = tableView.rows(in: tableView.visibleRect)
    let anchors: [(entry: FolderEntry, y: CGFloat)] =
      !moved && tableView.visibleRect.minY > 0
      ? (visible.location..<NSMaxRange(visible)).filter(entries.indices.contains).map {
        (entries[$0], tableView.rect(ofRow: $0).minY)
      } : []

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

    if !anchors.isEmpty {
      let kept = anchors.lazy.compactMap { anchor in
        FolderOrder.index(of: anchor.entry, in: self.entries).map { (row: $0, y: anchor.y) }
      }.first

      guard let kept else { return }

      let clip = scrollView.contentView
      var origin = clip.bounds.origin
      origin.y += tableView.rect(ofRow: kept.row).minY - kept.y

      clip.scroll(to: origin)
      scrollView.reflectScrolledClipView(clip)
    } else if revealsPick, let first = rows.first {
      tableView.scrollRowToVisible(first)
      revealsPick = false
    }
  }

  private static func namesMatch(_ old: [FolderEntry], _ new: [FolderEntry]) -> Bool {
    old.count == new.count && zip(old, new).allSatisfy { $0.name.utf8.elementsEqual($1.name.utf8) }
  }

  func hold(_ reason: RowHold) {
    let wasHeld = !holds.isEmpty
    holds[reason] = visit

    if !wasHeld { onHoldChange?(true) }
  }

  /// Draws the rows that waited, with what is picked now, once no hold on the visit is left.
  func release(_ reason: RowHold) {
    guard holds.removeValue(forKey: reason) != nil else { return }

    if !holds.values.contains(visit), let heldEntries {
      let picked = Set(tableView.selectedRowIndexes.map { Array(entries[$0].name.utf8) })
      show(heldEntries, picked: picked, visit: visit)
    }

    if holds.isEmpty { onHoldChange?(false) }
  }

  /// Takes a press on `row`, or on no row for -1, before the table tracks it.
  func pressBegan(row: Int, clicks: Int, modifiers: NSEvent.ModifierFlags = []) {
    hold(.press)

    // No press can begin during a drag, so a drag still held here ended untold. The press's own
    // hold keeps its rows where they are.
    holds[.drag] = nil

    if clicks == 1 {
      firstPressed = entries.indices.contains(row) ? Array(entries[row].name.utf8) : []
    }

    let picked = tableView.selectedRowIndexes
    let plain = modifiers.isDisjoint(with: [.command, .shift, .control, .option])

    allowed = nil
    refusedDrag = false
    narrowsTo = clicks == 1 && plain && picked.count > 1 && picked.contains(row) ? row : nil

    if entries.indices.contains(row) {
      onPressCarrying?((picked.contains(row) ? picked : [row]).map { entries[$0] })
    }
  }

  /// A click on one of several picked rows picks it alone. AppKit does that about half a second
  /// after the release, and drops it when the rows are drawn anew meanwhile, as rows held during
  /// the press are. So it is done here, before they are.
  func pressEnded() {
    if let narrowsTo, holds[.press] == visit {
      tableView.selectRowIndexes([narrowsTo], byExtendingSelection: false)
    }

    narrowsTo = nil
    refusedDrag = false
    release(.press)
  }

  /// Whether the drag that asks for `row` may start. AppKit has no call that asks about a drag as a
  /// whole when one starts, since `canDragRows` comes with every press. So the first row asked for
  /// decides for all of them. A drag refused is a press that still began one.
  private func mayDrag(from row: Int) -> Bool {
    narrowsTo = nil

    let picked = tableView.selectedRowIndexes
    let rows = picked.contains(row) ? picked : [row]

    if let allowed, allowed.rows == rows { return allowed.answer }

    let answer = allowsDrag?(rows.map { entries[$0] }) ?? true
    allowed = (rows, answer)
    refusedDrag = !answer

    return answer
  }

  @objc private func doubleClicked(_ sender: Any?) {
    openClicked(row: tableView.clickedRow, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
  }

  /// Picks the row under the pointer alone and opens it. A click with Command or Shift builds a
  /// pick, so such a double-click opens the pick only when the row is in it. A double-click on the
  /// header or below the last row clicks no row, and opens nothing.
  ///
  /// A folder listed again between the two clicks can put another entry under the pointer, so it
  /// opens only the entry the first click was on.
  func openClicked(row: Int, modifiers: NSEvent.ModifierFlags = []) {
    guard entries.indices.contains(row),
      firstPressed.map({ entries[row].name.utf8.elementsEqual($0) }) ?? true
    else { return }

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

  /// AppKit asks for each picked row when a drag starts on one of them, and otherwise for the row
  /// under the pointer alone. Only the file's URL travels. A name as plain text could run as a
  /// command where it is pasted.
  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
    -> (any NSPasteboardWriting)?
  {
    guard entries.indices.contains(row), mayDrag(from: row), let path = pathForDrag?(entries[row])
    else { return nil }

    // Made from the path's bytes, the URL keeps each accent as the name has it, and nothing is read
    // from disk.
    let url = path.withCString {
      URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil)
    }
    let item = NSPasteboardItem()
    item.setString(url.absoluteString, forType: .fileURL)

    return item
  }

  func tableView(
    _ tableView: NSTableView, draggingSession session: NSDraggingSession,
    willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet
  ) {
    dragBegan()
  }

  /// The app that takes a drop does the work, a move included. uniterm changes no file here,
  /// whatever `operation` says.
  func tableView(
    _ tableView: NSTableView, draggingSession session: NSDraggingSession,
    endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    dragEnded()
  }

  func dragBegan() {
    hold(.drag)
  }

  func dragEnded() {
    release(.drag)
  }

  func tableView(
    _ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet
  ) -> IndexSet {
    refusedDrag ? tableView.selectedRowIndexes : proposed
  }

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
/// applet's `focus()`, since AppKit moves the keyboard before the pane's frame sees the press. It
/// also tells when it starts and stops tracking a press.
///
/// Return and Enter open what is picked. The arrow keys and type-select stay the table's own.
final class KeyboardTableView: NSTableView {
  var onTakeKeyboard: (() -> Void)?
  var onOpen: (() -> Void)?
  var onPressBegan: ((_ row: Int, _ clicks: Int, _ modifiers: NSEvent.ModifierFlags) -> Void)?
  var onPressEnded: (() -> Void)?

  private static let openKeyCodes: Set<UInt16> = [36, 76]

  /// What a drop may do with a dragged file. Another app may move or copy it. Inside uniterm it is
  /// only copied. Delete is never offered.
  static func dragOperations(for context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .move] : .copy
  }

  override func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    Self.dragOperations(for: context)
  }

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

  override func mouseDown(with event: NSEvent) {
    onPressBegan?(
      row(at: convert(event.locationInWindow, from: nil)), event.clickCount, event.modifierFlags)
    defer { onPressEnded?() }

    super.mouseDown(with: event)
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
