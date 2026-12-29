import BrowserTestSupport
import Foundation
import WebKit
import XCTest

@testable import BrowserInspector

extension WebKitSmokeTests {
  static let rawPages: FixtureServer.Handler = { request in
    switch request.path {
    case "/frame":
      return .html("<html><body>frame</body></html>")

    case "/w.js":
      return .init(
        headers: [("Content-Type", "text/javascript")],
        body: Data("var wv = 41; self.onmessage = function () { postMessage(1); };".utf8))

    default:
      return .html(
        """
        <html><head><style>#a { color: red; }</style></head><body><p id=a>hello</p>
        <iframe src="/frame"></iframe>
        <script>
        var pagev = 7; indexedDB.open('db1', 1);
        function startWorker() { window.w = new Worker('/w.js'); }
        function flood(n) { for (var i = 0; i < n; i++) { console.log('line ' + i); } }
        </script></body></html>
        """)
    }
  }

  /// Raw protocol passthrough against a real web view.
  ///
  /// The driver diffs the live registry against the table, runs a DOM read chain, a small
  /// evaluation, and a worker evaluation, and records what a subscribed controller hears. It lists
  /// the execution contexts and shows that a named content world is of type user and refused. It
  /// measures the relay cost of a raw evaluation that returns 4 MiB of ASCII, one that returns
  /// text of control characters, and a result past the limit. It floods the typed and raw lanes
  /// together, proves the reset by an object group that no longer answers, and shows storage of
  /// another origin refused.
  func rawDriver(_ recorder: Recorder) async {
    var failures: [String] = []
    var measured: [String] = []

    func check(_ ok: Bool, _ what: String) {
      if !ok { failures.append(what) }

      XCTAssertTrue(ok, what)
    }

    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(
        available: [
          .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging,
          .cssRules, .profiler, .rawProtocol,
        ]))

