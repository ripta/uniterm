import Foundation

/// The script that runs inside the hidden inspector frontend. It runs in the frontend's own content
/// process, never in the app.
///
/// It is the only code that touches the frontend's internals: `InspectorBackend`,
/// `InspectorFrontendHost`, and `WI`. It sends host commands to the inspected tab's page target and
/// reports replies and events back as bounded messages. The frontend slices before it reports. A
/// message past the forward limit reaches the host only as a notice with its size.
///
/// The host calls it with a session token and a strictly increasing sequence. The bridge refuses
/// any call whose token is not the live session's, which covers an old session. The inspected page
/// has no path to the frontend, so it cannot call the bridge at all.
enum InspectorBridgeScript {
  static let globalName = "__unitermInspectorBridge"
  static let handlerName = "unitermInspectorBridge"

  static func source(
    handlerName: String, expectations: InspectorExpectations, admission: InspectorAdmission
  ) -> String {
    var config: [String: Any] = [
      "handler": handlerName,
      "idBase": InspectorLimits.idBase,
      "maxForwarded": InspectorLimits.maxForwardedMessageBytes,
      "maxEnvelope": InspectorLimits.maxEnvelopeBytes,
      "maxCommand": InspectorLimits.maxCommandBytes,
      "maxPending": InspectorLimits.maxPending,
      "parseLimit": 128 * 1024,
      "readyAttempts": 400,
      "readyIntervalMs": 25,
      "commands": expectations.commands.map(\.name),
      "events": expectations.events.map(\.name),
    ]

    if let methods = admission.methods { config["admittedMethods"] = methods.sorted() }
    if let events = admission.events { config["admittedEvents"] = events.sorted() }

    let data = try! JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    let json = String(decoding: data, as: UTF8.self)

    return template.replacingOccurrences(of: "__CONFIG__", with: json)
      .replacingOccurrences(of: "__GLOBAL__", with: globalName)
  }

