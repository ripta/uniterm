import AppKit
import AppletKit
import PDFKit
import Theme

/// What the pane shows now.
enum TextViewerBody: Equatable {
  /// A message in place of a document. It may offer the Open button, or the Reload button for a
  /// page that stopped.
  case message(String, offersOpen: Bool, offersReload: Bool)
  case pdf
  case text
  case markdown
}

/// The find actions a view's own find machinery would take. The pane takes them instead, so the
/// viewer's find bar answers and the system find pasteboard stays untouched.
enum BuiltInFindAction {
  case show
  case next
  case previous
  case useSelection

  /// Reads the `NSTextFinder.Action` tag a find menu item or `performFindPanelAction` carries.
  @MainActor
  init?(sender: Any?) {
    guard let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag else { return nil }

    switch NSTextFinder.Action(rawValue: tag) {
    case .showFindInterface?: self = .show
    case .nextMatch?: self = .next
    case .previousMatch?: self = .previous
    case .setSearchString?: self = .useSelection
    default: return nil
    }
  }
}

/// A PDF view that gives file drops to the pane instead of taking them.
final class DropThroughPDFView: PDFView {
  /// Called with an action the link policy refused, so the pane can say so.
  var onRefusedAction: ((PDFAction) -> Void)?

  /// Called for a find action sent down the responder chain.
  var onFindAction: ((BuiltInFindAction) -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    stopPageAnalysis()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    stopPageAnalysis()
  }

  /// Stops PDFKit from sending each page that shows to Vision for text recognition.
  ///
  /// That work can block its dispatch threads and never let them go. With 64 documents open it holds
  /// every thread the process may have, and nothing else in the app that needs one runs again.
  ///
  /// PDFKit has no public setting for this, so the key is checked first. On a system without it, the
  /// view keeps PDFKit's default.
  private func stopPageAnalysis() {
    guard responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")) else { return }

    setValue(false, forKey: "documentAnalysisEnabled")
  }

  @objc func performFindPanelAction(_ sender: Any?) {
    guard let action = BuiltInFindAction(sender: sender) else { return }

    onFindAction?(action)
  }

  override func performTextFinderAction(_ sender: Any?) {
    performFindPanelAction(sender)
  }

  /// Scrolls so `y` on `page` sits about a third of the way down the view. Going to the point
  /// itself puts it flush with the top edge, where it is clipped. With `clampedToPage`, a point near
  /// the top of the page shows the page top, so the reader sees the page from its start.
  func show(page: PDFPage, at y: CGFloat, clampedToPage: Bool) {
    let box = page.bounds(for: .cropBox)
    let margin = bounds.height * 0.33 / max(scaleFactor, 0.01)
    let top = clampedToPage ? min(y + margin, box.maxY) : y + margin

    go(to: PDFDestination(page: page, at: CGPoint(x: box.minX, y: top)))
  }

  override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

  override func perform(_ action: PDFAction) {
    guard LinkPolicy.allows(action) else {
      onRefusedAction?(action)
      return
    }

    super.perform(action)
  }
}

/// Holds the document views. It reports each layout pass after its own subviews have a frame, so
/// the pane can place a restored anchor once the document view has a size.
final class BodyHostView: NSView {
  var onLayout: (() -> Void)?

  /// True while the host holds the keyboard for a body that is gone, or for a pane asked to focus
  /// while it shows only a message. Only then can it become first responder, so AppKit never hands
  /// it the keyboard unasked. A click on a message or its margin goes up to the pane, which asks
  /// the viewer for focus.
  var isParking = false

  /// Holds the keyboard while one body is gone and the next has not shown, and while a focused pane
  /// shows only a message. It is no key view, so Tab never stops here, and it adopts no key
  /// protocol, so it delivers no key to a controller.
  override var acceptsFirstResponder: Bool { isParking }

  override var canBecomeKeyView: Bool { false }

  override func resignFirstResponder() -> Bool {
    isParking = false

    FocusTrace.log("the text viewer's body host gives up the keyboard")

    return super.resignFirstResponder()
  }

