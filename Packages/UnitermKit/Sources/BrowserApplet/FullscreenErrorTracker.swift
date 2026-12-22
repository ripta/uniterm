import Foundation
import WebKit

/// Hears from any frame of a page that a request to enter fullscreen failed, and that the page
/// handled an input that gave it activation.
///
/// The script runs in a world of its own, so the page cannot see it or call its handler. For a
/// failure it only reports that a trusted `fullscreenerror` event fired and when. It does not say
/// why the request failed: the event carries no reason, and whether the budget caused it is for the
/// tab to judge from its own record of when the preference was off.
///
/// The handler holds the tracker weakly. Holding it strongly would make the web view, its
/// controller, the handler, and the tab a cycle.
@MainActor
final class FullscreenErrorTracker {
  static let world = WKContentWorld.world(name: "uniterm.fullscreen-error")
  static let handlerName = "unitermFullscreenError"

  /// Runs in the page's own world in every frame at document start. WebKit builds a prototype's
  /// members when the page's script first touches it, and builds none that the preference hides at
  /// that moment. A page whose first look at `Element` came after the preference went off would lose
  /// `requestFullscreen` for good, so uniterm looks first, while the preference is on. The look
  /// reads two prototypes and changes nothing.
  static let touchSource = "Element.prototype; Document.prototype; 0;"

  /// Runs in every frame at document start. Each failed request, and each input that gives the page
  /// activation, is one small report that the tab handles in constant time, so a page that fails
  /// requests in a loop costs only what its own loop costs.
  ///
  /// WebKit fires `webkitfullscreenerror` right after `fullscreenerror` for the same failure, so the
  /// script listens to the standard one alone and each failure reports once.
  ///
  /// The inputs that give activation are a press of a mouse button and a press of any key but Esc.
  /// The report carries no key and no place. It is sent as the page begins to handle the input, when
  /// the activation is already given, so a report says the activation is no longer on its way.
  static let source = """
    (function () {
      function post(body) {
        try { window.webkit.messageHandlers.\(handlerName).postMessage(body); } catch (error) {}
      }

      function handled(event) {
        if (event.isTrusted && event.key !== 'Escape') { post({ activated: true }); }
      }

      window.addEventListener('mousedown', handled, true);
      window.addEventListener('keydown', handled, true);

      document.addEventListener('fullscreenerror', function (event) {
        if (event.isTrusted) { post({ at: Date.now() }); }
      }, true);
    })();
    """

  /// Called with the time a request failed in a page.
  var onReport: ((Date) -> Void)?

  /// Called as a page handles an input that gave it activation.
  var onActivation: (() -> Void)?

  private weak var controller: WKUserContentController?
  private weak var scripts: TabUserScripts?
  private var proxy: Proxy?

  init() {}

  func install(in controller: WKUserContentController, scripts: TabUserScripts) {
    guard self.controller == nil else { return }

    let proxy = Proxy(tracker: self)

    controller.add(proxy, contentWorld: Self.world, name: Self.handlerName)
    scripts.setFullscreenError(true)

    self.controller = controller
    self.scripts = scripts
    self.proxy = proxy
  }

  func remove() {
    controller?.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world)
    scripts?.setFullscreenError(false)

    controller = nil
    scripts = nil
    proxy = nil
  }

  /// One report. Anything that is not an input's or a dictionary with a finite time is dropped.
  func receive(_ body: Any) {
    guard let dictionary = body as? [String: Any] else { return }

    if dictionary["activated"] as? Bool == true {
      onActivation?()
      return
    }

    guard let milliseconds = dictionary["at"] as? Double, milliseconds.isFinite else { return }

    onReport?(Date(timeIntervalSince1970: milliseconds / 1000))
  }

  @MainActor
  private final class Proxy: NSObject, WKScriptMessageHandler {
    private weak var tracker: FullscreenErrorTracker?

    init(tracker: FullscreenErrorTracker) {
      self.tracker = tracker
    }

    func userContentController(
      _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      tracker?.receive(message.body)
    }
  }
}
