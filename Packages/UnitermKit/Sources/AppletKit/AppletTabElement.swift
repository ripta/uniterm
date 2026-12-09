import AppKit

struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
}

/// Runs `body` on the main actor from an accessibility override. AppKit declares those overrides
/// without isolation but calls them on the main thread.
func onMain<Result>(_ body: @MainActor () -> Result) -> Result {
  MainActor.assumeIsolated { Unchecked(value: body()) }.value
}

/// What a tab's accessibility element reports and does. It reads the entry and the bar now: the
/// position follows an insert, so `tab-N` names where the tab sits at the time of the query. Its
/// actions name the tab by ID, so an element that outlives a shift still acts on its own tab.
@MainActor
final class AppletTabElementModel {
  weak var entry: AppletTabEntry?
  weak var bar: AppletTabBar?
  weak var element: AppletTabElement?

  private var closeChild: AppletTabChildElement?
  private var markerChildren: [AppletMarkerKind: AppletTabChildElement] = [:]

  init(entry: AppletTabEntry, bar: AppletTabBar) {
    self.entry = entry
    self.bar = bar
  }

  var position: Int { entry?.position ?? 0 }

  var identifier: String { "tab-\(position)" }

  var value: String? {
    guard let id = entry?.id else { return nil }

    return bar?.isSelectedTab(id) == true ? "selected" : "unselected"
  }

  var frame: NSRect {
    guard let entry, let bar else { return .zero }

    return bar.screenFrame(ofTab: entry.position)
  }

  /// The close button first, then one element for each marker in kind order.
  func children() -> [AppletTabChildElement] {
    guard let entry else { return [] }

    let markers = entry.markers.ordered
    let close = closeChild ?? AppletTabChildElement(parent: self, kind: .close)

    closeChild = close

    var kept: [AppletMarkerKind: AppletTabChildElement] = [:]

    for marker in markers {
      kept[marker.kind] =
        markerChildren[marker.kind]
        ?? AppletTabChildElement(parent: self, kind: .marker(marker.kind))
    }

    markerChildren = kept

    return [close] + markers.compactMap { kept[$0.kind] }
  }

  /// The child whose frame holds the screen point, if one does.
  func hitChild(atScreen point: NSPoint) -> AppletTabChildElement? {
    children().first { $0.model.frame.contains(point) }
  }

  func press() -> Bool {
    guard let id = entry?.id, let bar else { return false }

    bar.selectTab(id: id)
    return true
  }

  func showMenu() -> Bool {
    guard let id = entry?.id, let bar else { return false }

    return bar.showMenu(forTab: id)
  }
}

/// The one accessibility element of a tab. The tab's entry holds it, so it is the same object as
/// the bar scrolls and as tabs open and close around it, and it goes away with the tab.
final class AppletTabElement: NSAccessibilityElement {
  let model: AppletTabElementModel

  @MainActor
  init(entry: AppletTabEntry, bar: AppletTabBar) {
    model = AppletTabElementModel(entry: entry, bar: bar)

    super.init()

    model.element = self
  }

  override func isAccessibilityElement() -> Bool { true }

  override func accessibilityRole() -> NSAccessibility.Role? { .button }

  override func accessibilityIdentifier() -> String {
    let model = model

    return onMain { model.identifier }
  }

  override func accessibilityLabel() -> String? {
    let model = model

    return onMain { model.entry?.title }
  }

  override func accessibilityValue() -> Any? {
    let model = model

    return onMain { model.value }
  }

  override func accessibilityParent() -> Any? {
    let model = model

    return onMain { model.bar }
  }

  override func accessibilityFrame() -> NSRect {
    let model = model

    return onMain { model.frame }
  }

  override func accessibilityChildren() -> [Any]? {
    let model = model

    return onMain { model.children() }
  }

  override func accessibilityPerformPress() -> Bool {
    let model = model

    return onMain { model.press() }
  }

  override func accessibilityPerformShowMenu() -> Bool {
    let model = model

    return onMain { model.showMenu() }
  }
}

@MainActor
final class AppletTabChildModel {
  enum Kind: Equatable {
    case close
    case marker(AppletMarkerKind)
  }

  weak var parent: AppletTabElementModel?
  let kind: Kind

  init(parent: AppletTabElementModel, kind: Kind) {
    self.parent = parent
    self.kind = kind
  }

  var identifier: String {
    let position = parent?.position ?? 0

    switch kind {
    case .close: return "tab-close-\(position)"
    case .marker(let marker): return "tab-\(position)-marker-\(marker.rawValue)"
    }
  }

  var label: String? {
    switch kind {
    case .close: return parent?.entry.map { "Close \($0.title)" }
    case .marker(let marker): return marker.accessibilityLabel
    }
  }

  var value: String? {
    guard case .marker(let kind) = kind, let marker = parent?.entry?.markers[kind],
      !marker.controllers.isEmpty
    else { return nil }

    return marker.controllers.joined(separator: ", ")
  }

  var frame: NSRect {
    guard let parent, let bar = parent.bar, let entry = parent.entry else { return .zero }

    let markers = entry.markers.ordered
    let frames = bar.childFrames(ofTab: entry.position, markerCount: markers.count)

    switch kind {
    case .close:
      return frames.close

    case .marker(let marker):
      guard let index = markers.firstIndex(where: { $0.kind == marker }) else { return .zero }

      return frames.markers[index]
    }
  }

  func press() -> Bool {
    guard case .close = kind, let id = parent?.entry?.id, let bar = parent?.bar else {
      return false
    }

    bar.closeTab(id: id)
    return true
  }

  func showMenu() -> Bool {
    parent?.showMenu() ?? false
  }
}

/// A tab's close button or one of its markers, as an assistive client sees it. Its actions name the
/// tab by ID.
final class AppletTabChildElement: NSAccessibilityElement {
  let model: AppletTabChildModel

  @MainActor
  init(parent: AppletTabElementModel, kind: AppletTabChildModel.Kind) {
    model = AppletTabChildModel(parent: parent, kind: kind)

    super.init()
  }

  override func isAccessibilityElement() -> Bool { true }

  override func accessibilityRole() -> NSAccessibility.Role? {
    let model = model

    return onMain {
      switch model.kind {
      case .close: .button
      case .marker: .image
      }
    }
  }

  override func accessibilityParent() -> Any? {
    let model = model

    return onMain { model.parent?.element }
  }

  override func accessibilityIdentifier() -> String {
    let model = model

    return onMain { model.identifier }
  }

  override func accessibilityLabel() -> String? {
    let model = model

    return onMain { model.label }
  }

  override func accessibilityValue() -> Any? {
    let model = model

    return onMain { model.value }
  }

  override func accessibilityFrame() -> NSRect {
    let model = model

    return onMain { model.frame }
  }

  override func accessibilityPerformPress() -> Bool {
    let model = model

    return onMain { model.press() }
  }

  override func accessibilityPerformShowMenu() -> Bool {
    let model = model

    return onMain { model.showMenu() }
  }
}
