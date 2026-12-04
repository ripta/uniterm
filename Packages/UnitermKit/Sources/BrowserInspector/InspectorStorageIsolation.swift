import WebKit

/// Gives the hidden frontend storage of its own.
///
/// WebKit builds the frontend of an inspector with the default persistent website data store, and
/// `_WKInspector` offers no way to choose another. That store holds the user's own Web Inspector
/// state: its settings in `localStorage`, and its breakpoints and Local Overrides in IndexedDB. A
/// hidden frontend that shared it would apply the user's choices to a controller's tab, and would
/// write its own into the user's inspector.
///
/// A script that runs at document start, before any frontend script, replaces both stores with ones
/// that live in the page's memory. The frontend then starts from its defaults, and nothing it saves
/// leaves its document. The connection refuses to go on when the replacement is not in place, so a
/// frontend never runs on the shared store.
///
/// The replacement belongs to the bridge's use of the view. When the bridge's session ends, the
/// script comes off, and a document that still runs on the replacement is reloaded, so the user's
/// inspector never opens on it.
@MainActor
enum InspectorStorageIsolation {
  static let marker = "__unitermStorageIsolated"

  static let source = """
    (function () {
      "use strict";
      var data = new Map();
      var storage = new Proxy({}, {
        get: function (target, name) {
          if (name === "getItem") { return function (key) { key = String(key); return data.has(key) ? data.get(key) : null; }; }
          if (name === "setItem") { return function (key, value) { data.set(String(key), String(value)); }; }
          if (name === "removeItem") { return function (key) { data.delete(String(key)); }; }
          if (name === "clear") { return function () { data.clear(); }; }
          if (name === "key") { return function (index) { var keys = Array.from(data.keys()); return index < keys.length ? keys[index] : null; }; }
          if (name === "length") { return data.size; }
          if (typeof name === "symbol") { return undefined; }
          return data.has(name) ? data.get(name) : undefined;
        },
        set: function (target, name, value) { data.set(String(name), String(value)); return true; },
        deleteProperty: function (target, name) { data.delete(String(name)); return true; },
        has: function (target, name) { return data.has(String(name)); },
        ownKeys: function () { return Array.from(data.keys()); },
        getOwnPropertyDescriptor: function (target, name) {
          return data.has(name) ? { value: data.get(name), enumerable: true, configurable: true, writable: true } : undefined;
        }
      });
      Object.defineProperty(window, "localStorage", { value: storage, configurable: true });
      Object.defineProperty(window, "indexedDB", { value: undefined, configurable: true });
      Object.defineProperty(window, "\(marker)", { value: true });
    })();
    """

  /// Adds the script to `frontend`, once. A frontend view that WebKit hands back keeps it.
  static func install(on frontend: WKWebView) {
    let controller = frontend.configuration.userContentController

    guard !controller.userScripts.contains(where: { $0.source == source }) else { return }

    controller.addUserScript(
      WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true,
        in: .page))
  }

  /// Takes the script off `frontend`, and leaves every other user script in place. WebKit hands the
  /// same view to the user's own inspector later, so a script left on it would put the user's
  /// settings, breakpoints, and overrides on in-memory stores.
  static func remove(from frontend: WKWebView) {
    let controller = frontend.configuration.userContentController
    let others = controller.userScripts.filter { $0.source != source }

    guard others.count != controller.userScripts.count else { return }

    controller.removeAllUserScripts()

    for script in others { controller.addUserScript(script) }
  }

  /// Whether the frontend's current document runs on the replacement stores.
  static func isActive(in frontend: WKWebView) async -> Bool {
    let value = try? await frontend.callAsyncJavaScript(
      "return window.\(marker) === true", arguments: [:], in: nil, contentWorld: .page)

    return (value as? Bool) == true
  }
}
