import AppKit
import AppletKit
import BrowserModel
import UniformTypeIdentifiers

/// The browser-wide list manager. It shows every source and how it is doing, imports a WebKit rule
/// list from a file, and removes a source.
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
  private let removeButton = NSButton(title: "Remove", target: nil, action: nil)
  private let message = NSTextField(wrappingLabelWithString: "")
  private let sign = NSTextField(wrappingLabelWithString: "")
  private let emptyNote = NSTextField(
    wrappingLabelWithString:
      "No lists yet. Import a WebKit content rule list in JSON, and every browser pane blocks "
      + "with it on its next load.")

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
      contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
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

    for (identifier, title, width) in [
      ("name", "Name", 260.0), ("rules", "Rules", 80.0), ("size", "Size", 90.0),
      ("status", "Status", 150.0),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))

      column.title = title
      column.width = width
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

    message.textColor = .secondaryLabelColor
    message.setAccessibilityIdentifier("content-blocking-message")

    importButton.target = self
    importButton.action = #selector(importPressed)
    importButton.setAccessibilityIdentifier("content-blocking-import")

    removeButton.target = self
    removeButton.action = #selector(removePressed)
    removeButton.setAccessibilityIdentifier("content-blocking-remove")
    removeButton.isEnabled = false

    for view in [heading, scrollView, emptyNote, sign, message, importButton, removeButton] {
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

      emptyNote.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 8),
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
      importButton.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -8),
      importButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
    ])
  }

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

    updateButtons()
  }

  private var selectedRow: ContentBlockingCatalog.Row? {
    let index = tableView.selectedRow

    return rows.indices.contains(index) ? rows[index] : nil
  }

  private func updateButtons() {
    importButton.isEnabled = !isBusy && !catalog.isReadOnly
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
        directory: homeDirectory, allowsMultipleSelection: false, contentTypes: [.json])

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

      show(Self.importedNote(for: source))
    } catch {
      show(
        "Did not import \(url.lastPathComponent). "
          + (ContentBlockingError(error).errorDescription ?? ""))
    }
  }

  /// What the manager says after an import. One rule reads as one rule.
  static func importedNote(for source: ContentBlockingSource) -> String {
    let count = source.ruleCount

    return "Imported \(source.name) with \(count) \(count == 1 ? "rule" : "rules")."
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
      switch entry.status {
      case .compiling: text = "Preparing"
      case .ready: text = "Ready"
      case .failed(let reason): text = "Failed: \(reason)"
      }
    }

    let field = NSTextField(labelWithString: text)

    field.lineBreakMode = .byTruncatingTail
    field.toolTip = text
    field.setAccessibilityIdentifier("content-blocking-\(identifier.rawValue)-\(row)")

    return field
  }

  public func tableViewSelectionDidChange(_ notification: Notification) {
    updateButtons()
  }
}
