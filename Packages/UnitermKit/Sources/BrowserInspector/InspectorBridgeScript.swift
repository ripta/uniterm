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
      "burst": InspectorLimits.eventBurst,
      "perSecond": InspectorLimits.eventsPerSecond,
      "dropReportMs": InspectorLimits.dropReportMilliseconds,
      "queueEvents": InspectorLimits.queuedEvents,
      "queueBytes": InspectorLimits.queuedBytes,
      "drainMs": InspectorLimits.drainMilliseconds,
      "heldEvents": InspectorLimits.heldEvents,
      "heldBytes": InspectorLimits.heldBytes,
      "maxWorkers": InspectorLimits.maxWorkers,
      "maxWorkerId": InspectorLimits.maxWorkerIDBytes,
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
        connection: null, dropped: 0, errors: 0,
        workers: {}, workerCount: 0, tokens: CONFIG.burst, tokenAt: Date.now(), drops: {},
        dropTimer: null, held: null, incoming: null, queue: [], queueBytes: 0, drainTimer: null
      };

      function countDrop(reason, count) {
        B.drops[reason] = (B.drops[reason] || 0) + (count || 1);
        if (B.dropTimer === null && B.alive) {
          B.dropTimer = setTimeout(flushDrops, CONFIG.dropReportMs);
        }
      }

      function flushDrops() {
        B.dropTimer = null;
        var counts = B.drops;
        B.drops = {};
        if (Object.keys(counts).length > 0) { post("dropped", { counts: counts }); }
      }

      function takeToken() {
        var now = Date.now();
        B.tokens = Math.min(CONFIG.burst, B.tokens + (now - B.tokenAt) * CONFIG.perSecond / 1000);
        B.tokenAt = now;
        if (B.tokens < 1) { return false; }
        B.tokens -= 1;
        return true;
      }

      function sendEvent(item) {
        var body = { method: item.method };
        if (item.oversized !== undefined) { body.oversized = item.oversized; }
        else { body.params = item.params === undefined ? null : item.params; }
        if (item.worker !== undefined) { body.worker = item.worker; }
        post("event", body);
      }

      function drain() {
        B.drainTimer = null;
        while (B.queue.length > 0 && takeToken()) {
          var item = B.queue.shift();
          B.queueBytes -= item.size;
          sendEvent(item);
        }
        if (B.queue.length > 0 && B.alive) { B.drainTimer = setTimeout(drain, CONFIG.drainMs); }
      }

      function forwardEvent(method, params, worker, oversized, size) {
        var item = { method: method, params: params, worker: worker, oversized: oversized, size: size || 0 };
        if (B.queue.length === 0 && takeToken()) { sendEvent(item); return; }
        B.queue.push(item);
        B.queueBytes += item.size;
        while (B.queue.length > CONFIG.queueEvents || B.queueBytes > CONFIG.queueBytes) {
          var oldest = B.queue.shift();
          B.queueBytes -= oldest.size;
          countDrop("rate");
        }
        if (B.drainTimer === null && B.alive) { B.drainTimer = setTimeout(drain, CONFIG.drainMs); }
      }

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

      function discardHeld() {
        if (B.held) { countDrop("held", B.held.items.length); }
        B.held = null;
      }

      function targetLost(oldId, newId) {
        if (B.validated !== null && (oldId === null || oldId === B.validated)) {
          B.validated = null;
          B.workers = {}; B.workerCount = 0;
          discardHeld();
          B.incoming = typeof newId === "string" ? newId : null;
          failAll("target-needs-validation");
          post("targetChanged", { old: oldId, "new": newId });
        }
      }

      function hold(targetId, innerText) {
        if (!/^\{"method":"(Console\.messageAdded|Worker\.[A-Za-z]+)"/.test(innerText.slice(0, 64))) { return; }
        if (!B.held || B.held.target !== targetId) { discardHeld(); B.held = { target: targetId, items: [], bytes: 0 }; }
        if (B.held.items.length >= CONFIG.heldEvents || B.held.bytes + innerText.length > CONFIG.heldBytes) { countDrop("held"); return; }
        B.held.items.push(innerText);
        B.held.bytes += innerText.length;
      }

      function releaseHeld(targetId) {
        var held = B.held;
        B.held = null; B.incoming = null;
        if (!held) { return; }
        if (held.target !== targetId) { countDrop("held", held.items.length); return; }
        held.items.forEach(function (text) { tapTarget(targetId, text); });
      }

      function tapWorker(params) {
        if (!params || typeof params.workerId !== "string" || typeof params.message !== "string") { return; }
        var head = params.message.slice(0, 64);
        if (/^\{"method":"Console\.messageRepeatCountUpdated"/.test(head)) { countDrop("repeat"); return; }
        if (!/^\{"method":"Console\.messageAdded"/.test(head)) { return; }
        if (!B.workers[params.workerId]) { return; }
        if (!B.subscribed["Console.messageAdded"]) { return; }
        if (overBytes(params.message, CONFIG.maxForwarded)) {
          forwardEvent("Console.messageAdded", null, params.workerId, params.message.length);
          return;
        }
        var inner = JSON.parse(params.message);
        forwardEvent("Console.messageAdded", inner.params, params.workerId, undefined, params.message.length);
      }

      function trackWorker(params, live) {
        if (!params || typeof params.workerId !== "string" || params.workerId.length === 0
          || params.workerId.length > CONFIG.maxWorkerId) { return; }
        if (live) {
          if (B.workers[params.workerId]) { return; }
          if (B.workerCount >= CONFIG.maxWorkers) { countDrop("worker-cap"); return; }
          if (!takeToken()) { countDrop("worker-rate"); return; }
          B.workers[params.workerId] = true; B.workerCount++;
          post("worker", { id: params.workerId, live: true });
        } else if (B.workers[params.workerId]) {
          delete B.workers[params.workerId]; B.workerCount--;
          if (!takeToken()) { countDrop("worker-rate"); return; }
          post("worker", { id: params.workerId, live: false });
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
        if (targetId !== B.validated) {
          if (targetId === B.incoming) { hold(targetId, innerText); } else { B.dropped++; }
          return;
        }
        var wrapped = /^\{"method":"Worker\.dispatchMessageFromWorker"/.test(innerText.slice(0, 64));
        if (overBytes(innerText, CONFIG.maxForwarded) && !wrapped) { tapOversized(innerText.length, innerText.slice(0, 160), innerText.slice(-48)); return; }
        var message = JSON.parse(innerText);
        if (isOurs(message.id)) { finish(message.id, message); return; }
        if (message.method === "Worker.workerCreated") { trackWorker(message.params, true); return; }
        if (message.method === "Worker.workerTerminated") { trackWorker(message.params, false); return; }
        if (message.method === "Worker.dispatchMessageFromWorker") { tapWorker(message.params); return; }
        if (message.method === "Console.messageRepeatCountUpdated") { countDrop("repeat"); return; }
        if (typeof message.method === "string" && B.subscribed[message.method]) {
          forwardEvent(message.method, message.params, undefined, undefined, innerText.length);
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
        if (methodMatch && methodMatch[1] === "Worker.dispatchMessageFromWorker") {
          countDrop("worker-oversized");
        } else if (methodMatch && B.subscribed[methodMatch[1]]) {
          forwardEvent(methodMatch[1], null, undefined, bytes);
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
        retire: function () {
          B.alive = false; API.alive = false; unhook();
          if (B.dropTimer !== null) { clearTimeout(B.dropTimer); B.dropTimer = null; }
          if (B.drainTimer !== null) { clearTimeout(B.drainTimer); B.drainTimer = null; }
          B.held = null; B.workers = {}; B.queue = []; B.queueBytes = 0;
        },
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
            B.workers = {}; B.workerCount = 0;
            releaseHeld(command.target);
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
