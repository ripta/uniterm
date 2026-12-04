import WebKit

/// Keeps a pause that lands before the bridge from reaching the hidden frontend.
///
/// The frontend connects its backend while its document loads, and the bridge goes in only once
/// that load has finished. A page that runs `debugger;` from its first moment can pause in between.
/// The frontend then handles the pause itself: `WI._debuggerDidPause` calls `bringToFront`, the
/// window comes up, and the session reads it as the user's inspector.
///
/// A script that runs at document start closes that gap in two ways. It wraps the backend
/// connection's `dispatch` as soon as the frontend creates the connection. From the first message
/// that carries `Debugger.paused`, it holds that message and every later one, in order, so the
/// frontend never sees a pause before the bridge does. When the bridge hooks in, it takes the held
/// messages through its own tap, which resumes a foreign pause and counts it. The script also
/// replaces `bringToFront` from the start, so the window cannot come up even if a pause slips past
/// the hold. The bridge keeps the original and puts it back when it unhooks.
///
/// The script shares the storage isolation's lifecycle. It goes on and comes off with it, so a
/// document that runs it is reloaded or closed when the bridge's session ends, the same as one that
/// runs the replacement stores. The user's inspector never runs on a held connection.
@MainActor
enum InspectorEarlyHold {
  static let marker = "__unitermEarlyHold"

  static let source = """
    (function () {
      "use strict";
      if (window.\(marker)) { return; }
      var early = { held: [], holding: false, released: false, bring: null, bringCalls: 0 };

      function carriesPause(message) {
        var text = typeof message === "string" ? message : null;
        if (text === null && message && typeof message === "object") {
          if (message.method === "Debugger.paused") { return true; }
          var params = message.params;
          text = params && typeof params.message === "string" ? params.message : null;
        }
        return text !== null && /Debugger\\.paused/.test(text.slice(0, 512));
      }

      function wrap(connection) {
        var real = connection.dispatch;
        connection.dispatch = function (message) {
          if (!early.released && (early.holding || carriesPause(message))) {
            early.holding = true;
            early.held.push(message);
            return undefined;
          }
          return real.apply(this, arguments);
        };
      }

      early.release = function (deliver) {
        early.released = true;
        var held = early.held;
        early.held = [];
        for (var i = 0; i < held.length; i++) { deliver(held[i]); }
        return held.length;
      };

      function stubBring(host) {
        if (!host || early.bring !== null) { return; }
        try {
          early.bring = host.bringToFront;
          host.bringToFront = function () { early.bringCalls++; };
        } catch (error) { early.bring = null; }
      }

      if (typeof InspectorFrontendHost !== "undefined") { stubBring(InspectorFrontendHost); }

      var backend;
      Object.defineProperty(window, "InspectorBackend", {
        configurable: true, enumerable: true,
        get: function () { return backend; },
        set: function (value) {
          backend = value;
          if (!value || typeof value !== "object") { return; }
          var connection;
          Object.defineProperty(value, "backendConnection", {
            configurable: true, enumerable: true,
            get: function () { return connection; },
            set: function (next) {
              connection = next;
              if (next && typeof next.dispatch === "function") { wrap(next); }
              if (typeof InspectorFrontendHost !== "undefined") { stubBring(InspectorFrontendHost); }
            }
          });
        }
      });

      Object.defineProperty(window, "\(marker)", { value: early });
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

  /// Takes the script off `frontend`, and leaves every other user script in place.
  static func remove(from frontend: WKWebView) {
    let controller = frontend.configuration.userContentController
    let others = controller.userScripts.filter { $0.source != source }

    guard others.count != controller.userScripts.count else { return }

    controller.removeAllUserScripts()

    for script in others { controller.addUserScript(script) }
  }
}
