import AppKit
import Theme

/// How a context menu reaches the screen. A menu opened by a click pops up at the click. One opened
/// by VoiceOver, with no event, pops up under the view.
@MainActor
public enum AppletContextMenu {
  public static func present(_ menu: NSMenu, event: NSEvent?, from view: NSView) {
    if let event {
      NSMenu.popUpContextMenu(menu, with: event, for: view)
    } else {
      menu.popUp(positioning: nil, at: anchor(under: view), in: view)
    }
  }

  /// Where a menu with no click hangs from: the view's leading bottom corner, whichever way the
  /// view's y axis runs.
  static func anchor(under view: NSView) -> NSPoint {
    NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.maxY : view.bounds.minY)
  }
}

/// One tab's view in the bar. The bar pools these and binds each to the tab it shows, so a bar
/// with thousands of tabs holds only the views that fit. The view carries the ID of the tab it
/// shows, and every action it takes names that ID.
///
/// The view hides itself from assistive clients. The bar vends one element per tab instead, so a
/// tab's element never hands off to a view as the bar scrolls.
@MainActor
final class AppletTabItem: NSView {
  private let label = NSTextField(labelWithString: "")
  private let closeButton = NSButton()
  private(set) var markerViews: [AppletMarkerView] = []
  private(set) var palette: ThemePalette = .latte

  /// The markers the tab shows between its title and its close button, in kind order. They sit in
  /// a region the title cannot reach, so a title cannot imitate one.
  var markers: [AppletMarker] = [] {
    didSet {
      guard markers != oldValue else { return }

      syncMarkerViews()
      needsLayout = true
    }
  }

  /// The ID of the tab this item shows. Nil while the item waits in the pool.
  var tabID: AppletTabID?

  var title = "" {
    didSet {
      guard title != oldValue else { return }

      label.stringValue = title
    }
  }

  var isSelected = false {
    didSet {
      guard isSelected != oldValue else { return }

      refresh()
    }
  }

  var onSelect: (() -> Void)?
  var onClose: (() -> Void)?

  /// Builds the tab's menu as it opens. Opening it never selects the tab.
  var onMenu: (() -> NSMenu?)?

  var present: (NSMenu, NSEvent?, NSView) -> Void = { menu, event, view in
    AppletContextMenu.present(menu, event: event, from: view)
  }

