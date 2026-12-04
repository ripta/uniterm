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
///
/// A network event reaches the host as a projection with fixed fields and caps, never as WebKit's
/// message. A response body is read by a dedicated transfer. The bridge checks the body's size
/// against its request table before it sends the command, keeps the decoded bytes, and hands them
/// to the host in chunks.
enum InspectorBridgeScript {
  static let globalName = "__unitermInspectorBridge"
  static let handlerName = "unitermInspectorBridge"

  static func source(
    handlerName: String, expectations: InspectorExpectations, admission: InspectorAdmission,
    controlIDSpan: Int = InspectorLimits.controlIDSpan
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
      "netBurst": InspectorLimits.networkBurst,
      "netPerSecond": InspectorLimits.networkPerSecond,
      "netQueueEvents": InspectorLimits.networkQueuedEvents,
      "netQueueBytes": InspectorLimits.networkQueuedBytes,
      "netParse": InspectorLimits.networkParseBytes,
      "maxTracked": InspectorLimits.maxTrackedRequests,
      "idBytes": NetworkLimits.idBytes,
      "urlBytes": NetworkLimits.urlBytes,
      "methodBytes": NetworkLimits.methodBytes,
      "typeBytes": NetworkLimits.typeBytes,
      "frameBytes": NetworkLimits.frameBytes,
      "statusTextBytes": NetworkLimits.statusTextBytes,
      "mimeBytes": NetworkLimits.mimeBytes,
      "errorBytes": NetworkLimits.errorBytes,
      "locationBytes": NetworkLimits.locationBytes,
      "sourceBytes": NetworkLimits.sourceBytes,
      "maxHeaders": NetworkLimits.headers,
      "headerNameBytes": NetworkLimits.headerNameBytes,
      "headerValueBytes": NetworkLimits.headerValueBytes,
      "headersBytes": NetworkLimits.headersBytes,
      "textLimit": NetworkLimits.textBodyBytes,
      "binaryLimit": NetworkLimits.bodyBytes,
      "binaryPrefixes": NetworkLimits.binaryPrefixes,
      "binaryTypes": NetworkLimits.binaryTypes.sorted(),
      "binaryKinds": NetworkLimits.binaryKinds,
      "chunkBytes": InspectorLimits.bodyChunkBytes,
      "bodyWaitMs": 20_000,
      "maxRetentionMs": 120_000,
      "maxRules": InspectorLimits.maxInterceptRules,
      "maxPattern": InspectorLimits.maxInterceptPatternBytes,
      "matchChars": InspectorLimits.maxMatchedAddressChars,
      "maxHeld": InspectorLimits.maxHeldIntercepts,
      "maxMock": InspectorLimits.maxMockBodyBytes,
      "maxPostData": InspectorLimits.maxPostDataBytes,
      "maxEditHeaders": InspectorLimits.maxEditedHeaders,
      "ctlBurst": InspectorLimits.interceptBurst,
      "ctlPerSecond": InspectorLimits.interceptsPerSecond,
      "holdFallbackMs": Int(InspectorLimits.interceptFallback.components.seconds) * 1000
        + Int(InspectorLimits.interceptFallback.components.attoseconds / 1_000_000_000_000_000),
      "resetWaitMs": InspectorLimits.resetWaitMilliseconds,
      "controlMethods": ControlProtocol.methods,
      "maxBreakpoints": InspectorLimits.maxBreakpoints,
      "maxBpPattern": InspectorLimits.maxBreakpointPatternBytes,
      "maxFrames": InspectorLimits.maxPausedFrames,
      "fnBytes": InspectorLimits.pausedFunctionBytes,
      "maxExpression": InspectorLimits.maxExpressionBytes,
      "dbgParse": InspectorLimits.debugParseChars,
      "evalChars": InspectorLimits.evalStringChars,
      "profMaxMs": InspectorLimits.profileMaxMilliseconds,
      "profParse": InspectorLimits.profileParseChars,
      "profBytes": NetworkLimits.bodyBytes,
      "cssRules": InspectorLimits.cssRules,
      "cssProps": InspectorLimits.cssProperties,
      "cssText": InspectorLimits.cssTextBytes,
      "cssReply": InspectorLimits.cssReplyBytes,
      "cssSelector": InspectorLimits.cssSelectorBytes,
      "dbgFallbackMs": Int(InspectorLimits.debugFallback.components.seconds) * 1000
        + Int(InspectorLimits.debugFallback.components.attoseconds / 1_000_000_000_000_000),
      "stepSettleMs": Int(InspectorLimits.stepSettle.components.seconds) * 1000
        + Int(InspectorLimits.stepSettle.components.attoseconds / 1_000_000_000_000_000),
      "commands": expectations.commands.map(\.name),
      "events": expectations.events.map(\.name),
      "rawMethods": InspectorRawAdmission.admittedMethods,
      "rawChangingMethods": InspectorRawAdmission.changingMethods,
      "rawWorkerMethods": InspectorRawAdmission.workerMethods.sorted(),
      "rawGroupMethods": InspectorRawAdmission.groupMethods.sorted(),
      "rawExcludedEvents": InspectorRawAdmission.excludedEvents.sorted(),
      "rawExcludedDomains": InspectorRawAdmission.excludedEventDomains.sorted(),
      "rawGroup": InspectorRawAdmission.group,
      "rawMaxParams": InspectorRawAdmission.maxParameterBytes,
      "rawMaxPending": InspectorRawAdmission.maxInFlight,
      "rawMaxSubs": InspectorRawAdmission.maxSubscriptions,
      "rawMax": InspectorRawAdmission.maxResultBytes,
      "rawParse": InspectorRawAdmission.parseChars,
      "rawInline": InspectorRawAdmission.inlineBytes,
      "rawPageSize": InspectorRawAdmission.maxPageSize,
      "ctlIdBase": InspectorLimits.idBase + InspectorLimits.controlIDOffset,
      "ctlIdSpan": controlIDSpan,
      "rawIdBase": InspectorLimits.idBase + InspectorLimits.rawIDOffset,
      "rawIdSpan": InspectorLimits.rawIDSpan,
      "rawBurst": InspectorLimits.rawBurst,
      "rawPerSecond": InspectorLimits.rawPerSecond,
      "rawQueueEvents": InspectorLimits.rawQueuedEvents,
      "rawQueueBytes": InspectorLimits.rawQueuedBytes,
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

      function newLane(burst, perSecond, maxEvents, maxBytes) {
        return { burst: burst, perSecond: perSecond, maxEvents: maxEvents, maxBytes: maxBytes,
          tokens: burst, tokenAt: Date.now(), queue: [], queueBytes: 0, timer: null };
      }

      var B = {
        alive: true, token: null, generation: 0, seq: 0, hostSeq: 0, validated: null,
        subscribed: {}, inner: {}, outer: {}, pendingCount: 0, original: null, wrapper: null,
        connection: null, dropped: 0, errors: 0,
        workers: {}, workerCount: 0, drops: { console: {}, network: {}, control: {}, raw: {} },
        dropTimer: null, held: null, incoming: null,
        lanes: {
          console: newLane(CONFIG.burst, CONFIG.perSecond, CONFIG.queueEvents, CONFIG.queueBytes),
          network: newLane(CONFIG.netBurst, CONFIG.netPerSecond, CONFIG.netQueueEvents, CONFIG.netQueueBytes),
          control: newLane(CONFIG.ctlBurst, CONFIG.ctlPerSecond, 0, 0),
          raw: newLane(CONFIG.rawBurst, CONFIG.rawPerSecond, CONFIG.rawQueueEvents, CONFIG.rawQueueBytes)
        },
        raw: { subscribed: {}, subCount: 0, calls: {}, outers: {}, byRequest: {}, pending: 0, seq: 0,
          group: false, groupWorkers: {}, issued: {} },
        reqs: {}, reqOrder: [], evicted: 0, body: null, bodySends: 0,
        after: {}, project: {}, dbgIds: {},
        ctl: { rules: {}, ruleCount: 0, held: {}, heldCount: 0, cache: null, quiet: false, seq: 0, callbacks: {}, outers: {}, resetTimer: null },
        dbg: { on: false, latched: false, episode: 0, paused: null, stepping: false, expect: null, bps: {}, bpCount: 0,
          wk: {}, exc: null, baseExc: undefined, frames: [], fallback: null, css: null, stepTimer: null, stepEpisode: 0 },
        prof: null, bring: null, bringCalls: 0
      };

      function countDrop(feature, reason, count) {
        var counts = B.drops[feature];
        counts[reason] = (counts[reason] || 0) + (count || 1);
        if (B.dropTimer === null && B.alive) {
          B.dropTimer = setTimeout(flushDrops, CONFIG.dropReportMs);
        }
      }

      function flushDrops() {
        B.dropTimer = null;
        ["console", "network", "control", "raw"].forEach(function (feature) {
          var counts = B.drops[feature];
          B.drops[feature] = {};
          if (Object.keys(counts).length > 0) { post("dropped", { feature: feature, counts: counts }); }
        });
      }

      function takeToken(lane) {
        var now = Date.now();
        lane.tokens = Math.min(lane.burst, lane.tokens + (now - lane.tokenAt) * lane.perSecond / 1000);
        lane.tokenAt = now;
        if (lane.tokens < 1) { return false; }
        lane.tokens -= 1;
        return true;
      }

      function sendEvent(item) {
        var body = { method: item.method };
        if (item.oversized !== undefined) { body.oversized = item.oversized; }
        else { body.params = item.params === undefined ? null : item.params; }
        if (item.worker !== undefined) { body.worker = item.worker; }
        post(item.feature === "raw" ? "rawEvent" : "event", body);
      }

      function drain(feature) {
        var lane = B.lanes[feature];
        lane.timer = null;
        while (lane.queue.length > 0 && takeToken(lane)) {
          var item = lane.queue.shift();
          lane.queueBytes -= item.size;
          sendEvent(item);
        }
        if (lane.queue.length > 0 && B.alive) { lane.timer = setTimeout(function () { drain(feature); }, CONFIG.drainMs); }
      }

      function forwardEvent(feature, method, params, worker, oversized, size) {
        var lane = B.lanes[feature];
        var item = { feature: feature, method: method, params: params, worker: worker, oversized: oversized, size: size || 0 };
        if (lane.queue.length === 0 && takeToken(lane)) { sendEvent(item); return; }
        lane.queue.push(item);
        lane.queueBytes += item.size;
        while (lane.queue.length > lane.maxEvents || lane.queueBytes > lane.maxBytes) {
          var oldest = lane.queue.shift();
          lane.queueBytes -= oldest.size;
          countDrop(feature, "rate");
        }
        if (lane.timer === null && B.alive) { lane.timer = setTimeout(function () { drain(feature); }, CONFIG.drainMs); }
      }

      function overBytes(text, limit) {
        if (text.length > limit) { return true; }
        if (text.length * 3 <= limit) { return false; }
        return new TextEncoder().encode(text).length > limit;
      }

      function utf8Length(text) { return new TextEncoder().encode(text).length; }

      function cutBytes(text, limit) {
        if (typeof text !== "string") { return ""; }
        if (text.length * 3 <= limit) { return text; }
        var bytes = new TextEncoder().encode(text);
        if (bytes.length <= limit) { return text; }
        var end = limit;
        while (end > 0 && (bytes[end] & 0xC0) === 0x80) { end--; }
        return new TextDecoder().decode(bytes.subarray(0, end));
      }

      function post(kind, body) {
        if (!B.alive || !B.token) { return; }
        body = body || {};
        body.session = B.token; body.gen = B.generation; body.seq = ++B.seq; body.kind = kind;
        var text = JSON.stringify(body);
        if (overBytes(text, CONFIG.maxEnvelope)) {
          B.dropped++;
          text = JSON.stringify({ session: B.token, gen: B.generation, seq: B.seq, kind: "dropped",
            feature: "console", reason: "envelope", bytes: text.length });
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
          result.raw = {};
          CONFIG.rawMethods.forEach(function (name) {
            var domain = domainOf(name), signature = null;
            var set = domain && domain._supportedCommandsForTargetType._map.get("page");
            if (set) {
              Array.from(set).forEach(function (command) {
                if (command._qualifiedName === name) {
                  signature = (command._callSignature || []).map(function (p) {
                    return p.name + ":" + String(p.type) + (p.optional ? "?" : "");
                  }).join(",");
                }
              });
            }
            result.raw[name] = signature;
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
        if (B.held) { countDrop("console", "held", B.held.items.length); }
        B.held = null;
      }

      function targetLost(oldId, newId) {
        if (B.validated !== null && (oldId === null || oldId === B.validated)) {
          B.validated = null;
          B.workers = {}; B.workerCount = 0;
          B.reqs = {}; B.reqOrder = [];
          ctlTargetLost();
          failBody("target");
          discardHeld();
          B.incoming = typeof newId === "string" ? newId : null;
          failAll("target-needs-validation");
          post("targetChanged", { old: oldId, "new": newId });
        }
      }

      function hold(targetId, innerText) {
        if (!/^\{"method":"(Console\.messageAdded|Network\.[A-Za-z]+|Worker\.[A-Za-z]+)"/.test(innerText.slice(0, 64))) { return; }
        if (/^\{"method":"Network\.[a-z]+Intercepted"/.test(innerText.slice(0, 64))) { return; }
        if (!B.held || B.held.target !== targetId) { discardHeld(); B.held = { target: targetId, items: [], bytes: 0 }; }
        if (B.held.items.length >= CONFIG.heldEvents || B.held.bytes + innerText.length > CONFIG.heldBytes) { countDrop("console", "held"); return; }
        B.held.items.push(innerText);
        B.held.bytes += innerText.length;
      }

      function releaseHeld(targetId) {
        var held = B.held;
        B.held = null; B.incoming = null;
        if (!held) { return; }
        if (held.target !== targetId) { countDrop("console", "held", held.items.length); return; }
        held.items.forEach(function (text) { tapTarget(targetId, text); });
      }

      function tapWorker(params, targetId) {
        if (!params || typeof params.workerId !== "string" || typeof params.message !== "string") { return; }
        if (rawWorkerMessage(params)) { return true; }
        var head = params.message.slice(0, 64);
        if (/^\{"(result|error)"/.test(head) && ctlSettleReply(params.message)) { return true; }
        if (/^\{"method":"Debugger\.(paused|resumed|breakpointResolved)"/.test(head)) { return dbgWorkerEvent(params, head, targetId); }
        if (/^\{"method":"Console\.messageRepeatCountUpdated"/.test(head)) { countDrop("console", "repeat"); return; }
        var network = /^\{"method":"Network\./.test(head);
        if (!network && !/^\{"method":"Console\.messageAdded"/.test(head)) { return; }
        if (!B.workers[params.workerId]) { return; }
        if (network) {
          if (params.message.length > CONFIG.netParse) { countDrop("network", "oversized"); return; }
          var netMessage = JSON.parse(params.message);
          netEvent(netMessage.method, netMessage.params, params.workerId);
          return;
        }
        if (!B.subscribed["Console.messageAdded"]) { return; }
        if (overBytes(params.message, CONFIG.maxForwarded)) {
          forwardEvent("console", "Console.messageAdded", null, params.workerId, params.message.length);
          return;
        }
        var inner = JSON.parse(params.message);
        forwardEvent("console", "Console.messageAdded", inner.params, params.workerId, undefined, params.message.length);
      }

      // A worker's message from a target the bridge has not validated yet. Only the bridge's own
      // replies and a worker's debugger events are taken. A pause the frontend saw would leave the
      // worker stopped, since only the bridge resumes it.
      function tapEarlyWorker(targetId, innerText) {
        var params = JSON.parse(innerText).params;
        if (!params || typeof params.workerId !== "string" || typeof params.message !== "string") { return false; }
        var head = params.message.slice(0, 64);
        if (/^\{"(result|error)"/.test(head) && ctlSettleReply(params.message)) { return true; }
        if (/^\{"method":"Debugger\.(paused|resumed|breakpointResolved)"/.test(head)) { return dbgWorkerEvent(params, head, targetId); }
        return false;
      }

      function trackWorker(params, live) {
        if (!params || typeof params.workerId !== "string" || params.workerId.length === 0
          || params.workerId.length > CONFIG.maxWorkerId) { return; }
        var lane = B.lanes.console;
        if (live) {
          if (B.workers[params.workerId]) { return; }
          if (B.workerCount >= CONFIG.maxWorkers) { countDrop("console", "worker-cap"); return; }
          if (!takeToken(lane)) { countDrop("console", "worker-rate"); return; }
          B.workers[params.workerId] = true; B.workerCount++;
          post("worker", { id: params.workerId, live: true });
        } else if (B.workers[params.workerId]) {
          delete B.workers[params.workerId]; B.workerCount--;
          if (!takeToken(lane)) { countDrop("console", "worker-rate"); return; }
          post("worker", { id: params.workerId, live: false });
        }
      }

      function failAll(reason) {
        Object.keys(B.inner).forEach(function (innerId) {
          var requestId = B.inner[innerId];
          post("reply", { requestId: requestId, ok: false, error: { message: reason } });
        });
        B.inner = {}; B.outer = {}; B.pendingCount = 0; B.after = {}; B.project = {};
      }

      function finish(innerId, message) {
        var requestId = B.inner[innerId];
        if (requestId === undefined) { return; }
        delete B.inner[innerId];
        delete B.dbgIds[innerId];
        B.pendingCount--;
        var after = B.after[innerId];
        if (after) { delete B.after[innerId]; try { after(message); } catch (error) { B.errors++; } }
        var project = B.project[innerId];
        delete B.project[innerId];
        Object.keys(B.outer).forEach(function (key) {
          if (B.outer[key] === requestId) { delete B.outer[key]; }
        });
        if (message.error !== undefined) {
          post("reply", { requestId: requestId, ok: false, error: message.error });
        } else if (project) {
          var projected;
          try { projected = project(message.result); } catch (error) {
            post("reply", { requestId: requestId, ok: false, error: { message: "unusable-result" } });
            return;
          }
          post("reply", { requestId: requestId, ok: true, result: projected });
        } else {
          post("reply", { requestId: requestId, ok: true, result: message.result });
        }
      }

      // Network control. The bridge consumes the interceptions that match a rule the controller
      // added, so the frontend never answers them, and holds each one until the host answers. The
      // frontend continues every interception it sees, so one the bridge does not consume is
      // continued by the frontend, and a request is never held with nobody to release it.

      function baselineCache() {
        try { return WI.settings.resourceCachingDisabled.value === true; } catch (error) { return false; }
      }

      function ctlHasState() {
        return B.ctl.ruleCount > 0 || B.ctl.heldCount > 0 || B.ctl.cache !== null || B.ctl.quiet || dbgCounts()
          || rawHasState();
      }

      function baselineBreakpoints() {
        try { return WI.debuggerManager.breakpointsEnabled !== false; } catch (error) { return true; }
      }

      // The frontend enables the debugger when it connects, so a page's debugger statement would
      // pause it and the frontend would bring a window to the front. Breakpoints stay inactive for
      // as long as the bridge runs, and reset gives the frontend's own setting back.
      function ctlQuiet() {
        if (B.validated === null) { return; }
        B.ctl.quiet = true;
        ctlSend("Debugger.setBreakpointsActive", { active: false }, function () {});
      }

      function rawSend(outerId, innerId, method, params, target) {
        var inner = JSON.stringify({ id: innerId, method: method, params: params });
        InspectorFrontendHost.sendMessageToBackend(JSON.stringify({ id: outerId,
          method: "Target.sendMessageToTarget", params: { targetId: target || B.validated, message: inner } }));
      }

      // A reply the bridge reads itself. The reply is parsed up to the debugger's own limit when
      // parse is set, which a CSS reply needs.
      // Control ids cycle through the span that sits below the raw ids, and skip one a reply still
      // waits on. Zero means every id tried is in use, so the caller refuses the command.
      function nextCtlSeq() {
        for (var tries = 0; tries < 64; tries++) {
          B.ctl.seq = B.ctl.seq % CONFIG.ctlIdSpan + 1;
          if (B.ctl.callbacks[CONFIG.ctlIdBase + B.ctl.seq] === undefined) { return B.ctl.seq; }
        }
        return 0;
      }

      function ctlSend(method, params, done, parse, target) {
        var seq = nextCtlSeq();
        if (seq === 0) {
          countDrop("control", "ids-exhausted");
          setTimeout(function () { try { done({ error: { message: "ids-exhausted" } }); } catch (error) { B.errors++; } }, 0);
          return;
        }
        var innerId = CONFIG.ctlIdBase + seq;
        var outerId = CONFIG.idBase + 1300000000 + seq;
        B.ctl.callbacks[innerId] = { done: done, outer: outerId };
        B.ctl.outers[outerId] = innerId;
        if (parse) { B.dbgIds[innerId] = true; }
        rawSend(outerId, innerId, method, params, target);
      }

      // A command whose reply goes back to the host. A projector turns WebKit's result into the
      // frontend's own projection first, and the reply is parsed up to the debugger's limit.
      function ctlHostSend(requestId, method, params, after, project) {
        var innerId = CONFIG.idBase + requestId;
        var outerId = CONFIG.idBase + 500000000 + requestId;
        B.inner[innerId] = requestId; B.outer[outerId] = requestId; B.pendingCount++;
        if (after) { B.after[innerId] = after; }
        if (project) { B.project[innerId] = project; B.dbgIds[innerId] = true; }
        rawSend(outerId, innerId, method, params);
      }

      function ctlContinue(id, stage) {
        if (B.validated === null) { return; }
        ctlSend("Network.interceptContinue", { requestId: id, stage: stage }, function () {});
      }

      function ctlDropHeld(id) {
        var entry = B.ctl.held[id];
        if (!entry) { return null; }
        if (entry.timer) { clearTimeout(entry.timer); }
        delete B.ctl.held[id];
        B.ctl.heldCount--;
        return entry;
      }

      function ctlFallback(id) {
        var entry = ctlDropHeld(id);
        if (!entry) { return; }
        ctlContinue(id, entry.stage);
        post("ctlExpired", { id: id });
      }

      function ctlTargetLost() {
        var count = B.ctl.heldCount;
        Object.keys(B.ctl.held).forEach(function (id) { ctlDropHeld(id); });
        var callbacks = B.ctl.callbacks;
        B.ctl.callbacks = {}; B.ctl.outers = {}; B.after = {};
        B.dbgIds = {}; B.project = {};
        dbgTargetLost();
        rawTargetLost();
        Object.keys(callbacks).forEach(function (key) {
          try { callbacks[key].done({}); } catch (error) { B.errors++; }
        });
        if (count > 0) { post("ctlLost", { count: count }); }
      }

      function ctlMatch(url, stage) {
        // A long address is not matched at all, so the request fails open and the frontend continues
        // it. A backtracking pattern on a short address can still stall this thread, which also runs
        // the fallback timer and the answers.
        if (url.length > CONFIG.matchChars) { return null; }
        var ids = Object.keys(B.ctl.rules);
        for (var i = 0; i < ids.length; i++) {
          var rule = B.ctl.rules[ids[i]];
          if (rule.stage !== stage || rule.removing) { continue; }
          if (rule.matcher) { if (rule.matcher.test(url)) { return rule; } continue; }
          if (rule.caseSensitive ? url === rule.url : url.toLowerCase() === rule.url.toLowerCase()) { return rule; }
        }
        return null;
      }

      function ctlIntercept(method, params) {
        if (!B.subscribed[method] || !params || typeof params.requestId !== "string") { return false; }
        var stage = method === "Network.requestIntercepted" ? "request" : "response";
        var source = stage === "request" ? params.request : params.response;
        if (!source || typeof source.url !== "string") { return false; }
        var rule = ctlMatch(source.url, stage);
        if (rule === null) { return false; }
        var id = params.requestId;
        if (overBytes(id, CONFIG.idBytes)) { return false; }
        ctlDropHeld(id);
        if (B.ctl.heldCount >= CONFIG.maxHeld) { ctlContinue(id, stage); countDrop("control", "intercept-overflow"); return true; }
        if (!takeToken(B.lanes.control)) { ctlContinue(id, stage); countDrop("control", "intercept-rate"); return true; }
        var projection = { id: id, stage: stage, rule: rule.id, url: cutBytes(source.url, CONFIG.urlBytes) };
        var headers = null;
        if (stage === "request") {
          projection.method = cutBytes(source.method, CONFIG.methodBytes);
          if (typeof source.postData === "string") { projection.postBytes = utf8Length(source.postData); }
          if (source.headers && typeof source.headers === "object" && !overBytes(JSON.stringify(source.headers), CONFIG.maxPostData * 2)) { headers = source.headers; }
        } else {
          projection.status = whole(source.status);
          projection.statusText = cutBytes(source.statusText, CONFIG.statusTextBytes);
          projection.mime = cutBytes(source.mimeType, CONFIG.mimeBytes);
        }
        var entry = { stage: stage, headers: headers, timer: null };
        entry.timer = setTimeout(function () { ctlFallback(id); }, CONFIG.holdFallbackMs);
        B.ctl.held[id] = entry; B.ctl.heldCount++;
        post("event", { method: method, params: projection });
        return true;
      }

      function mergeHeaders(original, set, remove) {
        var result = {}, replaced = {}, removed = {};
        (remove || []).forEach(function (name) { removed[String(name).toLowerCase()] = true; });
        Object.keys(set || {}).forEach(function (name) { replaced[name.toLowerCase()] = true; });
        Object.keys(original).forEach(function (name) {
          var key = name.toLowerCase();
          if (!removed[key] && !replaced[key]) { result[name] = original[name]; }
        });
        Object.keys(set || {}).forEach(function (name) { result[name] = String(set[name]); });
        return result;
      }

      var ERROR_TYPES = ["General", "AccessControl", "Cancellation", "Timeout"];

      function ctlAnswer(command) {
        var id = command.id;
        var entry = typeof id === "string" ? B.ctl.held[id] : undefined;
        if (!entry) { return answer(false, { error: "expired" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        var action = command.action, method, params;
        if (action === "continue") {
          method = "Network.interceptContinue"; params = { requestId: id, stage: entry.stage };
        } else if (action === "modify") {
          if (entry.stage !== "request") { return answer(false, { error: "wrong-stage" }); }
          method = "Network.interceptWithRequest"; params = { requestId: id };
          if (typeof command.url === "string") {
            if (overBytes(command.url, CONFIG.urlBytes)) { return answer(false, { error: "invalid" }); }
            params.url = command.url;
          }
          if (typeof command.method === "string") {
            if (!/^[A-Za-z]{1,16}$/.test(command.method)) { return answer(false, { error: "invalid" }); }
            params.method = command.method;
          }
          if (typeof command.postData === "string") {
            if (overBytes(command.postData, CONFIG.maxPostData)) { return answer(false, { error: "invalid" }); }
            params.postData = command.postData;
          }
          var set = command.setHeaders, remove = command.removeHeaders;
          if (set !== undefined && !validHeaders(set)) { return answer(false, { error: "invalid" }); }
          if (remove !== undefined && (!Array.isArray(remove) || !remove.every(function (name) {
            return typeof name === "string" && /^[!#$%&'*+.^_`|~0-9A-Za-z-]{1,64}$/.test(name); }))) {
            return answer(false, { error: "invalid" });
          }
          var edits = (set ? Object.keys(set).length : 0) + (remove ? remove.length : 0);
          if (edits > CONFIG.maxEditHeaders) { return answer(false, { error: "invalid" }); }
          if (edits > 0) {
            if (entry.headers === null) { return answer(false, { error: "headers-unavailable" }); }
            params.headers = mergeHeaders(entry.headers, set, remove);
          }
        } else if (action === "mock") {
          var content = command.content;
          if (typeof content !== "string") { return answer(false, { error: "invalid" }); }
          var decoded = command.base64 === true ? Math.floor(content.length * 3 / 4) : utf8Length(content);
          if (decoded > CONFIG.maxMock + 2) { return answer(false, { error: "invalid" }); }
          if (!Number.isInteger(command.status) || command.status < 100 || command.status > 599) { return answer(false, { error: "invalid" }); }
          if (command.headers !== undefined && !validHeaders(command.headers)) { return answer(false, { error: "invalid" }); }
          if (command.base64 === true && !/^[A-Za-z0-9+\/]*={0,2}$/.test(content)) { return answer(false, { error: "invalid" }); }
          method = entry.stage === "request" ? "Network.interceptRequestWithResponse" : "Network.interceptWithResponse";
          params = { requestId: id, content: content, base64Encoded: command.base64 === true,
            mimeType: cutBytes(String(command.mime || "text/plain"), CONFIG.mimeBytes), status: command.status,
            statusText: cutBytes(String(command.statusText || ""), CONFIG.statusTextBytes),
            headers: command.headers && typeof command.headers === "object" ? command.headers : {} };
        } else if (action === "fail") {
          if (entry.stage !== "request") { return answer(false, { error: "wrong-stage" }); }
          if (ERROR_TYPES.indexOf(command.errorType) < 0) { return answer(false, { error: "invalid" }); }
          method = "Network.interceptRequestWithError"; params = { requestId: id, errorType: command.errorType };
        } else {
          return answer(false, { error: "invalid" });
        }
        ctlDropHeld(id);
        ctlHostSend(command.requestId, method, params);
        return answer(true);
      }

      function ctlRule(command) {
        var spec = command.rule;
        if (!spec || !Number.isInteger(spec.id) || spec.id < 1 || typeof spec.url !== "string" || spec.url.length === 0
          || (spec.stage !== "request" && spec.stage !== "response")) { return answer(false, { error: "invalid" }); }
        if (overBytes(spec.url, CONFIG.maxPattern)) { return answer(false, { error: "invalid" }); }
        if (B.ctl.rules[spec.id]) { return answer(false, { error: "invalid" }); }
        if (B.ctl.ruleCount >= CONFIG.maxRules) { return answer(false, { error: "too-many-rules" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        var regex = spec.regex === true, caseSensitive = spec.caseSensitive !== false, matcher = null;
        if (regex) {
          try { matcher = new RegExp(spec.url, caseSensitive ? "" : "i"); } catch (error) { return answer(false, { error: "bad-pattern" }); }
        }
        B.ctl.rules[spec.id] = { id: spec.id, url: spec.url, stage: spec.stage, regex: regex, caseSensitive: caseSensitive, matcher: matcher };
        B.ctl.ruleCount++;
        var id = spec.id;
        ctlHostSend(command.requestId, "Network.addInterception",
          { url: spec.url, stage: spec.stage, caseSensitive: caseSensitive, isRegex: regex },
          function (message) {
            if (message.error !== undefined && B.ctl.rules[id]) { delete B.ctl.rules[id]; B.ctl.ruleCount--; }
          });
        return answer(true);
      }

      // A rule leaves the table only once WebKit confirms the removal. A refused removal keeps the
      // rule, which no longer matches, so a reset removes it again.
      function ctlRuleRemove(command) {
        var rule = B.ctl.rules[command.rule];
        if (!rule) { post("reply", { requestId: command.requestId, ok: true, result: {} }); return answer(true); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        rule.removing = true;
        var id = command.rule;
        ctlHostSend(command.requestId, "Network.removeInterception",
          { url: rule.url, stage: rule.stage, caseSensitive: rule.caseSensitive, isRegex: rule.regex },
          function (message) {
            if (message.error === undefined && B.ctl.rules[id]) { delete B.ctl.rules[id]; B.ctl.ruleCount--; }
          });
        return answer(true);
      }

      function validHeaders(object) {
        if (!object || typeof object !== "object" || Array.isArray(object)) { return false; }
        var names = Object.keys(object);
        if (names.length > CONFIG.maxEditHeaders) { return false; }
        return names.every(function (name) {
          var value = object[name];
          return /^[!#$%&'*+.^_`|~0-9A-Za-z-]{1,64}$/.test(name) && typeof value === "string"
            && !overBytes(value, CONFIG.headerValueBytes) && !/[\u0000-\u0008\u000a-\u001f\u007f]/.test(value);
        });
      }

      function ctlCache(command) {
        if (command.disabled !== null && typeof command.disabled !== "boolean") { return answer(false, { error: "invalid" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        var value = command.disabled === null ? baselineCache() : command.disabled;
        B.ctl.cache = command.disabled === null ? null : value;
        ctlHostSend(command.requestId, "Network.setResourceCachingDisabled", { disabled: value });
        return answer(true);
      }

      // A reset has a scope. "network" puts back the rules and the cache. "debug" puts back the
      // debugger, the profiler, and the matched-rules job. "all" puts back everything, and it
      // gives the frontend's own breakpoint setting back too.
      function ctlReset(scope) {
        var state = B.ctl, outstanding = 1, failures = 0, continued = 0, finished = false;
        var everything = scope === "all";
        var network = scope === "network" || everything, debug = scope === "debug" || everything;
        var rawScope = scope === "raw" || everything;
        var live = B.validated !== null && mainTargetId() === B.validated;
        function conclude() {
          if (finished) { return; }
          finished = true;
          if (state.resetTimer !== null) { clearTimeout(state.resetTimer); state.resetTimer = null; }
          post("ctlReset", { failures: failures, continued: continued });
        }
        function done(message) {
          if (message && message.error !== undefined) { failures++; }
          if (--outstanding === 0) { conclude(); }
        }
        var held = network ? state.held : {}, rules = network ? state.rules : {}, hadCache = network && state.cache !== null;
        Object.keys(held).forEach(function (id) {
          if (held[id].timer) { clearTimeout(held[id].timer); }
          if (live) { continued++; outstanding++; ctlSend("Network.interceptContinue", { requestId: id, stage: held[id].stage }, done); }
        });
        Object.keys(rules).forEach(function (key) {
          var rule = rules[key];
          if (live) {
            outstanding++;
            ctlSend("Network.removeInterception", { url: rule.url, stage: rule.stage, caseSensitive: rule.caseSensitive, isRegex: rule.regex }, done);
          }
        });
        if (live && hadCache) { outstanding++; ctlSend("Network.setResourceCachingDisabled", { disabled: baselineCache() }, done); }
        if (debug) {
          dbgTeardown(live, function (method, params) { outstanding++; ctlSend(method, params, done); }, everything);
          B.dbg.latched = false;
        }
        if (rawScope) { rawEnd(live, function (method, params) { outstanding++; ctlSend(method, params, done); }); }
        if (everything) {
          if (live && state.quiet) { outstanding++; ctlSend("Debugger.setBreakpointsActive", { active: baselineBreakpoints() }, done); }
          state.quiet = false;
        }
        if (network) { state.held = {}; state.heldCount = 0; state.rules = {}; state.ruleCount = 0; state.cache = null; }
        state.resetTimer = setTimeout(function () { failures += Math.max(outstanding, 1); conclude(); }, CONFIG.resetWaitMs);
        done();
      }

      function ctlReapply() {
        if (B.ctl.ruleCount === 0 && B.ctl.cache === null) { return; }
        var outstanding = 1, failures = 0;
        function done(message) {
          if (message && message.error !== undefined) { failures++; }
          if (--outstanding === 0) { post("ctlApplied", { failures: failures }); }
        }
        Object.keys(B.ctl.rules).forEach(function (key) {
          var rule = B.ctl.rules[key];
          outstanding++;
          ctlSend("Network.addInterception", { url: rule.url, stage: rule.stage, caseSensitive: rule.caseSensitive, isRegex: rule.regex }, done);
        });
        if (B.ctl.cache !== null) { outstanding++; ctlSend("Network.setResourceCachingDisabled", { disabled: B.ctl.cache }, done); }
        done();
      }

      // Debugger, profiler, and matched rules. The bridge consumes every Debugger and
      // ScriptProfiler event, so the frontend never sees a pause and never brings a window forward.
      // A pause the controller did not cause is resumed at once and counted. The host owns the
      // pause deadline. The frontend's own fallback resumes a page the host forgot.

      function dbgBaselineExceptions() {
        try {
          var manager = WI.debuggerManager;
          if (manager.allExceptionsBreakpoint && manager.allExceptionsBreakpoint.disabled === false) { return "all"; }
          if (manager.uncaughtExceptionsBreakpoint && manager.uncaughtExceptionsBreakpoint.disabled === false) { return "uncaught"; }
        } catch (error) { }
        return "none";
      }

      function dbgScriptURL(scriptId) {
        try {
          var script = WI.debuggerManager.scriptForIdentifier(scriptId, WI.mainTarget);
          if (script && typeof script.url === "string") { return script.url; }
        } catch (error) { }
        return "";
      }

      // A pause on a target the bridge has not validated, or one it cannot attribute, is resumed at
      // once. The reply is never read.
      function dbgForeignResume(targetId) {
        ctlSend("Debugger.resume", {}, function () { }, false, targetId);
        countDrop("control", "foreign-pause");
      }

      function dbgReason(reason) { return cutBytes(typeof reason === "string" ? reason : "other", 32); }

      function dbgPausedOwn(params) {
        var d = B.dbg;
        var reason = typeof params.reason === "string" ? params.reason : "other";
        if (!d.on || d.latched || (d.paused !== null && !d.stepping)) { return false; }
        if (reason === "Breakpoint" || d.expect !== null) { return true; }
        return (reason === "Exception" || reason === "assert") && d.exc !== null && d.exc !== "none";
      }

      function dbgPaused(params) {
        var d = B.dbg;
        if (!params || !Array.isArray(params.callFrames) || !dbgPausedOwn(params)) {
          dbgForeignResume(B.validated);
          return;
        }
        d.expect = null;
        dbgClearStepTimer();
        if (!d.stepping) { d.episode++; }
        d.stepping = false;
        d.frames = [];
        var list = params.callFrames, frames = [];
        for (var i = 0; i < list.length && i < CONFIG.maxFrames; i++) {
          var frame = list[i] || {}, location = frame.location || {};
          d.frames.push(typeof frame.callFrameId === "string" ? frame.callFrameId : null);
          frames.push({ index: i, "function": cutBytes(String(frame.functionName || ""), CONFIG.fnBytes),
            url: cutBytes(dbgScriptURL(location.scriptId), CONFIG.urlBytes),
            line: whole(location.lineNumber), column: whole(location.columnNumber) });
        }
        var projection = { episode: d.episode, reason: dbgReason(params.reason), frames: frames,
          framesCut: Math.max(list.length - frames.length, 0) };
        var data = params.data;
        if (data && typeof data.breakpointId === "string" && d.wk[data.breakpointId] !== undefined) {
          projection.breakpoint = d.wk[data.breakpointId];
        }
        while (projection.frames.length > 1 && overBytes(JSON.stringify(projection), 40 * 1024)) {
          projection.frames.pop();
          projection.framesCut++;
        }
        d.paused = { episode: d.episode };
        if (d.fallback === null) { d.fallback = setTimeout(dbgFallback, CONFIG.dbgFallbackMs); }
        post("event", { method: "Debugger.paused", params: projection });
      }

      // A pause too large to parse. It is the controller's when one was asked for, and carries no
      // frames. Otherwise the page resumes.
      function dbgPausedOversized() {
        var d = B.dbg;
        if (!dbgPausedOwn({ reason: "other" }) || d.expect === null) { dbgForeignResume(B.validated); return; }
        d.expect = null;
        if (!d.stepping) { d.episode++; }
        d.stepping = false;
        d.frames = [];
        d.paused = { episode: d.episode };
        if (d.fallback === null) { d.fallback = setTimeout(dbgFallback, CONFIG.dbgFallbackMs); }
        post("event", { method: "Debugger.paused", params: { episode: d.episode, reason: "other", oversized: true,
          frames: [], framesCut: 0 } });
      }

      function dbgClearStepTimer() {
        if (B.dbg.stepTimer !== null) { clearTimeout(B.dbg.stepTimer); B.dbg.stepTimer = null; }
      }

      // WebKit sends no resumed event for a step. A step that leaves the outermost frame pauses
      // again at the next statement the page runs, and when the page runs none, no pause comes. The
      // step is settled when none arrives in time, so the page counts as running, the deadline ends,
      // and a later pause of the page's own is not taken for the controller's.
      function dbgStepSettled() {
        var d = B.dbg;
        d.stepTimer = null;
        if (!d.stepping) { return; }
        var episode = d.stepEpisode;
        d.stepping = false; d.expect = null; d.paused = null; d.frames = [];
        if (d.fallback !== null) { clearTimeout(d.fallback); d.fallback = null; }
        post("event", { method: "Debugger.resumed", params: { episode: episode, settled: true } });
      }

      function dbgResumed() {
        var d = B.dbg;
        if (d.paused === null) { return; }
        var episode = d.paused.episode;
        d.paused = null;
        d.frames = [];
        if (!d.stepping && d.fallback !== null) { clearTimeout(d.fallback); d.fallback = null; }
        post("event", { method: "Debugger.resumed", params: { episode: episode } });
      }

      function dbgResolved(params) {
        var d = B.dbg;
        if (!params || typeof params.breakpointId !== "string" || d.wk[params.breakpointId] === undefined) { return; }
        var location = params.location || {};
        post("event", { method: "Debugger.breakpointResolved", params: { breakpoint: d.wk[params.breakpointId],
          line: whole(location.lineNumber), column: whole(location.columnNumber) } });
      }

      // Returns true. A Debugger event never reaches the frontend.
      function dbgEvent(targetId, innerText, head) {
        var paused = /^\{"method":"Debugger\.paused"/.test(head);
        if (targetId !== B.validated) {
          if (paused) { dbgForeignResume(targetId); }
          return true;
        }
        if (innerText.length > CONFIG.dbgParse) {
          if (paused) { dbgPausedOversized(); }
          return true;
        }
        var message = JSON.parse(innerText);
        if (paused) { dbgPaused(message.params); }
        else if (/^\{"method":"Debugger\.resumed"/.test(head)) { dbgResumed(); }
        else { dbgResolved(message.params); }
        return true;
      }

      // Settles the callback of a reply the bridge asked for itself. A worker's reply arrives wrapped
      // and a reply from a target the bridge has not validated arrives unwrapped, so each is read by
      // the id at its end.
      function ctlSettleReply(text) {
        var match = /"id":(\d+)\}$/.exec(text.slice(-48));
        if (!match) { return false; }
        var id = Number(match[1]), internal = B.ctl.callbacks[id];
        if (!internal) { return false; }
        delete B.ctl.callbacks[id]; delete B.ctl.outers[internal.outer]; delete B.dbgIds[id];
        try { internal.done({}); } catch (error) { B.errors++; }
        return true;
      }

      // A dedicated worker's pause arrives wrapped. A controller never debugs a worker, so every
      // such pause resumes, whether or not the worker is tracked.
      // A worker's pause is never the controller's, so it is resumed on the target it came from,
      // validated or not.
      function dbgWorkerEvent(params, head, targetId) {
        if (/^\{"method":"Debugger\.paused"/.test(head)
          && params.workerId.length > 0 && params.workerId.length <= CONFIG.maxWorkerId) {
          var seq = nextCtlSeq();
          if (seq === 0) { countDrop("control", "ids-exhausted"); return true; }
          var commandId = CONFIG.ctlIdBase + seq;
          B.ctl.callbacks[commandId] = { done: function () { }, outer: 0 };
          var inner = JSON.stringify({ id: commandId, method: "Debugger.resume", params: {} });
          ctlSend("Worker.sendMessageToWorker", { workerId: params.workerId, message: inner }, function () { }, false,
            targetId);
          countDrop("control", "foreign-pause");
        }
        return true;
      }

      function dbgFallback() {
        var d = B.dbg;
        d.fallback = null;
        if (d.paused === null && !d.stepping) { return; }
        d.latched = true;
        dbgRecoverRun("fallback");
      }

      // Puts the debugger back. `send` sends one command and counts its reply. A final teardown
      // leaves breakpoint activity to the caller, which gives the frontend's own setting back.
      function dbgTeardown(live, send, final) {
        var d = B.dbg;
        if (d.fallback !== null) { clearTimeout(d.fallback); d.fallback = null; }
        dbgClearStepTimer();
        var wasPaused = d.paused !== null || d.stepping;
        var bps = d.bps, hadExc = d.exc !== null, wasOn = d.on, baseExc = d.baseExc;
        d.on = false; d.paused = null; d.stepping = false; d.expect = null; d.bps = {}; d.bpCount = 0;
        d.wk = {}; d.frames = []; d.exc = null; d.baseExc = undefined;
        if (live) {
          if (wasPaused) { send("Debugger.resume", {}); }
          Object.keys(bps).forEach(function (id) {
            if (bps[id].wk) { send("Debugger.removeBreakpoint", { breakpointId: bps[id].wk }); }
          });
          if (hadExc) { send("Debugger.setPauseOnExceptions", { state: baseExc || "none" }); }
          if (wasOn && !final) { send("Debugger.setBreakpointsActive", { active: false }); }
        }
        var prof = B.prof;
        B.prof = null;
        if (prof) {
          if (prof.timer !== null) { clearTimeout(prof.timer); }
          if (prof.wait !== null) { clearTimeout(prof.wait); }
          if (live && (prof.state === "running" || prof.state === "starting")) { send("ScriptProfiler.stopTracking", {}); }
          post("bodyFailed", { transfer: prof.transfer, reason: "bridge-ended" });
        }
        dbgCssEnd(d.css, "bridge-ended");
      }

      function dbgRecoverRun(reason) {
        var outstanding = 1, failures = 0, finished = false, timer = null;
        function conclude() {
          if (finished) { return; }
          finished = true;
          if (timer !== null) { clearTimeout(timer); }
          post("dbgNotice", { what: "recovered", reason: reason, failures: failures });
        }
        function done(message) {
          if (message && message.error !== undefined) { failures++; }
          if (--outstanding === 0) { conclude(); }
        }
        var live = B.validated !== null && mainTargetId() === B.validated;
        B.dbg.latched = true;
        dbgTeardown(live, function (method, params) { outstanding++; ctlSend(method, params, done); }, false);
        timer = setTimeout(function () { failures += Math.max(outstanding, 1); conclude(); }, CONFIG.resetWaitMs);
        done();
      }

      function dbgTargetLost() {
        var d = B.dbg;
        dbgClearStepTimer();
        var hadPause = d.paused !== null || d.stepping;
        if (d.fallback !== null) { clearTimeout(d.fallback); d.fallback = null; }
        d.paused = null; d.stepping = false; d.expect = null; d.frames = []; d.wk = {};
        Object.keys(d.bps).forEach(function (id) { d.bps[id].wk = null; });
        var prof = B.prof;
        B.prof = null;
        if (prof) {
          if (prof.timer !== null) { clearTimeout(prof.timer); }
          if (prof.wait !== null) { clearTimeout(prof.wait); }
          post("bodyFailed", { transfer: prof.transfer, reason: "target" });
        }
        dbgCssEnd(d.css, "target");
        if (hadPause) { post("dbgNotice", { what: "lost", reason: "target" }); }
      }

      // After a replacement target validates, the breakpoints and the exception state go onto it.
      function dbgReapply() {
        var d = B.dbg;
        if (!d.on || d.latched) { return; }
        var outstanding = 1, failures = 0;
        function done(message) {
          if (message && message.error !== undefined) { failures++; }
          if (--outstanding === 0) { post("dbgNotice", { what: "applied", failures: failures }); }
        }
        outstanding++;
        ctlSend("Debugger.setBreakpointsActive", { active: true }, done);
        Object.keys(d.bps).forEach(function (id) {
          var spec = d.bps[id], params = { lineNumber: spec.line };
          if (spec.url !== undefined) { params.url = spec.url; } else { params.urlRegex = spec.regex; }
          if (spec.column !== undefined) { params.columnNumber = spec.column; }
          outstanding++;
          ctlSend("Debugger.setBreakpointByUrl", params, function (message) {
            var wk = message.result && message.result.breakpointId;
            if (message.error === undefined && typeof wk === "string" && d.bps[id]) { d.bps[id].wk = wk; d.wk[wk] = Number(id); }
            done(message);
          });
        });
        if (d.exc !== null) { outstanding++; ctlSend("Debugger.setPauseOnExceptions", { state: d.exc }, done); }
        done();
      }

      function dbgCounts() {
        var d = B.dbg;
        return d.on || d.bpCount > 0 || d.paused !== null || d.stepping || d.exc !== null || B.prof !== null || d.css !== null;
      }

      function dbgOk(command) {
        var d = B.dbg;
        if (!d.on || d.latched) { return answer(false, { error: d.latched ? "recovered" : "not-debugging" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        return null;
      }

      function dbgOn(command) {
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        var d = B.dbg;
        d.on = true; d.latched = false;
        ctlHostSend(command.requestId, "Debugger.setBreakpointsActive", { active: true }, function (message) {
          if (message.error !== undefined) { d.on = false; }
        });
        return answer(true);
      }

      function dbgBreakpoint(command) {
        var refused = dbgOk(command);
        if (refused !== null) { return refused; }
        var d = B.dbg, id = command.id;
        if (!Number.isInteger(id) || id < 1 || d.bps[id]) { return answer(false, { error: "invalid" }); }
        if (d.bpCount >= CONFIG.maxBreakpoints) { return answer(false, { error: "too-many-breakpoints" }); }
        var hasUrl = typeof command.url === "string" && command.url.length > 0;
        var hasRegex = typeof command.urlRegex === "string" && command.urlRegex.length > 0;
        if (hasUrl === hasRegex) { return answer(false, { error: "invalid" }); }
        var pattern = hasUrl ? command.url : command.urlRegex;
        if (overBytes(pattern, CONFIG.maxBpPattern)) { return answer(false, { error: "invalid" }); }
        if (hasRegex) { try { new RegExp(command.urlRegex); } catch (error) { return answer(false, { error: "bad-pattern" }); } }
        if (!Number.isInteger(command.line) || command.line < 0 || command.line > 2147483647) { return answer(false, { error: "invalid" }); }
        var column = command.column;
        if (column !== undefined && (!Number.isInteger(column) || column < 0 || column > 2147483647)) { return answer(false, { error: "invalid" }); }
        var spec = { line: command.line, wk: null };
        var params = { lineNumber: command.line };
        if (hasUrl) { spec.url = command.url; params.url = command.url; } else { spec.regex = command.urlRegex; params.urlRegex = command.urlRegex; }
        if (column !== undefined) { spec.column = column; params.columnNumber = column; }
        d.bps[id] = spec; d.bpCount++;
        ctlHostSend(command.requestId, "Debugger.setBreakpointByUrl", params, function (message) {
          var wk = message.result && message.result.breakpointId;
          if (message.error !== undefined || typeof wk !== "string") {
            if (d.bps[id] === spec) { delete d.bps[id]; d.bpCount--; }
            return;
          }
          spec.wk = wk; d.wk[wk] = id;
        });
        return answer(true);
      }

      function dbgBreakpointRemove(command) {
        var d = B.dbg, spec = d.bps[command.id];
        if (!spec) { post("reply", { requestId: command.requestId, ok: true, result: {} }); return answer(true); }
        if (spec.wk === null) { return answer(false, { error: "not-ready" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        ctlHostSend(command.requestId, "Debugger.removeBreakpoint", { breakpointId: spec.wk }, function (message) {
          if (message.error === undefined && d.bps[command.id] === spec) {
            delete d.wk[spec.wk]; delete d.bps[command.id]; d.bpCount--;
          }
        });
        return answer(true);
      }

      function dbgPause(command) {
        var refused = dbgOk(command);
        if (refused !== null) { return refused; }
        B.dbg.expect = "pause";
        ctlHostSend(command.requestId, "Debugger.pause", {});
        return answer(true);
      }

      function dbgResume(command) {
        var refused = dbgOk(command), d = B.dbg;
        if (refused !== null) { return refused; }
        if (d.paused === null) { return answer(false, { error: "not-paused" }); }
        if (d.fallback !== null) { clearTimeout(d.fallback); d.fallback = null; }
        d.stepping = false;
        dbgClearStepTimer();
        ctlHostSend(command.requestId, "Debugger.resume", {});
        return answer(true);
      }

      var STEPS = { over: "Debugger.stepOver", into: "Debugger.stepInto", out: "Debugger.stepOut" };

      function dbgStep(command) {
        var refused = dbgOk(command), d = B.dbg;
        if (refused !== null) { return refused; }
        if (d.paused === null) { return answer(false, { error: "not-paused" }); }
        if (!Object.prototype.hasOwnProperty.call(STEPS, command.kind)) { return answer(false, { error: "invalid" }); }
        d.stepping = true; d.expect = "step"; d.stepEpisode = d.paused.episode;
        dbgClearStepTimer();
        d.stepTimer = setTimeout(dbgStepSettled, CONFIG.stepSettleMs);
        ctlHostSend(command.requestId, STEPS[command.kind], {});
        return answer(true);
      }

      function dbgExceptions(command) {
        var refused = dbgOk(command), d = B.dbg;
        if (refused !== null) { return refused; }
        if (["none", "uncaught", "all"].indexOf(command.state) < 0) { return answer(false, { error: "invalid" }); }
        if (d.baseExc === undefined) { d.baseExc = dbgBaselineExceptions(); }
        var state = command.state;
        ctlHostSend(command.requestId, "Debugger.setPauseOnExceptions", { state: state }, function (message) {
          if (message.error === undefined) { d.exc = state; }
        });
        return answer(true);
      }

      function dbgCap(text) { return text.length > CONFIG.evalChars ? text.slice(0, CONFIG.evalChars) : text; }

      // The expression runs as a direct eval inside an arrow function in the frame, so it sees the
      // frame's scope. The wrapper returns one tagged string, so no object of the page's ever
      // leaves it. A string longer than the cap reports its length.
      function dbgWrap(expression) {
        return "(()=>{try{var __r=eval(" + JSON.stringify(expression) + ");var __t=typeof __r;"
          + "if(__t==='string'){return __r.length<=" + CONFIG.evalChars + "?'s:'+__r:'S:'+__r.length}"
          + "if(__t==='number'||__t==='boolean'||__t==='bigint'||__t==='undefined'){return 'p:'+__t+':'+String(__r)}"
          + "if(__r===null){return 'p:null:null'}"
          + "return 'o:'+__t+':'+Object.prototype.toString.call(__r)}"
          + "catch(__e){return 'e:'+String(__e&&__e.name).slice(0,64)+': '+String(__e&&__e.message).slice(0,256)}})()";
      }

      function dbgProjectEval(result) {
        var value = result && result.result;
        if (!value || value.type !== "string" || typeof value.value !== "string") { throw new Error("shape"); }
        var text = value.value, rest = text.slice(2);
        if (text.indexOf("s:") === 0) { return { kind: "string", value: dbgCap(rest) }; }
        if (text.indexOf("S:") === 0) { return { kind: "string-too-long", size: whole(Number(rest)) }; }
        if (text.indexOf("p:") === 0) {
          var colon = rest.indexOf(":");
          return { kind: rest.slice(0, colon), value: dbgCap(rest.slice(colon + 1)) };
        }
        if (text.indexOf("o:") === 0) { return { kind: "object", value: dbgCap(rest) }; }
        if (text.indexOf("e:") === 0) { return { kind: "error", value: dbgCap(rest) }; }
        throw new Error("tag");
      }

      function dbgEval(command) {
        var refused = dbgOk(command), d = B.dbg;
        if (refused !== null) { return refused; }
        if (d.paused === null) { return answer(false, { error: "not-paused" }); }
        if (command.episode !== d.paused.episode) { return answer(false, { error: "stale-frame" }); }
        if (!Number.isInteger(command.frame) || command.frame < 0 || command.frame >= d.frames.length
          || typeof d.frames[command.frame] !== "string") { return answer(false, { error: "no-frame" }); }
        if (typeof command.expression !== "string" || command.expression.length === 0
          || overBytes(command.expression, CONFIG.maxExpression)) { return answer(false, { error: "invalid" }); }
        ctlHostSend(command.requestId, "Debugger.evaluateOnCallFrame", { callFrameId: d.frames[command.frame],
          expression: dbgWrap(command.expression), objectGroup: "uniterm-debug", includeCommandLineAPI: false,
          doNotPauseOnExceptionsAndMuteConsole: true, returnByValue: false, generatePreview: false,
          saveResult: false, emulateUserGesture: command.gesture === true }, undefined, dbgProjectEval);
        return answer(true);
      }

      function dbgDocument(callback) {
        var finished = false;
        function got(document) {
          if (finished) { return; }
          finished = true;
          callback(document && Number.isInteger(document.id) ? document.id : null);
        }
        try {
          var promise = WI.domManager.requestDocument(got);
          if (promise && typeof promise.then === "function") { promise.then(got, function () { got(null); }); }
        } catch (error) { got(null); }
      }

      function dbgProjectRules(result) {
        var list = result && Array.isArray(result.matchedCSSRules) ? result.matchedCSSRules : [];
        var rules = [], cut = 0;
        for (var i = 0; i < list.length; i++) {
          if (rules.length >= CONFIG.cssRules) { cut = list.length - i; break; }
          var rule = list[i] && list[i].rule;
          if (!rule) { continue; }
          var style = rule.style || {};
          var props = Array.isArray(style.cssProperties) ? style.cssProperties : [], out = [], propCut = 0;
          for (var j = 0; j < props.length; j++) {
            if (out.length >= CONFIG.cssProps) { propCut = props.length - j; break; }
            var prop = props[j] || {};
            out.push({ name: cutBytes(String(prop.name), 256), value: cutBytes(String(prop.value), CONFIG.cssText),
              important: prop.priority === "important" });
          }
          var entry = { selector: cutBytes(String(rule.selectorList && rule.selectorList.text || ""), CONFIG.cssSelector),
            origin: cutBytes(String(rule.origin || ""), 24), properties: out, propertiesCut: propCut };
          if (typeof rule.sourceURL === "string" && rule.sourceURL.length > 0) { entry.url = cutBytes(rule.sourceURL, CONFIG.urlBytes); }
          rules.push(entry);
        }
        var projected = { rules: rules, rulesCut: cut };
        while (rules.length > 0 && overBytes(JSON.stringify(projected), CONFIG.cssReply)) {
          rules.pop();
          projected.rulesCut++;
        }
        return projected;
      }

      function dbgCssEnd(job, error, result) {
        if (!job || B.dbg.css !== job) { return; }
        clearTimeout(job.timer);
        B.dbg.css = null;
        if (error) { post("reply", { requestId: job.requestId, ok: false, error: { message: error } }); }
        else { post("reply", { requestId: job.requestId, ok: true, result: result }); }
      }

      function dbgCss(command) {
        var d = B.dbg;
        var selector = command.selector;
        if (typeof selector !== "string" || selector.length === 0 || overBytes(selector, CONFIG.cssSelector)) { return answer(false, { error: "invalid" }); }
        if (d.css !== null) { return answer(false, { error: "busy" }); }
        var job = { requestId: command.requestId, timer: null };
        d.css = job;
        job.timer = setTimeout(function () { dbgCssEnd(job, "timed-out"); }, CONFIG.bodyWaitMs);
        dbgDocument(function (root) {
          if (d.css !== job) { return; }
          if (root === null) { dbgCssEnd(job, "no-document"); return; }
          ctlSend("DOM.querySelector", { nodeId: root, selector: selector }, function (found) {
            if (d.css !== job) { return; }
            if (found.error !== undefined) { dbgCssEnd(job, "bad-selector"); return; }
            var node = found.result && found.result.nodeId;
            if (!Number.isInteger(node) || node <= 0) { dbgCssEnd(job, "no-node"); return; }
            ctlSend("CSS.getMatchedStylesForNode", { nodeId: node, includePseudo: false, includeInherited: false }, function (reply) {
              if (d.css !== job) { return; }
              if (reply.error !== undefined) { dbgCssEnd(job, reply.error.message === "oversized" ? "oversized" : "refused"); return; }
              var projected;
              try { projected = dbgProjectRules(reply.result); } catch (error) { dbgCssEnd(job, "unusable-result"); return; }
              dbgCssEnd(job, null, projected);
            }, true);
          });
        });
        return answer(true);
      }

      // Profiles. The frontend asks for samples, keeps a compact copy no larger than the bulk limit,
      // and sends it to the host in chunks through the body transfer. WebKit has relayed the whole
      // result through the app by then, so the limit bounds the frontend's copy and nothing upstream.
      function profFail(reason, size) {
        var prof = B.prof;
        if (!prof) { return; }
        B.prof = null;
        if (prof.timer !== null) { clearTimeout(prof.timer); }
        if (prof.wait !== null) { clearTimeout(prof.wait); }
        var message = { transfer: prof.transfer, reason: reason };
        if (size !== undefined) { message.size = size; }
        post("bodyFailed", message);
      }

      function profStop() {
        var prof = B.prof;
        if (!prof || prof.state !== "running") { return; }
        prof.state = "stopping";
        if (prof.timer !== null) { clearTimeout(prof.timer); prof.timer = null; }
        prof.wait = setTimeout(function () { profFail("timed-out"); }, CONFIG.bodyWaitMs);
        ctlSend("ScriptProfiler.stopTracking", {}, function (message) {
          if (message.error !== undefined) { profFail("invalid"); }
        });
      }

      function profComplete(params) {
        var prof = B.prof;
        if (!prof || prof.state !== "stopping") { return; }
        var traces = params && params.samples && Array.isArray(params.samples.stackTraces) ? params.samples.stackTraces : [];
        var frames = [], table = {}, samples = [];
        traces.forEach(function (trace) {
          var stack = (Array.isArray(trace.stackFrames) ? trace.stackFrames : []).map(function (frame) {
            var key = String(frame.name) + "|" + String(frame.url) + "|" + frame.line + ":" + frame.column;
            if (table[key] === undefined) { table[key] = frames.length; frames.push([String(frame.name), String(frame.url), whole(frame.line), whole(frame.column)]); }
            return table[key];
          });
          samples.push([typeof trace.timestamp === "number" ? trace.timestamp : 0, stack]);
        });
        var text = JSON.stringify({ duration: prof.durationMs, frames: frames, samples: samples });
        var bytes = new TextEncoder().encode(text);
        if (bytes.length > CONFIG.profBytes) { profFail("too-large", bytes.length); return; }
        if (B.body !== null && B.body.raw) { failBody("preempted"); }
        if (B.body !== null) { profFail("busy"); return; }
        var transfer = prof.transfer;
        B.prof = null;
        if (prof.wait !== null) { clearTimeout(prof.wait); }
        var body = { transfer: transfer, innerId: 0, outerId: 0, state: "ready", limit: CONFIG.profBytes, maxChars: 0,
          retentionMs: 30000, timer: null, waitTimer: null, bytes: bytes, size: bytes.length, text: true };
        B.body = body;
        body.timer = setTimeout(function () { if (B.body === body) { clearBody(); } }, 30000);
        post("bodyReady", { transfer: transfer, size: bytes.length, text: true });
      }

      // ScriptProfiler events are consumed, so the frontend's timeline never starts a capture. The
      // message length is checked before it is parsed.
      function profEvent(targetId, innerText, head) {
        if (targetId !== B.validated || !/^\{"method":"ScriptProfiler\.trackingComplete"/.test(head)) { return true; }
        if (innerText.length > CONFIG.profParse) { profFail("too-large", innerText.length); return true; }
        profComplete(JSON.parse(innerText).params);
        return true;
      }

      function profStart(command) {
        if (B.prof !== null) { return answer(false, { error: "busy" }); }
        if (B.body !== null && B.body.raw) { failBody("preempted"); }
        if (B.body !== null) { return answer(false, { error: "busy" }); }
        try { if (WI.timelineManager.isCapturing()) { return answer(false, { error: "busy" }); } } catch (error) { }
        if (!Number.isInteger(command.transfer) || command.transfer < 1) { return answer(false, { error: "invalid" }); }
        if (!Number.isInteger(command.durationMs) || command.durationMs < 1 || command.durationMs > CONFIG.profMaxMs) { return answer(false, { error: "invalid" }); }
        if (B.pendingCount >= CONFIG.maxPending) { return answer(false, { error: "too-many-pending" }); }
        var prof = { transfer: command.transfer, durationMs: command.durationMs, state: "starting", timer: null, wait: null };
        B.prof = prof;
        ctlHostSend(command.requestId, "ScriptProfiler.startTracking", { includeSamples: true }, function (message) {
          if (B.prof !== prof) { return; }
          if (message.error !== undefined) { B.prof = null; return; }
          prof.state = "running";
          prof.timer = setTimeout(profStop, prof.durationMs);
        });
        return answer(true);
      }

      function dbgOp(command) {
        if (command.op === "dbg-recover") { dbgRecoverRun("host"); return answer(true); }
        if (B.validated === null || mainTargetId() !== B.validated) { return answer(false, { error: "target-needs-validation" }); }
        if (!Number.isInteger(command.requestId)) { return answer(false, { error: "invalid" }); }
        if (command.op === "dbg-on") { return dbgOn(command); }
        if (command.op === "dbg-bp-set") { return dbgBreakpoint(command); }
        if (command.op === "dbg-bp-remove") { return dbgBreakpointRemove(command); }
        if (command.op === "dbg-pause") { return dbgPause(command); }
        if (command.op === "dbg-resume") { return dbgResume(command); }
        if (command.op === "dbg-step") { return dbgStep(command); }
        if (command.op === "dbg-exceptions") { return dbgExceptions(command); }
        if (command.op === "dbg-eval") { return dbgEval(command); }
        if (command.op === "dbg-css") { return dbgCss(command); }
        if (command.op === "prof-start") { return profStart(command); }
        if (command.op === "prof-stop") {
          if (B.prof === null || B.prof.state !== "running") { return answer(false, { error: "not-running" }); }
          profStop();
          return answer(true);
        }
        return answer(false, { error: "unknown-op" });
      }

      // Raw passthrough. A raw call has its own id space, in-flight counter, subscription set, and
      // event lane, so it never takes what the typed features hold. A reply that fails to parse or
      // to validate fails only its own call. The bridge checks the table and the parameters again,
      // and it confines every context and object to the page world of the tab's main origin, so
      // uniterm's own content worlds are out of reach. A check that cannot be answered fails closed.

      function rawMainOrigin() {
        var frame = WI.networkManager.mainFrame;
        var origin = frame && frame.securityOrigin;
        return typeof origin === "string" && origin.length > 0 && origin !== "null" ? origin : null;
      }

      function rawContext(id) {
        if (!Number.isInteger(id)) { return false; }
        var main = rawMainOrigin();
        if (main === null) { return false; }
        var found = false;
        Array.from(WI.networkManager.frames).forEach(function (frame) {
          if (frame.securityOrigin !== main) { return; }
          var list = frame.executionContextList;
          var contexts = list && (list.contexts || list._contexts) || [];
          contexts.forEach(function (context) {
            if (context.id === id && context.type === "normal") { found = true; }
          });
        });
        return found;
      }

      // The ids a raw session was handed, by scope: "page", a worker's id, and "sheet". A call may
      // name an object or a style sheet only if a raw reply or event gave it out, so the ids the
      // frontend and the typed debugger hold are out of reach however guessable they are.
      function rawIssue(scope, key) {
        var set = B.raw.issued[scope] || (B.raw.issued[scope] = { map: {}, order: [] });
        if (set.map[key]) { return; }
        set.map[key] = true; set.order.push(key);
        while (set.order.length > 8192) { delete set.map[set.order.shift()]; }
      }

      function rawIssued(scope, key) {
        var set = B.raw.issued[scope];
        return !!set && set.map[key] === true;
      }

      function rawUnescape(text) {
        try { return JSON.parse('"' + text + '"'); } catch (error) { return null; }
      }

      function rawScan(scope, text, sheets) {
        var objects = /"(?:objectId|promiseObjectId|functionId)":"((?:[^"\\]|\\.)*)"/g, match;
        while ((match = objects.exec(text)) !== null) {
          var id = rawUnescape(match[1]);
          if (id !== null) { rawIssue(scope, id); }
        }
        if (!sheets) { return; }
        var styles = /"styleSheetId":"((?:[^"\\]|\\.)*)"/g;
        while ((match = styles.exec(text)) !== null) {
          var sheet = rawUnescape(match[1]);
          if (sheet !== null) { rawIssue("sheet", sheet); }
        }
      }

      // Returns null when the id may be used, or the reason it may not.
      function rawObjectCheck(text, worker) {
        if (typeof text !== "string" || text.length > 256) { return "object-refused"; }
        var parsed;
        try { parsed = JSON.parse(text); } catch (error) { return "object-refused"; }
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) { return "object-refused"; }
        if (Object.keys(parsed).sort().join(",") !== "id,injectedScriptId") { return "object-refused"; }
        if (!Number.isInteger(parsed.id) || !Number.isInteger(parsed.injectedScriptId)) { return "object-refused"; }
        if (!worker && !rawContext(parsed.injectedScriptId)) { return "object-refused"; }
        return rawIssued(worker || "page", text) ? null : "not-issued";
      }

      function rawFrameIds() {
        var main = rawMainOrigin(), ids = {};
        if (main === null) { return ids; }
        Array.from(WI.networkManager.frames).forEach(function (frame) {
          if (frame.securityOrigin === main) { ids[frame.id] = true; }
        });
        return ids;
      }

      function rawSheetCheck(id) {
        return typeof id === "string" && rawIssued("sheet", id) ? null : "not-issued";
      }

      // A reply that lists frames or style sheets leaves out those of another origin, so a
      // controller is never handed an id it could not use.
      function rawFilter(method, result) {
        var main = rawMainOrigin();
        if (method === "Page.getResourceTree") {
          var keep = function (node) {
            if (!node || !node.frame || main === null || node.frame.securityOrigin !== main) { return null; }
            if (Array.isArray(node.childFrames)) { node.childFrames = node.childFrames.map(keep).filter(Boolean); }
            return node;
          };
          var tree = keep(result.frameTree);
          if (tree === null) { return false; }
          result.frameTree = tree;
        } else if (method === "CSS.getAllStyleSheets") {
          var ids = rawFrameIds();
          result.headers = (Array.isArray(result.headers) ? result.headers : []).filter(function (header) {
            return header && ids[header.frameId] === true;
          });
        }
        return true;
      }

      function rawParams(method, params, worker, gesture) {
        if (!params || typeof params !== "object" || Array.isArray(params)) { return "bad-parameters"; }
        if (overBytes(JSON.stringify(params), CONFIG.rawMaxParams)) { return "bad-parameters"; }
        if (params.includeCommandLineAPI === true || params.saveResult === true) { return "bad-parameters"; }
        if (params.emulateUserGesture === true && gesture !== true) { return "needs-browser-input"; }
        try {
          var scope = worker || null;
          var named = [];
          ["objectId", "promiseObjectId", "functionId"].forEach(function (key) {
            if (params[key] !== undefined) { named.push(params[key]); }
          });
          if (params.arguments !== undefined) {
            if (!Array.isArray(params.arguments)) { throw "bad-parameters"; }
            params.arguments.forEach(function (argument) {
              if (argument && typeof argument === "object" && argument.objectId !== undefined) { named.push(argument.objectId); }
            });
          }
          if (params.frameId !== undefined && rawFrameIds()[params.frameId] !== true) { throw "frame-refused"; }
          named.forEach(function (text) {
            var why = rawObjectCheck(text, scope);
            if (why !== null) { throw why; }
          });
          [params.styleSheetId, params.styleId && params.styleId.styleSheetId, params.ruleId && params.ruleId.styleSheetId]
            .forEach(function (id) {
              if (id === undefined || id === null) { return; }
              var why = rawSheetCheck(id);
              if (why !== null) { throw why; }
            });
          if (params.contextId !== undefined && (worker || !rawContext(params.contextId))) { throw "context-refused"; }
          if (method.indexOf("IndexedDB.") === 0) {
            if (params.securityOrigin !== rawMainOrigin()) { throw "origin-refused"; }
            if (method === "IndexedDB.requestData"
              && !(Number.isInteger(params.pageSize) && params.pageSize >= 1 && params.pageSize <= CONFIG.rawPageSize)) {
              throw "bad-parameters";
            }
          }
          if (method === "DOMStorage.getDOMStorageItems") {
            var storage = params.storageId;
            if (!storage || typeof storage !== "object" || storage.securityOrigin !== rawMainOrigin()) { throw "origin-refused"; }
          }
          if (CONFIG.rawGroupMethods.indexOf(method) >= 0) { params.objectGroup = CONFIG.rawGroup; }
        } catch (reason) {
          return typeof reason === "string" ? reason : "context-unknown";
        }
        return null;
      }

      function rawDone(innerId) {
        var call = B.raw.calls[innerId];
        if (!call) { return null; }
        delete B.raw.calls[innerId]; delete B.raw.outers[call.outer]; delete B.raw.byRequest[call.requestId];
        B.raw.pending--;
        return call;
      }

      function rawFail(innerId, reason, size) {
        var call = rawDone(innerId);
        if (!call) { return; }
        var body = { requestId: call.requestId, reason: reason };
        if (size !== undefined) { body.size = size; }
        post("rawFailed", body);
      }

      // The result is re-serialized, so a size is the size the host would keep. A result past the
      // limit fails with its size. A small one is answered inline. A larger one waits in the one body
      // slot, which a typed transfer preempts.
      function rawFinish(innerId, message) {
        var call = rawDone(innerId);
        if (!call) { return; }
        if (message.error !== undefined) {
          post("reply", { requestId: call.requestId, ok: false, error: message.error });
          return;
        }
        var result = message.result;
        if (result === null || typeof result !== "object") {
          post("rawFailed", { requestId: call.requestId, reason: "invalid" });
          return;
        }
        try {
          if (!rawFilter(call.method, result)) {
            post("rawFailed", { requestId: call.requestId, reason: "frame-refused" });
            return;
          }
        } catch (error) {
          post("rawFailed", { requestId: call.requestId, reason: "invalid" });
          return;
        }
        var text = JSON.stringify(result);
        rawScan(call.worker || "page", text, call.worker === undefined);
        var size = utf8Length(text);
        if (size > CONFIG.rawMax) {
          post("rawFailed", { requestId: call.requestId, reason: "too-large", size: size });
          return;
        }
        if (size <= CONFIG.rawInline) {
          post("reply", { requestId: call.requestId, ok: true, result: result });
          return;
        }
        if (B.body !== null) {
          post("rawFailed", { requestId: call.requestId, reason: "busy" });
          return;
        }
        var bytes = new TextEncoder().encode(text);
        var body = { transfer: call.transfer, innerId: 0, outerId: 0, state: "ready", limit: CONFIG.rawMax, maxChars: 0,
          retentionMs: 30000, timer: null, waitTimer: null, bytes: bytes, size: bytes.length, text: true, raw: true };
        B.body = body;
        body.timer = setTimeout(function () { if (B.body === body) { clearBody(); } }, 30000);
        post("rawReady", { requestId: call.requestId, transfer: call.transfer, size: bytes.length });
      }

      function rawParseable(tail, length) {
        if (length > CONFIG.rawParse) { return false; }
        var match = /"id":(\d+)\}$/.exec(tail);
        return !!match && B.raw.calls[Number(match[1])] !== undefined;
      }

      // A document the frontend already holds answers DOM.getDocument. WebKit's own answer would
      // bind a second tree, which cancels every node id the frontend and the controller hold.
      function rawGetDocument(innerId) {
        var finished = false;
        function got(node) {
          if (finished) { return; }
          finished = true;
          if (!node || !Number.isInteger(node.id)) { rawFail(innerId, "no-document"); return; }
          var count = typeof node.childNodeCount === "number" ? whole(node.childNodeCount) : 0;
          rawFinish(innerId, { result: { root: { nodeId: node.id, nodeType: 9, nodeName: "#document",
            localName: "", nodeValue: "", childNodeCount: count } } });
        }
        try {
          var promise = WI.domManager.requestDocument(got);
          if (promise && typeof promise.then === "function") { promise.then(got, function () { got(null); }); }
        } catch (error) { got(null); }
      }

      function rawOp(command) {
        if (B.validated === null || mainTargetId() !== B.validated) { return answer(false, { error: "target-needs-validation" }); }
        if (!Number.isInteger(command.requestId) || !Number.isInteger(command.transfer) || command.transfer < 1) {
          return answer(false, { error: "invalid" });
        }
        var method = command.method;
        if (typeof method !== "string" || CONFIG.rawMethods.indexOf(method) < 0) { return answer(false, { error: "raw:method-refused" }); }
        var worker = typeof command.worker === "string" ? command.worker : undefined;
        if (command.worker !== undefined && command.worker !== null && worker === undefined) { return answer(false, { error: "raw:worker-refused" }); }
        if (worker !== undefined && (!B.workers[worker] || CONFIG.rawWorkerMethods.indexOf(method) < 0)) {
          return answer(false, { error: "raw:worker-refused" });
        }
        if (B.raw.pending >= CONFIG.rawMaxPending) { return answer(false, { error: "busy" }); }
        if (B.raw.seq >= CONFIG.rawIdSpan) { return answer(false, { error: "raw:ids-exhausted" }); }
        var params = command.params === undefined ? {} : command.params;
        if (CONFIG.rawChangingMethods.indexOf(method) >= 0 && command.script !== true) {
          return answer(false, { error: "raw:needs-browser-script" });
        }
        var refused = rawParams(method, params, worker, command.gesture === true);
        if (refused !== null) { return answer(false, { error: "raw:" + refused }); }
        var seq = ++B.raw.seq;
        var innerId = CONFIG.rawIdBase + seq;
        var outerId = CONFIG.idBase + 1400000000 + seq;
        B.raw.calls[innerId] = { requestId: command.requestId, method: method, worker: worker, outer: outerId, transfer: command.transfer };
        B.raw.outers[outerId] = innerId; B.raw.byRequest[command.requestId] = innerId; B.raw.pending++;
        if (method !== "Runtime.releaseObject" && method !== "Runtime.releaseObjectGroup" && /^(Runtime|DOM|Canvas|Animation|Network)\./.test(method)) {
          if (worker !== undefined) { B.raw.groupWorkers[worker] = true; } else { B.raw.group = true; }
        }
        if (method === "DOM.getDocument") { rawGetDocument(innerId); return answer(true); }
        if (worker !== undefined) {
          var inner = JSON.stringify({ id: innerId, method: method, params: params });
          ctlSend("Worker.sendMessageToWorker", { workerId: worker, message: inner }, function (reply) {
            if (reply.error !== undefined) { rawFail(innerId, "refused"); }
          });
        } else {
          rawSend(outerId, innerId, method, params);
        }
        return answer(true);
      }

      function rawSubscribe(command) {
        var names = Array.isArray(command.events) ? command.events : [];
        if (names.length > CONFIG.rawMaxSubs) { return answer(false, { error: "raw:too-many-subscriptions" }); }
        var next = {}, count = 0;
        for (var i = 0; i < names.length; i++) {
          var name = names[i];
          if (typeof name !== "string" || !/^[A-Z][A-Za-z]*\.[a-z][A-Za-z]*$/.test(name)
            || CONFIG.rawExcludedEvents.indexOf(name) >= 0
            || CONFIG.rawExcludedDomains.indexOf(name.split(".")[0]) >= 0) {
            return answer(false, { error: "raw:event-refused" });
          }
          if (!next[name]) { next[name] = true; count++; }
        }
        var lane = B.lanes.raw;
        lane.queue = lane.queue.filter(function (item) {
          if (next[item.method]) { return true; }
          lane.queueBytes -= item.size;
          countDrop("raw", "unsubscribed");
          return false;
        });
        B.raw.subscribed = next; B.raw.subCount = count;
        return answer(true);
      }

      function rawEvent(innerText) {
        var match = /^\{"method":"([A-Za-z]+\.[A-Za-z]+)"/.exec(innerText.slice(0, 64));
        if (!match || !B.raw.subscribed[match[1]]) { return; }
        if (overBytes(innerText, CONFIG.maxForwarded)) { countDrop("raw", "oversized"); return; }
        var parsed = JSON.parse(innerText);
        rawScan("page", innerText, false);
        forwardEvent("raw", match[1], parsed.params, undefined, undefined, innerText.length);
      }

      // A worker message is a reply to a raw call when its id is one, and an event otherwise.
      function rawWorkerMessage(params) {
        var head = params.message.slice(0, 64);
        if (/^\{"(result|error)"/.test(head)) {
          var match = /"id":(\d+)\}$/.exec(params.message.slice(-48));
          var call = match ? B.raw.calls[Number(match[1])] : undefined;
          if (!call || call.worker !== params.workerId) { return false; }
          if (params.message.length > CONFIG.rawParse) { rawFail(Number(match[1]), "too-large", params.message.length); }
          else { rawFinish(Number(match[1]), JSON.parse(params.message)); }
          return true;
        }
        var event = /^\{"method":"([A-Za-z]+\.[A-Za-z]+)"/.exec(head);
        if (event && B.raw.subscribed[event[1]] && B.workers[params.workerId]) {
          if (overBytes(params.message, CONFIG.maxForwarded)) { countDrop("raw", "oversized"); return false; }
          var inner = JSON.parse(params.message);
          rawScan(params.workerId, params.message, false);
          forwardEvent("raw", event[1], inner.params, params.workerId, undefined, params.message.length);
        }
        return false;
      }

      function rawHasState() {
        return B.raw.group || B.raw.subCount > 0 || B.raw.pending > 0 || Object.keys(B.raw.groupWorkers).length > 0;
      }

      function rawTargetLost() {
        Object.keys(B.raw.calls).forEach(function (id) { rawFail(Number(id), "target"); });
        B.raw.group = false; B.raw.groupWorkers = {}; B.raw.issued = {};
        if (B.body !== null && B.body.raw) { clearBody(); }
      }

      // Ends everything raw holds. The calls fail, the subscriptions and the queue go, and the
      // object group is released on the page and on each worker a call touched. `send` counts the
      // replies the reset waits for.
      function rawEnd(live, send) {
        var calls = B.raw.calls;
        B.raw.calls = {}; B.raw.outers = {}; B.raw.byRequest = {}; B.raw.pending = 0;
        Object.keys(calls).forEach(function (id) {
          post("rawFailed", { requestId: calls[id].requestId, reason: "bridge-ended" });
        });
        if (B.body !== null && B.body.raw) { clearBody(); }
        B.raw.subscribed = {}; B.raw.subCount = 0;
        var lane = B.lanes.raw;
        lane.queue = []; lane.queueBytes = 0;
        if (live && B.raw.group) { send("Runtime.releaseObjectGroup", { objectGroup: CONFIG.rawGroup }); }
        Object.keys(B.raw.groupWorkers).forEach(function (workerId) {
          if (!live || !B.workers[workerId]) { return; }
          var seq = nextCtlSeq();
          if (seq === 0) { countDrop("control", "ids-exhausted"); return; }
          var message = JSON.stringify({ id: CONFIG.ctlIdBase + seq, method: "Runtime.releaseObjectGroup",
            params: { objectGroup: CONFIG.rawGroup } });
          send("Worker.sendMessageToWorker", { workerId: workerId, message: message });
        });
        B.raw.group = false; B.raw.groupWorkers = {}; B.raw.issued = {};
      }

      // Network observation. The request table is updated before any rate limit, so a projection
      // that is dropped still counts toward a body's size.

      function isBinaryMime(mime) {
        var type = String(mime || "").toLowerCase().split(";")[0].trim();
        if (type === "image/svg+xml") { return false; }
        for (var i = 0; i < CONFIG.binaryPrefixes.length; i++) {
          if (type.indexOf(CONFIG.binaryPrefixes[i]) === 0) { return true; }
        }
        return CONFIG.binaryTypes.indexOf(type) >= 0;
      }

      function track(id) {
        var entry = B.reqs[id];
        if (!entry) {
          entry = B.reqs[id] = { id: id, mime: "", finished: false, failed: false, data: 0, decoded: null, known: false, sawRequest: false, sawResponse: false, encoded: true, type: "", source: "" };
          B.reqOrder.push(id);
          while (B.reqOrder.length > CONFIG.maxTracked) { delete B.reqs[B.reqOrder.shift()]; B.evicted++; }
        }
        return entry;
      }

      function projectHeaders(headers) {
        var names = headers && typeof headers === "object" ? Object.keys(headers) : [];
        var list = [], bytes = 0, cut = false;
        for (var i = 0; i < names.length; i++) {
          if (list.length >= CONFIG.maxHeaders) { cut = true; break; }
          var name = cutBytes(names[i], CONFIG.headerNameBytes);
          var value = cutBytes(String(headers[names[i]]), CONFIG.headerValueBytes);
          var size = utf8Length(name) + utf8Length(value);
          if (bytes + size > CONFIG.headersBytes) { cut = true; break; }
          bytes += size;
          list.push([name, value]);
        }
        return { list: list, count: names.length, cut: cut || names.length > list.length };
      }

      function whole(number) {
        var value = Math.trunc(Number(number));
        return isFinite(value) && value >= 0 ? Math.min(value, 9007199254740991) : 0;
      }

      function hasEncoding(headers) {
        if (!headers || typeof headers !== "object") { return true; }
        var names = Object.keys(headers);
        for (var i = 0; i < names.length; i++) {
          if (names[i].toLowerCase() === "content-encoding") {
            var value = String(headers[names[i]]).trim().toLowerCase();
            return value !== "" && value !== "identity";
          }
        }
        return false;
      }

      function locationOf(headers) {
        if (!headers || typeof headers !== "object") { return undefined; }
        var names = Object.keys(headers);
        for (var i = 0; i < names.length; i++) {
          if (names[i].toLowerCase() === "location") { return cutBytes(String(headers[names[i]]), CONFIG.locationBytes); }
        }
        return undefined;
      }

      function netEvent(method, params, worker) {
        if (!B.subscribed[method] || !params || typeof params.requestId !== "string") { return; }
        var id = cutBytes(params.requestId, CONFIG.idBytes);
        var page = worker === undefined;
        var projection;
        var entry = page ? B.reqs[id] : undefined;

        if (method === "Network.dataReceived") {
          if (entry && typeof params.dataLength === "number" && params.dataLength >= 0) { entry.data += params.dataLength; }
          return;
        }

        if (method === "Network.requestWillBeSent") {
          var request = params.request || {};
          if (page) {
            entry = track(id);
            entry.finished = false; entry.failed = false; entry.data = 0; entry.decoded = null; entry.known = false; entry.mime = ""; entry.sawRequest = true; entry.sawResponse = false; entry.encoded = true; entry.source = ""; entry.type = cutBytes(params.type || "Other", CONFIG.typeBytes);
          }
          var headers = projectHeaders(request.headers);
          projection = { id: id, url: cutBytes(request.url, CONFIG.urlBytes), method: cutBytes(request.method, CONFIG.methodBytes),
            type: cutBytes(params.type || "Other", CONFIG.typeBytes), headers: headers.list,
            headerCount: headers.count, headersCut: headers.cut };
          if (typeof params.frameId === "string") { projection.frame = cutBytes(params.frameId, CONFIG.frameBytes); }
          if (typeof request.postData === "string") { projection.postBytes = utf8Length(request.postData); }
          if (params.redirectResponse) {
            projection.redirectStatus = whole(params.redirectResponse.status);
            var location = locationOf(params.redirectResponse.headers);
            if (location !== undefined) { projection.redirectLocation = location; }
          }
        } else if (method === "Network.responseReceived") {
          if (page && !entry) { entry = track(id); }
          var response = params.response || {};
          if (entry) {
            entry.mime = cutBytes(response.mimeType, CONFIG.mimeBytes);
            entry.sawResponse = true;
            entry.source = cutBytes(response.source || "", CONFIG.sourceBytes);
            if (typeof params.type === "string") { entry.type = cutBytes(params.type, CONFIG.typeBytes); }
            entry.encoded = hasEncoding(response.headers);
          }
          var responseHeaders = projectHeaders(response.headers);
          projection = { id: id, status: whole(response.status), statusText: cutBytes(response.statusText, CONFIG.statusTextBytes),
            mime: cutBytes(response.mimeType, CONFIG.mimeBytes), source: cutBytes(response.source || "unknown", CONFIG.sourceBytes),
            headers: responseHeaders.list, headerCount: responseHeaders.count, headersCut: responseHeaders.cut };
          if (typeof response.url === "string") { projection.url = cutBytes(response.url, CONFIG.urlBytes); }
          if (typeof params.type === "string") { projection.type = cutBytes(params.type, CONFIG.typeBytes); }
        } else if (method === "Network.loadingFinished") {
          if (page && !entry) { entry = track(id); }
          var metrics = params.metrics || {};
          var decoded = typeof metrics.responseBodyDecodedSize === "number" ? whole(metrics.responseBodyDecodedSize) : null;
          var received = typeof metrics.responseBodyBytesReceived === "number" ? whole(metrics.responseBodyBytesReceived) : null;
          var counted = entry ? entry.data : 0;
          // WebKit's decoded size runs over by whole megabytes at random, so it is trusted only for
          // an encoded response, where it is the one number that is not the wire count. A response
          // whose headers were not seen counts as encoded.
          var encoded = !entry || !entry.sawResponse || entry.encoded;
          var basis = encoded ? decoded : received;
          var size = Math.max(counted, received === null ? 0 : received, encoded && decoded !== null ? decoded : 0);
          var known = basis !== null && size > 0 && (!entry || (entry.sawRequest && entry.source === "network"));
          if (entry) { entry.finished = true; entry.decoded = decoded; entry.known = known; entry.data = size; }
          projection = { id: id, decoded: size, known: known };
          if (received !== null) { projection.encoded = received; }
        } else if (method === "Network.loadingFailed") {
          if (page && !entry) { entry = track(id); }
          if (entry) { entry.failed = true; }
          projection = { id: id, error: cutBytes(String(params.errorText || ""), CONFIG.errorBytes), canceled: !!params.canceled };
        } else if (method === "Network.requestServedFromMemoryCache") {
          var resource = params.resource || {};
          var cachedMime = cutBytes(resource.response && resource.response.mimeType, CONFIG.mimeBytes);
          var bodySize = typeof resource.bodySize === "number" ? whole(resource.bodySize) : null;
          if (page) {
            entry = track(id);
            entry.finished = true; entry.failed = false; entry.sawRequest = true; entry.mime = cachedMime; entry.data = bodySize === null ? 0 : bodySize;
            entry.decoded = bodySize; entry.known = false; entry.type = cutBytes(resource.type || "Other", CONFIG.typeBytes); entry.source = "memory-cache";
          }
          projection = { id: id, url: cutBytes(resource.url, CONFIG.urlBytes), type: cutBytes(resource.type || "Other", CONFIG.typeBytes),
            mime: cachedMime, decoded: bodySize === null ? 0 : bodySize, known: false };
          if (typeof params.frameId === "string") { projection.frame = cutBytes(params.frameId, CONFIG.frameBytes); }
          if (resource.response && typeof resource.response.status === "number") { projection.status = whole(resource.response.status); }
        } else {
          return;
        }

        forwardEvent("network", method, projection, worker, undefined, JSON.stringify(projection).length);
      }

      // Body transfer. At most one is active. The bridge checks the size before it sends.

      function clearBody() {
        var body = B.body;
        if (!body) { return; }
        if (body.timer) { clearTimeout(body.timer); }
        if (body.waitTimer) { clearTimeout(body.waitTimer); }
        B.body = null;
      }

      function failBody(reason, size) {
        var body = B.body;
        if (!body) { return; }
        var transfer = body.transfer;
        clearBody();
        var message = { transfer: transfer, reason: reason };
        if (size !== undefined) { message.size = size; }
        post("bodyFailed", message);
      }

      function gotBody(message) {
        var body = B.body;
        if (!body || body.state !== "waiting") { return; }
        if (body.waitTimer) { clearTimeout(body.waitTimer); body.waitTimer = null; }
        if (message.error !== undefined) { failBody("expired"); return; }
        var result = message.result;
        if (!result || typeof result.body !== "string" || typeof result.base64Encoded !== "boolean") { failBody("invalid"); return; }
        var bytes;
        try {
          if (result.base64Encoded) {
            if (result.body.length > Math.ceil(body.limit / 3) * 4 + 4) { failBody("too-large", result.body.length); return; }
            var binary = atob(result.body);
            if (binary.length > body.limit) { failBody("too-large", binary.length); return; }
            bytes = new Uint8Array(binary.length);
            for (var i = 0; i < binary.length; i++) { bytes[i] = binary.charCodeAt(i); }
          } else {
            bytes = new TextEncoder().encode(result.body);
            if (bytes.length > Math.min(body.limit, CONFIG.textLimit)) { failBody("too-large", bytes.length); return; }
          }
        } catch (error) {
          failBody("invalid");
          return;
        }
        body.bytes = bytes; body.size = bytes.length; body.text = !result.base64Encoded; body.state = "ready";
        var current = body;
        body.timer = setTimeout(function () { if (B.body === current) { clearBody(); } }, body.retentionMs);
        post("bodyReady", { transfer: body.transfer, size: bytes.length, text: body.text });
      }

      function gotBodyText(text) {
        var body = B.body;
        if (!body || body.state !== "waiting") { return; }
        if (text.length > body.maxChars) { failBody("too-large", text.length); return; }
        var outer = JSON.parse(text);
        gotBody(JSON.parse(outer.params.message));
      }

      function bodyReplyId(tail, body) {
        var match = /"id":(\d+)\}$/.exec(tail);
        return !!match && Number(match[1]) === body.innerId;
      }

      // Returns true when the bridge consumed the message, so the frontend never sees it.
      function tapTarget(targetId, innerText) {
        var early = innerText.slice(0, 64);
        if (B.raw.subCount > 0 && targetId === B.validated) { rawEvent(innerText); }
        if (/^\{"method":"Debugger\.(paused|resumed|breakpointResolved)"/.test(early)) { return dbgEvent(targetId, innerText, early); }
        if (/^\{"method":"ScriptProfiler\./.test(early)) { return profEvent(targetId, innerText, early); }
        if (targetId !== B.validated) {
          if (ctlSettleReply(innerText)) { return true; }
          if (/^\{"method":"Worker\.dispatchMessageFromWorker"/.test(early) && tapEarlyWorker(targetId, innerText)) { return true; }
          if (targetId === B.incoming) { hold(targetId, innerText); } else { B.dropped++; }
          return false;
        }
        var head = early;
        var wrapped = /^\{"method":"Worker\.dispatchMessageFromWorker"/.test(head);
        var network = /^\{"method":"Network\./.test(head);
        if (network && innerText.length > CONFIG.netParse) { countDrop("network", "oversized"); return false; }
        if (overBytes(innerText, CONFIG.maxForwarded) && !wrapped && !network && !(B.body && bodyReplyId(innerText.slice(-48), B.body))
          && !dbgParseable(innerText.slice(-48), innerText.length) && !rawParseable(innerText.slice(-48), innerText.length)) {
          tapOversized(innerText.length, innerText.slice(0, 160), innerText.slice(-48));
          return false;
        }
        var message = JSON.parse(innerText);
        if (B.body && message.id === B.body.innerId) { gotBody(message); return false; }
        if (B.raw.calls[message.id] !== undefined) { rawFinish(message.id, message); return false; }
        var internal = B.ctl.callbacks[message.id];
        if (internal) {
          delete B.ctl.callbacks[message.id]; delete B.ctl.outers[internal.outer]; delete B.dbgIds[message.id];
          internal.done(message);
          return false;
        }
        if (isOurs(message.id)) { finish(message.id, message); return false; }
        if (message.method === "Worker.workerCreated") { trackWorker(message.params, true); return false; }
        if (message.method === "Worker.workerTerminated") { trackWorker(message.params, false); return false; }
        if (message.method === "Worker.dispatchMessageFromWorker") { return tapWorker(message.params, targetId) === true; }
        if (message.method === "Console.messageRepeatCountUpdated") { countDrop("console", "repeat"); return false; }
        if (message.method === "Network.requestIntercepted" || message.method === "Network.responseIntercepted") {
          return ctlIntercept(message.method, message.params);
        }
        if (typeof message.method === "string" && message.method.indexOf("Network.") === 0) { netEvent(message.method, message.params, undefined); return false; }
        if (typeof message.method === "string" && B.subscribed[message.method]) {
          forwardEvent("console", message.method, message.params, undefined, undefined, innerText.length);
        }
        return false;
      }

      // A reply the debugger reads is parsed up to its own limit. A longer one fails its reader.
      function dbgParseable(tail, length) {
        if (length > CONFIG.dbgParse) { return false; }
        var match = /"id":(\d+)\}$/.exec(tail);
        return !!match && B.dbgIds[Number(match[1])] === true;
      }

      function tapOversized(bytes, head, tail) {
        var idMatch = /"id":(\d+)\}$/.exec(tail);
        if (idMatch && isOurs(Number(idMatch[1]))) {
          var innerId = Number(idMatch[1]);
          if (B.raw.calls[innerId] !== undefined) { rawFail(innerId, "too-large", bytes); return; }
          var internal = B.ctl.callbacks[innerId];
          if (internal) {
            delete B.ctl.callbacks[innerId]; delete B.ctl.outers[internal.outer]; delete B.dbgIds[innerId];
            internal.done({ error: { message: "oversized" } });
            return;
          }
          delete B.dbgIds[innerId]; delete B.project[innerId];
          var requestId = B.inner[innerId];
          if (requestId === undefined) { return; }
          delete B.inner[innerId];
          B.pendingCount--;
          post("reply", { requestId: requestId, ok: false, oversized: bytes });
          return;
        }
        var methodMatch = /^\{"method":"([A-Za-z]+\.[A-Za-z]+)"/.exec(head);
        if (methodMatch && methodMatch[1] === "Worker.dispatchMessageFromWorker") {
          countDrop("console", "worker-oversized");
        } else if (methodMatch && B.subscribed[methodMatch[1]]) {
          forwardEvent("console", methodMatch[1], null, undefined, bytes);
        }
      }

      function tap(message) {
        if (!B.alive) { return false; }
        var text = typeof message === "string" ? message : null;
        if (text !== null && text.length > CONFIG.parseLimit) {
          var head = /^\{"method":"Target\.dispatchMessageFromTarget","params":\{"targetId":"([^"]+)","message":"/.exec(text.slice(0, 200));
          if (!head) { return false; }
          var tail = text.slice(-64).replace(/\\"/g, "\"");
          var inner = text.slice(head[0].length, head[0].length + 160).replace(/\\"/g, "\"");
          if (head[1] === B.validated && B.raw.subCount > 0) {
            var rawHead = /^\{"method":"([A-Za-z]+\.[A-Za-z]+)"/.exec(inner);
            if (rawHead && B.raw.subscribed[rawHead[1]]) { countDrop("raw", "oversized"); }
          }
          var isDebugger = /^\{"method":"Debugger\./.test(inner), isProfiler = /^\{"method":"ScriptProfiler\./.test(inner);
          if (isDebugger || isProfiler) {
            var paused = /^\{"method":"Debugger\.paused"/.test(inner);
            if (head[1] !== B.validated) { if (paused) { dbgForeignResume(head[1]); } return true; }
            var limit = isProfiler ? CONFIG.profParse : CONFIG.dbgParse;
            if (text.length > limit) {
              if (paused) { dbgPausedOversized(); }
              if (/^\{"method":"ScriptProfiler\.trackingComplete"/.test(inner)) { profFail("too-large", text.length); }
              return true;
            }
            var bigEvent = JSON.parse(text);
            return tapTarget(bigEvent.params.targetId, bigEvent.params.message);
          }
          if (head[1] !== B.validated) { B.dropped++; return false; }
          var stripped = tail.replace(/"\}\}$/, "");
          if (dbgParseable(stripped, text.length)) {
            var bigReply = JSON.parse(text);
            return tapTarget(bigReply.params.targetId, bigReply.params.message);
          }
          if (rawParseable(stripped, text.length)) {
            var rawReply = JSON.parse(text);
            return tapTarget(rawReply.params.targetId, rawReply.params.message);
          }
          if (B.body && B.body.state === "waiting" && bodyReplyId(stripped, B.body)) { gotBodyText(text); return false; }
          if (/^\{"method":"Network\./.test(inner)) {
            if (text.length > CONFIG.netParse) { countDrop("network", "oversized"); return false; }
            var big = JSON.parse(text);
            return tapTarget(big.params.targetId, big.params.message);
          }
          tapOversized(text.length, inner, stripped);
          return false;
        }
        var parsed = text !== null ? JSON.parse(text) : message;
        if (parsed.method === "Target.dispatchMessageFromTarget") {
          return tapTarget(parsed.params.targetId, parsed.params.message);
        } else if (parsed.method === "Target.didCommitProvisionalTarget") {
          targetLost(parsed.params.oldTargetId, parsed.params.newTargetId);
        } else if (parsed.method === "Target.targetDestroyed") {
          targetLost(parsed.params.targetId, null);
        } else if (isOurs(parsed.id)) {
          if (parsed.error !== undefined && B.body && parsed.id === B.body.outerId) {
            failBody("expired");
          } else if (parsed.error !== undefined && B.ctl.outers[parsed.id] !== undefined) {
            var internalId = B.ctl.outers[parsed.id];
            var callback = B.ctl.callbacks[internalId];
            delete B.ctl.outers[parsed.id]; delete B.ctl.callbacks[internalId];
            if (callback) { callback.done({ error: parsed.error }); }
          } else if (parsed.error !== undefined && B.raw.outers[parsed.id] !== undefined) {
            rawFinish(B.raw.outers[parsed.id], { error: parsed.error });
          } else if (parsed.error !== undefined && B.outer[parsed.id] !== undefined) {
            var requestId = B.outer[parsed.id];
            Object.keys(B.inner).forEach(function (key) {
              if (B.inner[key] === requestId) {
                var after = B.after[key];
                delete B.after[key]; delete B.project[key]; delete B.dbgIds[key];
                delete B.inner[key]; B.pendingCount--;
                if (after) { after({ error: parsed.error }); }
              }
            });
            delete B.outer[parsed.id];
            post("reply", { requestId: requestId, ok: false, error: parsed.error });
          } else {
            delete B.outer[parsed.id]; delete B.ctl.outers[parsed.id]; delete B.raw.outers[parsed.id];
          }
        }
        return false;
      }

      function hook() {
        var connection = InspectorBackend.backendConnection;
        B.connection = connection;
        B.original = connection.dispatch;
        B.wrapper = function (message) {
          var consumed = false;
          try { consumed = tap(message) === true; } catch (error) { B.errors++; }
          if (consumed) { return undefined; }
          return B.original.apply(this, arguments);
        };
        connection.dispatch = B.wrapper;
        var early = window.__unitermEarlyHold;
        try {
          B.bring = early && early.bring ? early.bring : InspectorFrontendHost.bringToFront;
          InspectorFrontendHost.bringToFront = function () { B.bringCalls++; };
        } catch (error) { B.bring = null; }
      }

      // The document-start hold kept every message from the first pause on. They go through the
      // wrapper now, in order, so a pause that came before the bridge is resumed as a foreign one.
      function releaseEarlyHold() {
        var early = window.__unitermEarlyHold;
        if (!early || typeof early.release !== "function") { return; }
        early.release(function (message) { B.connection.dispatch(message); });
      }

      function unhook() {
        if (B.connection && B.connection.dispatch === B.wrapper) { B.connection.dispatch = B.original; }
        B.connection = null;
        if (B.bring !== null) {
          try { InspectorFrontendHost.bringToFront = B.bring; } catch (error) { }
          B.bring = null;
        }
      }

      function waitUntilReady(attempt) {
        if (!B.alive) { return; }
        var ready = typeof InspectorBackend !== "undefined" && InspectorBackend.backendConnection
          && typeof InspectorFrontendHost !== "undefined" && mainTargetId() !== null;
        if (ready) {
          try {
            hook();
            releaseEarlyHold();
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

      function bodyOpen(command) {
        if (B.validated === null) { return answer(false, { error: "target" }); }
        if (!B.subscribed["Network.loadingFinished"]) { return answer(false, { error: "not-watching" }); }
        if (B.body !== null && B.body.raw) { failBody("preempted"); }
        if (B.body !== null) { return answer(false, { error: "busy" }); }
        if (!Number.isInteger(command.transfer) || command.transfer < 1) { return answer(false, { error: "invalid" }); }
        var entry = typeof command.ref === "string" ? B.reqs[command.ref] : undefined;
        if (!entry) { return answer(false, { error: "expired" }); }
        if (entry.failed) { return answer(false, { error: "load-failed" }); }
        if (!entry.finished) { return answer(false, { error: "not-finished" }); }
        if (!entry.known) { return answer(false, { error: "size-unknown" }); }
        var size = entry.data;
        var limit = isBinaryMime(entry.mime) && CONFIG.binaryKinds.indexOf(entry.type) >= 0 ? CONFIG.binaryLimit : CONFIG.textLimit;
        if (size > limit) { return answer(false, { error: "too-large", size: size }); }
        if (mainTargetId() !== B.validated) {
          targetLost(B.validated, mainTargetId());
          return answer(false, { error: "target" });
        }
        var retention = Number.isInteger(command.retentionMs) ? Math.min(Math.max(command.retentionMs, 1), CONFIG.maxRetentionMs) : CONFIG.maxRetentionMs;
        var innerId = CONFIG.idBase + 100000000 + command.transfer;
        var outerId = CONFIG.idBase + 900000000 + command.transfer;
        var body = { transfer: command.transfer, innerId: innerId, outerId: outerId, state: "waiting", limit: limit,
          maxChars: limit * 7 + 4096, retentionMs: retention, timer: null, waitTimer: null, bytes: null, size: 0, text: false };
        B.body = body;
        body.waitTimer = setTimeout(function () { if (B.body === body && body.state === "waiting") { failBody("timed-out"); } }, CONFIG.bodyWaitMs);
        B.bodySends++;
        var innerText = JSON.stringify({ id: innerId, method: "Network.getResponseBody", params: { requestId: entry.id } });
        InspectorFrontendHost.sendMessageToBackend(JSON.stringify({ id: outerId,
          method: "Target.sendMessageToTarget", params: { targetId: B.validated, message: innerText } }));
        return answer(true);
      }

      function bodyChunk(command) {
        var body = B.body;
        if (!body || body.transfer !== command.transfer || body.state !== "ready") { return answer(false, { error: "expired" }); }
        var offset = command.offset;
        if (!Number.isInteger(offset) || offset < 0 || offset >= body.size) { return answer(false, { error: "invalid" }); }
        var end = Math.min(body.size, offset + CONFIG.chunkBytes);
        var text = String.fromCharCode.apply(null, body.bytes.subarray(offset, end));
        post("bodyChunk", { transfer: body.transfer, offset: offset, data: btoa(text) });
        return answer(true);
      }

      var API = {
        alive: true,
        start: function (token, generation) {
          B.token = token; B.generation = generation;
          waitUntilReady(0);
          return "started";
        },
        retire: function () {
          B.alive = false; API.alive = false; unhook();          if (B.dropTimer !== null) { clearTimeout(B.dropTimer); B.dropTimer = null; }
          Object.keys(B.lanes).forEach(function (feature) {
            var lane = B.lanes[feature];
            if (lane.timer !== null) { clearTimeout(lane.timer); lane.timer = null; }
            lane.queue = []; lane.queueBytes = 0;
          });
          clearBody();
          Object.keys(B.ctl.held).forEach(function (id) { if (B.ctl.held[id].timer) { clearTimeout(B.ctl.held[id].timer); } });
          if (B.ctl.resetTimer !== null) { clearTimeout(B.ctl.resetTimer); B.ctl.resetTimer = null; }
          if (B.dbg.fallback !== null) { clearTimeout(B.dbg.fallback); B.dbg.fallback = null; }
          if (B.dbg.css !== null) { clearTimeout(B.dbg.css.timer); B.dbg.css = null; }
          if (B.prof !== null) {
            if (B.prof.timer !== null) { clearTimeout(B.prof.timer); }
            if (B.prof.wait !== null) { clearTimeout(B.prof.wait); }
            B.prof = null;
          }
          B.held = null; B.workers = {}; B.reqs = {}; B.reqOrder = [];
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
            ctlQuiet();
            ctlReapply();
            dbgReapply();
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
          if (command.op === "stats") {
            return answer(true, { bodySends: B.bodySends, tracked: B.reqOrder.length, evicted: B.evicted,
              body: B.body ? B.body.state : null, errors: B.errors, dropped: B.dropped,
              rules: B.ctl.ruleCount, held: B.ctl.heldCount, cache: B.ctl.cache,
              debugging: B.dbg.on, latched: B.dbg.latched, paused: B.dbg.paused !== null,
              breakpoints: B.dbg.bpCount, bringCalls: B.bringCalls, profiling: B.prof !== null,
              rawSent: B.raw.seq, rawPending: B.raw.pending, rawSubscriptions: B.raw.subCount, rawGroup: B.raw.group,
              rawQueued: B.lanes.raw.queue.length,
              ctlSent: B.ctl.seq, ctlCallbacks: Object.keys(B.ctl.callbacks).length });
          }
          if (command.op.indexOf("dbg-") === 0 || command.op.indexOf("prof-") === 0) { return dbgOp(command); }
          if (command.op.indexOf("ctl-") === 0) {
            if (B.validated === null || mainTargetId() !== B.validated) {
              if (command.op !== "ctl-reset") { return answer(false, { error: "target-needs-validation" }); }
            }
            if (!Number.isInteger(command.requestId) && command.op !== "ctl-reset") { return answer(false, { error: "invalid" }); }
            if (command.op === "ctl-rule") { return ctlRule(command); }
            if (command.op === "ctl-rule-remove") { return ctlRuleRemove(command); }
            if (command.op === "ctl-answer") { return ctlAnswer(command); }
            if (command.op === "ctl-cache") { return ctlCache(command); }
            if (command.op === "ctl-reset") {
              ctlReset(["network", "debug", "raw"].indexOf(command.scope) >= 0 ? command.scope : "all");
              return answer(true);
            }
            return answer(false, { error: "unknown-op" });
          }
          if (command.op === "raw-send") { return rawOp(command); }
          if (command.op === "raw-subscribe") { return rawSubscribe(command); }
          if (command.op === "body-open") { return bodyOpen(command); }
          if (command.op === "body-chunk") { return bodyChunk(command); }
          if (command.op === "body-release") {
            if (B.body && B.body.transfer === command.transfer) { clearBody(); }
            return answer(true);
          }
          if (command.op === "pending") { return answer(true, { count: B.pendingCount }); }
          if (command.op === "release") {
            var releaseInner = CONFIG.idBase + command.requestId;
            if (B.inner[releaseInner] !== undefined) { delete B.inner[releaseInner]; B.pendingCount--; }
            delete B.after[releaseInner]; delete B.project[releaseInner]; delete B.dbgIds[releaseInner];
            delete B.outer[CONFIG.idBase + 500000000 + command.requestId];
            if (B.raw.byRequest[command.requestId] !== undefined) { rawDone(B.raw.byRequest[command.requestId]); }
            return answer(true);
          }
          if (command.op === "dispose") {
            if (ctlHasState()) { return answer(false, { error: "control-active" }); }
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
