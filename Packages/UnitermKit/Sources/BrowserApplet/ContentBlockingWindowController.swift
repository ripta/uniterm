import AppKit
import AppletKit
import BrowserModel
import ListWire
import UniformTypeIdentifiers

/// The browser-wide list manager. It shows every source and how it is doing, imports a WebKit rule
/// list from a file, subscribes to one at a web address, and removes a source.
///
/// It reads and changes the catalog and nothing else. A change never reaches into a tab, so a page
/// already open keeps the lists it loaded under, and a tab picks the new set up on its next load.
/// The window follows the catalog, so an import from any pane shows here at once.
@MainActor
public final class ContentBlockingWindowController: NSWindowController {
  private let catalog: ContentBlockingCatalog
  private let picker: OpenPicker
  private let homeDirectory: URL

  private let tableView = NSTableView()
  private let importButton = NSButton(title: "Import\u{2026}", target: nil, action: nil)
  private let subscribeButton = NSButton(title: "Subscribe\u{2026}", target: nil, action: nil)
  private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let message = NSTextField(wrappingLabelWithString: "")
  private let sign = NSTextField(wrappingLabelWithString: "")
  private let emptyNote = NSTextField(
    wrappingLabelWithString:
      "No lists yet. Import a filter list or a WebKit content rule list in JSON, or subscribe to "
      + "one at a web address, and every browser pane blocks with it on its next load.")

  private var observation: ContentBlockingCatalog.Wait?
  private var isBusy = false

  private(set) var rows: [ContentBlockingCatalog.Row] = []

