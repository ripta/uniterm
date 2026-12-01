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

      function newLane(burst, perSecond, maxEvents, maxBytes) {
        return { burst: burst, perSecond: perSecond, maxEvents: maxEvents, maxBytes: maxBytes,
          tokens: burst, tokenAt: Date.now(), queue: [], queueBytes: 0, timer: null };
      }

      var B = {
        alive: true, token: null, generation: 0, seq: 0, hostSeq: 0, validated: null,
        subscribed: {}, inner: {}, outer: {}, pendingCount: 0, original: null, wrapper: null,
        connection: null, dropped: 0, errors: 0,
        workers: {}, workerCount: 0, drops: { console: {}, network: {} },
        dropTimer: null, held: null, incoming: null,
        lanes: {
          console: newLane(CONFIG.burst, CONFIG.perSecond, CONFIG.queueEvents, CONFIG.queueBytes),
          network: newLane(CONFIG.netBurst, CONFIG.netPerSecond, CONFIG.netQueueEvents, CONFIG.netQueueBytes)
        },
        reqs: {}, reqOrder: [], evicted: 0, body: null, bodySends: 0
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
        ["console", "network"].forEach(function (feature) {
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
        post("event", body);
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
        var item = { method: method, params: params, worker: worker, oversized: oversized, size: size || 0 };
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
          failBody("target");
          discardHeld();
          B.incoming = typeof newId === "string" ? newId : null;
          failAll("target-needs-validation");
          post("targetChanged", { old: oldId, "new": newId });
        }
      }

      function hold(targetId, innerText) {
        if (!/^\{"method":"(Console\.messageAdded|Network\.[A-Za-z]+|Worker\.[A-Za-z]+)"/.test(innerText.slice(0, 64))) { return; }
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

      function tapWorker(params) {
        if (!params || typeof params.workerId !== "string" || typeof params.message !== "string") { return; }
        var head = params.message.slice(0, 64);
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

      function tapTarget(targetId, innerText) {
        if (targetId !== B.validated) {
          if (targetId === B.incoming) { hold(targetId, innerText); } else { B.dropped++; }
          return;
        }
        var head = innerText.slice(0, 64);
        var wrapped = /^\{"method":"Worker\.dispatchMessageFromWorker"/.test(head);
        var network = /^\{"method":"Network\./.test(head);
        if (network && innerText.length > CONFIG.netParse) { countDrop("network", "oversized"); return; }
        if (overBytes(innerText, CONFIG.maxForwarded) && !wrapped && !network && !(B.body && bodyReplyId(innerText.slice(-48), B.body))) {
          tapOversized(innerText.length, innerText.slice(0, 160), innerText.slice(-48));
          return;
        }
        var message = JSON.parse(innerText);
        if (B.body && message.id === B.body.innerId) { gotBody(message); return; }
        if (isOurs(message.id)) { finish(message.id, message); return; }
        if (message.method === "Worker.workerCreated") { trackWorker(message.params, true); return; }
        if (message.method === "Worker.workerTerminated") { trackWorker(message.params, false); return; }
        if (message.method === "Worker.dispatchMessageFromWorker") { tapWorker(message.params); return; }
        if (message.method === "Console.messageRepeatCountUpdated") { countDrop("console", "repeat"); return; }
        if (typeof message.method === "string" && message.method.indexOf("Network.") === 0) { netEvent(message.method, message.params, undefined); return; }
        if (typeof message.method === "string" && B.subscribed[message.method]) {
          forwardEvent("console", message.method, message.params, undefined, undefined, innerText.length);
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
          countDrop("console", "worker-oversized");
        } else if (methodMatch && B.subscribed[methodMatch[1]]) {
          forwardEvent("console", methodMatch[1], null, undefined, bytes);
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
          var stripped = tail.replace(/"\}\}$/, "");
          if (B.body && B.body.state === "waiting" && bodyReplyId(stripped, B.body)) { gotBodyText(text); return; }
          if (/^\{"method":"Network\./.test(inner)) {
            if (text.length > CONFIG.netParse) { countDrop("network", "oversized"); return; }
            var big = JSON.parse(text);
            tapTarget(big.params.targetId, big.params.message);
            return;
          }
          tapOversized(text.length, inner, stripped);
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
          if (parsed.error !== undefined && B.body && parsed.id === B.body.outerId) {
            failBody("expired");
          } else if (parsed.error !== undefined && B.outer[parsed.id] !== undefined) {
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

      function bodyOpen(command) {
        if (B.validated === null) { return answer(false, { error: "target" }); }
        if (!B.subscribed["Network.loadingFinished"]) { return answer(false, { error: "not-watching" }); }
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
              body: B.body ? B.body.state : null, errors: B.errors, dropped: B.dropped });
          }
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
