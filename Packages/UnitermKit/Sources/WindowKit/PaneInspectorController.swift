import AppKit
import AppletKit
import Foundation

/// The panel itself. It floats above the app's windows, never takes key status, and hides when the
/// app is inactive.
///
/// A key window that resigns key tells its terminal surfaces that they lost focus, and a program
/// that watches focus reports acts on it. The panel therefore refuses key and main status, and the
/// controller shows it with `orderFront`, never `makeKeyAndOrderFront`. It holds no text view that
/// a click could select, since a selectable text view wants first responder.
final class PaneInspectorPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// A button that acts on the click that reaches it, though its window is never key.
private final class FirstClickButton: NSButton {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A vertical stack whose first row sits at the top of a scrolling document.
private final class FlippedStack: NSStackView {
  override var isFlipped: Bool { true }
}

/// Owns the Pane Inspector: the panel, its model, and its Copy controls.
///
/// The app delegate owns one, as it owns the Controllers window. The window menu and the palette
/// toggle it through one command whose title never changes, so a user's App Shortcuts remap of it
/// keeps matching.
@MainActor
public final class PaneInspectorController {
  static let panelIdentifier = "pane-inspector"

  private let model: PaneInspectorModel
  private let copier: InspectorCopier
  let picker: PanePicker
  private var panel: PaneInspectorPanel?
  private var stack: FlippedStack?
  private var scroll: NSScrollView?
  private var pickButton: NSButton?
  private var followButton: NSButton?
  private var observers: [NSObjectProtocol] = []
  private var appIsActive: Bool

  private(set) var isShown = false

  /// True while the model observes and polls: the panel is open and the app is active.
  var isPolling: Bool { model.isActive }

  var shownPanel: NSPanel? { panel }

  /// Reads the target now, as the poll does. A test drives it without a timer.
  func refreshNow() { model.read() }

  /// The sections the user opened or closed by hand, over the selected tab's default.
  private var expansion: [String: Bool] = [:]

  /// The undo-only part of each field, encoded off the main thread under the cap. A part is encoded
  /// once for as long as it stays equal, and a result for a part that changed meanwhile is dropped.
  /// A failed encode keeps its entry, so it is not tried again on every redraw. Everything here is
  /// released when the panel hides.
  private struct UndoEntry {
    let state: AppletUndoState
    var result: BudgetedJSON?
    var failed = false
  }

  private var undo: [String: UndoEntry] = [:]
  private var undoTasks: [String: Task<Void, Never>] = [:]

  /// The row drawn for each field, kept while its source stays equal so a redraw escapes and lays
  /// out only the fields that changed.
  private var rows: [String: (field: InspectorField, view: NSView)] = [:]

  /// Draws are counted so a test can show that an unchanged read draws nothing.
  private(set) var drawCount = 0

  /// `pasteboard` is where Copy writes. A test passes a private one.
  public convenience init(windows: WindowSet, pasteboard: NSPasteboard = .general) {
    self.init(windows: windows, pasteboard: pasteboard, appIsActive: NSApp?.isActive ?? true)
  }