  public init(
    catalog: ContentBlockingCatalog, picker: @escaping OpenPicker,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
  ) {
    self.catalog = catalog
    self.picker = picker
    self.homeDirectory = homeDirectory

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 420),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)

    window.title = "Content Blocking Lists"
    window.identifier = NSUserInterfaceItemIdentifier("content-blocking-window")
    window.setAccessibilityIdentifier("content-blocking-window")
    window.isReleasedWhenClosed = false
    window.isRestorable = false

    super.init(window: window)

    buildContent()

    observation = catalog.observe { [weak self] in self?.reload() }

    reload()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public func present() {
    NSApp.activate()
    reload()
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
  }

  // MARK: Content

  private func buildContent() {
    guard let contentView = window?.contentView else { return }

    let heading = NSTextField(
      labelWithString:
        "Rule lists every browser tab blocks with. A change applies on a tab's next load.")

    heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    heading.lineBreakMode = .byTruncatingTail

    for (identifier, title, width) in Self.columns {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))

      column.title = title
      column.width = width
      column.minWidth = identifier == "status" ? width : 40
      tableView.addTableColumn(column)
    }

    tableView.dataSource = self
    tableView.delegate = self
    tableView.usesAlternatingRowBackgroundColors = true
    tableView.setAccessibilityIdentifier("content-blocking-table")

    let scrollView = NSScrollView()

    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true

    emptyNote.textColor = .secondaryLabelColor
    emptyNote.setAccessibilityIdentifier("content-blocking-empty")

    sign.textColor = .systemOrange
    sign.isHidden = true
    sign.setAccessibilityIdentifier("content-blocking-unreadable")

    detail.textColor = .secondaryLabelColor
    detail.isSelectable = true
    detail.setAccessibilityIdentifier("content-blocking-detail")

    message.textColor = .secondaryLabelColor
    message.setAccessibilityIdentifier("content-blocking-message")

    importButton.target = self
    importButton.action = #selector(importPressed)
    importButton.setAccessibilityIdentifier("content-blocking-import")

    subscribeButton.target = self
    subscribeButton.action = #selector(subscribePressed)
    subscribeButton.setAccessibilityIdentifier("content-blocking-subscribe")

    removeButton.target = self
    removeButton.action = #selector(removePressed)
    removeButton.setAccessibilityIdentifier("content-blocking-remove")
    removeButton.isEnabled = false

    for view in [
      heading, scrollView, detail, emptyNote, sign, message, importButton, subscribeButton,
      removeButton,
    ] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }

    NSLayoutConstraint.activate([
      heading.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
      heading.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      heading.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

      scrollView.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
      scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),

      detail.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 8),
      detail.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      detail.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

      emptyNote.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 8),
      emptyNote.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      emptyNote.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

      sign.topAnchor.constraint(equalTo: emptyNote.bottomAnchor, constant: 8),
      sign.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      sign.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

      message.topAnchor.constraint(equalTo: sign.bottomAnchor, constant: 8),
      message.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
      message.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      message.bottomAnchor.constraint(lessThanOrEqualTo: importButton.topAnchor, constant: -12),

      removeButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
      removeButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
      subscribeButton.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -8),
      subscribeButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
      importButton.trailingAnchor.constraint(equalTo: subscribeButton.leadingAnchor, constant: -8),
      importButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
    ])
  }

  static var columns: [(String, String, CGFloat)] {
    [
      ("name", "Name", 260), ("rules", "Rules", 80), ("size", "Size", 90),
      ("status", "Status", statusColumnWidth),
    ]
  }

  /// The window is as wide as its columns, the space the table puts between them, the margins, and
  /// a scroller, so the table never squeezes the status column below its text.
  static var windowWidth: CGFloat {
    let columns = Self.columns

    return columns.reduce(0) { $0 + $1.2 } + CGFloat(columns.count)
      * NSTableView().intercellSpacing.width + 2 * 20 + 20
  }

  /// The width of the status column. It fits the longest status a source can show, so none is cut.
  /// A failure's reason is long and runs past any width, and its tooltip carries it whole.
  static var statusColumnWidth: CGFloat {
    let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    let widest =
      Self.statusTexts.map {
        NSAttributedString(string: $0, attributes: [.font: font]).size().width
      }.max() ?? 0

    return ceil(widest) + 24
  }

  /// Every status a source shows apart from a failure's reason.
  static let statusTexts = [
    "Preparing", "Ready", "Ready, checking", "Ready, update failed", "Ready, conversion failed",
  ]

  /// Follows the catalog. The selection stays on the same source across a change.
  func reload() {
    let selected = selectedRow?.id

    rows = catalog.rows

    tableView.reloadData()

    if let selected, let index = rows.firstIndex(where: { $0.id == selected }) {
      tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    emptyNote.isHidden = !rows.isEmpty || catalog.unreadableCount > 0

    var lines: [String] = []

    if let notice = catalog.notice { lines.append(notice) }

    if catalog.unreadableCount > 0 {
      let count = catalog.unreadableCount

      lines.append(
        "The saved lists hold \(count) \(count == 1 ? "entry" : "entries") this version of uniterm "
          + "cannot read. They stay in the file unchanged and block nothing here.")
    }

    sign.stringValue = lines.joined(separator: "\n")
    sign.isHidden = lines.isEmpty

    refreshDetail()

    updateButtons()
  }

  /// Shows the detail of the selected source at once, then adds the conversion report when it has
  /// been read. The report file is read off the main thread, so a selection never waits on a disk.
  private func refreshDetail() {
    guard let row = selectedRow else {
      detail.stringValue = ""

      return
    }

    detail.stringValue = Self.detailText(for: row)

    guard row.source.conversion != nil else { return }

    let id = row.id
    let source = row.source

    Task { @MainActor [weak self] in
      guard let self, let summary = await catalog.report(for: source),
        let current = selectedRow, current.id == id
      else { return }

      detail.stringValue = Self.detailText(for: current, summary: summary)
    }
  }

  /// The lines under the table for the selected source. A list imported once from JSON has none.
  /// A list made from filter text says what its conversion kept and left out, and why its last
  /// update did not take when it did not.
  static func detailText(
    for row: ContentBlockingCatalog.Row, summary: ConversionSummary? = nil
  ) -> String {
    var lines: [String] = []

    if let subscription = row.source.subscription {
      lines += SubscriptionDetail.lines(for: subscription, isChecking: row.isChecking)
    }

    if let problem = row.conversionProblem {
      lines.append("The last text was not taken. \(problem) The earlier rules stay in force.")
    }

    if let summary { lines += summary.lines() }

    return lines.joined(separator: "\n")
  }

  /// The status column. A subscription that is ready keeps its rules while a check runs or after
  /// one fails, and says so.
  static func statusText(for row: ContentBlockingCatalog.Row) -> String {
    switch row.status {
    case .compiling:
      return "Preparing"

    case .failed(let reason):
      return "Failed: \(reason)"

    case .ready:
      if row.conversionProblem != nil { return "Ready, conversion failed" }

      guard let subscription = row.source.subscription else { return "Ready" }

      if row.isChecking { return "Ready, checking" }

      return subscription.error == nil ? "Ready" : "Ready, update failed"
    }
  }

  private var selectedRow: ContentBlockingCatalog.Row? {
    let index = tableView.selectedRow

    return rows.indices.contains(index) ? rows[index] : nil
  }

  private func updateButtons() {
    importButton.isEnabled = !isBusy && !catalog.isReadOnly
    subscribeButton.isEnabled = !isBusy && !catalog.isReadOnly
    removeButton.isEnabled =
      !isBusy && !catalog.isReadOnly && selectedRow.map { !$0.isBuiltIn } == true
  }

  private func show(_ text: String) {
    message.stringValue = text
  }

  // MARK: Actions

  @objc private func importPressed() {
    guard !isBusy else { return }

    isBusy = true
    updateButtons()
    show("")

    Task { @MainActor [weak self] in
      guard let self else { return }

      defer {
        isBusy = false
        updateButtons()
      }

      let request = OpenPanelRequest(
        directory: homeDirectory, allowsMultipleSelection: false, contentTypes: [.json, .plainText])

      guard let url = await picker(request, window).first else { return }

      await importFile(url)
    }
  }

  /// Reads a file off the main thread, with a bound, then hands its bytes to the catalog.
  func importFile(_ url: URL) async {
    let name = ContentBlockingRules.displayName(fromFile: url.lastPathComponent)

    let read = await Task.detached(priority: .userInitiated) {
      () -> Result<Data, ContentBlockingError> in
      do {
        guard
          let data = try ContentBlockingStorage.readBounded(
            url, maxBytes: ContentBlockingBounds.maxListBytes)
        else { return .failure(.unreadable("\(url.lastPathComponent) does not exist")) }

        return .success(data)
      } catch {
        return .failure(ContentBlockingError(error))
      }
    }.value

    do {
      let data = try read.get()
      let source = try await catalog.importList(data, name: name)
      let summary = await catalog.report(for: source)

      show(Self.importedNote(for: source, summary: summary))
    } catch {
      show(
        "Did not import \(url.lastPathComponent). "
          + (ContentBlockingError(error).errorDescription ?? ""))
    }
  }

  /// What the manager says after an import. One rule reads as one rule. A list made from filter
  /// text also says how many filters the conversion left out.
  static func importedNote(
    for source: ContentBlockingSource, summary: ConversionSummary? = nil
  ) -> String {
    let count = source.ruleCount

    return "Imported \(source.name) with \(count) \(count == 1 ? "rule" : "rules")."
      + Self.leftOut(summary)
  }

  private static func leftOut(_ summary: ConversionSummary?) -> String {
    guard let summary, summary.skippedFilters > 0 else { return "" }

    let count = summary.skippedFilters

    return " \(count) \(count == 1 ? "filter was" : "filters were") left out."
  }

  @objc private func subscribePressed() {
    guard !isBusy, let window else { return }

    let field = NSTextField(string: "")

    field.frame = NSRect(x: 0, y: 0, width: 360, height: 22)
    field.placeholderString = "https://example.com/rules.txt"
    field.setAccessibilityIdentifier("content-blocking-url-field")

    let alert = NSAlert()

    alert.messageText = "Subscribe to a list"
    alert.informativeText =
      "The address of a filter list or of a WebKit content rule list in JSON. uniterm fetches it "
      + "now, then checks for a newer one once a day."
    alert.accessoryView = field
    alert.addButton(withTitle: "Subscribe")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }

      let address = field.stringValue

      Task { @MainActor [weak self] in await self?.subscribe(to: address) }
    }
  }

  /// Subscribes to `address`, with the manager busy while the list is fetched and compiled.
  func subscribe(to address: String) async {
    guard !isBusy else { return }

    isBusy = true
    updateButtons()
    show("Fetching the list\u{2026}")

    defer {
      isBusy = false
      updateButtons()
    }

    do {
      let source = try await catalog.subscribe(address)
      let summary = await catalog.report(for: source)

      show(Self.subscribedNote(for: source, summary: summary))
    } catch {
      show("Did not subscribe. " + (ContentBlockingError(error).errorDescription ?? ""))
    }
  }

  /// What the manager says after a subscription. One rule reads as one rule.
  static func subscribedNote(
    for source: ContentBlockingSource, summary: ConversionSummary? = nil
  ) -> String {
    let count = source.ruleCount

    return "Subscribed to \(source.name) with \(count) \(count == 1 ? "rule" : "rules")."
      + Self.leftOut(summary)
  }

  @objc private func removePressed() {
    guard !isBusy, let row = selectedRow, !row.isBuiltIn else { return }

    isBusy = true
    updateButtons()

    Task { @MainActor [weak self] in
      guard let self else { return }

      defer {
        isBusy = false
        updateButtons()
      }

      do {
        try await catalog.remove(row.id)
        show("Removed \(row.source.name).")
      } catch {
        show(
          "Did not remove \(row.source.name). "
            + (ContentBlockingError(error).errorDescription ?? ""))
      }
    }
  }
}

extension ContentBlockingWindowController: NSTableViewDataSource, NSTableViewDelegate {
  public func numberOfRows(in tableView: NSTableView) -> Int {
    rows.count
  }

  public func tableView(
    _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
  ) -> NSView? {
    guard rows.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }

    let entry = rows[row]
    let text: String

    switch identifier.rawValue {
    case "name":
      text = entry.isBuiltIn ? "\(entry.source.name), built in" : entry.source.name

    case "rules":
      text = entry.source.ruleCount.formatted()

    case "size":
      text = ByteCountFormatter.string(
        fromByteCount: Int64(entry.source.byteCount), countStyle: .file)

    default:
      text = Self.statusText(for: entry)
    }

    let field = NSTextField(labelWithString: text)

    field.lineBreakMode = .byTruncatingTail
    field.toolTip = text
    field.setAccessibilityIdentifier("content-blocking-\(identifier.rawValue)-\(row)")

    return field
  }

  public func tableViewSelectionDidChange(_ notification: Notification) {
    refreshDetail()
    updateButtons()
  }
}
