import AppKit
import AppletKit
import Theme

/// The command palette's search field and the list of results under it.
///
/// This view is the field. The results live in a separate panel that the window places beside it,
/// over the pane area. A floating palette and a docked one share both. The field sits in the window
/// either way, and the panel opens away from it, so showing results never resizes a pane.
///
/// The view holds no commands. The window gives it entries and learns what the user chose. While
/// active, the keyboard belongs to the field. The arrow keys, Return, and Escape reach the list
/// through the field's delegate, and a click on a row never takes the keyboard from the field. An
/// inactive docked palette takes no keyboard at all. A click on it asks the window to activate it.
@MainActor
final class CommandPaletteView: NSView, NSTextFieldDelegate, NSTableViewDataSource,
  NSTableViewDelegate
{
  static let width: CGFloat = 560
  static let rowHeight: CGFloat = 28
  static let maximumVisibleRows = 8

  /// The padding between the results panel's border and its rows.
  static let resultsPadding: CGFloat = 6

  /// The sizes of the field's box. The text centers in it at its own height, so a taller box adds
  /// room above and below the text and never moves the text to the top.
  struct Style: Equatable {
    var height: CGFloat
    var fontSize: CGFloat
    var cornerRadius: CGFloat
    var textInset: CGFloat

    /// The filter chip's height and text size. The chip leaves 2 points above and below it in the
    /// shortest field.
    var chipHeight: CGFloat
    var chipFontSize: CGFloat

    /// A floating palette is a card over the panes, so it has room for a larger field.
    static let floating = Style(
      height: 40, fontSize: 15, cornerRadius: 10, textInset: 14, chipHeight: 26, chipFontSize: 13)

    /// A palette docked at the bottom sits in a strip that costs the panes its height.
    static let docked = Style(
      height: 24, fontSize: 13, cornerRadius: 6, textInset: 10, chipHeight: 18, chipFontSize: 11)

    /// A palette docked at the top sits in the title bar row, beside the traffic lights.
    static let titleBar = Style(
      height: 22, fontSize: 13, cornerRadius: 6, textInset: 10, chipHeight: 18, chipFontSize: 11)
  }

  /// The room the field gives up at its trailing edge while it shows the pending state.
  static let pendingRoom: CGFloat = 20

  /// The gap between the chip and the text after it.
  static let chipGap: CGFloat = 6

  /// How the window presents the palette. A floating palette is hidden until it is active. A docked
  /// one is always on show.
  enum Presentation {
    case floating
    case docked
  }

  let field = PaletteField()

  /// The results, in a view of their own so a docked palette can open them over the panes.
  let results = PaletteResultsPanel()

  /// The filter in the field, drawn before the text.
  let chip = PaletteChipView()

  private let table = PaletteTableView()
  private var palette: ThemePalette = .latte
  private var resultsHeight: NSLayoutConstraint?
  private var textLeading: NSLayoutConstraint?
  private var textAfterChip: NSLayoutConstraint?
  private var textTrailing: NSLayoutConstraint?
  private var chipLeading: NSLayoutConstraint?
  private var chipHeight: NSLayoutConstraint?

  private(set) var style: Style = .floating

  private(set) var presentation: Presentation = .floating
  private(set) var isActive = false

  /// The key equivalent of the menu item that activates the palette, spelled for a person. A docked
  /// palette names it in its placeholder while it is inactive.
  private(set) var hotkeyHint: String?

  /// How many rows the view asks for at a time. The worker ranks every tab, and the view holds a
  /// prefix of the ranking so a list of 10,000 tabs never reaches the main thread whole. A page
  /// holds all of uniterm's commands with room to spare, so only a long list of tabs pages.
  static let defaultPageSize = 200

  /// The rows asked for at a time. A test sets a small one to page through a short list.
  var pageSize = CommandPaletteView.defaultPageSize

  /// Runs the check for more rows after the table finishes building the row it is in. The table
  /// must not reload from inside its own callback, so the check waits for the next turn of the main
  /// run loop. A test replaces it to run the check at a moment it picks.
  var deferFetch: (@escaping @MainActor () -> Void) -> Void = { work in
    DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
  }

  /// The entries on show, best first. They are a prefix of the ranking. `totalCount` says how long
  /// the whole ranking is.
  private(set) var entries: [PaletteEntry] = []

  /// How many rows the ranking holds, of which the view holds `entries.count`.
  private(set) var totalCount = 0

  /// True from the moment the window asks for a ranking until the answer lands. The rows on show
  /// are the previous query's meanwhile, so keys that read the list wait.
  private(set) var isAwaitingRows = false

  /// True while more rows of the current ranking are on their way.
  private(set) var isFetchingRows = false

  /// How many rows the view holds or has asked for. A refresh of the rows on show covers that many.
  private(set) var requestedRowCount = 0

  /// True while the field shows that an answer is overdue.
  private(set) var isPending = false

  /// A key that reads the list, held until the list it reads arrives.
  enum QueuedKey: Equatable {
    case down
    case up
    case enter
    case tab
  }

  private(set) var queuedKeys: [QueuedKey] = []

  private let pendingIndicator = NSProgressIndicator()

  /// The entry Return would run. It is an ID, so a list that re-sorts keeps the same entry
  /// highlighted.
  private(set) var selection: PaletteEntryID? {
    didSet {
      if selection != nil { dimmedSelection = nil }

      onSelectionChange?(selectedEntry)

      if let id = selection, id != lastAnnounced, let entry = selectedEntry {
        lastAnnounced = id
        announce("\(entry.title), \(entry.spokenValue)")
      }
    }
  }

  /// The row VoiceOver last heard announced. A selection that lands on it again, as a typed query
  /// that keeps the same first choice does, says nothing new.
  private var lastAnnounced: PaletteEntryID?

  /// The row that was selected when it dimmed in place. Nothing is selected then, and Up and Down
  /// move from where this row stands rather than from an end of the list.
  private var dimmedSelection: PaletteEntryID?

  /// What the chip narrows the list to. Like the text, it lasts until the palette hides.
  private(set) var filter: PaletteFilter?

  /// Runs when the search text changes, with the new text.
  var onQueryChange: ((String) -> Void)?

  /// Runs when the view needs more rows of the ranking, with where they start and how many.
  var onFetch: ((_ offset: Int, _ count: Int) -> Void)?

  /// Runs when the user chooses an enabled entry, with Return or a click.
  var onChoose: ((PaletteEntry) -> Void)?

  /// Runs with the selected row, or nil, whenever the selection or the selected row's content
  /// changes. The window outlines the pane a foreign command's row will run in.
  var onSelectionChange: ((PaletteEntry?) -> Void)?

  /// Says a line aloud to VoiceOver. A test replaces it to read what the user would hear.
  var announce: (String) -> Void = { text in
    guard let app = NSApp else { return }

    NSAccessibility.post(
      element: app, notification: .announcementRequested,
      userInfo: [
        .announcement: text,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  /// The window point of the last pointer event that moved the pointer. A re-sort, a scroll, or an
  /// in-place update under a resting pointer repeats a point, and a repeat selects nothing.
  private var lastPointer: NSPoint?

  /// Runs when the user asks to hide the palette with Escape.
  var onDismiss: (() -> Void)?

  /// Runs when the user clicks an inactive docked palette.
  var onActivate: (() -> Void)?

  var query: String { field.stringValue }

  override var isFlipped: Bool { true }

  override var wantsUpdateLayer: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    layer?.borderWidth = 1

    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.delegate = self
    field.translatesAutoresizingMaskIntoConstraints = false
    field.setAccessibilityIdentifier("command-palette-field")
    field.onInactiveClick = { [weak self] in self?.onActivate?() }
    addSubview(field)

    chip.translatesAutoresizingMaskIntoConstraints = false
    chip.isHidden = true
    chip.onRemove = { [weak self] in self?.setFilter(nil) }
    addSubview(chip)

    pendingIndicator.style = .spinning
    pendingIndicator.controlSize = .small
    pendingIndicator.isIndeterminate = true
    pendingIndicator.isDisplayedWhenStopped = false
    pendingIndicator.isHidden = true
    pendingIndicator.translatesAutoresizingMaskIntoConstraints = false
    pendingIndicator.setAccessibilityElement(true)
    pendingIndicator.setAccessibilityRole(.progressIndicator)
    pendingIndicator.setAccessibilityLabel("Searching")
    pendingIndicator.setAccessibilityValueDescription("Searching")
    pendingIndicator.setAccessibilityIdentifier("command-palette-pending")
    addSubview(pendingIndicator)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.style = .plain
    table.headerView = nil
    table.rowHeight = Self.rowHeight
    table.intercellSpacing = .zero
    table.selectionHighlightStyle = .none
    table.backgroundColor = .clear
    table.refusesFirstResponder = true
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(rowClicked(_:))
    table.onPointerMoved = { [weak self] point in self?.pointerMoved(toWindowPoint: point) }
    table.setAccessibilityIdentifier("command-palette-list")

    results.install(table)
    results.translatesAutoresizingMaskIntoConstraints = false

    // The panel's height is a preference. The window bounds it to the content area.
    let height = results.heightAnchor.constraint(equalToConstant: 0)
    height.priority = .defaultHigh
    height.isActive = true
    resultsHeight = height

    // The field keeps its own height, so its text is centered in the box at any box height.
    let leading = field.leadingAnchor.constraint(equalTo: leadingAnchor)
    let trailing = field.trailingAnchor.constraint(equalTo: trailingAnchor)
    textLeading = leading
    textTrailing = trailing

    // With a chip, the text starts after it. The two leading constraints swap in `updateChip`.
    textAfterChip = field.leadingAnchor.constraint(
      equalTo: chip.trailingAnchor, constant: Self.chipGap)

    let chipStart = chip.leadingAnchor.constraint(equalTo: leadingAnchor)
    let chipTall = chip.heightAnchor.constraint(equalToConstant: Style.floating.chipHeight)
    chipLeading = chipStart
    chipHeight = chipTall

    NSLayoutConstraint.activate([
      field.centerYAnchor.constraint(equalTo: centerYAnchor),
      leading,
      trailing,
      chipStart,
      chipTall,
      chip.centerYAnchor.constraint(equalTo: centerYAnchor),
      pendingIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
      pendingIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("command-palette")
    apply(style: .floating)
    updatePresentation()
  }

  /// Sizes the field's font, corners, and text inset. The window sets the box's height to match.
  func apply(style: Style) {
    self.style = style
    field.font = .systemFont(ofSize: style.fontSize)
    layer?.cornerRadius = style.cornerRadius
    textLeading?.constant = style.textInset
    textTrailing?.constant = -style.textInset - (isPending ? Self.pendingRoom : 0)
    chipLeading?.constant = style.textInset
    chipHeight?.constant = style.chipHeight
    chip.apply(fontSize: style.chipFontSize)
  }

  // MARK: Presentation

  /// Chooses floating or docked. The caller keeps the palette inactive across the change.
  func present(as presentation: Presentation) {
    self.presentation = presentation
    updatePresentation()
  }

  /// Activates the palette, or deactivates it. An active palette takes the keyboard and shows its
  /// results. An inactive floating palette is hidden, and an inactive docked one shows its
  /// placeholder.
  func setActive(_ active: Bool) {
    isActive = active
    updatePresentation()
  }

  func setHotkeyHint(_ hint: String?) {
    guard hint != hotkeyHint else { return }

    hotkeyHint = hint
    updatePresentation()
  }

  private func updatePresentation() {
    isHidden = presentation == .floating && !isActive
    field.acceptsKeyboard = presentation == .floating || isActive
    results.isHidden = !isActive || entries.isEmpty

    field.placeholderString =
      filter?.placeholder
      ?? Self.placeholder(presentation: presentation, isActive: isActive, hint: hotkeyHint)
  }

  /// What the field says when it is empty. An inactive docked palette is the only place the user
  /// is told how to reach it, so it names the key.
  static func placeholder(presentation: Presentation, isActive: Bool, hint: String?) -> String {
    guard presentation == .docked, !isActive else { return "Search tabs and commands" }

    guard let hint else { return "Search tabs and commands" }

    return "Search tabs and commands (\(hint))"
  }

  /// Whether a point, in window coordinates, is on the field or on the results.
  func contains(windowPoint point: NSPoint) -> Bool {
    if bounds.contains(convert(point, from: nil)) { return true }

    return !results.isHidden && results.bounds.contains(results.convert(point, from: nil))
  }

  override func mouseDown(with event: NSEvent) {
    if isActive {
      super.mouseDown(with: event)
    } else {
      onActivate?()
    }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func updateLayer() {
    layer?.backgroundColor = palette[.mantle].cgColor
    layer?.borderColor = palette[.surface1].cgColor
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    field.textColor = palette[.text].nsColor
    needsDisplay = true
    results.apply(palette)
    chip.apply(palette)
    table.reloadData()
  }

  // MARK: Filter

  /// Puts a filter in the field as a chip, or takes the chip away. The text clears, so what the
  /// user typed to find the filter does not search inside it.
  func setFilter(_ filter: PaletteFilter?) {
    self.filter = filter
    updateChip()
    setText("")
  }

  private func updateChip() {
    if let filter {
      chip.show(filter)
    }

    chip.isHidden = filter == nil

    // The leading constraint in use goes first, so the two are never active together.
    let (off, on) = filter == nil ? (textAfterChip, textLeading) : (textLeading, textAfterChip)
    off?.isActive = false
    on?.isActive = true
    updatePresentation()
  }

  /// Replaces the text with the caret at its end, and lists again for it.
  private func setText(_ text: String) {
    if let editor = field.currentEditor() {
      editor.string = text
      editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    } else {
      field.stringValue = text
    }

    queuedKeys = []
    selection = nil
    onQueryChange?(field.stringValue)
  }

  /// The keys that fill in a category's keyword, such as Control-K for `kind:`. They belong to the
  /// palette only while its field holds the keyboard. Otherwise the key goes on, so a closed
  /// palette or an inactive docked one binds nothing.
  static let keywordKeys: [KeyChord: PaletteFilter.Category] = [
    KeyChord("a", .control): .applet,
    KeyChord("k", .control): .kind,
  ]

  /// True while the palette is active and its field takes what is typed.
  var holdsKeyboard: Bool {
    guard isActive, let editor = field.currentEditor() else { return false }

    return window?.firstResponder === editor
  }

  /// Takes a key that belongs to the palette while its field holds the keyboard. The window asks
  /// before any view, so a terminal that takes Control chords as input never sees it.
  func handleKey(_ event: NSEvent) -> Bool {
    guard holdsKeyboard,
      let category = Self.keywordKeys[
        KeyChord(event.charactersIgnoringModifiers ?? "", event.modifierFlags)]
    else { return false }

    setText(category.keyword)
    return true
  }

  /// Tab completes a keyword hint, or turns the highlighted suggestion into the chip. It never
  /// moves the keyboard out of the field.
  private func completeWithTab() {
    if let hint = entries.first(where: { $0.kind == .filterKeyword }),
      case .filterKeyword(let category) = hint.id
    {
      setText(category.keyword)
    } else if let entry = selectedEntry, case .filter(let filter) = entry.id {
      setFilter(filter)
    }
  }

  // MARK: Entries

  /// Shows a fresh list, as a whole ranking.
  func setEntries(_ entries: [PaletteEntry]) {
    setEntries(
      entries, total: entries.count,
      firstChoice: PaletteListing.firstChoice(
        in: entries, emptyQuery: PaletteRanking.isEmpty(query)))
  }

  /// Shows the top rows of a fresh ranking. The selection stays on its entry when the entry is still
  /// there and can run. Otherwise it moves to `firstChoice`, which the worker found over the whole
  /// ranking, so the choice does not depend on how many rows the view holds.
  ///
  /// With no query, the first choice is the most recent tab other than the current one, so Return
  /// goes back to where the user was. With no other tab it is the first other entry that can run.
  ///
  /// The keys that waited for this list replay against it, in the order they were pressed.
  func setEntries(_ entries: [PaletteEntry], total: Int, firstChoice: PaletteEntryID?) {
    self.entries = entries
    totalCount = max(total, entries.count)
    requestedRowCount = entries.count
    dimmedSelection = nil
    isAwaitingRows = false
    isFetchingRows = false
    setPending(false)

    // The same entry stays highlighted, wherever it sorted to.
    if selection.map({ id in !entries.contains { $0.id == id && $0.isSelectable } }) ?? true {
      selection = firstChoice
    }

    showRows()
    scrollToSelection()
    onSelectionChange?(selectedEntry)
    drainKeys()
  }

  /// Brings the rows on show up to date where they stand. The caller keeps every row in its
  /// place, and this never picks a row on its own.
  ///
  /// A selected row that dims loses the selection, and no row takes it, so Return runs nothing.
  /// Moving the selection to another row would make a second Return run a command the user never
  /// looked at.
  func updateEntriesInPlace(_ entries: [PaletteEntry], total: Int? = nil) {
    self.entries = entries
    totalCount = max(total ?? totalCount, entries.count)

    if !isFetchingRows { requestedRowCount = entries.count }

    if let id = selection, !entries.contains(where: { $0.id == id && $0.isSelectable }) {
      selection = nil
      dimmedSelection = id
    }

    showRows()
    onSelectionChange?(selectedEntry)
  }

  /// Adds the next rows of the ranking, as the rows the view asked for arrive. The keys that waited
  /// for them replay.
  func appendEntries(_ rows: [PaletteEntry], total: Int) {
    entries += rows
    totalCount = max(total, entries.count)
    requestedRowCount = entries.count
    isFetchingRows = false

    showRows()
    onSelectionChange?(selectedEntry)
    drainKeys()
  }

  /// Notes that a ranking was asked for. The rows on show are the previous query's until it lands.
  /// Reading keys wait, and a click acts at once on the row seen.
  func expectRows() {
    isAwaitingRows = true
    isFetchingRows = false
  }

  /// Shows or hides the pending state at the field's trailing edge. The old rows stay.
  func setPending(_ pending: Bool) {
    guard pending != isPending else { return }

    isPending = pending
    textTrailing?.constant = -style.textInset - (pending ? Self.pendingRoom : 0)
    pendingIndicator.isHidden = !pending

    if pending {
      pendingIndicator.startAnimation(nil)
    } else {
      pendingIndicator.stopAnimation(nil)
    }
  }

  private func showRows() {
    let rows = min(entries.count, Self.maximumVisibleRows)
    resultsHeight?.constant = CGFloat(rows) * Self.rowHeight + 2 * Self.resultsPadding
    results.isHidden = !isActive || entries.isEmpty

    table.reloadData()
  }

  /// Clears the text and the selection for the next time the palette shows. Every way the palette
  /// hides comes here, so no queued key outlives the list it was pressed against.
  func reset() {
    queuedKeys = []
    isAwaitingRows = false
    isFetchingRows = false
    totalCount = 0
    requestedRowCount = 0
    setPending(false)
    field.stringValue = ""
    selection = nil
    lastAnnounced = nil
    dimmedSelection = nil
    filter = nil
    updateChip()
    entries = []
    results.isHidden = true
    table.reloadData()
  }

  var selectedEntry: PaletteEntry? {
    entries.first { $0.id == selection }
  }

  /// Moves the selection one selectable row in the direction of `step`. It starts from the selected
  /// row, or from the row that dimmed, or from an end of the list. A move that runs off the rows the
  /// view holds asks for more and waits. A move that runs off the whole ranking wraps.
  ///
  /// Returns false when the move needs rows the view does not hold yet.
  @discardableResult
  private func moveSelection(by step: Int) -> Bool {
    let row = (selection ?? dimmedSelection).flatMap { id in entries.firstIndex { $0.id == id } }
    let more = entries.count < totalCount

    if step < 0, row == nil, more {
      requestRows(count: Int.max)
      return false
    }

    let beyond: Int?

    if step > 0 {
      beyond = entries.indices.dropFirst((row ?? -1) + 1).first { entries[$0].isSelectable }
    } else {
      beyond = entries.indices.prefix(row ?? entries.count).last { entries[$0].isSelectable }
    }

    if let beyond {
      select(entries[beyond].id)
      return true
    }

    if more {
      requestRows(count: step > 0 ? pageSize : Int.max)
      return false
    }

    let wrapped =
      step > 0 ? entries.first(where: \.isSelectable) : entries.last(where: \.isSelectable)

    if let wrapped { select(wrapped.id) }

    return true
  }

  private func requestRows(count: Int) {
    isFetchingRows = true
    requestedRowCount = count >= totalCount - entries.count ? totalCount : entries.count + count
    onFetch?(entries.count, count)
  }

  /// Asks for the next page when the rows on show run near their end, as the user scrolls.
  private func fetchNearEnd(row: Int) {
    guard !isAwaitingRows, !isFetchingRows, entries.count < totalCount,
      row >= entries.count - max(pageSize / 5, 1)
    else { return }

    requestRows(count: pageSize)
  }

  /// Moves the selection onto a row the user chose by key, pointer, or click. Any selection that
  /// lands on another row announces it to VoiceOver, with what it is and where it will run, so a
  /// selection a typed query moves announces too.
  private func select(_ id: PaletteEntryID) {
    selection = id
    table.reloadData()
    scrollToSelection()
  }

  /// Selects the row under a pointer that really moved. A dimmed row, a keyword hint, and a notice
  /// leave the selection as it is.
  func pointerMoved(toWindowPoint point: NSPoint) {
    guard point != lastPointer else { return }

    lastPointer = point

    let row = table.row(at: table.convert(point, from: nil))

    guard entries.indices.contains(row), entries[row].isSelectable, entries[row].id != selection
    else { return }

    select(entries[row].id)
  }

  private func scrollToSelection() {
    if let row = entries.firstIndex(where: { $0.id == selection }) {
      table.scrollRowToVisible(row)
    }
  }

  /// A suggestion becomes the chip. Anything else goes to the window to run.
  private func chooseSelection() {
    guard let entry = selectedEntry, entry.isSelectable else { return }

    if case .filter(let filter) = entry.id {
      setFilter(filter)
    } else {
      onChoose?(entry)
    }
  }

  @objc private func rowClicked(_ sender: Any?) {
    click(row: table.clickedRow)
  }

  /// A click on the selected row runs it. A click on any other row only selects it, so a row the
  /// user never saw selected never runs, even when the list moved under a resting pointer. A
  /// keyword hint completes at once.
  func click(row: Int) {
    guard entries.indices.contains(row) else { return }

    if case .filterKeyword(let category) = entries[row].id {
      setText(category.keyword)
      return
    }

    guard entries[row].isSelectable else { return }

    guard entries[row].id == selection else {
      select(entries[row].id)
      return
    }

    chooseSelection()
  }

  // MARK: Field delegate

  func controlTextDidChange(_ notification: Notification) {
    // New text picks the first choice again, and the keys pressed against the old text are void.
    queuedKeys = []
    selection = nil
    onQueryChange?(field.stringValue)
  }

  // MARK: Keys

  /// A key that reads the list acts at once when the list is the one the user sees, and waits when
  /// the answer to the current text is still on its way. It then acts on the entry highlighted for
  /// that text, as the user meant.
  func press(_ key: QueuedKey) {
    if isAwaitingRows || isFetchingRows {
      queuedKeys.append(key)
    } else {
      perform(key)
    }
  }

  private func perform(_ key: QueuedKey) {
    switch key {
    case .down:
      if !moveSelection(by: 1) { queuedKeys.insert(.down, at: 0) }

    case .up:
      if !moveSelection(by: -1) { queuedKeys.insert(.up, at: 0) }

    case .enter:
      chooseSelection()

    case .tab:
      completeWithTab()
    }
  }

  private func drainKeys() {
    while !isAwaitingRows, !isFetchingRows, !queuedKeys.isEmpty {
      perform(queuedKeys.removeFirst())
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)):
      press(.down)

    case #selector(NSResponder.moveUp(_:)):
      press(.up)

    case #selector(NSResponder.insertNewline(_:)):
      press(.enter)

    case #selector(NSResponder.cancelOperation(_:)):
      onDismiss?()

    case #selector(NSResponder.insertTab(_:)):
      press(.tab)

    case #selector(NSResponder.insertBacktab(_:)):
      break

    case #selector(NSResponder.deleteBackward(_:)):
      // Backspace in an empty field takes the chip away. Otherwise it edits the text.
      guard textView.string.isEmpty, filter != nil else { return false }

      setFilter(nil)

    default:
      return false
    }

    return true
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int {
    entries.count
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
    -> NSView?
  {
    let view = PaletteRowView()
    view.configure(entries[row], selected: entries[row].id == selection, palette: palette)

    if entries.count < totalCount {
      deferFetch { [weak self] in self?.fetchNearEnd(row: row) }
    }

    return view
  }
}

/// The search field. An inactive docked palette must not take the keyboard, not even from a click.
/// The click asks the window to activate the palette instead.
@MainActor
final class PaletteField: NSTextField {
  var acceptsKeyboard = true
  var onInactiveClick: (() -> Void)?

  override var acceptsFirstResponder: Bool { acceptsKeyboard && super.acceptsFirstResponder }

  override func mouseDown(with event: NSEvent) {
    if acceptsKeyboard {
      super.mouseDown(with: event)
    } else {
      onInactiveClick?()
    }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The results list. It is a card of its own, placed beside the field and over the panes.
@MainActor
final class PaletteResultsPanel: NSView {
  private let scroll = NSScrollView()
  private var palette: ThemePalette = .latte

  override var isFlipped: Bool { true }

  override var wantsUpdateLayer: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.borderWidth = 1
    layer?.masksToBounds = true

    scroll.hasVerticalScroller = true
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsetsZero
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)

    let padding = CommandPaletteView.resultsPadding

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: topAnchor, constant: padding),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("command-palette-results")
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func install(_ table: NSTableView) {
    scroll.documentView = table
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    needsDisplay = true
  }

  override func updateLayer() {
    layer?.backgroundColor = palette[.mantle].cgColor
    layer?.borderColor = palette[.surface1].cgColor
  }
}

/// The filter in the palette's field: the filter's icon, its name, and a button that removes it.
/// Nothing in it takes the keyboard, so the field keeps it while the user clicks the button.
@MainActor
final class PaletteChipView: NSView {
  private let icon = NSImageView()
  private let label = NSTextField(labelWithString: "")
  let removeButton = NSButton()
  private var palette: ThemePalette = .latte

  var onRemove: (() -> Void)?

  override var isFlipped: Bool { true }

  override var wantsUpdateLayer: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true

    icon.imageScaling = .scaleProportionallyDown
    icon.translatesAutoresizingMaskIntoConstraints = false
    addSubview(icon)

    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    addSubview(label)

    removeButton.isBordered = false
    removeButton.refusesFirstResponder = true
    removeButton.imagePosition = .imageOnly
    removeButton.image = NSImage(
      systemSymbolName: "xmark", accessibilityDescription: "Remove filter")
    removeButton.target = self
    removeButton.action = #selector(remove(_:))
    removeButton.translatesAutoresizingMaskIntoConstraints = false
    removeButton.setAccessibilityIdentifier("command-palette-chip-remove")
    removeButton.setAccessibilityLabel("Remove filter")
    addSubview(removeButton)

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      removeButton.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 3),
      removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
      removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      removeButton.widthAnchor.constraint(equalToConstant: 14),
      removeButton.heightAnchor.constraint(equalToConstant: 14),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("command-palette-chip")
    apply(fontSize: CommandPaletteView.Style.floating.chipFontSize)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// The filter's name, for a test or for accessibility to read.
  var text: String { label.stringValue }

  func show(_ filter: PaletteFilter) {
    label.stringValue = filter.name
    icon.image = NSImage(systemSymbolName: filter.symbolName, accessibilityDescription: nil)
    setAccessibilityLabel(filter.name)
  }

  /// Sizes the text, the icon, and the corners to the field's style.
  func apply(fontSize: CGFloat) {
    label.font = .systemFont(ofSize: fontSize)
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: fontSize - 1, weight: .medium)
    removeButton.symbolConfiguration = NSImage.SymbolConfiguration(
      pointSize: fontSize - 4, weight: .semibold)
    layer?.cornerRadius = fontSize >= 13 ? 6 : 4
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    label.textColor = palette[.text].nsColor
    icon.contentTintColor = palette[.blue].nsColor
    removeButton.contentTintColor = palette.secondaryText.nsColor
    needsDisplay = true
  }

  override func updateLayer() {
    layer?.backgroundColor = palette[.surface0].cgColor
  }

  @objc private func remove(_ sender: Any?) {
    onRemove?()
  }
}

/// A table that never takes the keyboard, so the field keeps it while the user clicks a row.
private final class PaletteTableView: NSTableView {
  /// Runs with the window point of each pointer move over the list.
  var onPointerMoved: ((NSPoint) -> Void)?

  private var pointerArea: NSTrackingArea?

  override var acceptsFirstResponder: Bool { false }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()

    if let pointerArea { removeTrackingArea(pointerArea) }

    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self,
      userInfo: nil)

    pointerArea = area
    addTrackingArea(area)
  }

  override func mouseMoved(with event: NSEvent) {
    onPointerMoved?(event.locationInWindow)
  }
}

/// One result row: an icon, the title, and on the right the applet's name or the kind.
private final class PaletteRowView: NSView {
  static let iconSize: CGFloat = 14

  private let icon = NSImageView()
  private let title = NSTextField(labelWithString: "")
  private let kind = NSTextField(labelWithString: "")

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    layer?.cornerRadius = 6

    // The icon keeps its place when a row has none, so every title starts at the same edge.
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    icon.imageScaling = .scaleProportionallyDown
    icon.translatesAutoresizingMaskIntoConstraints = false
    addSubview(icon)

    title.font = .systemFont(ofSize: 13)
    title.lineBreakMode = .byTruncatingTail
    title.translatesAutoresizingMaskIntoConstraints = false
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addSubview(title)

    kind.font = .systemFont(ofSize: 11)
    kind.translatesAutoresizingMaskIntoConstraints = false
    kind.setContentHuggingPriority(.required, for: .horizontal)
    addSubview(kind)

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
      icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
      title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      kind.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      kind.centerYAnchor.constraint(equalTo: centerYAnchor),
      title.trailingAnchor.constraint(lessThanOrEqualTo: kind.leadingAnchor, constant: -12),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.row)
    setAccessibilityIdentifier("command-palette-row")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func configure(_ entry: PaletteEntry, selected: Bool, palette: ThemePalette) {
    kind.stringValue = selected && entry.kind == .filter ? "Tab to filter" : entry.label
    icon.image = entry.symbolName.flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)
    }

    let onAccent = palette.onAccent

    let titleColor: NSColor
    let detailColor: NSColor

    if selected {
      layer?.backgroundColor = palette[.blue].cgColor
      titleColor = onAccent.nsColor
      detailColor = onAccent.nsColor
      kind.textColor = onAccent.nsColor
      icon.contentTintColor = onAccent.nsColor
    } else {
      layer?.backgroundColor = NSColor.clear.cgColor
      switch (entry.kind, entry.isEnabled) {
      case (.notice, _): titleColor = palette.secondaryText.nsColor
      case (_, true): titleColor = palette[.text].nsColor
      case (_, false): titleColor = palette[.overlay0].nsColor
      }

      detailColor = palette.secondaryText.nsColor
      kind.textColor = palette.secondaryText.nsColor
      icon.contentTintColor = palette.secondaryText.nsColor
    }

    let truncating = NSMutableParagraphStyle()
    truncating.lineBreakMode = .byTruncatingTail

    let text = NSMutableAttributedString(
      string: entry.title,
      attributes: [
        .foregroundColor: titleColor, .font: NSFont.systemFont(ofSize: 13),
        .paragraphStyle: truncating,
      ])

    if let reason = entry.reason, !reason.isEmpty {
      text.append(
        NSAttributedString(
          string: "  " + reason,
          attributes: [
            .foregroundColor: titleColor, .font: NSFont.systemFont(ofSize: 11),
            .paragraphStyle: truncating,
          ]))
    }

    if let detail = entry.detail, !detail.isEmpty {
      text.append(
        NSAttributedString(
          string: "  " + detail,
          attributes: [
            .foregroundColor: detailColor, .font: NSFont.systemFont(ofSize: 11),
            .paragraphStyle: truncating,
          ]))
    }

    title.attributedStringValue = text

    setAccessibilityLabel(entry.title)
    setAccessibilityValue(entry.spokenValue)
    setAccessibilityHelp(entry.detail)
    setAccessibilitySelected(selected)
  }
}