  /// True while the close button holds the keyboard. A bar never recycles such an item.
  var holdsFocus: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }

    return responder === closeButton || responder.isDescendant(of: self)
  }

  override var mouseDownCanMoveWindow: Bool { false }

  override func menu(for event: NSEvent) -> NSMenu? {
    onMenu?()
  }

  /// Opens the tab's menu, at the event or under the tab. False when the host offers none.
  @discardableResult
  func showMenu(_ event: NSEvent?) -> Bool {
    guard let menu = onMenu?() else { return false }

    present(menu, event, self)
    return true
  }

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    layer?.cornerRadius = 5

    label.lineBreakMode = .byTruncatingTail
    label.font = .systemFont(ofSize: 12)
    label.setAccessibilityElement(false)
    addSubview(label)

    closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")
    closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
    closeButton.imagePosition = .imageOnly
    closeButton.isBordered = false
    closeButton.target = self
    closeButton.action = #selector(closeClicked(_:))
    closeButton.setAccessibilityElement(false)
    addSubview(closeButton)

    setAccessibilityElement(false)
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Where the close button and the markers sit in a tab of this size, in the tab's own
  /// coordinates, and the title's area. The item lays itself out by it, and the bar's accessibility
  /// elements read it for their frames.
  static func slots(in bounds: NSRect, markerCount: Int) -> (
    close: NSRect, markers: [NSRect], label: NSRect
  ) {
    let side: CGFloat = 16
    let close = NSRect(
      x: bounds.maxX - side - 6, y: (bounds.height - side) / 2, width: side, height: side)

    var slotEdge = close.minX
    var frames: [NSRect] = []

    for _ in 0..<markerCount {
      let size = AppletMarkerView.size
      slotEdge -= size.width + markerGap
      frames.append(
        NSRect(
          x: slotEdge, y: (bounds.height - size.height) / 2, width: size.width,
          height: size.height))
    }

    let label = NSRect(x: 10, y: 0, width: max(0, slotEdge - 14), height: bounds.height)

    return (close, frames.reversed(), label)
  }

  override func layout() {
    super.layout()

    let slots = Self.slots(in: bounds, markerCount: markerViews.count)

    closeButton.frame = slots.close

    for (view, frame) in zip(markerViews, slots.markers) { view.frame = frame }

    let height = label.intrinsicContentSize.height
    label.frame = NSRect(
      x: slots.label.minX, y: (bounds.height - height) / 2, width: slots.label.width,
      height: height)
  }

  private static let markerGap: CGFloat = 2

  private func syncMarkerViews() {
    while markerViews.count > markers.count {
      markerViews.removeLast().removeFromSuperview()
    }

    while markerViews.count < markers.count {
      let view = AppletMarkerView(markers[markerViews.count], palette: palette)
      view.exposesAccessibility = false
      view.onContextMenu = { [weak self] event in self?.showMenu(event) ?? false }
      addSubview(view)
      markerViews.append(view)
    }

    for (view, marker) in zip(markerViews, markers) {
      view.configure(marker)
    }
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control), showMenu(event) { return }

    onSelect?()
  }

  override func rightMouseDown(with event: NSEvent) {
    guard !showMenu(event) else { return }

    super.rightMouseDown(with: event)
  }

  var markerFrames: [NSRect] { markerViews.map(\.frame) }

  @objc private func closeClicked(_ sender: Any?) {
    onClose?()
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    refresh()
  }

  private func refresh() {
    layer?.backgroundColor = isSelected ? palette[.base].cgColor : NSColor.clear.cgColor
    label.textColor = (isSelected ? palette[.text] : palette[.subtext0]).nsColor
    closeButton.contentTintColor = palette[.overlay1].nsColor

    for view in markerViews { view.apply(palette) }
  }
}

/// The strip of tabs above an applet's content. It hides itself below two tabs, by the rule every
/// applet shares. When the tabs do not fit it scrolls sideways, and it shows a fade at each edge
/// that has more tabs past it.
///
/// The bar holds the applet's tab list and reads it as it draws. It keeps views only for the tabs
/// in view and a margin, binds them from the list at each update, scroll, and layout, and finds
/// each tab's frame by arithmetic, since every tab has one width. Its select, close, and menu
/// calls name a tab by ID, so a stale position never acts on the wrong tab. It also vends one
/// accessibility element per tab, built when a query first reaches the tab.
@MainActor
public final class AppletTabBar: NSView {
  public static let height: CGFloat = 28

  static let gap: CGFloat = 2
  static let inset: CGFloat = 4
  private static let narrowest: CGFloat = 80
  private static let widest: CGFloat = 200
  private static let fadeWidth: CGFloat = 14

  /// How many tabs past each edge of the view stay bound, so a scroll step shows no blank tab.
  private static let margin = 2

  /// The bar's running totals: items made, items bound, frames set, palettes applied, and
  /// accessibility elements built.
  struct Counts: Equatable {
    var itemsCreated = 0
    var itemsBound = 0
    var framesSet = 0
    var paletteApplies = 0
    var elementsBuilt = 0
  }

  private(set) var counts = Counts()

  private var bound: [Int: AppletTabItem] = [:]
  private var pool: [AppletTabItem] = []
  private var list: AppletTabList?
  private let scrollView = AppletTabScrollView()
  private let strip = NSView()
  private let leadingFade = AppletTabBarFade(leading: true)
  private let trailingFade = AppletTabBarFade(leading: false)
  private let newButton = NSButton()
  private var palette: ThemePalette = .latte

  private var selectedIndex = 0
  private var shownCount = 0
  private var revealPending = false
  private var laidOutWidth: CGFloat = -1