    do {
      let server = try await FixtureServer.start(handler: Self.rawPages)
      let other = try await FixtureServer.start(handler: { _ in .html("<html><body>o</body></html>")
      })

      defer {
        server.stop()
        other.stop()
      }

      let page = SmokePage()
      let world = WKContentWorld.world(name: "uniterm.smoke-world")

      await page.load(server.url("/"))

      _ = try? await page.view.evaluateJavaScript("var secret = 1; 1", in: nil, contentWorld: world)

      var heard: [InspectorEvent] = []
      var lost: [String: Int] = [:]
      let session = InspectorTabSession(view: page.view)
      let control = try await RawControl.start(
        on: page.view, gate: gate, session: session,
        onEvent: { heard.append($0) }, onLoss: { lost[$0, default: 0] += $1 }, onEnd: { _ in })

      guard let connection = session.live, let frontend = connection.session?.frontend else {
        throw InspectorError.notReady
      }

      func call(_ method: String, _ params: String = "{}", worker: String? = nil) async -> [String:
        Any]?
      {
        guard
          let data = try? await control.send(
            method: method, paramsJSON: params, worker: worker, activation: .none, script: true),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        return object
      }

      func front(_ body: String) async -> String {
        let value = try? await frontend.callAsyncJavaScript(
          body, arguments: [:], in: nil, contentWorld: .page)

        return (value as? String) ?? ""
      }

      measured.append(
        connection.rawDrift.isEmpty
          ? "every admitted command as the table has it"
          : "refused as drifted: \(connection.rawDrift.keys.sorted().joined(separator: ", "))")

      let registered = await front(
        """
        var out = [];
        var domains = InspectorBackend._registeredDomains;
        Object.keys(domains).forEach(function (name) {
          var set = domains[name]._supportedCommandsForTargetType._map.get("page");
          if (set) { Array.from(set).forEach(function (c) { out.push(c._qualifiedName); }); }
        });
        return JSON.stringify(out);
        """)
      let names =
        (try? JSONSerialization.jsonObject(with: Data(registered.utf8)) as? [String]) ?? []
      let missing = names.filter { InspectorRawAdmission.table[$0] == nil }

      check(missing.isEmpty, "commands the table lacks: \(missing)")
      measured.append(
        "\(names.count) page commands registered, \(InspectorRawAdmission.admittedMethods.count) admitted, "
          + "\(missing.count) not in the table")

      let document = await call("DOM.getDocument")
      let root = ((document?["root"] as? [String: Any])?["nodeId"] as? NSNumber)?.intValue ?? -1
      let found = await call("DOM.querySelector", "{\"nodeId\":\(root),\"selector\":\"#a\"}")
      let node = (found?["nodeId"] as? NSNumber)?.intValue ?? -1
      let html = await call("DOM.getOuterHTML", "{\"nodeId\":\(node)}")
      let again = await call("DOM.getDocument")
      let requery = await call("DOM.querySelector", "{\"nodeId\":\(root),\"selector\":\"#a\"}")

      check(html?["outerHTML"] as? String == "<p id=\"a\">hello</p>", "the DOM read chain")
      check(
        ((again?["root"] as? [String: Any])?["nodeId"] as? NSNumber)?.intValue == root
          && (requery?["nodeId"] as? NSNumber)?.intValue == node,
        "a second getDocument rebound the tree")

      let small = await call(
        "Runtime.evaluate", "{\"expression\":\"pagev\",\"returnByValue\":true}")

      check(
        ((small?["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue == 7,
        "a small evaluation")

      _ = try? await page.view.evaluateJavaScript("startWorker(); 0")

      let end = Date().addingTimeInterval(10)

      while Date() < end, connection.session?.liveWorkers.isEmpty ?? true {
        try? await Task.sleep(for: .milliseconds(50))
      }

      if let worker = connection.session?.liveWorkers.first {
        let answer = await call(
          "Runtime.evaluate", "{\"expression\":\"wv\",\"returnByValue\":true}", worker: worker)

        check(
          ((answer?["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue == 41,
          "a worker evaluation")
      } else {
        check(false, "no dedicated worker became live")
      }

      let contexts = await front(
        """
        var out = [];
        Array.from(WI.networkManager.frames).forEach(function (f) {
          f.executionContextList.contexts.forEach(function (c) { out.push({id: c.id, type: c.type, name: c.name, frame: f.url}); });
        });
        return JSON.stringify(out);
        """)
      let list =
        (try? JSONSerialization.jsonObject(with: Data(contexts.utf8)) as? [[String: Any]]) ?? []
      let user = list.first { ($0["name"] as? String) == "uniterm.smoke-world" }
      let userId = (user?["id"] as? NSNumber)?.intValue ?? -1

      check(user?["type"] as? String == "user", "the named world is not of type user: \(list)")

      var refused = "no error"

      do {
        _ = try await control.send(
          method: "Runtime.evaluate",
          paramsJSON: "{\"expression\":\"secret\",\"contextId\":\(userId)}",
          worker: nil, activation: .none, script: true)
      } catch let error as RawError { refused = error.name } catch { refused = "\(error)" }

      check(refused == "context-refused", "a named world's context was reachable: \(refused)")

      let object = (small?["result"] as? [String: Any])?["objectId"] as? String ?? ""
      let made = await call("Runtime.evaluate", "{\"expression\":\"({a:1})\"}")
      let objectId = ((made?["result"] as? [String: Any])?["objectId"] as? String) ?? object

      measured.append(
        "contexts: \(list.map { "\($0["id"] ?? "?"):\($0["type"] ?? "?")" }.joined(separator: ",")); "
          + "an object id reads \(objectId)")

      for (label, expression, limit) in [
        ("4 MiB ASCII", "'x'.repeat(4194304)", 4 * 1024 * 1024),
        ("2 MiB of control characters", "'\\\\u0001'.repeat(2097152)", 2 * 1024 * 1024),
        ("past the limit", "'x'.repeat(8388609)", 8 * 1024 * 1024 + 1),
      ] {
        let heartbeat = Heartbeat()
        let pid = getpid()

        Footprint.resetPeak(of: pid)

        let before = Footprint.read(of: pid)

        heartbeat.start()

        let started = Date()
        var outcome = "refused"

        do {
          let data = try await control.send(
            method: "Runtime.evaluate",
            paramsJSON: "{\"expression\":\"\(expression)\",\"returnByValue\":true}", worker: nil,
            activation: .none, script: true)

          outcome = "\(data.count) bytes kept"
        } catch let error as RawError {
          outcome = error.name
        } catch {
          outcome = "\(error)"
        }

        let after = Footprint.read(of: pid)
        let stall = heartbeat.stop()
        let growth = (Int64(after?.intervalPeak ?? 0) - Int64(before?.current ?? 0)) / 1_000_000

        measured.append(
          "\(label) (\(limit) chars): \(outcome), +\(growth) MB peak, "
            + "\(Int(Date().timeIntervalSince(started) * 1000)) ms, main actor stalled "
            + "\(Int(stall)) ms")

        if label == "past the limit" {
          check(outcome == "too-large", "a result past 8 MiB: \(outcome)")
        }
      }

      var typed = 0

      connection.eventHandler = { _ in typed += 1 }
      try await connection.subscribe(to: ["Console.messageAdded"])
      try await control.subscribe(to: ["Console.messageAdded"])

      _ = try? await page.view.evaluateJavaScript("flood(5000); 0")
      try? await Task.sleep(for: .seconds(3))

      measured.append(
        "a flood of 5,000 logs: \(typed) typed events, \(heard.count) raw events, raw drops \(lost)"
      )
      check(typed >= InspectorLimits.eventBurst && !lost.isEmpty, "the lanes did not stay apart")

      let report = await connection.resetControl(scope: .raw)
      let gone = await call(
        "Runtime.getProperties",
        "{\"objectId\":\"\(objectId.replacingOccurrences(of: "\"", with: "\\\""))\"}")

      check(report?.failures == 0 && gone == nil, "the reset left an object group alive")
      check(session.isActive(.raw), "the reset ended the session")

      let own = server.url("/").absoluteString.dropLast()
      let foreign = other.url("/").absoluteString.dropLast()
      let names1 = await call("IndexedDB.requestDatabaseNames", "{\"securityOrigin\":\"\(own)\"}")
      let names2 = await call(
        "IndexedDB.requestDatabaseNames", "{\"securityOrigin\":\"\(foreign)\"}")

      check(
        (names1?["databaseNames"] as? [String]) == ["db1"] && names2 == nil,
        "storage of another origin")

      let frames = await front(
        "return JSON.stringify(WI.targets.map(function (t) { return t.type; }));")

      measured.append("targets \(frames); the cross-origin frame is not addressed")

      await control.stop()

      recorder.record(
        .rawProtocol, failures.isEmpty ? .pass : .fail,
        failures.isEmpty
          ? "admitted commands, a reset, and a result bound of \(InspectorRawAdmission.maxResultBytes) bytes after WebKit's relay; "
            + measured.joined(separator: "; ")
          : failures.joined(separator: "; "))
    } catch {
      recorder.record(.rawProtocol, .fail, "\(error)")
    }
  }
}
