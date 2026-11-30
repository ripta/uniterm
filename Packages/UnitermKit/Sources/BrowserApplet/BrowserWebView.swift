import AppKit
import AppletKit
import WebKit

/// The context menu's new-window items, which the browser turns into new-tab items.
///
/// WebKit builds the menu, and its items carry fixed identifiers. The rewrite keys on the
/// identifier, never on the title, since a title follows the user's language. The items keep
/// WebKit's action, which asks for a new window, and the tab's UI delegate answers that with a tab,
/// so a link opened from the menu goes through the same scheme gate as any new window. Each
/// rewritten item first tells the web view that the user chose it, since a choice from a menu is the
/// user's own act, and no script can make one.
enum NewTabMenu {
  static let titles: [String: String] = [
    "WKMenuItemIdentifierOpenLinkInNewWindow": "Open Link in New Tab",
    "WKMenuItemIdentifierOpenImageInNewWindow": "Open Image in New Tab",
    "WKMenuItemIdentifierOpenFrameInNewWindow": "Open Frame in New Tab",
    "WKMenuItemIdentifierOpenMediaInNewWindow": "Open Media in New Tab",
  ]

  /// Stands between a rewritten item and WebKit's action. The menu holds an item's target
  /// weakly, so the web view keeps the forwarders for as long as the menu can be open.
  @MainActor
  final class Forwarder: NSObject {
    private weak var target: AnyObject?
    private let action: Selector?
    private let onChoose: @MainActor () -> Void

    init(target: AnyObject?, action: Selector?, onChoose: @escaping @MainActor () -> Void) {
      self.target = target
      self.action = action
      self.onChoose = onChoose
    }

    @objc func forward(_ sender: Any?) {
      onChoose()

      guard let action else { return }

      NSApplication.shared.sendAction(action, to: target, from: sender)
    }
  }

  /// Retitles the new-window items and routes each through a forwarder. The forwarders come back
  /// for the caller to keep.
  @MainActor
  static func rewrite(_ menu: NSMenu, onChoose: @escaping @MainActor () -> Void) -> [Forwarder] {
    var forwarders: [Forwarder] = []

    for item in menu.items {
      guard let identifier = item.identifier?.rawValue, let title = titles[identifier] else {
        continue
      }

      let forwarder = Forwarder(target: item.target, action: item.action, onChoose: onChoose)

      item.title = title
      item.target = forwarder
      item.action = #selector(Forwarder.forward(_:))

      forwarders.append(forwarder)
    }

    return forwarders
  }
}

/// The link under a right-click, found from the page's own elements.
///
/// WebKit's Download Linked File item starts a download that no navigation delegate hook sees, and
/// WebKit gives the browser no public way to learn the link. So the browser reads the link itself.
/// The script runs in a client world, which a page's script cannot reach. It looks through open
/// shadow roots and same-origin frames. A link in a frame of another origin is not found.
enum LinkUnderPoint {
  static let script = """
    function link(element) {
      while (element) {
        if (element.matches && element.matches('a[href], area[href]')) {
          return new URL(element.getAttribute('href'), element.baseURI).href;
        }

        element = element.parentElement || (element.getRootNode && element.getRootNode().host);
      }

      return null;
    }

    function hit(doc, x, y) {
      let element = doc.elementFromPoint(x, y);

      while (element && element.shadowRoot) {
        const inner = element.shadowRoot.elementFromPoint(x, y);

        if (!inner || inner === element) { break; }

        element = inner;
      }

      if (element && (element.tagName === 'IFRAME' || element.tagName === 'FRAME')) {
        let inner = null;

        try { inner = element.contentDocument; } catch (error) { return null; }

        if (!inner) { return null; }

        const box = element.getBoundingClientRect();

        return hit(inner, x - box.left - element.clientLeft, y - box.top - element.clientTop);
      }

      return link(element);
    }

    return hit(document, x, y);
    """
}

/// The browser's web view. It turns the mouse's back and forward buttons into history steps, which
/// WebKit's own view ignores.
@MainActor
final class BrowserWebView: WKWebView {
  enum HistoryButton: Equatable {
    case back
    case forward
  }