  /// Each of these names the tab by ID. The applet resolves the ID when the call arrives.
  public var onSelect: ((AppletTabID) -> Void)?
  public var onClose: ((AppletTabID) -> Void)?
  public var onNew: (() -> Void)?

  /// Builds the menu of the tab with this ID as the user opens it. The applet forwards it to its
  /// host. The ID names the tab even when it is not selected.
  public var onMenu: ((AppletTabID) -> NSMenu?)?

  /// How a menu reaches the screen. A test replaces it, since a pop-up menu runs its own loop.
  public var presenter: (NSMenu, NSEvent?, NSView) -> Void = { menu, event, view in
    AppletContextMenu.present(menu, event: event, from: view)
  }

  /// How far in from the trailing edge the host's control badge reaches. The tabs and the new-tab
  /// button stay clear of it, and the bar's background still runs under it.
  public var trailingReserve: CGFloat = 0 {
    didSet {
      guard trailingReserve != oldValue else { return }

      revealPending = true
      needsLayout = true
    }
  }

  override public var isFlipped: Bool { true }

  override public var mouseDownCanMoveWindow: Bool { false }

  override public init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true

    scrollView.drawsBackground = false
    scrollView.hasHorizontalScroller = false
    scrollView.hasVerticalScroller = false
    scrollView.verticalScrollElasticity = .none
    scrollView.horizontalScrollElasticity = .allowed
    scrollView.borderType = .noBorder
    scrollView.documentView = strip
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollView.setAccessibilityElement(false)
    scrollView.onShiftScroll = { [weak self] delta in self?.scroll(by: delta) }
    strip.setAccessibilityElement(false)
    addSubview(scrollView)
    addSubview(leadingFade)
    addSubview(trailingFade)

    NotificationCenter.default.addObserver(
      self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification,
      object: scrollView.contentView)

    newButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New tab")
    newButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    newButton.imagePosition = .imageOnly
    newButton.isBordered = false
    newButton.target = self
    newButton.action = #selector(newClicked(_:))
    newButton.setAccessibilityIdentifier("new-tab")
    newButton.setAccessibilityLabel("New tab")
    addSubview(newButton)

    refreshColors()
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Follows `list`. The bar hides itself while the list has fewer than two tabs. The new-tab
  /// control shows only when the applet can open a tab. A selection that changed, or a tab that
  /// opened, scrolls the selected tab into view. The call binds only the tabs in view.
  public func update(list: AppletTabList, canOpenTab: Bool) {
    self.list = list

    let count = list.count
    let selected = list.selectedPosition ?? 0

    if selected != selectedIndex || count != shownCount {
      revealPending = true
    }

    let countChanged = count != shownCount

    selectedIndex = selected
    shownCount = count
    isHidden = !AppletTabList.barShows(forTabCount: count)
    newButton.isHidden = !canOpenTab
    needsLayout = true

    rebind()

    if countChanged { NSAccessibility.post(element: self, notification: .layoutChanged) }
  }

  /// The title each tab in view draws now. A test reads it inside a capture to show which titles
  /// the image carries.
  public var drawnTitles: [AppletTabID: String] {
    var titles: [AppletTabID: String] = [:]

    for item in bound.values {
      if let id = item.tabID { titles[id] = item.title }
    }

    return titles
  }

  /// The tabs whose titles draw blank. A capture for a program sets it to the tabs whose files the
  /// program may not read, so the image never carries a name the program's read scope withholds.
  /// It is empty for the user's own capture and for the screen.
  private var blankedTitles: Set<AppletTabID> = []

  /// Draws the bar with the titles of `tabs` blank while `render` runs, then draws it as it was.
  /// A capture wraps its view render in it. The bar is hidden with one tab, and then there is
  /// nothing to blank.
  public func rendering<T>(blankingTitlesOf tabs: Set<AppletTabID>, _ render: () -> T) -> T {
    guard !tabs.isEmpty, !isHidden else { return render() }

    blankedTitles = tabs
    rebind()

    defer {
      blankedTitles = []
      rebind()
    }

    return render()
  }

