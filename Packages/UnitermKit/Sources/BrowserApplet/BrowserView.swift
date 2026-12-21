import AppKit
import AppletKit
import Theme
import WebKit

/// The browser pane's own view: a toolbar with back, forward, and reload buttons and an address
/// bar, above the page.
///
/// The view holds no browsing state. The applet tells it what to show, and it reports what the user
/// did.
@MainActor
final class BrowserView: NSView, NSTextFieldDelegate {
  let backButton = BrowserView.makeButton(
    symbol: "chevron.left", label: "Back", identifier: "browser-back")
  let forwardButton = BrowserView.makeButton(
    symbol: "chevron.right", label: "Forward", identifier: "browser-forward")
  let reloadButton = BrowserView.makeButton(
    symbol: "arrow.clockwise", label: "Reload", identifier: "browser-reload")
  let addressField = NSTextField()

  /// Warns that the page is not fully secure. While hidden it takes no room in the toolbar.
  let securityIcon = NSImageView()

  /// The profile every browser pane shows. There is one store, so every pane shows the default
  /// profile. The button opens a popover that names it. The popover has no controls, since a second
  /// profile is a decision for the user.
  static let profileName = "Default Profile"
  let profileButton = BrowserView.makeButton(
    symbol: "person.crop.circle", label: "Profile: \(BrowserView.profileName)",
    identifier: "browser-profile")
  let profilePopover = ProfilePopover(profileName: BrowserView.profileName)

  /// Turns content blocking off or on for the selected tab. The button shows the tab's state, and
  /// the tooltip says what a press does.
  let blockingButton = BrowserView.makeButton(
    symbol: "shield.lefthalf.filled", label: "Content Blocking", identifier: "browser-blocking")

  var onBack: () -> Void = {}
  var onForward: () -> Void = {}
  var onReload: () -> Void = {}
  var onToggleBlocking: () -> Void = {}

  /// The user pressed Return in the address bar with this text.
  var onSubmit: (String) -> Void = { _ in }

  /// Covers the page when the tab could not load one. It sits above whichever web view shows.
  let errorPage = BrowserErrorView()

  /// Shows one JavaScript dialog over the page, inside the pane.
  let dialogView = BrowserDialogView()

  /// Covers the page while a controller has it paused, and explains a debugger that stopped.
  let pauseView = BrowserPauseView()

  /// Stands in for a page that cannot answer while no card covers it. See `PageWaitNote`.
  let waitNote = PageWaitNote()

  /// What keeps `page` from answering, as the user may be told it, or nil while it answers. The
  /// applet answers at each call, from what it knows of every pane's dialogs, so this view holds
  /// no browsing state and nothing that can go stale. See `PageWaits`.
  var pageWaitsOn: (NSView) -> PageBlock? = { _ in nil }

  /// Posts a layout change that names the element now in the page's place. A test records it.
  var postLayoutChange: (NSView) -> Void = { element in
    NSAccessibility.post(
      element: element, notification: .layoutChanged, userInfo: [.uiElements: [element]])
  }

  /// What the last layout change named, so a check that changes nothing posts nothing.
  private var announcedStandIn: StandIn = .page

  /// The user chose Load over HTTP on the error page.
  var onLoadOverHTTP: () -> Void = {}

  /// The user dropped files on the tab bar or the toolbar.
  var onDropFiles: ([URL]) -> Void = { _ in }

  /// The strip of tabs above the toolbar. The applet hides it while it has one tab.
  let tabBar = AppletTabBar()

  /// The strip that holds the controls. It is a plain view around the stack, since a stack view's own
  /// vertical edge insets sit at a priority just under its hugging priority, so the stack ignores
  /// them and shrinks to the field's height. Here the padding is a required constraint.
  let toolbar = NSView()
  private static let verticalPadding: CGFloat = 6
  private static let horizontalPadding: CGFloat = 8
  private let controls = NSStackView()
  private var tabBarHeight: NSLayoutConstraint?
  private var controlsTrailing: NSLayoutConstraint?

  /// How far in from the trailing edge the host's control badge reaches. The tab bar and the
  /// toolbar's trailing button stay clear of it.
  var badgeReach: CGFloat = 0 {
    didSet {
      tabBar.trailingReserve = badgeReach
      controlsTrailing?.constant = -(Self.horizontalPadding + badgeReach)
    }
  }