  /// `appIsActive` is the app's state when the controller is made. A test names it, since a test
  /// host is not the active app.
  init(
    windows: WindowSet, pasteboard: NSPasteboard, appIsActive: Bool, picker: PanePicker? = nil
  ) {
    model = PaneInspectorModel(windows: windows)
    copier = InspectorCopier(pasteboard: pasteboard)
    self.appIsActive = appIsActive
    self.picker = picker ?? PanePicker(environment: .live(windows: windows))

    model.onChange = { [weak self] in self?.draw() }

    if picker == nil {
      self.picker.environment.panelWindowNumber = { [weak self] in
        guard let panel = self?.panel, panel.isVisible else { return nil }

        return panel.windowNumber
      }
    }

    self.picker.onPick = { [weak self] pick in self?.picked(pick) }
    self.picker.onEnd = { [weak self] in self?.syncHeader() }

    let center = NotificationCenter.default

    observers.append(
      center.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.activationChanged(false) } })
    observers.append(
      center.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.activationChanged(true) } })
  }

  /// Opens the panel, or closes it when it is open.
  public func toggle() {
    isShown ? close() : open()
  }

  public func open() {
    let panel = makePanelIfNeeded()

    isShown = true
    panel.orderFront(nil)
    syncActivity()
  }

  public func close() {
    isShown = false
    panel?.orderOut(nil)
    syncActivity()
  }

  /// The model runs only while the panel can be seen: open, and the app active, since the panel
  /// hides when the app is inactive.
  private func syncActivity() {
    model.setActive(isShown && appIsActive)

    if model.isActive {
      if stack?.arrangedSubviews.isEmpty == true { draw() }
    } else {
      picker.end(forgettingPresses: !appIsActive)
      releaseRetained()
    }
  }

  // MARK: Pick mode

  private func picked(_ pick: PanePick) {
    if let tab = pick.tab { expansion[PaneInspection.tabSectionID(tab)] = nil }

    model.pick(window: pick.window, pane: pick.pane, tab: pick.tab)
    readAndShowTarget()
  }

  /// Reads the target now and draws. A pick of the pane already shown reads an equal inspection and
  /// draws nothing, though the line that says what the panel does has changed.
  private func readAndShowTarget() {
    let drawn = drawCount

    model.read()

    if drawCount == drawn { draw() }

    syncHeader()
  }

  @objc private func pickPressed(_ sender: NSButton) {
    if picker.isArmed {
      picker.end()
    } else {
      picker.start()
    }

    syncHeader()
  }

  @objc private func followPressed(_ sender: NSButton) {
    model.follow()
    readAndShowTarget()
  }

  /// The target button reads on while pick mode runs. The follow toggle is on while following. It
  /// can only be turned on, and it is off and disabled only while a pick holds the target.
  private func syncHeader() {
    let armed = picker.isArmed

    pickButton?.state = armed ? .on : .off
    pickButton?.setAccessibilityValue(armed ? "on" : "off")
    pickButton?.setAccessibilityLabel(armed ? "Stop picking" : "Pick a pane or tab")

    var following = true

    if case .picked = model.target { following = false }

    followButton?.state = following ? .on : .off
    followButton?.isEnabled = !following
    followButton?.setAccessibilityValue(following ? "on" : "off")
  }

  /// A hidden panel holds no drawn text, no encoded part, and no running encode.
  private func releaseRetained() {
    for task in undoTasks.values { task.cancel() }

    undoTasks = [:]
    undo = [:]
    rows = [:]

    guard let stack else { return }

    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  /// Waits for the encodes that run now. A test awaits it instead of the clock.
  func settleUndo() async {
    for task in Array(undoTasks.values) { await task.value }
  }

  private func activationChanged(_ active: Bool) {
    appIsActive = active
    syncActivity()
  }

  // MARK: Building

  private func makePanelIfNeeded() -> PaneInspectorPanel {
    if let panel { return panel }

    let panel = PaneInspectorPanel(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
      styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
      backing: .buffered, defer: true)

    panel.title = "Pane Inspector"
    panel.identifier = NSUserInterfaceItemIdentifier(Self.panelIdentifier)
    panel.setAccessibilityIdentifier(Self.panelIdentifier)
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
    panel.minSize = NSSize(width: 360, height: 240)
    panel.setFrameAutosaveName("")

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true

    let stack = FlippedStack()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
    stack.translatesAutoresizingMaskIntoConstraints = false

    scroll.documentView = stack

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
    ])

    let pick = FirstClickButton(title: "Pick", target: self, action: #selector(pickPressed(_:)))

    pick.setButtonType(.pushOnPushOff)
    pick.bezelStyle = .rounded
    pick.image = NSImage(systemSymbolName: "scope", accessibilityDescription: nil)
    pick.imagePosition = .imageLeading
    pick.toolTip = "Click a pane or a tab to inspect it. Esc cancels."
    pick.setAccessibilityIdentifier("inspector-pick")

    let follow = FirstClickButton(
      title: "Follow focus", target: self, action: #selector(followPressed(_:)))

    follow.setButtonType(.switch)
    follow.toolTip = "Show the focused pane again"
    follow.setAccessibilityIdentifier("inspector-follow")

    let header = NSStackView(views: [pick, follow])

    header.orientation = .horizontal
    header.spacing = 12
    header.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 12)
    header.translatesAutoresizingMaskIntoConstraints = false

    scroll.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()

    container.addSubview(header)
    container.addSubview(scroll)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: container.topAnchor),
      header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      header.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])

    panel.contentView = container
    pickButton = pick
    followButton = follow

    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: panel, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.isShown = false
          self?.syncActivity()
        }
      })

    self.panel = panel
    self.stack = stack
    self.scroll = scroll

    if let visible = NSScreen.main?.visibleFrame {
      panel.setFrameTopLeftPoint(
        NSPoint(x: visible.maxX - panel.frame.width - 16, y: visible.maxY - 16))
    } else {
      panel.center()
    }

    return panel
  }

  // MARK: Drawing

  private func draw() {
    guard let stack, let scroll else { return }

    drawCount += 1

    let offset = scroll.contentView.bounds.origin

    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }

    let inspection = model.inspection

    func add(_ view: NSView) {
      stack.addArrangedSubview(view)

      if view is NSStackView || view is NSTextField {
        view.widthAnchor.constraint(
          equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)
        ).isActive = true
      }
    }

    syncHeader()

    add(note(Self.targetLine(model.target), identifier: "inspector-target"))

    switch inspection.state {
    case .noWindow:
      add(note("No window is open, so there is no pane to inspect.", identifier: "inspector-state"))

    case .gone(let window, let pane):
      add(
        note(
          "The inspected pane is gone: window \(window), pane \(pane.rawValue). The panel shows "
            + "no other pane until it follows focus again.", identifier: "inspector-state"))

    case .shown:
      for section in inspection.sections { add(sectionView(section)) }
    }

    let live = Set(inspection.sections.flatMap(\.fields).map(\.id))

    rows = rows.filter { live.contains($0.key) }

    scroll.contentView.scroll(to: offset)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  static func targetLine(_ target: PaneInspectorModel.Target) -> String {
    switch target {
    case .following: return "Following the focused pane of the window used last"
    case .picked(_, _, let tab):
      return tab == nil ? "Showing the picked pane" : "Showing the picked tab"
    }
  }

  private func note(_ text: String, identifier: String) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)

    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    field.textColor = .secondaryLabelColor
    field.setAccessibilityIdentifier(identifier)

    return field
  }

  private func sectionView(_ section: InspectorSection) -> NSView {
    let body = NSStackView()
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = 4

    let isOpen = !section.isCollapsible || (expansion[section.id] ?? section.startsExpanded)

    let header: NSView

    if section.isCollapsible {
      let button = FirstClickButton(
        title: section.heading, target: self, action: #selector(toggleSection(_:)))

      button.image = NSImage(
        systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
      button.imagePosition = .imageLeading
      button.isBordered = false
      button.alignment = .left
      button.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      button.identifier = NSUserInterfaceItemIdentifier(section.id)
      button.setAccessibilityIdentifier("inspector-section-\(section.id)")
      button.setAccessibilityLabel(section.heading)
      button.setAccessibilityValue(isOpen ? "expanded" : "collapsed")

      header = button
    } else {
      let label = NSTextField(labelWithString: section.heading)

      label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      label.setAccessibilityIdentifier("inspector-section-\(section.id)")

      header = label
    }

    body.addArrangedSubview(header)

    if isOpen {
      for field in section.fields {
        let row = fieldRow(field)

        body.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
      }
    }

    return body
  }

  @objc private func toggleSection(_ sender: NSButton) {
    guard let id = sender.identifier?.rawValue else { return }

    let current = expansion[id] ?? inspectionStartsExpanded(id)

    expansion[id] = !current
    draw()
  }

  private func inspectionStartsExpanded(_ id: String) -> Bool {
    model.inspection.sections.first { $0.id == id }?.startsExpanded ?? false
  }

  private func fieldRow(_ field: InspectorField) -> NSView {
    if let kept = rows[field.id], kept.field == field { return kept.view }

    let row = makeRow(field)

    rows[field.id] = (field, row)

    return row
  }

  private func makeRow(_ field: InspectorField) -> NSView {
    let label = NSTextField(wrappingLabelWithString: field.label)

    label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    label.textColor = .secondaryLabelColor
    label.setAccessibilityIdentifier("inspector-label-\(field.id)")
    label.widthAnchor.constraint(equalToConstant: 128).isActive = true
    label.setContentHuggingPriority(.required, for: .horizontal)

    let shown = drawn(field)

    let value = NSTextField(wrappingLabelWithString: shown.text.isEmpty ? " " : shown.text)

    value.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    value.lineBreakMode = .byCharWrapping
    value.isSelectable = false
    value.setAccessibilityIdentifier("inspector-value-\(field.id)")
    value.setAccessibilityLabel(field.label)
    value.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
    value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let column = NSStackView(views: [value])

    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 2
    column.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

    if shown.cutBytes > 0 {
      let cut = note(
        "\(shown.cutBytes) bytes cut from this view. Copy copies the whole value.",
        identifier: "inspector-cut-\(field.id)")

      column.addArrangedSubview(cut)
    }

    let row = NSStackView(views: [label, column])

    row.orientation = .horizontal
    row.alignment = .top
    row.spacing = 8
    row.distribution = .fill

    if Self.isCopyable(field.value) {
      let copy = FirstClickButton(
        image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy")
          ?? NSImage(), target: self, action: #selector(copyField(_:)))

      copy.isBordered = false
      copy.toolTip = "Copy the full value of \(field.label)"
      copy.setAccessibilityLabel("Copy \(field.label)")
      copy.setAccessibilityIdentifier("inspector-copy-\(field.id)")
      copy.identifier = NSUserInterfaceItemIdentifier(field.id)
      copy.setContentHuggingPriority(.required, for: .horizontal)

      row.addArrangedSubview(copy)
    }

    return row
  }

  static func isCopyable(_ value: InspectorField.Value) -> Bool {
    if case .note = value { return false }

    return true
  }

  @objc private func copyField(_ sender: NSButton) {
    guard let id = sender.identifier?.rawValue,
      let field = model.inspection.sections.lazy.flatMap(\.fields).first(where: { $0.id == id })
    else { return }

    copier.copy(field.value)
  }

  /// What a field draws now. An undo-only part draws a placeholder until its encode finishes.
  private func drawn(_ field: InspectorField) -> InspectedText {
    switch field.value {
    case .text(let text), .note(let text): return InspectorText.plain(text)
    case .json(let value): return InspectorText.json(value)
    case .bytes(let data): return InspectorText.bytes(data)

    case .undo(let state):
      if let kept = undo[field.id], kept.state == state {
        if kept.failed { return InspectedText(text: "This part could not be encoded.") }

        guard let result = kept.result else { return InspectedText(text: "Encoding\u{2026}") }

        var shown = InspectorText.json(result.value)

        shown.cutBytes += result.cutBytes

        return shown
      }

      undo[field.id] = UndoEntry(state: state)
      encodeUndo(field.id, state)

      return InspectedText(text: "Encoding\u{2026}")
    }
  }

  private func encodeUndo(_ id: String, _ state: AppletUndoState) {
    undoTasks[id]?.cancel()

    undoTasks[id] = Task { @MainActor [weak self] in
      let result = await Task.detached(priority: .userInitiated) {
        try? state.json(budget: InspectorText.cap)
      }.value

      guard let self, model.isActive, !Task.isCancelled, var kept = undo[id], kept.state == state
      else { return }

      kept.result = result
      kept.failed = result == nil
      undo[id] = kept
      undoTasks[id] = nil
      rows[id] = nil

      draw()
    }
  }
}