  /// Scrolls the selected tab into view at the next layout, though nothing about it changed. An
  /// applet calls this when the user selects the tab that is already selected, since that is the
  /// way back to a tab the user scrolled out of view.
  public func revealSelected() {
    revealPending = true
    needsLayout = true
  }

  /// How far the tabs are scrolled in from the leading edge.
  public var scrollOffset: CGFloat { scrollView.contentView.bounds.minX }

  /// The one width every tab has, and the width of the area the tabs scroll in.
  private var geometry: (tab: CGFloat, viewport: CGFloat) {
    let side: CGFloat = 22
    let trailing = newButton.isHidden ? 0 : side + Self.inset
    let viewportWidth = max(0, bounds.width - 2 * Self.inset - trailing - trailingReserve)
    let count = CGFloat(max(shownCount, 1))
    let width = min(
      Self.widest, max(Self.narrowest, (viewportWidth - Self.gap * (count - 1)) / count))

    return (width, viewportWidth)
  }

  private func stripFrame(ofTab position: Int) -> NSRect {
    let width = geometry.tab

    return NSRect(
      x: CGFloat(position) * (width + Self.gap), y: 3, width: width, height: bounds.height - 6)
  }

  /// The frame of a tab, in the bar's own coordinates, with the scroll applied. It follows from the
  /// position and the one tab width, so a tab with no view has one.
  public func frame(ofTab position: Int) -> NSRect {
    convert(stripFrame(ofTab: position), from: strip)
  }

  /// The visible part of the bar, in its own coordinates. Tabs and their markers show only here.
  public var viewport: NSRect { scrollView.frame }

  var frameOfNewButton: NSRect { newButton.frame }

  /// The view bound to the tab at `position`. Nil while the tab is out of view.
  func tabItem(at position: Int) -> AppletTabItem? { bound[position] }

  func markerFrames(inTab position: Int) -> [NSRect] {
    bound[position]?.markerFrames ?? []
  }

  /// How many views the bar holds, bound or waiting in the pool.
  var viewCount: Int { bound.count + pool.count }

  var boundPositions: [Int] { bound.keys.sorted() }

  var isLeadingFadeShowing: Bool { !leadingFade.isHidden }
  var isTrailingFadeShowing: Bool { !trailingFade.isHidden }

  /// The ID of the tab whose item holds `view`, a view somewhere under `root`. The walk climbs from
  /// `view` and stops at `root`, so a bar outside `root` is never read. It finds a tab for a hit on
  /// a tab's title, its markers, or its close button, and none for the new-tab control, the bar's
  /// background, or a view outside every item. The host uses it to map a click to a tab without
  /// naming the item type.
  public static func tabID(under view: NSView, within root: NSView) -> AppletTabID? {
    guard view === root || view.isDescendant(of: root) else { return nil }

    var current: NSView? = view

    while let candidate = current {
      if let item = candidate as? AppletTabItem { return item.tabID }

      if candidate === root { return nil }

      current = candidate.superview
    }

    return nil
  }

  /// Scrolls the tabs sideways by this much, as a wheel or a trackpad does.
  public func scroll(by delta: CGFloat) {
    setScrollOffset(scrollOffset + delta)
  }

  override public func layout() {
    super.layout()

    let side: CGFloat = 22
    let (width, viewportWidth) = geometry
    let count = CGFloat(max(shownCount, 1))
    let contentWidth = max(0, count * width + Self.gap * (count - 1))
    let shown = shownCount > 0 ? contentWidth : 0

    scrollView.frame = NSRect(x: Self.inset, y: 0, width: viewportWidth, height: bounds.height)
    strip.frame = NSRect(x: 0, y: 0, width: max(shown, viewportWidth), height: bounds.height)

    newButton.frame = NSRect(
      x: Self.inset + min(shown + Self.gap, viewportWidth + Self.inset),
      y: (bounds.height - side) / 2, width: side, height: side)

    leadingFade.frame = NSRect(
      x: scrollView.frame.minX, y: 0, width: Self.fadeWidth, height: bounds.height)
    trailingFade.frame = NSRect(
      x: scrollView.frame.maxX - Self.fadeWidth, y: 0, width: Self.fadeWidth, height: bounds.height)

    let resized = bounds.width != laidOutWidth
    laidOutWidth = bounds.width

    if revealPending || resized {
      revealPending = false
      scrollSelectedIntoView()
    }

    setScrollOffset(scrollOffset)
    rebind()
    refreshFades()
  }