  /// A key that reaches the host while it parks the keyboard has nowhere to go, and it must not beep.
  override func keyDown(with event: NSEvent) {}

  override func layout() {
    super.layout()
    onLayout?()
  }
}

/// A text view that gives file drops to the pane instead of taking them.
final class DropThroughTextView: NSTextView {
  /// Called for a find action sent down the responder chain.
  var onFindAction: ((BuiltInFindAction) -> Void)?

  override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

  override func performFindPanelAction(_ sender: Any?) {
    guard let action = BuiltInFindAction(sender: sender) else { return }

    onFindAction?(action)
  }

  override func performTextFinderAction(_ sender: Any?) {
    performFindPanelAction(sender)
  }
}

/// The viewer's body: a PDF view, a text view in a scroll view, and a message that stands in for
/// them. It takes a dropped file anywhere in the pane, the PDF and the text included.
///
/// The text view uses TextKit 1, since only that layout draws `NSTextTable`. Its built-in find bar
/// and find panel are off. The pane owns find.
@MainActor
final class TextViewerView: NSView {
  var onOpen: (() -> Void)?
  var onReload: (() -> Void)?
  var onTryAgain: (() -> Void)?

  /// Gets the dropped files. Returns false to refuse them.
  var onDrop: (([URL]) -> Bool)?

  /// Called after each layout pass of the body, so the pane can place a restored anchor once the
  /// document view has a size.
  var onLayout: (() -> Void)? {
    get { bodyHost.onLayout }
    set { bodyHost.onLayout = newValue }
  }

  let pdfView = DropThroughPDFView()
  let scrollView = NSScrollView()
  let textView: DropThroughTextView
  private let messageLabel = NSTextField(wrappingLabelWithString: "")
  private let openButton = NSButton(title: "Open\u{2026}", target: nil, action: nil)
  private let reloadButton = NSButton(title: "Reload", target: nil, action: nil)
  private lazy var tryAgainButton = PaneActionButton(
    title: "Try Again", identifier: "text-viewer-try-again"
  ) { [weak self] in self?.onTryAgain?() }
  private(set) var markdownView: MarkdownView?
  let readWait = ReadWaitNotice()
  private let messageStack = NSStackView()
  private(set) var body = TextViewerBody.message("", offersOpen: false, offersReload: false)

  /// Offers Try Again under the message shown now. The next body takes the offer away.
  func offerTryAgain() {
    tryAgainButton.isHidden = false
  }

  let findBar = FindBarView()
  let sidebar = ContentsSidebarView()

  /// The tab's content: the document or the message, without the find bar and the sidebar.
  var documentArea: NSView { bodyHost }

  /// Holds the document views and the message. The find bar sits above it and the sidebar beside it.
  private let bodyHost = BodyHostView()
  private let mainColumn = NSStackView()
  private let layoutRow = NSStackView()

  override var isFlipped: Bool { true }

  /// The responder the next document takes the keyboard from once it shows.
  ///
  /// It is the body host once the host holds the keyboard. The host takes it for a pane asked to
  /// focus with no document to take it, and from a body that went. When the host could not take
  /// the keyboard, it is the responder that held it instead.
  ///
  /// A pane routed a file is focused before its document shows. A Markdown page that a message
  /// replaces leaves the keyboard with the host.
  ///
  /// The document takes the keyboard only from this same responder, so a focus the user moved
  /// meanwhile stays where it is. A pane nobody asked to focus never takes the keyboard.
  private weak var focusWaitsOn: NSResponder?
  private var focusWanted = false