  private static let template = #"""
    (function () {
      "use strict";
      var CONFIG = __CONFIG__;
      var previous = window.__GLOBAL__;
      if (previous && typeof previous.retire === "function") { previous.retire(); }

      var B = {
        alive: true, token: null, generation: 0, seq: 0, hostSeq: 0, validated: null,
        subscribed: {}, inner: {}, outer: {}, pendingCount: 0, original: null, wrapper: null,
        connection: null, dropped: 0, errors: 0
      };

      function overBytes(text, limit) {
        if (text.length > limit) { return true; }
        if (text.length * 3 <= limit) { return false; }
        return new TextEncoder().encode(text).length > limit;
      }

      function post(kind, body) {
        if (!B.alive || !B.token) { return; }
        body = body || {};
        body.session = B.token; body.gen = B.generation; body.seq = ++B.seq; body.kind = kind;
        var text = JSON.stringify(body);
        if (overBytes(text, CONFIG.maxEnvelope)) {
          B.dropped++;
          text = JSON.stringify({ session: B.token, gen: B.generation, seq: B.seq, kind: "dropped",
            reason: "envelope", bytes: text.length });
        }
        window.webkit.messageHandlers[CONFIG.handler].postMessage(text);
      }

      function isOurs(id) { return typeof id === "number" && id >= CONFIG.idBase; }

      function registrations() {
        var result = { commands: {}, events: {}, registryError: null };
        try {
          var domains = InspectorBackend._registeredDomains;
          function domainOf(name) { return domains[name.split(".")[0]]; }
          CONFIG.commands.forEach(function (name) {
            var domain = domainOf(name), found = null;
            var set = domain && domain._supportedCommandsForTargetType._map.get("page");
            if (set) {
              Array.from(set).forEach(function (command) {
                if (command._qualifiedName === name) {
                  found = {
                    parameters: (command._callSignature || []).map(function (p) {
                      return { name: p.name, type: String(p.type), optional: !!p.optional };
                    }),
                    reply: Array.from(command._replySignature || [])
                  };
                }
              });
            }
            result.commands[name] = found;
          });
          CONFIG.events.forEach(function (name) {
            var domain = domainOf(name), found = null;
            var set = domain && domain._supportedEventsForTargetType._map.get("page");
            if (set) {
              Array.from(set).forEach(function (event) {
                if (event._qualifiedName === name) {
                  found = { parameters: Array.from(event._parameterNames || []) };
                }
              });
            }
            result.events[name] = found;
          });
        } catch (error) {
          result.registryError = String(error && error.message || error);
        }
        return result;
      }

      function mainTargetId() {
        var target = typeof WI !== "undefined" && WI.mainTarget;
        return target && target.type === "page" ? target.identifier : null;
      }

      function targetLost(oldId, newId) {
        if (B.validated !== null && (oldId === null || oldId === B.validated)) {
          B.validated = null;
          failAll("target-needs-validation");
          post("targetChanged", { old: oldId, "new": newId });
        }
      }

      function failAll(reason) {
        Object.keys(B.inner).forEach(function (innerId) {
          var requestId = B.inner[innerId];
          post("reply", { requestId: requestId, ok: false, error: { message: reason } });
        });
        B.inner = {}; B.outer = {}; B.pendingCount = 0;
      }

      function finish(innerId, message) {
        var requestId = B.inner[innerId];
        if (requestId === undefined) { return; }
        delete B.inner[innerId];
        B.pendingCount--;
        Object.keys(B.outer).forEach(function (key) {
          if (B.outer[key] === requestId) { delete B.outer[key]; }
        });
        if (message.error !== undefined) {
          post("reply", { requestId: requestId, ok: false, error: message.error });
        } else {
          post("reply", { requestId: requestId, ok: true, result: message.result });
        }
      }

      function tapTarget(targetId, innerText) {
        if (targetId !== B.validated) { B.dropped++; return; }
        if (overBytes(innerText, CONFIG.maxForwarded)) { tapOversized(innerText.length, innerText.slice(0, 160), innerText.slice(-48)); return; }
        var message = JSON.parse(innerText);
        if (isOurs(message.id)) { finish(message.id, message); return; }
        if (typeof message.method === "string" && B.subscribed[message.method]) {
          post("event", { method: message.method, params: message.params === undefined ? null : message.params });
        }
      }

      function tapOversized(bytes, head, tail) {
        var idMatch = /"id":(\d+)\}$/.exec(tail);
        if (idMatch && isOurs(Number(idMatch[1]))) {
          var innerId = Number(idMatch[1]);
          var requestId = B.inner[innerId];
          if (requestId === undefined) { return; }
          delete B.inner[innerId];
          B.pendingCount--;
          post("reply", { requestId: requestId, ok: false, oversized: bytes });
          return;
        }
        var methodMatch = /^\{"method":"([A-Za-z]+\.[A-Za-z]+)"/.exec(head);
        if (methodMatch && B.subscribed[methodMatch[1]]) {
          post("event", { method: methodMatch[1], oversized: bytes });
        }
      }

      function tap(message) {
        if (!B.alive) { return; }
        var text = typeof message === "string" ? message : null;
        if (text !== null && text.length > CONFIG.parseLimit) {
          var head = /^\{"method":"Target\.dispatchMessageFromTarget","params":\{"targetId":"([^"]+)","message":"/.exec(text.slice(0, 200));
          if (!head) { return; }
          var tail = text.slice(-64).replace(/\\"/g, "\"");
          var inner = text.slice(head[0].length, head[0].length + 160).replace(/\\"/g, "\"");
          if (head[1] !== B.validated) { B.dropped++; return; }
          tapOversized(text.length, inner, tail.replace(/"\}\}$/, ""));
          return;
        }
        var parsed = text !== null ? JSON.parse(text) : message;
        if (parsed.method === "Target.dispatchMessageFromTarget") {
          tapTarget(parsed.params.targetId, parsed.params.message);
        } else if (parsed.method === "Target.didCommitProvisionalTarget") {
          targetLost(parsed.params.oldTargetId, parsed.params.newTargetId);
        } else if (parsed.method === "Target.targetDestroyed") {
          targetLost(parsed.params.targetId, null);
        } else if (isOurs(parsed.id)) {
          if (parsed.error !== undefined && B.outer[parsed.id] !== undefined) {
            var requestId = B.outer[parsed.id];
            Object.keys(B.inner).forEach(function (key) { if (B.inner[key] === requestId) { delete B.inner[key]; B.pendingCount--; } });
            delete B.outer[parsed.id];
            post("reply", { requestId: requestId, ok: false, error: parsed.error });
          } else {
            delete B.outer[parsed.id];
          }
        }
      }

      function hook() {
        var connection = InspectorBackend.backendConnection;
        B.connection = connection;
        B.original = connection.dispatch;
        B.wrapper = function (message) {
          try { tap(message); } catch (error) { B.errors++; }
          return B.original.apply(this, arguments);
        };
        connection.dispatch = B.wrapper;
      }

      function unhook() {
        if (B.connection && B.connection.dispatch === B.wrapper) { B.connection.dispatch = B.original; }
        B.connection = null;
      }

      function waitUntilReady(attempt) {
        if (!B.alive) { return; }
        var ready = typeof InspectorBackend !== "undefined" && InspectorBackend.backendConnection
          && typeof InspectorFrontendHost !== "undefined" && mainTargetId() !== null;
        if (ready) {
          try {
            hook();
            post("ready", { target: mainTargetId(), registrations: registrations() });
          } catch (error) {
            post("failed", { reason: String(error && error.message || error) });
          }
          return;
        }
        if (attempt >= CONFIG.readyAttempts) {
          post("failed", { reason: "the frontend never reached a page target" });
          return;
        }
        setTimeout(function () { waitUntilReady(attempt + 1); }, CONFIG.readyIntervalMs);
      }

      function answer(ok, extra) {
        var body = extra || {};
        body.ok = ok;
        return JSON.stringify(body);
      }

      var API = {
        alive: true,
        start: function (token, generation) {
          B.token = token; B.generation = generation;
          waitUntilReady(0);
          return "started";
        },
        retire: function () { B.alive = false; API.alive = false; unhook(); },
        deliver: function (token, text) {
          if (!B.alive || token !== B.token) { return answer(false, { error: "stale-session" }); }
          if (typeof text !== "string" || overBytes(text, CONFIG.maxCommand)) { return answer(false, { error: "oversized-command" }); }
          var command;
          try { command = JSON.parse(text); } catch (error) { return answer(false, { error: "malformed" }); }
          if (typeof command.n !== "number" || command.n <= B.hostSeq) { return answer(false, { error: "replayed" }); }
          B.hostSeq = command.n;
          if (command.op === "validate") {
            if (mainTargetId() !== command.target) { return answer(false, { error: "target-refused" }); }
            B.validated = command.target;
            return answer(true);
          }
          if (command.op === "inspect") {
            return answer(true, { target: mainTargetId(), registrations: registrations(), hooked: B.connection !== null });
          }
          if (command.op === "subscribe") {
            B.subscribed = {};
            (command.events || []).forEach(function (name) {
              if (!/^[A-Z][A-Za-z]*\.[a-z][A-Za-z]*$/.test(name)) { return; }
              if (CONFIG.admittedEvents && CONFIG.admittedEvents.indexOf(name) < 0) { return; }
              B.subscribed[name] = true;
            });
            return answer(true);
          }
          if (command.op === "pending") { return answer(true, { count: B.pendingCount }); }
          if (command.op === "release") {
            var releaseInner = CONFIG.idBase + command.requestId;
            if (B.inner[releaseInner] !== undefined) { delete B.inner[releaseInner]; B.pendingCount--; }
            delete B.outer[CONFIG.idBase + 500000000 + command.requestId];
            return answer(true);
          }
          if (command.op === "dispose") {
            var remaining = B.pendingCount;
            API.retire();
            return answer(true, { pending: remaining });
          }
          if (command.op !== "send") { return answer(false, { error: "unknown-op" }); }
          if (B.validated === null) { return answer(false, { error: "target-not-validated" }); }
          if (command.target !== undefined && command.target !== B.validated) { return answer(false, { error: "target-refused" }); }
          if (mainTargetId() !== B.validated) {
            var lost = B.validated;
            targetLost(lost, mainTargetId());
            return answer(false, { error: "target-needs-validation" });
          }
          if (!/^[A-Z][A-Za-z]*\.[a-z][A-Za-z]*$/.test(command.method) || command.method.indexOf("Target.") === 0) {
            return answer(false, { error: "method-refused" });
          }
          if (CONFIG.admittedMethods && CONFIG.admittedMethods.indexOf(command.method) < 0) {
            return answer(false, { error: "method-refused" });
          }
          if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
          var innerId = CONFIG.idBase + command.requestId;
          var outerId = CONFIG.idBase + 500000000 + command.requestId;
          B.inner[innerId] = command.requestId; B.outer[outerId] = command.requestId; B.pendingCount++;
          var inner = JSON.stringify({ id: innerId, method: command.method, params: command.params || {} });
          InspectorFrontendHost.sendMessageToBackend(JSON.stringify({ id: outerId,
            method: "Target.sendMessageToTarget", params: { targetId: B.validated, message: inner } }));
          return answer(true);
        }
      };

      window.__GLOBAL__ = API;
      return "installed";
    })()
    """#
}