  private var page: NSView?

  /// Holds the page's web view and whatever WebKit puts beside it, below the toolbar. Each page gets
  /// one of its own. Only the pane's view tree keeps it, so taking it out of the pane ends it. See
  /// `show(page:)`.
  private weak var pageSlot: PageSlot?
  private var palette = ThemePalette.latte
  private(set) var addressIsInvalid = false

  /// What the address bar shows when the user is not editing it.
  private var shownAddress = ""

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true

    addressField.placeholderString = "Enter address"
    addressField.bezelStyle = .roundedBezel
    addressField.lineBreakMode = .byTruncatingTail
    addressField.usesSingleLineMode = true
    addressField.delegate = self
    addressField.setAccessibilityIdentifier("browser-address")
    addressField.setAccessibilityLabel("Address")
    addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)

    securityIcon.image = NSImage(
      systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Not secure")
    securityIcon.setAccessibilityIdentifier("browser-security")
    securityIcon.setAccessibilityLabel("Not secure")
    securityIcon.setAccessibilityHelp("This page is not fully secure.")
    securityIcon.setAccessibilityElement(true)
    securityIcon.setAccessibilityRole(.image)
    securityIcon.toolTip = "Not secure"
    securityIcon.isHidden = true
    securityIcon.setContentHuggingPriority(.required, for: .horizontal)

    profileButton.target = self
    profileButton.action = #selector(showProfile)
    profileButton.setContentHuggingPriority(.required, for: .horizontal)

    backButton.target = self
    backButton.action = #selector(back)
    forwardButton.target = self
    forwardButton.action = #selector(forward)
    reloadButton.target = self
    reloadButton.action = #selector(reload)
    blockingButton.target = self
    blockingButton.action = #selector(toggleBlocking)
    blockingButton.setContentHuggingPriority(.required, for: .horizontal)
    show(blockingBypassed: false)

    controls.orientation = .horizontal
    controls.alignment = .centerY
    controls.spacing = 6
    controls.setViews(
      [
        backButton, forwardButton, reloadButton, securityIcon, addressField, blockingButton,
        profileButton,
      ],
      in: .leading)
    controls.setHuggingPriority(.required, for: .vertical)
    controls.setClippingResistancePriority(.required, for: .vertical)
    controls.translatesAutoresizingMaskIntoConstraints = false

    toolbar.addSubview(controls)
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    toolbar.setAccessibilityElement(true)
    toolbar.setAccessibilityRole(.group)
    toolbar.setAccessibilityIdentifier("browser-toolbar")

    tabBar.translatesAutoresizingMaskIntoConstraints = false
    tabBar.isHidden = true

    dialogView.translatesAutoresizingMaskIntoConstraints = false
    pauseView.translatesAutoresizingMaskIntoConstraints = false

    waitNote.translatesAutoresizingMaskIntoConstraints = false
    waitNote.block = { [weak self] in self?.pageBlock }
    waitNote.standsIn = { [weak self] in self?.standIn == .note }

    errorPage.translatesAutoresizingMaskIntoConstraints = false
    errorPage.onLoadOverHTTP = { [weak self] in self?.onLoadOverHTTP() }
    errorPage.onReload = { [weak self] in self?.onReload() }

    addSubview(waitNote)
    addSubview(tabBar)
    addSubview(toolbar)

    let height = tabBar.heightAnchor.constraint(equalToConstant: 0)
    tabBarHeight = height

    let controlsEdge = controls.trailingAnchor.constraint(
      equalTo: toolbar.trailingAnchor, constant: -Self.horizontalPadding)

    controlsTrailing = controlsEdge

    NSLayoutConstraint.activate([
      tabBar.topAnchor.constraint(equalTo: topAnchor),
      tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
      tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),
      height,
      toolbar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
      toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
      controls.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: Self.verticalPadding),
      controls.bottomAnchor.constraint(
        equalTo: toolbar.bottomAnchor, constant: -Self.verticalPadding),
      controls.leadingAnchor.constraint(
        equalTo: toolbar.leadingAnchor, constant: Self.horizontalPadding),
      controlsEdge,
      waitNote.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      waitNote.leadingAnchor.constraint(equalTo: leadingAnchor),
      waitNote.trailingAnchor.constraint(equalTo: trailingAnchor),
      waitNote.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
      Self.yielding(waitNote.bottomAnchor.constraint(equalTo: bottomAnchor)),
    ])

    setAccessibilityIdentifier("browser")
    setAccessibilityElement(true)
    setAccessibilityRole(.group)

    registerForDraggedTypes([.fileURL])

    apply(palette)
  }

  // MARK: Dropped files

  /// Whether a drop at `point`, in this view's coordinates, opens files.
  ///
  /// Only the tab bar and the toolbar take one.
  ///
  /// The page is WebKit's. The web view registers for file drops itself, for a page's upload
  /// field, so a drop on it reaches the web view.
  ///
  /// A drop on a view over the page, such as the error page, reaches this view and is refused.
  func acceptsFileDrop(at point: NSPoint) -> Bool {
    [tabBar, toolbar].contains { !$0.isHidden && $0.frame.contains(point) }
  }

  /// The local files on a pasteboard, in order. Anything that is not a file URL is left out.
  static func droppedFiles(on pasteboard: NSPasteboard) -> [URL] {
    let read = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])

    return (read as? [URL] ?? []).filter(\.isFileURL)
  }

  /// Opens the files of a drop at `point`. It returns false when the point takes no drop or the
  /// pasteboard holds no file.
  func dropFiles(from pasteboard: NSPasteboard, at point: NSPoint) -> Bool {
    guard acceptsFileDrop(at: point) else { return false }

    let files = Self.droppedFiles(on: pasteboard)

    guard !files.isEmpty else { return false }

    onDropFiles(files)

    return true
  }

  private func dropOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
    acceptsFileDrop(at: convert(sender.draggingLocation, from: nil)) ? .copy : []
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    dropOperation(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    dropOperation(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    dropFiles(from: sender.draggingPasteboard, at: convert(sender.draggingLocation, from: nil))
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not used")
  }

  /// A pane too short for the toolbar keeps the toolbar whole and lets the page run off the bottom.
  /// The page's bottom edge yields for that reason, and the toolbar's padding never does.
  private static func yielding(_ constraint: NSLayoutConstraint) -> NSLayoutConstraint {
    constraint.priority = NSLayoutConstraint.Priority(999)
    return constraint
  }

  /// Puts `webView` below the toolbar. A view the pane already shows stays where it is, and so
  /// does one WebKit holds in its own fullscreen window, since a tab closed in the background
  /// reaches this for the selected tab's view. Taking another view off screen ends its page's
  /// fullscreen in the same turn.
  ///
  /// The web view fills a slot of its own by its autoresizing mask, and the slot holds no
  /// constraint. WebKit saves every constraint the web view's superview holds when a page enters
  /// fullscreen, and activates them again when the exit finishes. A constraint does not keep the
  /// views it names alive, and the exit can finish after a closed tab's web view is gone. Activating
  /// one then messaged the freed web view, and the app crashed. With nothing saved, WebKit has
  /// nothing to activate.
  ///
  /// The slot goes with its page. WebKit puts the web view back beside the placeholder it left in the
  /// slot, so an exit that finishes late cannot put an old page under the one the pane shows now. The
  /// placeholder also says when the exit has ended. See `BrowserWebView.removeFromPane()`.
  func show(page webView: NSView) {
    if page === webView {
      if let pageSlot, webView.superview === pageSlot { return }

      if let held = webView as? WKWebView, held.fullscreenState != .notInFullscreen,
        held.window != nil
      {
        return
      }
    }

    // A page the pane takes back is not leaving it. WebKit put the view nowhere, as when a page dialog
    // ends a fullscreen, and nobody asked the page to leave.
    if let old = page, old !== webView {
      if let browser = old as? BrowserWebView {
        browser.removeFromPane()
      } else {
        old.removeFromSuperview()
      }
    }

    pageSlot?.removeFromSuperview()

    let slot = PageSlot(frame: webView.frame)

    page = webView
    pageSlot = slot
    (webView as? BrowserWebView)?.slot = slot

    slot.translatesAutoresizingMaskIntoConstraints = false
    addSubview(slot)

    webView.translatesAutoresizingMaskIntoConstraints = true
    webView.autoresizingMask = [.width, .height]
    webView.frame = slot.bounds
    slot.addSubview(webView)

    // The slot's least height names the toolbar, since a constraint on the slot's height alone would
    // be the slot's own.
    NSLayoutConstraint.activate([
      slot.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      slot.leadingAnchor.constraint(equalTo: leadingAnchor),
      slot.trailingAnchor.constraint(equalTo: trailingAnchor),
      slot.bottomAnchor.constraint(greaterThanOrEqualTo: toolbar.bottomAnchor),
      Self.yielding(slot.bottomAnchor.constraint(equalTo: bottomAnchor)),
    ])

    errorPage.removeFromSuperview()
    addSubview(errorPage, positioned: .above, relativeTo: slot)

    NSLayoutConstraint.activate([
      errorPage.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      errorPage.leadingAnchor.constraint(equalTo: leadingAnchor),
      errorPage.trailingAnchor.constraint(equalTo: trailingAnchor),
      errorPage.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
      Self.yielding(errorPage.bottomAnchor.constraint(equalTo: bottomAnchor)),
    ])

    dialogView.removeFromSuperview()
    addSubview(dialogView, positioned: .above, relativeTo: errorPage)

    NSLayoutConstraint.activate([
      dialogView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      dialogView.leadingAnchor.constraint(equalTo: leadingAnchor),
      dialogView.trailingAnchor.constraint(equalTo: trailingAnchor),
      dialogView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
      Self.yielding(dialogView.bottomAnchor.constraint(equalTo: bottomAnchor)),
    ])

    pauseView.removeFromSuperview()
    addSubview(pauseView, positioned: .above, relativeTo: dialogView)

    NSLayoutConstraint.activate([
      pauseView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      pauseView.leadingAnchor.constraint(equalTo: leadingAnchor),
      pauseView.trailingAnchor.constraint(equalTo: trailingAnchor),
      pauseView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
      Self.yielding(pauseView.bottomAnchor.constraint(equalTo: bottomAnchor)),
    ])
  }

  /// Covers the page with what went wrong, or uncovers it.
  func show(error: LoadErrorPage?) {
    errorPage.show(error)
  }

  /// Shows one item for each tab. The bar takes no room while the shared rule hides it.
  func show(tabs: AppletTabList) {
    tabBar.update(list: tabs, canOpenTab: true)
    tabBarHeight?.constant =
      AppletTabList.barShows(forTabCount: tabs.count) ? AppletTabBar.height : 0
  }

  func show(canGoBack: Bool, canGoForward: Bool, isLoading: Bool) {
    backButton.isEnabled = canGoBack
    forwardButton.isEnabled = canGoForward

    reloadButton.toolTip = isLoading ? "Reload, loading" : "Reload"
  }

  /// Shows whether blocking is off in the selected tab. A shield with a slash says it is off.
  func show(blockingBypassed bypassed: Bool) {
    let symbol = bypassed ? "shield.slash" : "shield.lefthalf.filled"
    let label = bypassed ? "Content blocking is off in this tab" : "Content blocking is on"

    blockingButton.image =
      NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
    blockingButton.toolTip =
      bypassed
      ? "Content blocking is off in this tab. Click to turn it on for the next load."
      : "Content blocking is on. Click to turn it off in this tab for the next load."
    blockingButton.setAccessibilityLabel(label)
    blockingButton.setAccessibilityValue(bypassed ? "off" : "on")
  }

  func show(securityWarning: Bool) {
    securityIcon.isHidden = !securityWarning
  }

  /// Shows `address` unless the user is typing in the bar. A page that finishes loading while the
  /// user edits must not overwrite the edit. A switch to another tab drops the edit, since the
  /// text belonged to the tab the user left.
  func show(address: String, replacingEdit: Bool = false) {
    shownAddress = address

    guard replacingEdit || !isEditingAddress else { return }

    addressField.stringValue = address

    if replacingEdit { markAddress(invalid: false) }
  }

  func focusAddress() {
    window?.makeFirstResponder(addressField)
    addressField.selectText(nil)
  }

  /// Marks the typed text as an address the browser refused. Any edit clears the mark.
  func markAddress(invalid: Bool) {
    addressIsInvalid = invalid

    addressField.textColor = invalid ? palette[.red].nsColor : palette[.text].nsColor
    addressField.setAccessibilityLabel(invalid ? "Address, invalid" : "Address")
    addressField.setAccessibilityHelp(invalid ? "This address cannot be loaded." : nil)
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette

    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    layer?.backgroundColor = palette[.base].cgColor
    tabBar.apply(palette)
    errorPage.apply(palette)
    dialogView.apply(palette)
    pauseView.apply(palette)
    addressField.textColor = addressIsInvalid ? palette[.red].nsColor : palette[.text].nsColor
    securityIcon.contentTintColor = palette[.yellow].nsColor
    profileButton.contentTintColor = palette[.subtext0].nsColor
    blockingButton.contentTintColor = palette[.subtext0].nsColor
    profilePopover.apply(palette)
  }

  var isEditingAddress: Bool {
    guard let editor = addressField.currentEditor() else { return false }

    return window?.firstResponder === editor
  }

  // MARK: A page that cannot answer

  /// What stands in the page's place for the keyboard and for accessibility.
  enum StandIn: Equatable {
    case page
    case card
    case note
  }

  /// What keeps the page on show from answering, or nil while it answers.
  var pageBlock: PageBlock? { page.flatMap(pageWaitsOn) }

  /// What stands in the page's place now: the dialog card while it shows, the note while the page
  /// cannot answer and no card covers it, and otherwise the page itself. The card shows only over a
  /// page that waits in its own dialog, so the page is out of reach whenever this is not `.page`.
  var standIn: StandIn {
    if !dialogView.isHidden { return .card }

    return pageBlock == nil ? .page : .note
  }

  /// Whether the pane shows `view` as its page, in its slot.
  func shows(page view: NSView?) -> Bool {
    guard let view, let pageSlot else { return false }

    return page === view && view.superview === pageSlot
  }

  /// Whether the keyboard is in the card or on the note.
  var standInHoldsKeyboard: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }

    return responder === waitNote || responder.isDescendant(of: dialogView)
  }

  /// Whether the keyboard is in the page.
  var pageHoldsKeyboard: Bool {
    guard let page, let responder = window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: page)
  }

  /// Gives the keyboard to whatever stands in the page's place. The card takes it at its own field
  /// or button, and a card or a page that holds it already keeps it where it is.
  ///
  /// `passingCard` gives it to the page as if no card showed, for a card about to hide over a page
  /// that answers. The keyboard then leaves the card before the card hides, so AppKit never hands it
  /// to whichever key view follows the card.
  func focusPage(passingCard: Bool = false) {
    guard let window else { return }

    let target: StandIn =
      passingCard && standIn == .card ? (pageBlock == nil ? .page : .card) : standIn

    switch target {
    case .card:
      if standInHoldsKeyboard { return }

      window.makeFirstResponder(dialogView.preferredResponder)

    case .note:
      if window.firstResponder === waitNote { return }

      window.makeFirstResponder(waitNote)

    case .page:
      guard let page, !pageHoldsKeyboard else { return }

      window.makeFirstResponder(page)
    }
  }

  /// Posts a layout change when what stands in the page's place changed since the last one, so
  /// VoiceOver's cursor leaves a page that cannot answer, and comes back when it can.
  func announceStandIn() {
    let now = standIn

    guard now != announcedStandIn else { return }

    announcedStandIn = now

    switch now {
    case .card: postLayoutChange(dialogView)
    case .note: postLayoutChange(waitNote)
    case .page: if let page { postLayoutChange(page) }
    }
  }

  /// Whether `view` is the page or holds part of it.
  private func holdsPage(_ view: NSView) -> Bool {
    if let page, view === page || view.isDescendant(of: page) { return true }

    guard let pageSlot else { return false }

    return view === pageSlot || view.isDescendant(of: pageSlot)
  }

  /// The children an assistive client may reach. While the page cannot answer, the page is left out
  /// and the note joins when no card covers the page. Otherwise the note is left out. Every list of
  /// children goes through here, so no path reaches a page that would never answer.
  private func reachable<Child>(_ children: [Child]) -> [Child] {
    let now = standIn
    let pageIsOut = now != .page

    var kept = children.filter { child in
      guard let view = child as? NSView else { return true }

      if view === waitNote { return now == .note }

      return !(pageIsOut && holdsPage(view))
    }

    if now == .note, !kept.contains(where: { ($0 as? NSView) === waitNote }),
      let note = waitNote as? Child
    {
      kept.append(note)
    }

    return kept
  }

  override func accessibilityChildren() -> [Any]? {
    super.accessibilityChildren().map(reachable)
  }

  override func accessibilityChildrenInNavigationOrder() -> [any NSAccessibilityElementProtocol]? {
    super.accessibilityChildrenInNavigationOrder().map(reachable)
  }

  /// The children, read on the main actor from an override AppKit declares without isolation but
  /// calls on the main thread.
  private nonisolated var childrenOnMain: [Any] {
    MainActor.assumeIsolated { MainActorValue(value: accessibilityChildren() ?? []) }.value
  }

  override func accessibilityArrayAttributeCount(_ attribute: NSAccessibility.Attribute) -> Int {
    guard attribute == .children else { return super.accessibilityArrayAttributeCount(attribute) }

    return childrenOnMain.count
  }

  override func accessibilityArrayAttributeValues(
    _ attribute: NSAccessibility.Attribute, index: Int, maxCount: Int
  ) -> [Any] {
    guard attribute == .children else {
      return super.accessibilityArrayAttributeValues(attribute, index: index, maxCount: maxCount)
    }

    let children = childrenOnMain
    let start = max(0, index)
    let end = min(children.count, start + max(0, maxCount))

    guard start < end else { return [] }

    return Array(children[start..<end])
  }

  override func accessibilityIndex(ofChild child: Any) -> Int {
    childrenOnMain.firstIndex { ($0 as AnyObject) === (child as AnyObject) } ?? NSNotFound
  }

  /// A point over the page area, while the page cannot answer, finds what covers it or the note,
  /// never the page.
  override func accessibilityHitTest(_ point: NSPoint) -> Any? {
    let covering = MainActor.assumeIsolated { MainActorValue(value: hitOverPage(point)) }.value

    return covering ?? super.accessibilityHitTest(point)
  }

  /// What a hit test at `point`, in screen coordinates, finds over a page that cannot answer, or
  /// nil when the page answers or the point is not over it.
  private func hitOverPage(_ point: NSPoint) -> Any? {
    guard standIn != .page, let window, let pageSlot else { return nil }

    let local = convert(window.convertPoint(fromScreen: point), from: nil)

    guard pageSlot.frame.contains(local) else { return nil }

    for cover in [pauseView, dialogView, errorPage] as [NSView] where !cover.isHidden {
      if cover.frame.contains(local) { return cover.accessibilityHitTest(point) ?? cover }
    }

    return waitNote
  }

  // MARK: Actions

  @objc private func back() { onBack() }
  @objc private func forward() { onForward() }
  @objc private func reload() { onReload() }
  @objc private func toggleBlocking() { onToggleBlocking() }
  @objc private func showProfile() { profilePopover.toggle(relativeTo: profileButton) }

  func control(
    _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
  ) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      onSubmit(addressField.stringValue)
      return true

    case #selector(NSResponder.cancelOperation(_:)):
      addressField.stringValue = shownAddress
      markAddress(invalid: false)
      focusPage()
      return true

    default:
      return false
    }
  }

  func controlTextDidChange(_ notification: Notification) {
    if addressIsInvalid { markAddress(invalid: false) }
  }

  private static func makeButton(symbol: String, label: String, identifier: String) -> NSButton {
    let button = NSButton(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
      target: nil, action: nil)

    button.bezelStyle = .texturedRounded
    button.isBordered = false
    button.toolTip = label
    button.setAccessibilityLabel(label)
    button.setAccessibilityIdentifier(identifier)
    button.refusesFirstResponder = true

    return button
  }
}

/// Carries an accessibility answer out of `MainActor.assumeIsolated`. It is read and used on the
/// main thread, where AppKit calls the overrides that read it.
private struct MainActorValue<Value>: @unchecked Sendable {
  let value: Value
}