  init() {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    layout.allowsNonContiguousLayout = true
    storage.addLayoutManager(layout)

    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    layout.addTextContainer(container)

    textView = DropThroughTextView(frame: .zero, textContainer: container)

    super.init(frame: .zero)

    wantsLayer = true
    registerForDraggedTypes([.fileURL])
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("text-viewer")

    pdfView.autoScales = true
    pdfView.displayMode = .singlePageContinuous
    pdfView.displaysPageBreaks = true
    pdfView.isHidden = true
    pdfView.translatesAutoresizingMaskIntoConstraints = false
    pdfView.setAccessibilityIdentifier("text-viewer-pdf")
    pdfView.unregisterDraggedTypes()

    textView.isEditable = false
    textView.isSelectable = true
    textView.isRichText = true
    textView.usesFindBar = false
    textView.usesFindPanel = false
    textView.isIncrementalSearchingEnabled = false
    textView.allowsUndo = false
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainerInset = NSSize(width: 24, height: 20)
    textView.setAccessibilityIdentifier("text-viewer-text")
    textView.unregisterDraggedTypes()

    scrollView.documentView = textView
    scrollView.hasVerticalScroller = true
    scrollView.drawsBackground = true
    scrollView.isHidden = true
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.setAccessibilityIdentifier("text-viewer-scroll")

    messageLabel.alignment = .center
    messageLabel.textColor = .secondaryLabelColor
    messageLabel.maximumNumberOfLines = 0
    messageLabel.setAccessibilityIdentifier("text-viewer-message")

    openButton.bezelStyle = .rounded
    openButton.target = self
    openButton.action = #selector(openPressed)
    openButton.setAccessibilityIdentifier("text-viewer-open")

    reloadButton.bezelStyle = .rounded
    reloadButton.target = self
    reloadButton.action = #selector(reloadPressed)
    reloadButton.setAccessibilityIdentifier("text-viewer-reload")

    messageStack.orientation = .vertical
    messageStack.alignment = .centerX
    messageStack.spacing = 12
    messageStack.translatesAutoresizingMaskIntoConstraints = false
    messageStack.addArrangedSubview(messageLabel)
    messageStack.addArrangedSubview(openButton)
    messageStack.addArrangedSubview(reloadButton)
    messageStack.addArrangedSubview(tryAgainButton)
    tryAgainButton.isHidden = true

    bodyHost.translatesAutoresizingMaskIntoConstraints = false
    bodyHost.addSubview(pdfView)
    bodyHost.addSubview(scrollView)
    bodyHost.addSubview(messageStack)
    readWait.translatesAutoresizingMaskIntoConstraints = false
    bodyHost.addSubview(readWait)

    NSLayoutConstraint.activate([
      readWait.centerXAnchor.constraint(equalTo: bodyHost.centerXAnchor),
      readWait.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor, constant: -12),
      readWait.leadingAnchor.constraint(greaterThanOrEqualTo: bodyHost.leadingAnchor, constant: 12),
      readWait.trailingAnchor.constraint(lessThanOrEqualTo: bodyHost.trailingAnchor, constant: -12),
      pdfView.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor),
      pdfView.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor),
      pdfView.topAnchor.constraint(equalTo: bodyHost.topAnchor),
      pdfView.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: bodyHost.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor),
      messageStack.centerXAnchor.constraint(equalTo: bodyHost.centerXAnchor),
      messageStack.centerYAnchor.constraint(equalTo: bodyHost.centerYAnchor),
      messageStack.leadingAnchor.constraint(
        greaterThanOrEqualTo: bodyHost.leadingAnchor, constant: 24),
      messageStack.trailingAnchor.constraint(
        lessThanOrEqualTo: bodyHost.trailingAnchor, constant: -24),
    ])

    findBar.translatesAutoresizingMaskIntoConstraints = false
    sidebar.translatesAutoresizingMaskIntoConstraints = false
    sidebar.isHidden = true

    mainColumn.orientation = .vertical
    mainColumn.spacing = 0
    mainColumn.alignment = .leading
    mainColumn.distribution = .fill
    mainColumn.translatesAutoresizingMaskIntoConstraints = false
    mainColumn.addArrangedSubview(findBar)
    mainColumn.addArrangedSubview(bodyHost)

    layoutRow.orientation = .horizontal
    layoutRow.spacing = 0
    layoutRow.alignment = .top
    layoutRow.distribution = .fill
    layoutRow.translatesAutoresizingMaskIntoConstraints = false
    layoutRow.addArrangedSubview(sidebar)
    layoutRow.addArrangedSubview(mainColumn)

    addSubview(layoutRow)

    NSLayoutConstraint.activate([
      layoutRow.leadingAnchor.constraint(equalTo: leadingAnchor),
      layoutRow.trailingAnchor.constraint(equalTo: trailingAnchor),
      layoutRow.topAnchor.constraint(equalTo: topAnchor),
      layoutRow.bottomAnchor.constraint(equalTo: bottomAnchor),
      sidebar.heightAnchor.constraint(equalTo: layoutRow.heightAnchor),
      mainColumn.heightAnchor.constraint(equalTo: layoutRow.heightAnchor),
      findBar.leadingAnchor.constraint(equalTo: mainColumn.leadingAnchor),
      findBar.trailingAnchor.constraint(equalTo: mainColumn.trailingAnchor),
      bodyHost.leadingAnchor.constraint(equalTo: mainColumn.leadingAnchor),
      bodyHost.trailingAnchor.constraint(equalTo: mainColumn.trailingAnchor),
    ])

    show(.message("", offersOpen: false, offersReload: false))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// True when the first responder sits inside `view`.
  private func keyboard(isIn view: NSView?) -> Bool {
    guard let view, let holder = window?.firstResponder as? NSView else { return false }

    return holder === view || holder.isDescendant(of: view)
  }

  /// Hiding or removing the view that holds the keyboard lets AppKit pass it to the next key view,
  /// which can be a neighbor pane. The body host takes it first, and the next body that shows takes
  /// it from there. A keyboard that is anywhere else is never touched, so a user's move stays.
  ///
  /// Each outcome is logged, since a key that reaches a neighbor pane after a page stops leaves no
  /// other record of whether the keyboard was parked.
  private func parkKeyboard(ifHeldBy views: [NSView?]) {
    guard views.contains(where: { keyboard(isIn: $0) }) else {
      FocusTrace.log(
        "the text viewer leaves the keyboard where it is as its body changes. "
          + FocusTrace.describe(window: window))
      return
    }

    parkKeyboard()
  }

  /// Puts the keyboard on the body host, and the next document that shows takes it from there.
  /// Returns false when the window would not move the keyboard.
  @discardableResult
  private func parkKeyboard() -> Bool {
    bodyHost.isParking = true

    guard window?.makeFirstResponder(bodyHost) == true else {
      bodyHost.isParking = false
      FocusTrace.log(
        "the text viewer could not park the keyboard on its body host. "
          + FocusTrace.describe(window: window))
      return false
    }

    FocusTrace.log("the text viewer parks the keyboard on its body host")

    focusWanted = true
    focusWaitsOn = bodyHost

    return true
  }

  func show(_ body: TextViewerBody) {
    parkKeyboard(ifHeldBy: [
      body == .pdf ? nil : pdfView, body == .text ? nil : scrollView,
      body == .markdown ? nil : markdownView,
    ])

    self.body = body
    tryAgainButton.isHidden = true

    pdfView.isHidden = body != .pdf
    scrollView.isHidden = body != .text
    markdownView?.isHidden = body != .markdown

    if case .message(let text, let offersOpen, let offersReload) = body {
      messageStack.isHidden = false
      messageLabel.stringValue = text
      messageLabel.isHidden = text.isEmpty
      openButton.isHidden = !offersOpen
      reloadButton.isHidden = !offersReload
    } else {
      messageStack.isHidden = true
    }

    if case .message = body { return }

    if focusWanted {
      focusWanted = false

      let takes = focusWaitsOn.map { window?.firstResponder === $0 } ?? false

      FocusTrace.log(
        "a text viewer's document shows with focus wanted. It waited on "
          + "\(FocusTrace.describe(focusWaitsOn)), so it \(takes ? "takes" : "leaves") the "
          + "keyboard. " + FocusTrace.describe(window: window))

      if takes { focusBody() }
    }
  }

  /// Takes the Markdown page out and ends its web content process.
  func removeMarkdown(parkingKeyboard: Bool = true) {
    if parkingKeyboard { parkKeyboard(ifHeldBy: [markdownView]) }

    markdownView?.close()
    markdownView?.removeFromSuperview()
    markdownView = nil
  }

  /// Puts the Markdown page in the pane. The web view is built when the first Markdown document
  /// opens, so a PDF or RTF pane never starts a web content process.
  func install(markdown view: MarkdownView) {
    markdownView?.removeFromSuperview()
    markdownView = view

    view.translatesAutoresizingMaskIntoConstraints = false
    view.isHidden = body != .markdown

    bodyHost.addSubview(view, positioned: .below, relativeTo: messageStack)

    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor),
      view.topAnchor.constraint(equalTo: bodyHost.topAnchor),
      view.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor),
    ])
  }

  /// Puts a Markdown page in the pane that renders a document the user cannot see yet. It sits
  /// under every other view, in the window, and not hidden. A web view that is hidden is throttled,
  /// and a render that waits on that would take longer than the page it replaces.
  func installStandby(_ view: MarkdownView) {
    view.isStandby = true
    view.translatesAutoresizingMaskIntoConstraints = false
    view.isHidden = false

    bodyHost.addSubview(view, positioned: .below, relativeTo: nil)

    NSLayoutConstraint.activate([
      view.leadingAnchor.constraint(equalTo: bodyHost.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: bodyHost.trailingAnchor),
      view.topAnchor.constraint(equalTo: bodyHost.topAnchor),
      view.bottomAnchor.constraint(equalTo: bodyHost.bottomAnchor),
    ])
  }

  /// Takes the standby page out and ends its web content process.
  func removeStandby(_ view: MarkdownView) {
    view.close()
    view.removeFromSuperview()
  }

  /// Makes the standby page the pane's page. The page it replaces is closed. Returns true when
  /// that page held the keyboard, which the caller gives to the new page once it shows.
  func promote(standby view: MarkdownView) -> Bool {
    let old = markdownView
    let held = (window?.firstResponder as? NSView).flatMap { holder in
      old.map { holder.isDescendant(of: $0) }
    }

    view.removeFromSuperview()
    view.isStandby = false
    install(markdown: view)

    if old !== view {
      old?.close()
      old?.removeFromSuperview()
    }

    return held ?? false
  }

  func focusBody() {
    focusWanted = false

    switch body {
    case .pdf: window?.makeFirstResponder(pdfView)
    case .text: window?.makeFirstResponder(textView)
    case .markdown: markdownView?.focusPage()
    case .message:
      // The pane asked for the keyboard, so it holds it now, as a pane that shows a document
      // does. Left with the responder that had it, the keyboard stays in the pane the user left,
      // and the window's focus mark follows it back there.
      if parkKeyboard() { return }

      focusWanted = true
      focusWaitsOn = window?.firstResponder

      FocusTrace.log(
        "a text viewer with no document wants the keyboard. It waits on the responder now. "
          + FocusTrace.describe(window: window))
    }
  }

  /// A document is laid out for paper, so its page stays white and keeps its own text colors. The
  /// theme colors the surround and the messages.
  func apply(_ palette: ThemePalette) {
    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    layer?.backgroundColor = palette[.base].cgColor
    scrollView.backgroundColor = palette[.mantle].nsColor
    textView.backgroundColor = .white
    pdfView.backgroundColor = palette[.mantle].nsColor
    messageLabel.textColor = palette.secondaryText.nsColor
    markdownView?.apply(palette)
    readWait.apply(palette)
    findBar.apply(palette)
    sidebar.apply(palette)
  }

  /// Shows or hides the contents sidebar.
  func setSidebar(visible: Bool) {
    sidebar.isHidden = !visible
  }

  @objc private func openPressed() {
    onOpen?()
  }

  @objc private func reloadPressed() {
    onReload?()
  }

  // MARK: Drop

  private func droppedFiles(_ sender: any NSDraggingInfo) -> [URL] {
    let objects = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])

    return (objects as? [URL]) ?? []
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    droppedFiles(sender).isEmpty ? [] : .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    onDrop?(droppedFiles(sender)) ?? false
  }
}