  /// Scrolls the selected tab fully into view, clear of the fade at an edge that has more tabs
  /// past it.
  private func scrollSelectedIntoView() {
    guard selectedIndex >= 0, selectedIndex < shownCount else { return }

    let item = stripFrame(ofTab: selectedIndex)
    let width = scrollView.frame.width
    var offset = scrollOffset

    let leadingMargin = selectedIndex > 0 ? Self.fadeWidth : 0
    let trailingMargin = selectedIndex < shownCount - 1 ? Self.fadeWidth : 0

    if item.maxX + trailingMargin > offset + width {
      offset = item.maxX + trailingMargin - width
    }

    if item.minX - leadingMargin < offset {
      offset = item.minX - leadingMargin
    }

    setScrollOffset(offset)
  }

  private func setScrollOffset(_ offset: CGFloat) {
    let limit = max(0, strip.frame.width - scrollView.frame.width)
    let clamped = min(max(0, offset), limit)

    guard clamped != scrollView.contentView.bounds.minX else { return }

    scrollView.contentView.scroll(to: NSPoint(x: clamped, y: 0))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  private func refreshFades() {
    let limit = strip.frame.width - scrollView.frame.width

    leadingFade.isHidden = scrollOffset <= 0.5
    trailingFade.isHidden = scrollOffset >= limit - 0.5
  }

  /// The positions that hold a view: the tabs in view and a margin each side, within the live
  /// count.
  private var wantedRange: Range<Int> {
    let count = list?.count ?? 0

    guard count > 0 else { return 0..<0 }

    let (width, viewportWidth) = geometry
    let step = width + Self.gap
    let first = Int((scrollOffset / step).rounded(.down)) - Self.margin
    let last = Int(((scrollOffset + max(viewportWidth, 1)) / step).rounded(.down)) + Self.margin
    let low = min(max(0, first), count - 1)
    let high = min(max(low, last), count - 1)

    return low..<(high + 1)
  }

  /// Binds a view to each tab in the wanted range and frees the views outside it. A view that
  /// holds the keyboard stays where it is until it loses it, unless its tab is gone. Then the
  /// keyboard goes to the window and the view is freed. Every setter the bind reaches does
  /// nothing for an unchanged value, so a pass over the range costs the range alone.
  private func rebind() {
    guard let list else { return }

    let range = wantedRange

    for (position, item) in bound where !range.contains(position) {
      let showsItsTab = list.entry(at: position)?.id == item.tabID

      if item.holdsFocus {
        guard !showsItsTab else { continue }

        window?.makeFirstResponder(nil)
      }

      release(item, at: position)
    }

    for position in range {
      guard let entry = list.entry(at: position) else { continue }

      let item = bound[position] ?? dequeue(at: position)

      counts.itemsBound += 1
      item.tabID = entry.id
      item.title = blankedTitles.contains(entry.id) ? "" : entry.title
      item.markers = entry.markers.ordered
      item.isSelected = position == selectedIndex

      let frame = stripFrame(ofTab: position)

      if item.frame != frame {
        item.frame = frame
        counts.framesSet += 1
      }
    }
  }

  private func release(_ item: AppletTabItem, at position: Int) {
    bound[position] = nil
    item.tabID = nil
    item.isHidden = true
    pool.append(item)
  }

  private func dequeue(at position: Int) -> AppletTabItem {
    let item: AppletTabItem

    if let recycled = pool.popLast() {
      item = recycled
      item.isHidden = false
    } else {
      item = AppletTabItem(frame: .zero)
      counts.itemsCreated += 1
      strip.addSubview(item)

      item.onSelect = { [weak self, weak item] in
        guard let id = item?.tabID else { return }

        self?.onSelect?(id)
      }

      item.onClose = { [weak self, weak item] in
        guard let id = item?.tabID else { return }

        self?.onClose?(id)
      }

      item.onMenu = { [weak self, weak item] in
        guard let id = item?.tabID else { return nil }

        return self?.onMenu?(id)
      }

      item.present = { [weak self] menu, event, view in self?.presenter(menu, event, view) }
    }

    item.apply(palette)
    counts.paletteApplies += 1
    bound[position] = item

    return item
  }

  @objc private func scrolled(_ note: Notification) {
    refreshFades()
    rebind()
  }

  /// The button the way an assistive client sees it. Vended as a view from an element that is not
  /// a view, AppKit wraps it in a second element with the same identifier, so the unwrapped
  /// button is vended instead.
  private var newButtonElement: Any {
    NSAccessibility.unignoredDescendant(of: newButton) ?? newButton
  }

  @objc private func newClicked(_ sender: Any?) {
    onNew?()
  }

  public func apply(_ palette: ThemePalette) {
    self.palette = palette

    for item in bound.values {
      item.apply(palette)
      counts.paletteApplies += 1
    }

    refreshColors()
  }

  private func refreshColors() {
    layer?.backgroundColor = palette[.mantle].cgColor
    newButton.contentTintColor = palette[.overlay1].nsColor
    leadingFade.color = palette[.mantle].nsColor
    trailingFade.color = palette[.mantle].nsColor
  }

  // MARK: Actions by ID

  func selectTab(id: AppletTabID) { onSelect?(id) }

  func closeTab(id: AppletTabID) { onClose?(id) }

  /// Opens the menu of the tab with this ID. It anchors on the tab's view when it has one, and on
  /// the bar when it has none. False when the host offers no menu.
  @discardableResult
  func showMenu(forTab id: AppletTabID) -> Bool {
    guard let menu = onMenu?(id) else { return false }

    let anchor = list?.position(of: id).flatMap { bound[$0] } ?? self

    presenter(menu, nil, anchor)
    return true
  }

  // MARK: Accessibility

  /// The tab's element, built on the first query that reaches it. It hangs on the tab's entry, so
  /// it stays the same object as the tab scrolls and as other tabs open and close.
  func element(at position: Int) -> AppletTabElement? {
    guard let entry = list?.entry(at: position) else { return nil }

    if let element = entry.element { return element }

    let element = AppletTabElement(entry: entry, bar: self)
    entry.element = element
    counts.elementsBuilt += 1

    return element
  }

  /// Scrolls the bar so the tab at `position` shows, as the scroll-to-visible action asks.
  func scrollTabIntoView(at position: Int) {
    let item = stripFrame(ofTab: position)
    let width = scrollView.frame.width
    var offset = scrollOffset

    if item.maxX > offset + width { offset = item.maxX - width }

    if item.minX < offset { offset = item.minX }

    setScrollOffset(offset)
  }

  func isSelectedTab(_ id: AppletTabID) -> Bool { list?.selected == id }

  func markerKinds(of id: AppletTabID) -> [AppletMarker] {
    list?.entry(for: id)?.markers.ordered ?? []
  }

  /// Where a tab sits on screen, from its position and the one tab width.
  func screenFrame(ofTab position: Int) -> NSRect {
    screenFrame(of: frame(ofTab: position))
  }

  func screenFrame(of rect: NSRect) -> NSRect {
    guard let window else { return rect }

    return window.convertToScreen(convert(rect, to: nil))
  }

  /// The close button's and markers' frames for a tab, on screen.
  func childFrames(ofTab position: Int, markerCount: Int) -> (close: NSRect, markers: [NSRect]) {
    let tab = frame(ofTab: position)
    let slots = AppletTabItem.slots(
      in: NSRect(origin: .zero, size: tab.size), markerCount: markerCount)

    func placed(_ rect: NSRect) -> NSRect {
      screenFrame(of: rect.offsetBy(dx: tab.minX, dy: tab.minY))
    }

    return (placed(slots.close), slots.markers.map(placed))
  }

  private var vendsChildren: Bool { !isHidden && shownCount > 0 }

  private var childCount: Int {
    guard vendsChildren else { return 0 }

    return shownCount + (newButton.isHidden ? 0 : 1)
  }

  override public func isAccessibilityElement() -> Bool { true }

  override public func accessibilityRole() -> NSAccessibility.Role? { .group }

  override public func accessibilityChildren() -> [Any]? {
    onMain { accessibilityChildrenOnMain(index: 0, maxCount: childCount) }
  }

  override public func accessibilityArrayAttributeCount(_ attribute: NSAccessibility.Attribute)
    -> Int
  {
    guard attribute == .children else { return super.accessibilityArrayAttributeCount(attribute) }

    return onMain { childCount }
  }

  override public func accessibilityArrayAttributeValues(
    _ attribute: NSAccessibility.Attribute, index: Int, maxCount: Int
  ) -> [Any] {
    guard attribute == .children else {
      return super.accessibilityArrayAttributeValues(attribute, index: index, maxCount: maxCount)
    }

    return onMain { accessibilityChildrenOnMain(index: index, maxCount: maxCount) }
  }

  private func accessibilityChildrenOnMain(index: Int, maxCount: Int) -> [Any] {
    let total = childCount
    let start = max(0, index)
    let end = min(total, start + max(0, maxCount))

    guard start < end else { return [] }

    var children: [Any] = []

    for position in start..<end {
      if position < shownCount {
        if let element = element(at: position) { children.append(element) }
      } else {
        children.append(newButtonElement)
      }
    }

    return children
  }

  override public func accessibilityHitTest(_ point: NSPoint) -> Any? {
    onMain { hitTestOnMain(point) } ?? super.accessibilityHitTest(point)
  }

  private func hitTestOnMain(_ point: NSPoint) -> Any? {
    guard vendsChildren, let window else { return nil }

    let local = convert(
      window.convertFromScreen(NSRect(origin: point, size: .zero)).origin, from: nil)

    if !newButton.isHidden, newButton.frame.contains(local) { return newButtonElement }

    guard viewport.contains(local) else { return self }

    let stripPoint = strip.convert(local, from: self)
    let step = geometry.tab + Self.gap
    let position = Int((stripPoint.x / step).rounded(.down))

    guard position >= 0, position < shownCount, let element = element(at: position) else {
      return self
    }

    return element.model.hitChild(atScreen: point) ?? element
  }
}

/// The scroll view behind the tabs. A trackpad's sideways swipe scrolls it as AppKit does. A wheel
/// turned with Shift held has no sideways part, so it scrolls the tabs by its up and down part.
@MainActor
private final class AppletTabScrollView: NSScrollView {
  var onShiftScroll: ((CGFloat) -> Void)?

  override func scrollWheel(with event: NSEvent) {
    guard event.modifierFlags.contains(.shift), event.scrollingDeltaX == 0,
      event.scrollingDeltaY != 0
    else { return super.scrollWheel(with: event) }

    let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10

    onShiftScroll?(-delta)
  }
}

/// A gradient over one edge of the scrolling tabs. It says that more tabs lie past that edge, and
/// it never takes a click.
@MainActor
private final class AppletTabBarFade: NSView {
  private let gradient = CAGradientLayer()
  private let leading: Bool

  var color: NSColor = .clear {
    didSet { refresh() }
  }

  init(leading: Bool) {
    self.leading = leading
    super.init(frame: .zero)

    wantsLayer = true
    isHidden = true
    gradient.startPoint = CGPoint(x: leading ? 0 : 1, y: 0.5)
    gradient.endPoint = CGPoint(x: leading ? 1 : 0, y: 0.5)
    layer?.addSublayer(gradient)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()

    gradient.frame = bounds
  }

  private func refresh() {
    gradient.colors = [color.withAlphaComponent(0.95).cgColor, color.withAlphaComponent(0).cgColor]
  }
}