  var onHistoryButton: ((HistoryButton) -> Void)?

  /// The user chose a new-tab item in the context menu.
  var onMenuChoice: (() -> Void)?

  /// The user chose Download Linked File. The lookup answers with the link under the click, or nil
  /// when the page shows none there.
  var onDownloadLinkChoice: ((Task<URL?, Never>) -> Void)?

  private var forwarders: [NewTabMenu.Forwarder] = []

  /// How many times the history record was read. A read costs time in step with the history, so a
  /// test counts them to show that a page's title changes read none.
  private(set) var interactionStateReads = 0

  override var interactionState: Any? {
    get {
      interactionStateReads += 1

      return super.interactionState
    }
    set { super.interactionState = newValue }
  }

  /// A real left mouse-up reached the view. Only the view sees one, so this is how the tab tells a
  /// link the user clicked from a link a script clicked.
  var onMouseUp: (() -> Void)?

  /// The mouse buttons numbered 4 and 5 have button numbers 3 and 4, counting from 0.
  static func historyButton(forButtonNumber number: Int) -> HistoryButton? {
    switch number {
    case 3: return .back
    case 4: return .forward
    default: return nil
    }
  }

  /// Hands an event a program's input command built to this view alone. The event is marked first,
  /// so no key equivalent path honors it. It goes to the handler of its own type and no further.
  func deliver(_ event: NSEvent) {
    SynthesizedEvents.mark(event)

    switch event.type {
    case .mouseMoved: mouseMoved(with: event)
    case .leftMouseDown: mouseDown(with: event)
    case .leftMouseUp: mouseUp(with: event)
    case .scrollWheel: scrollWheel(with: event)
    case .keyDown: keyDown(with: event)
    case .keyUp: keyUp(with: event)
    default: break
    }
  }

  /// A key equivalent from a program's input is never taken, so it cannot become a window key or a
  /// menu command through this view.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !SynthesizedEvents.contains(event) else { return false }

    return super.performKeyEquivalent(with: event)
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)

    forwarders = NewTabMenu.rewrite(menu) { [weak self] in self?.onMenuChoice?() }
    forwarders += takeOverDownloadLinkItem(in: menu, event: event)
  }

  /// Replaces WebKit's action for Download Linked File, which saves nothing here, with the browser's
  /// own download of the link under the click. The lookup starts as the menu opens, so its answer is
  /// ready by the time the user chooses.
  private func takeOverDownloadLinkItem(in menu: NSMenu, event: NSEvent) -> [NewTabMenu.Forwarder] {
    let identifier = "WKMenuItemIdentifierDownloadLinkedFile"

    guard let item = menu.items.first(where: { $0.identifier?.rawValue == identifier }) else {
      return []
    }

    let point = convert(event.locationInWindow, from: nil)
    let lookup = Task { await link(at: point) }

    let forwarder = NewTabMenu.Forwarder(target: nil, action: nil) { [weak self] in
      self?.onDownloadLinkChoice?(lookup)
    }

    item.target = forwarder
    item.action = #selector(NewTabMenu.Forwarder.forward(_:))

    return [forwarder]
  }

  private func link(at point: NSPoint) async -> URL? {
    let zoom = max(pageZoom, 0.01)

    let result = try? await callAsyncJavaScript(
      LinkUnderPoint.script, arguments: ["x": point.x / zoom, "y": point.y / zoom], in: nil,
      contentWorld: .defaultClient)

    return (result as? String).flatMap { URL(string: $0) }
  }

  override func mouseUp(with event: NSEvent) {
    onMouseUp?()

    super.mouseUp(with: event)
  }

  override func otherMouseDown(with event: NSEvent) {
    guard Self.historyButton(forButtonNumber: event.buttonNumber) == nil else { return }

    super.otherMouseDown(with: event)
  }

  override func otherMouseUp(with event: NSEvent) {
    guard let button = Self.historyButton(forButtonNumber: event.buttonNumber) else {
      super.otherMouseUp(with: event)
      return
    }

    onHistoryButton?(button)
  }
}
