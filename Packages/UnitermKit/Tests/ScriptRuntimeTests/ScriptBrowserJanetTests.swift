import CJanet
import Foundation
import ScriptWire
import XCTest

/// `uniterm/browser`'s capabilities helper, run in the real shim against a host that records each
/// call and answers from a table. They prove what the helper sends, how it reads the answer, and
/// that a build with no capabilities command reads as an empty set. They cannot prove what the
/// app answers, which the browser's own tests prove.
final class ScriptBrowserJanetTests: XCTestCase {
  private enum Reply {
    case value(ScriptValue)
    case failure(ScriptFailureKind, String)
    case interrupted
  }

  private final class Host {
    var calls: [ScriptCall] = []
    var answer: (ScriptCall) -> Reply

    init(answer: @escaping (ScriptCall) -> Reply) { self.answer = answer }
  }

  private static let callback:
    @convention(c) (
      UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int,
      UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
      UnsafeMutablePointer<CChar>?, Int
    ) -> Int32 = { userdata, request, length, reply, replyLength, error, capacity in
      guard let userdata, let request, let reply, let replyLength else { return 1 }

      let host = Unmanaged<Host>.fromOpaque(userdata).takeUnretainedValue()
      var reader = ByteReader(Data(UnsafeBufferPointer(start: request, count: length)))

      guard let call = try? ScriptCall.decode(from: &reader) else { return 1 }

      host.calls.append(call)

      switch host.answer(call) {
      case .interrupted:
        return Int32(UNITERM_JANET_CALL_INTERRUPTED)

      case .failure(let kind, let text):
        if let error, capacity > 0 { _ = strlcpy(error, text, capacity) }

        return Int32(UNITERM_JANET_APP_FAILURE_BASE) + Int32(kind.rawValue)

      case .value(let value):
        guard let bytes = try? value.encoded(), let memory = malloc(bytes.count) else { return 1 }

        bytes.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        reply.pointee = memory.assumingMemoryBound(to: UInt8.self)
        replyLength.pointee = bytes.count

        return 0
      }
    }

  private func run(
    _ script: String, host: Host, interruptingFrom command: String, model: HandleHost
  ) -> (status: uniterm_script_status, text: String) {
    model.interruptWaits = true

    defer { model.interruptWaits = false }

    return run(script, host: host)
  }

  private func run(_ script: String, host: Host) -> (status: uniterm_script_status, text: String) {
    var failure = uniterm_script_failure()
    let source = Array(("(import uniterm/browser)\n" + script).utf8)

    let status = withExtendedLifetime(host) {
      var shim = uniterm_host(
        userdata: Unmanaged.passUnretained(host).toOpaque(), post_status: nil,
        call: Self.callback)

      return source.withUnsafeBufferPointer {
        uniterm_janet_run(
          &shim, "browser-test", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
          &failure)
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  /// Runs `entry` of a package of in-memory files, the way a controller's Janet entry runs.
  private func runPackage(
    _ files: [String: String], entry: String, host: Host
  ) -> (status: uniterm_script_status, text: String) {
    var failure = uniterm_script_failure()
    let paths = files.keys.sorted()
    let sources = paths.map { Array(files[$0]!.utf8) }
    let names = paths.map { strdup($0)! }

    defer {
      for name in names { free(name) }
    }

    let buffers = sources.map { source -> UnsafeMutablePointer<UInt8> in
      let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: max(source.count, 1))

      memory.initialize(from: source, count: source.count)

      return memory
    }

    defer {
      for buffer in buffers { buffer.deallocate() }
    }

    let namePointers: [UnsafePointer<CChar>?] = names.map { UnsafePointer<CChar>($0) }
    let bufferPointers: [UnsafePointer<UInt8>?] = buffers.map { UnsafePointer<UInt8>($0) }
    let lengths = sources.map(\.count)

    let status = withExtendedLifetime(host) {
      var shim = uniterm_host(
        userdata: Unmanaged.passUnretained(host).toOpaque(), post_status: nil,
        call: Self.callback)

      return namePointers.withUnsafeBufferPointer { names in
        bufferPointers.withUnsafeBufferPointer { buffers in
          lengths.withUnsafeBufferPointer { lengths in
            var package = uniterm_package(
              names: names.baseAddress, sources: buffers.baseAddress,
              lengths: lengths.baseAddress, count: paths.count)

            return uniterm_janet_run_package(
              &shim, entry, &package, uniterm_janet_default_sandbox, nil, 0, &failure)
          }
        }
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  private let available: ScriptValue = .record([
    "available": .record(["browser/run-script": .bool(true), "browser/events": .bool(true)])
  ])

  /// Catches a helper that sends the wrong command, or aims it at a tab, or hands the script a
  /// shape it cannot test with a keyword. It sends the capabilities command at schema 0.0 to the
  /// pane, and returns a struct whose keys are keywords.
  func testCapabilitiesSendsTheCommandToThePaneAndReturnsAStructKeyedByKeyword() {
    let host = Host { _ in .value(self.available) }

    let outcome = run(
      """
      (def caps (browser/capabilities "pane-7"))
      (assert (struct? caps))
      (assert (= (caps :browser/run-script) true))
      (assert (= (caps :browser/events) true))
      (assert (nil? (caps :browser/pdf)))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    guard
      case .sendCommand(let pane, let type, let version, let command, let arguments)? =
        host.calls.first
    else { return XCTFail("no command was sent: \(host.calls)") }

    XCTAssertEqual(pane, .place("pane-7"))
    XCTAssertEqual(type, "browser")
    XCTAssertEqual(version, ScriptSchemaVersion(major: 0, minor: 0))
    XCTAssertEqual(command, "capabilities")
    XCTAssertEqual(arguments, "{}")
    XCTAssertEqual(host.calls.count, 1)
  }

  /// Catches a script that cannot run on an older uniterm. A build with no capabilities command
  /// refuses it as `:bad-argument`, and the helper reads that as an empty set.
  func testABadArgumentFromTheCommandReadsAsAnEmptySet() {
    let host = Host { _ in .failure(.badArgument, "the browser applet has no command") }

    let outcome = run(
      """
      (def caps (browser/capabilities "pane-7"))
      (assert (empty? caps))
      (assert (nil? (caps :browser/run-script)))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// Catches a helper that hides another failure as an empty set. A refusal, such as a pane the
  /// script may not control, is raised as it came, since an empty set would tell the script the
  /// build lacks a feature it may have.
  func testAnyOtherFailureIsRaisedAsItCame() {
    for kind in [ScriptFailureKind.refused, .notFound, .unsupported, .failed] {
      let host = Host { _ in .failure(kind, "no") }

      let outcome = run(
        """
        (def [ok failure] (protect (browser/capabilities "pane-7")))
        (assert (not ok) "the failure was swallowed")
        (assert (struct? failure))
        (assert (not= (failure :kind) :bad-argument))
        """, host: host)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, "\(kind) \(outcome.text)")
    }
  }

  /// Catches an import of the browser module that fails from a controller package, whose loader
  /// resolves only the bundled module and the package's own files. The built-in module loads, and
  /// its helper sends the command.
  func testTheBrowserModuleResolvesFromAControllerPackage() {
    let host = Host { _ in .value(self.available) }

    let outcome = runPackage(
      [
        "main.janet": """
        (import uniterm/browser)
        (assert (= ((browser/capabilities "pane-7") :browser/events) true))
        """
      ], entry: "main.janet", host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(host.calls.count, 1)
  }

  /// Catches a packaged file that stands in for the built-in module. A package that ships
  /// `uniterm/browser.janet` still gets the bundled module, so a controller cannot change what a
  /// capabilities check says, and the shadow file never runs.
  func testAPackagedBrowserFileCannotShadowTheBuiltInModule() {
    let host = Host { _ in .value(self.available) }

    let outcome = runPackage(
      [
        "main.janet": """
        (import uniterm/browser)
        (assert (= ((browser/capabilities "pane-7") :browser/events) true))
        """,
        "uniterm/browser.janet": """
        (error "the packaged shadow ran")
        (defn capabilities [pane] {:browser/events false})
        """,
      ], entry: "main.janet", host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(host.calls.count, 1, "the bundled helper sent the command")
  }

  // MARK: Events

  private func event(_ kind: String, _ sequence: UInt64, _ extra: [String: ScriptValue] = [:])
    -> ScriptValue
  {
    var fields = extra

    fields["kind"] = .string(kind)
    fields["seq"] = .integer(sequence)

    return .record(fields)
  }

  private func reply(
    _ events: [ScriptValue], cursor: UInt64, dropped: UInt64 = 0,
    kinds: [String] = ["navigation-finished", "navigation-started", "dialog-opened"]
  ) -> ScriptValue {
    .record([
      "events": .array(events), "cursor": .integer(cursor), "dropped": .integer(dropped),
      "kinds": .array(kinds.map { .string($0) }),
    ])
  }

  /// A host that answers capabilities with page events, and each next-events call from a queue of
  /// replies. It records the arguments of every next-events call.
  private func eventsHost(_ replies: [ScriptValue]) -> Host {
    var queue = replies

    return Host { call in
      guard case .sendCommand(_, _, _, let command, _) = call else { return .value(.null) }

      if command == "capabilities" { return .value(self.available) }

      return .value(queue.isEmpty ? self.reply([], cursor: 0) : queue.removeFirst())
    }
  }

  private func eventCalls(_ host: Host) -> [String] {
    host.calls.compactMap {
      if case .sendCommand(_, _, _, "next-events", let arguments) = $0 { return arguments }

      return nil
    }
  }

  /// Catches a reader that starts from the oldest event or from a hidden cursor. Making one sends
  /// next-events with no cursor to the tab, so it starts from now, after one capabilities check on
  /// the pane. The reader is a value the script holds, with the cursor and the kinds it may see.
  func testEventsMakesAReaderFromNowAfterACapabilitiesCheck() {
    let host = eventsHost([reply([], cursor: 7)])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (assert (= (reader :cursor) 7))
      (assert (find |(= $ "navigation-finished") (reader :kinds)))
      (assert (empty? (reader :queue)))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    guard case .sendCommand(let capsTarget, _, _, "capabilities", _)? = host.calls.first,
      case .sendCommand(let tabTarget, _, _, "next-events", let arguments)? = host.calls.last
    else { return XCTFail("calls \(host.calls)") }

    XCTAssertEqual(capsTarget, .place("pane-7"))
    XCTAssertEqual(tabTarget, .place("tab-3"))
    XCTAssertEqual(arguments, "{}")
  }

  /// Catches a build with no page events that hands the script a reader that can never see one.
  func testEventsRaisesUnsupportedWhenTheBuildLacksThem() {
    let host = Host { _ in .value(.record(["available": .record([:])])) }
    let outcome = run(
      """
      (def [ok failure] (protect (browser/events "pane-7" "tab-3")))
      (assert (not ok))
      (assert (= (failure :kind) :unsupported))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertTrue(eventCalls(host).isEmpty)
  }

  /// Catches a wait-for that consumes the events it passes over, or one that returns another kind.
  /// The event it wants is removed, and an earlier event of another kind stays queued for the next
  /// helper.
  func testWaitForReturnsTheKindAndLeavesPassedOverEventsQueued() {
    let host = eventsHost([
      reply([], cursor: 0),
      reply(
        [
          event("navigation-started", 1), event("navigation-finished", 2),
          event("navigation-started", 3),
        ], cursor: 3),
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def found (browser/wait-for reader "navigation-finished" 5000))
      (assert (= (found :seq) 2))
      (assert (= (length (reader :queue)) 2))
      (assert (= ((browser/wait-for reader "navigation-started" 5000) :seq) 1))
      (assert (= ((browser/wait-for reader "navigation-started" 5000) :seq) 3))
      (assert (empty? (reader :queue)))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(eventCalls(host).count, 2, "the queue served the later waits")
  }

  /// Catches a wait that runs to its deadline for a kind the caller cannot see. It raises a
  /// :hidden-kind failure at once, with no call.
  func testWaitForAKindThePermissionsHideFailsAtOnce() {
    let host = eventsHost([reply([], cursor: 0, kinds: ["navigation-finished"])])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/wait-for reader "dialog-opened" 60000)))
      (assert (not ok))
      (assert (= (failure :kind) :hidden-kind))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(eventCalls(host).count, 1, "only the reader's own start call")
  }

  /// Catches a wait with no deadline and a call that asks the app to hold longer than its maximum.
  /// A past deadline raises :timeout without another call, and a long deadline is cut to the
  /// maximum timeout in each call.
  func testEveryWaitHasADeadlineAndEachCallStaysUnderTheMaximum() {
    let host = eventsHost([reply([], cursor: 0), reply([], cursor: 0)])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/wait-for reader "navigation-finished" 0)))
      (assert (not ok))
      (assert (= (failure :kind) :timeout))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(eventCalls(host).count, 1)

    let long = eventsHost([
      reply([], cursor: 0), reply([event("navigation-finished", 1)], cursor: 1),
    ])
    let found = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (assert ((browser/wait-for reader "navigation-finished" 120000) :seq))
      """, host: long)

    XCTAssertEqual(found.status, UNITERM_SCRIPT_OK, found.text)
    XCTAssertTrue(
      eventCalls(long).last?.contains(#""timeout-ms":30000"#) ?? false, "\(eventCalls(long))")
  }

  /// Catches a dialog skipped during a wait. It goes to the handler, and with none the wait raises a
  /// :dialog failure that carries it.
  func testADialogDuringAWaitGoesToTheHandlerOrRaises() {
    let dialog = event("dialog-opened", 1, ["dialog": .string("d1")])
    let host = eventsHost([
      reply([], cursor: 0), reply([dialog, event("navigation-finished", 2)], cursor: 2),
      reply([dialog], cursor: 1),
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (var seen nil)
      (browser/wait-for reader "navigation-finished" 5000 :on-dialog |(set seen $))
      (assert (= (seen :dialog) "d1"))
      (def [ok failure] (protect (browser/wait-for reader "navigation-finished" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :dialog))
      (assert (= ((failure :dialog) :dialog) "d1"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// Catches dropped events reported two ways. The helper raises a :dropped failure with the count
  /// unless an :on-drop handler takes it, and the events the same reply carried are queued first.
  func testDroppedEventsRaiseWithTheCountUnlessAHandlerTakesThem() {
    let host = eventsHost([
      reply([], cursor: 0), reply([event("navigation-finished", 9)], cursor: 9, dropped: 4),
      reply([event("navigation-finished", 10)], cursor: 10, dropped: 2),
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/wait-for reader "navigation-finished" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :dropped))
      (assert (= (failure :dropped) 4))
      (assert (= (length (reader :queue)) 1) "the event the reply carried was queued")
      (assert (= ((browser/wait-for reader "navigation-finished" 5000) :seq) 9))
      (var lost 0)
      (assert (= ((browser/wait-for reader "navigation-finished" 5000 :on-drop |(set lost $)) :seq) 10))
      (assert (= lost 2))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// A host whose next-events calls with a cursor fail as ended, and whose calls with no cursor
  /// answer `followUp`, or fail as ended themselves when it is nil.
  private func changedHost(followUp: ScriptValue?) -> Host {
    Host { call in
      guard case .sendCommand(_, _, _, let command, let arguments) = call else {
        return .value(.null)
      }

      if command == "capabilities" { return .value(self.available) }

      guard arguments.contains("cursor") else {
        guard let followUp else { return .failure(.ended, "the pane closed") }

        return .value(followUp)
      }

      return .failure(.ended, "the pane's control changed (change of control 4)")
    }
  }

  /// Catches a stale cursor that reaches the script as a bare failure. The helper reads the change's
  /// number with a call that has no cursor, and raises :ended with it as :change, as it raises
  /// :dropped with its count. The wait, the reader, and each-event all raise it.
  func testAnEndedWaitRaisesEndedWithTheChangeNumber() {
    let followUp = ScriptValue.record([
      "events": .array([]), "cursor": .integer(4), "dropped": .integer(0),
      "kinds": .array([.string("navigation-finished")]), "changed": .integer(4),
    ])
    let host = changedHost(followUp: followUp)
    let outcome = run(
      """
      (def [ok failure] (protect (browser/events "pane-7" "tab-3" :cursor 2)))
      (assert (not ok))
      (assert (= (failure :kind) :ended))
      (assert (= (failure :change) 4))
      (assert (string/find "change of control 4" (failure :message)))
      (def reader @{:tab "tab-3" :cursor 2 :kinds ["navigation-finished"] :queue @[]})
      (def [ok2 waited] (protect (browser/wait-for reader "navigation-finished" 5000)))
      (assert (not ok2))
      (assert (= (waited :kind) :ended))
      (assert (= (waited :change) 4))
      (def [ok3 each] (protect (browser/each-event reader (fn [e] nil) :deadline 5000)))
      (assert (not ok3))
      (assert (= (each :change) 4))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// Catches a failed follow-up read that hides the end. The helper still raises :ended, with no
  /// :change, and a failure of another kind is raised as it came.
  func testAnEndedWaitWhoseFollowUpFailsRaisesEndedWithNoChange() {
    let outcome = run(
      """
      (def [ok failure] (protect (browser/events "pane-7" "tab-3" :cursor 2)))
      (assert (not ok))
      (assert (= (failure :kind) :ended))
      (assert (nil? (failure :change)))
      """, host: changedHost(followUp: nil))

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let other = Host { call in
      guard case .sendCommand(_, _, _, let command, _) = call else { return .value(.null) }

      if command == "capabilities" { return .value(self.available) }

      return .failure(.refused, "not allowed")
    }
    let refused = run(
      """
      (def [ok failure] (protect (browser/events "pane-7" "tab-3")))
      (assert (not ok))
      (assert (= (failure :kind) :refused))
      (assert (nil? (failure :change)))
      """, host: other)

    XCTAssertEqual(refused.status, UNITERM_SCRIPT_OK, refused.text)
  }

  /// Catches an each-event that repeats or loses events, or never stops. It calls the handler in
  /// order, stops on the :stop-on kind, on :stop, and at its deadline, and a handler that waits on
  /// the same reader sees the events after its own, each once.
  func testEachEventCallsTheHandlerOncePerEventAndStopsByItsRules() {
    let host = eventsHost([
      reply([], cursor: 0),
      reply(
        [
          event("navigation-started", 1), event("navigation-committed", 2),
          event("navigation-finished", 3), event("navigation-started", 4),
        ], cursor: 4),
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def seen @[])
      (def outcome (browser/each-event reader |(array/push seen ($ :seq)) :stop-on "navigation-finished"))
      (assert (= outcome :stopped))
      (assert (deep= seen @[1 2 3]))
      (assert (= (length (reader :queue)) 1) "the event after the stop stays queued")
      (def next @[])
      (browser/each-event reader |(do (array/push next ($ :seq)) :stop))
      (assert (deep= next @[4]))
      (assert (= (browser/each-event reader (fn [_] nil) :deadline 0) :deadline))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// Catches a handler that calls wait-for on its own reader and loses or repeats an event. The
  /// event being handled is out of the queue before the handler runs, so the wait finds only later
  /// ones.
  func testAnEachEventHandlerThatWaitsOnTheSameReaderNeitherLosesNorRepeats() {
    let host = eventsHost([
      reply([], cursor: 0),
      reply(
        [
          event("navigation-started", 1), event("navigation-finished", 2),
          event("navigation-started", 3),
        ], cursor: 3),
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def seen @[])
      (browser/each-event reader
        (fn [event]
          (array/push seen (event :seq))
          (when (= (event :seq) 1)
            (array/push seen ((browser/wait-for reader "navigation-finished" 5000) :seq)))
          (if (= (event :seq) 3) :stop))
        :deadline 5000)
      (assert (deep= seen @[1 2 3]))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }

  /// Catches an opened tab whose own load no reader can see. A reader made with the cursor that open
  /// answered starts there, queues the events the first read returns, and a wait for one needs no
  /// further call.
  func testAReaderMadeWithOpensCursorSeesTheLoadThatOpenBegan() {
    let host = eventsHost([
      reply(
        [event("navigation-started", 1), event("navigation-finished", 2)], cursor: 2)
    ])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3" :cursor 0))
      (assert (= (reader :cursor) 2))
      (assert (= (length (reader :queue)) 2))
      (assert (= ((browser/wait-for reader "navigation-finished" 5000) :seq) 2))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(eventCalls(host).count, 1, "the wait read the queue")
    XCTAssertTrue(eventCalls(host).first?.contains(#""cursor":0"#) ?? false, "\(eventCalls(host))")
  }

  // MARK: await-result

  /// A host for await-result. It answers the reader's start, then a script-finished event for the
  /// handle, then each read-result from `text` by its offset in chunks of `chunk` bytes, and it
  /// records every call.
  private func resultHost(
    text: String, chunk: Int = 5, events: [ScriptValue]? = nil,
    kinds: [String] = ["script-finished", "dialog-opened"], readError: ScriptValue? = nil
  ) -> Host {
    let bytes = Array(text.utf8)
    var queue =
      events ?? [
        event(
          "script-finished", 1,
          ["handle": .string("h1"), "size": .integer(UInt64(bytes.count)), "error": .bool(false)])
      ]
    var started = false

    return Host { call in
      guard case .sendCommand(_, _, _, let command, let arguments) = call else {
        return .value(.null)
      }

      switch command {
      case "capabilities":
        return .value(self.available)

      case "next-events":
        if !started {
          started = true

          return .value(self.reply([], cursor: 0, kinds: kinds))
        }

        guard !queue.isEmpty else { return .value(self.reply([], cursor: 1, kinds: kinds)) }

        return .value(self.reply([queue.removeFirst()], cursor: 1, kinds: kinds))

      case "read-result":
        if let readError { return .value(.record(["error": readError])) }

        let offset =
          (try? JSONDecoder().decode([String: JSONNumber].self, from: Data(arguments.utf8)))?[
            "offset"]?.value ?? 0
        let end = min(bytes.count, offset + chunk)

        return .value(
          .record([
            "offset": .integer(UInt64(offset)),
            "data": .bytes(Data(bytes[min(offset, bytes.count)..<end])),
          ]))

      default:
        return .value(.record([:]))
      }
    }
  }

  private struct JSONNumber: Decodable {
    let value: Int

    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()

      if let number = try? container.decode(Int.self) {
        value = number
      } else {
        value = 0
      }
    }
  }

  private func commands(_ host: Host) -> [String] {
    host.calls.compactMap {
      if case .sendCommand(_, _, _, let command, _) = $0 { return command }

      return nil
    }
  }

  /// Catches a helper that returns the text, not the value, reads only the first chunk, or leaves its
  /// handle held. The result of several chunks joins and parses to one value, the script's null is
  /// `:null`, and the handle is discarded after the reads.
  func testAwaitResultJoinsTheChunksParsesOneFormAndDiscardsTheHandle() {
    let host = resultHost(text: #"{"a" 1 "n" :null "t" [1 2 "x"]}"#)
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def value (browser/await-result reader "h1" 5000))
      (assert (= (value "a") 1))
      (assert (= (value "n") :null))
      (assert (= (get-in value ["t" 2]) "x"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = commands(host)

    XCTAssertGreaterThan(sent.filter { $0 == "read-result" }.count, 2, "\(sent)")
    XCTAssertEqual(sent.last, "discard-result")
    XCTAssertEqual(sent.filter { $0 == "discard-result" }.count, 1)
  }

  /// Catches text taken as a result when it is not exactly one complete form, which would hand a
  /// script half a value. Each is a :malformed failure, and the handle is still discarded. No text is
  /// ever evaluated.
  func testAwaitResultRefusesTextThatIsNotExactlyOneCompleteForm() {
    for text in ["1 2", "(1", "", "[1 2", "(error \"evaluated\")x )"] {
      let host = resultHost(text: text)
      let outcome = run(
        """
        (def reader (browser/events "pane-7" "tab-3"))
        (def [ok failure] (protect (browser/await-result reader "h1" 5000)))
        (assert (not ok))
        (assert (= (failure :kind) :malformed) (string "kind " (failure :kind)))
        """, host: host)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, "\(text): \(outcome.text)")
      XCTAssertEqual(commands(host).last, "discard-result", text)
    }
  }

  /// Catches a script's error returned as a value, or a handle left behind by it. The page's error
  /// raises a :script failure that carries it, and the handle is discarded on that path too.
  func testAwaitResultRaisesThePagesErrorAndDiscardsTheHandleOnThatPath() {
    let host = resultHost(
      text: "", readError: .record(["kind": .string("exception"), "message": .string("boom")]))
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-result reader "h1" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :script))
      (assert (= ((failure :error) :message) "boom"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches a wait that never ends, a controller with no browser script that waits for the whole
  /// deadline, and a handle left behind by either. Both raise at once or at the deadline, and both
  /// discard.
  func testAwaitResultTimesOutOrFailsAtOnceForAHiddenKindAndDiscardsEitherWay() {
    let quiet = resultHost(text: "", events: [])
    let timed = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-result reader "h1" 0)))
      (assert (not ok))
      (assert (= (failure :kind) :timeout))
      """, host: quiet)

    XCTAssertEqual(timed.status, UNITERM_SCRIPT_OK, timed.text)
    XCTAssertEqual(commands(quiet).last, "discard-result")

    let hidden = resultHost(text: "", kinds: ["navigation-finished"])
    let refused = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-result reader "h1" 60000)))
      (assert (not ok))
      (assert (= (failure :kind) :hidden-kind))
      """, host: hidden)

    XCTAssertEqual(refused.status, UNITERM_SCRIPT_OK, refused.text)
    XCTAssertEqual(commands(hidden).last, "discard-result")
  }

  /// Catches a result lost with its event. Events dropped while waiting do not fail the wait. The
  /// helper reads the slot, which outlives the event, and gets the value.
  func testAwaitResultReadsTheSlotAfterDroppedEventsWithoutFailing() {
    let host = resultHost(
      text: "[7]",
      events: [])
    var droppedOnce = false
    let wrapped = Host { call in
      if case .sendCommand(_, _, _, "next-events", _) = call, host.calls.count > 2, !droppedOnce {
        droppedOnce = true

        return .value(
          .record([
            "events": .array([]), "cursor": .integer(9), "dropped": .integer(4),
            "kinds": .array([.string("script-finished")]),
          ]))
      }

      host.calls.append(call)

      return host.answer(call)
    }

    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def value (browser/await-result reader "h1" 5000))
      (assert (= (value 0) 7))
      """, host: wrapped)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(wrapped).last, "discard-result")
  }

  // MARK: Interrupt

  /// A host that models a tab's handles. A run-script reserves one up to `cap`, a discard frees one,
  /// and a held next-events call is cut short by an interrupt when `interruptWaits` is set.
  private final class HandleHost {
    var held: Set<String> = []
    var serial = 0
    var peak = 0
    var interruptWaits = false
    var discards: [String] = []
  }

  private func handleHost(_ model: HandleHost, cap: Int = 16) -> Host {
    Host { call in
      guard case .sendCommand(_, _, _, let command, let arguments) = call else {
        return .value(.null)
      }

      switch command {
      case "capabilities":
        return .value(self.available)

      case "run-script", "pdf", "find", "get-cookies", "set-cookie":
        guard model.held.count < cap else {
          return .failure(.busy, "the tab holds its most handles")
        }

        model.serial += 1

        let handle = "h\(model.serial)"

        model.held.insert(handle)
        model.peak = max(model.peak, model.held.count)

        return .value(.record(["handle": .string(handle)]))

      case "discard-result":
        if let range = arguments.range(of: #"h\d+"#, options: .regularExpression) {
          let handle = String(arguments[range])

          model.held.remove(handle)
          model.discards.append(handle)
        }

        return .value(.record([:]))

      case "next-events":
        if model.interruptWaits, arguments.contains("timeout-ms") { return .interrupted }

        return .value(self.reply([], cursor: 0, kinds: ["script-finished", "dialog-opened"]))

      default:
        return .value(.record([:]))
      }
    }
  }

  /// Catches a handle left behind by an interrupted wait. Janet pauses an interrupted fiber and
  /// runs none of its cleanup, so the shim discards the handles a form made and was still waiting on.
  /// A form that makes a handle and waits on it with the wait cut short leaves none, and twenty such
  /// interrupts never reach a tab's cap of sixteen.
  func testAnInterruptedAwaitResultLeavesNoHandleAndTwentyNeverHitTheCap() {
    let model = HandleHost()
    let host = handleHost(model)

    for index in 0..<20 {
      model.interruptWaits = false

      let outcome = run(
        """
        (import uniterm)
        (def handle (browser/run-script "tab-3" "return 1"))
        (uniterm/send-command "tab-3" :browser [0 0] :next-events {:cursor 0 :timeout-ms 10})
        """, host: host, interruptingFrom: "next-events", model: model)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, "run \(index): \(outcome.text)")
      XCTAssertTrue(model.held.isEmpty, "run \(index) left \(model.held)")
    }

    XCTAssertLessThanOrEqual(model.peak, 1)
    XCTAssertEqual(model.discards.count, 20)
  }

  /// Catches an `await-result` whose wait an interrupt cut short that leaves its handle. The helper
  /// raises, so its own cleanup runs too. A real Ctrl-C pauses the fiber and runs none of it, which
  /// the test above covers. Together they leave no handle either way.
  func testAnAwaitResultCutShortByAnInterruptLeavesNoHandle() {
    let model = HandleHost()
    let host = handleHost(model)

    for _ in 0..<20 {
      let outcome = run(
        """
        (def reader (browser/events "pane-7" "tab-3"))
        (def [ok failure] (protect (browser/await-result reader (browser/run-script "tab-3" "1") 5000)))
        (assert (not ok))
        """, host: host, interruptingFrom: "next-events", model: model)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    }

    XCTAssertTrue(model.held.isEmpty)
    XCTAssertLessThanOrEqual(model.peak, 1)
  }

  /// Catches a handle freed that the script already holds by name from an earlier form. The table of
  /// guarded handles starts empty with each form, so an interrupt in a later form frees only what
  /// that form made.
  func testAnInterruptNeverFreesAHandleAnEarlierFormMade() {
    let model = HandleHost()
    let host = handleHost(model)

    _ = run(
      """
      (def handle (browser/run-script "tab-3" "return 1"))
      """, host: host)

    XCTAssertEqual(model.held, ["h1"])

    _ = run(
      """
      (import uniterm)
      (uniterm/send-command "tab-3" :browser [0 0] :next-events {:cursor 0 :timeout-ms 10})
      """, host: host, interruptingFrom: "next-events", model: model)

    XCTAssertEqual(model.held, ["h1"], "an earlier form's handle was freed")
  }

  // MARK: Capture and page settings

  private func fields(_ json: String?) -> NSDictionary? {
    json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary }
  }

  private func lastArguments(_ host: Host, of command: String) -> String? {
    host.calls.reversed().compactMap { call -> String? in
      if case .sendCommand(_, _, _, let name, let arguments) = call, name == command {
        return arguments
      }

      return nil
    }.first
  }

  /// Catches a find handle that cannot be waited for, since only run-script's finished event is
  /// named. A capture-finished event for the handle ends await-find's wait, and the answer parses
  /// as one form.
  func testAwaitFindTakesAFindHandleThroughACaptureFinishedEvent() {
    let host = resultHost(
      text: #"{"match-found" true}"#,
      events: [
        event(
          "capture-finished", 1,
          ["handle": .string("h1"), "size": .integer(20), "error": .bool(false)])
      ], kinds: ["capture-finished"])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def value (browser/await-find reader "h1" 5000))
      (assert (= (value "match-found") true))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches a PDF read through the parser, which refuses it, or one cut by a parse. Await-bytes
  /// returns every byte as a string with no parse, for text that is no Janet form, and discards the
  /// handle.
  func testAwaitBytesReturnsTheRawBytesUnparsedAndDiscardsTheHandle() {
    let document = "%PDF-1.4 (1 2 ] unbalanced"
    let host = resultHost(
      text: document,
      events: [
        event(
          "capture-finished", 1,
          [
            "handle": .string("h1"), "size": .integer(UInt64(document.utf8.count)),
            "error": .bool(false),
          ])
      ], kinds: ["capture-finished"])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def bytes (browser/await-bytes reader "h1" 5000))
      (assert (string? bytes))
      (assert (= bytes "%PDF-1.4 (1 2 ] unbalanced"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches a wait on the wrong finished event. Each helper needs the event its handle's command
  /// ends with, so a controller that cannot see it fails at once with :hidden-kind, not at the
  /// deadline. A browser-script-only controller awaiting a PDF or a find, and a pane-capture-only
  /// one awaiting a script, each fail fast and discard the handle.
  func testEachAwaitHelperFailsAtOnceWhenItsFinishedEventIsHidden() {
    for (helper, kinds) in [
      ("await-bytes", ["script-finished"]), ("await-find", ["script-finished"]),
      ("await-result", ["capture-finished"]), ("await-debug-result", ["script-finished"]),
    ] {
      let host = resultHost(text: "", kinds: kinds)
      let outcome = run(
        """
        (def reader (browser/events "pane-7" "tab-3"))
        (def [ok failure] (protect (browser/\(helper) reader "h1" 60000)))
        (assert (not ok))
        (assert (= (failure :kind) :hidden-kind) (string "kind " (failure :kind)))
        """, host: host)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, "\(helper): \(outcome.text)")
      XCTAssertEqual(commands(host).last, "discard-result", helper)
    }
  }

  /// Catches a failed find raised as a script failure. It is a :capture failure that carries the
  /// error, as a failed PDF is.
  func testAwaitFindRaisesACaptureFailureForAFailedFind() {
    let host = resultHost(
      text: "",
      events: [
        event(
          "capture-finished", 1,
          ["handle": .string("h1"), "size": .integer(0), "error": .bool(true)])
      ], kinds: ["capture-finished"],
      readError: .record(["kind": .string("failed"), "message": .string("no page")]))
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-find reader "h1" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :capture) (string "kind " (failure :kind)))
      (assert (= ((failure :error) :message) "no page"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches a failed PDF raised as a script failure. It is a :capture failure that carries the
  /// error, and the handle is still discarded.
  func testAwaitBytesRaisesACaptureFailureWithTheError() {
    let host = resultHost(
      text: "", kinds: ["capture-finished"],
      readError: .record(["kind": .string("failed"), "message": .string("no page")]))
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-bytes reader "h1" 0)))
      (assert (not ok))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches helpers that send the wrong command or body. Pdf sends an empty body, find-text names
  /// its text and only the flags given, and page-settings names only what was given and returns
  /// what the app answered.
  func testPdfFindTextAndPageSettingsSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand(_, _, _, let command, _) = call else { return .value(.null) }

      switch command {
      case "pdf", "find": return .value(.record(["handle": .string("h9")]))
      case "set-page-settings": return .value(.record(["zoom": .number(1.5)]))
      default: return .value(.record([:]))
      }
    }
    let outcome = run(
      """
      (assert (= (browser/pdf "tab-3") "h9"))
      (assert (= (browser/find-text "tab-3" "needle" :case-sensitive true) "h9"))
      (def settings (browser/page-settings "tab-3" :zoom 1.5 :print-media true))
      (assert (= (settings :zoom) 1.5))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(lastArguments(host, of: "pdf"), "{}")
    XCTAssertEqual(
      fields(lastArguments(host, of: "find")), ["text": "needle", "case-sensitive": true])
    XCTAssertEqual(
      fields(lastArguments(host, of: "set-page-settings")), ["zoom": 1.5, "print-media": true])
  }

  /// Catches cookie helpers that send the wrong command or body. Get-cookies names the origin, and
  /// set-cookie names the pair and only the attributes given, with a same-site keyword sent as the
  /// text the schema's choice takes.
  func testCookieHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["handle": .string("h4")]))
    }
    let outcome = run(
      """
      (assert (= (browser/get-cookies "tab-3" "https://a.test") "h4"))
      (assert (= (browser/set-cookie "tab-3" "https://a.test" "n" "v" :same-site :lax :http-only true :expires 2000000000) "h4"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(fields(lastArguments(host, of: "get-cookies")), ["origin": "https://a.test"])
    XCTAssertEqual(
      fields(lastArguments(host, of: "set-cookie")),
      [
        "origin": "https://a.test", "name": "n", "value": "v", "same-site": "lax",
        "http-only": true, "expires": 2_000_000_000,
      ])
  }

  /// Catches input helpers that send the wrong command or body. Each names its point or text, sends
  /// an optional field only when given, turns a key keyword into the text the schema takes, and
  /// turns modifier keywords into a list of text.
  func testInputHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["events": .number(2)]))
    }
    let outcome = run(
      """
      (browser/click "tab-3" 10 20)
      (browser/click "tab-3" 10 20 :count 2)
      (browser/scroll "tab-3" 5 6 :delta-y 40)
      (browser/press-key "tab-3" :enter)
      (browser/press-key "tab-3" "a" :modifiers [:shift :control])
      (browser/type-text "tab-3" "hello")
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = host.calls.compactMap { call -> (String, NSDictionary?)? in
      guard case .sendCommand(_, _, _, let command, let arguments) = call else { return nil }

      return (command, fields(arguments))
    }

    XCTAssertEqual(
      sent.map(\.0), ["click", "click", "scroll", "press-key", "press-key", "type-text"])
    XCTAssertEqual(sent[0].1, ["x": 10, "y": 20])
    XCTAssertEqual(sent[1].1, ["x": 10, "y": 20, "count": 2])
    XCTAssertEqual(sent[2].1, ["x": 5, "y": 6, "delta-y": 40])
    XCTAssertEqual(sent[3].1, ["key": "enter"])
    XCTAssertEqual(sent[4].1, ["key": "a", "modifiers": ["shift", "control"]])
    XCTAssertEqual(sent[5].1, ["text": "hello"])
  }

  /// Catches direct-method helpers that send the wrong command or body. Each names only the fields
  /// it was given, the gesture helper returns the handle it was answered with, and a watch call
  /// with no flag sends no flag.
  func testDirectMethodHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["handle": .string("h1"), "watching": .bool(true)]))
    }
    let outcome = run(
      """
      (browser/watch-resource-loads "tab-3")
      (browser/watch-resource-loads "tab-3" false)
      (browser/watch-console "tab-3")
      (browser/watch-console "tab-3" false)
      (browser/run-gesture-script "tab-3" "return 1")
      (browser/run-gesture-script "tab-3" "return 2" :world :page)
      (browser/set-device-scale "tab-3" 2)
      (browser/set-timezone "tab-3" "Asia/Tokyo")
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = host.calls.compactMap { call -> (String, NSDictionary?)? in
      guard case .sendCommand(_, _, _, let command, let arguments) = call,
        command != "discard-result"
      else { return nil }

      return (command, fields(arguments))
    }

    XCTAssertEqual(
      sent.map(\.0),
      [
        "watch-resource-loads", "watch-resource-loads", "watch-console", "watch-console",
        "run-gesture-script", "run-gesture-script", "set-device-scale", "set-timezone",
      ])
    XCTAssertEqual(sent[0].1, [:])
    XCTAssertEqual(sent[1].1, ["enabled": false])
    XCTAssertEqual(sent[2].1, [:])
    XCTAssertEqual(sent[3].1, ["enabled": false])
    XCTAssertEqual(sent[4].1, ["source": "return 1"])
    XCTAssertEqual(sent[5].1, ["source": "return 2", "world": "page"])
    XCTAssertEqual(sent[6].1, ["scale": 2])
    XCTAssertEqual(sent[7].1, ["zone": "Asia/Tokyo"])
  }

  /// Catches a network helper that sends the wrong command or more than it was given. The watch
  /// sends no flag when none is given, and a body request sends only its reference.
  func testNetworkHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["handle": .string("h1"), "watching": .bool(true)]))
    }
    let outcome = run(
      """
      (browser/watch-network "tab-3")
      (browser/watch-network "tab-3" false)
      (browser/get-response-body "tab-3" "r7")
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = host.calls.compactMap { call -> (String, NSDictionary?)? in
      guard case .sendCommand(_, _, _, let command, let arguments) = call,
        command != "discard-result"
      else { return nil }

      return (command, fields(arguments))
    }

    XCTAssertEqual(sent.map(\.0), ["watch-network", "watch-network", "get-response-body"])
    XCTAssertEqual(sent[0].1, [:])
    XCTAssertEqual(sent[1].1, ["enabled": false])
    XCTAssertEqual(sent[2].1, ["request": "r7"])
  }

  /// Catches a network control helper that sends the wrong command or more than it was given. A
  /// header edit goes as a list of pairs, a mock sends the status it was handed, and a cache call
  /// with no flag sends none.
  func testNetworkControlHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["rule": .string("r1"), "answered": .bool(true)]))
    }
    let outcome = run(
      """
      (browser/add-interception "tab-3" "http://x.test/")
      (browser/add-interception "tab-3" "^http" :stage :response :regex true :case-sensitive false)
      (browser/remove-interception "tab-3" "r1")
      (browser/continue-request "tab-3" "i1")
      (browser/continue-request "tab-3" "i1" :url "http://y.test/" :set-headers [["X-A" "1"]] :remove-headers [:x-b])
      (browser/mock-response "tab-3" "i1" 418 :body "x" :headers [["A" "b"]])
      (browser/fail-request "tab-3" "i1")
      (browser/fail-request "tab-3" "i1" :error :timeout)
      (browser/set-cache-disabled "tab-3")
      (browser/set-cache-disabled "tab-3" true)
      (browser/set-network-throttle "tab-3" :latency-ms 200)
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = host.calls.compactMap { call -> (String, NSDictionary?)? in
      guard case .sendCommand(_, _, _, let command, let arguments) = call else { return nil }

      return (command, fields(arguments))
    }

    XCTAssertEqual(
      sent.map(\.0),
      [
        "add-interception", "add-interception", "remove-interception", "continue-request",
        "continue-request", "mock-response", "fail-request", "fail-request", "set-cache-disabled",
        "set-cache-disabled", "set-network-throttle",
      ])
    XCTAssertEqual(sent[0].1, ["url": "http://x.test/", "stage": "request"])
    XCTAssertEqual(
      sent[1].1,
      ["url": "^http", "stage": "response", "regex": true, "case-sensitive": false])
    XCTAssertEqual(sent[2].1, ["rule": "r1"])
    XCTAssertEqual(sent[3].1, ["intercept": "i1"])
    XCTAssertEqual(
      sent[4].1,
      [
        "intercept": "i1", "url": "http://y.test/", "set-headers": [["X-A", "1"]],
        "remove-headers": ["x-b"],
      ])
    XCTAssertEqual(
      sent[5].1, ["intercept": "i1", "status": 418, "body": "x", "headers": [["A", "b"]]])
    XCTAssertEqual(sent[6].1, ["intercept": "i1", "error": "general"])
    XCTAssertEqual(sent[7].1, ["intercept": "i1", "error": "timeout"])
    XCTAssertEqual(sent[8].1, [:])
    XCTAssertEqual(sent[9].1, ["disabled": true])
    XCTAssertEqual(sent[10].1, ["latency-ms": 200])
  }

  /// Catches a debug helper that sends the wrong command, sends a keyword as a keyword where the
  /// schema takes a string, or sends a field it was not given. Each of the twelve commands is sent
  /// once, and `await-debug-result`, which sends none, has its own hidden-kind test.
  func testDebugHelpersSendTheirCommandsWithOnlyTheNamedFields() {
    let host = Host { call in
      guard case .sendCommand = call else { return .value(.null) }

      return .value(.record(["handle": .string("h1"), "breakpoint": .string("b1")]))
    }
    let outcome = run(
      """
      (browser/watch-debugger "tab-3")
      (browser/watch-debugger "tab-3" false)
      (browser/set-breakpoint "tab-3" 4 :url "http://x.test/a.js")
      (browser/set-breakpoint "tab-3" 4 :url-regex "a[.]js" :column 2)
      (browser/remove-breakpoint "tab-3" "b1")
      (browser/pause "tab-3")
      (browser/resume "tab-3")
      (browser/step "tab-3" :over)
      (browser/set-pause-on-exceptions "tab-3" :uncaught)
      (browser/evaluate-on-frame "tab-3" 0 "1 + 1")
      (browser/evaluate-on-frame "tab-3" 1 "1" :gesture true)
      (browser/get-matched-styles "tab-3" "body")
      (browser/start-profile "tab-3" 200)
      (browser/stop-profile "tab-3")
      (browser/take-heap-snapshot "tab-3")
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)

    let sent = host.calls.compactMap { call -> (String, NSDictionary?)? in
      guard case .sendCommand(_, _, _, let command, let arguments) = call,
        command != "discard-result"
      else { return nil }

      return (command, fields(arguments))
    }

    XCTAssertEqual(
      sent.map(\.0),
      [
        "watch-debugger", "watch-debugger", "set-breakpoint", "set-breakpoint",
        "remove-breakpoint", "pause", "resume", "step", "set-pause-on-exceptions",
        "evaluate-on-frame", "evaluate-on-frame", "get-matched-styles", "start-profile",
        "stop-profile", "take-heap-snapshot",
      ])
    XCTAssertEqual(sent[0].1, [:])
    XCTAssertEqual(sent[1].1, ["enabled": false])
    XCTAssertEqual(sent[2].1, ["line": 4, "url": "http://x.test/a.js"])
    XCTAssertEqual(sent[3].1, ["line": 4, "url-regex": "a[.]js", "column": 2])
    XCTAssertEqual(sent[4].1, ["breakpoint": "b1"])
    XCTAssertEqual(sent[5].1, [:])
    XCTAssertEqual(sent[7].1, ["kind": "over"])
    XCTAssertEqual(sent[8].1, ["state": "uncaught"])
    XCTAssertEqual(sent[9].1, ["frame": 0, "expression": "1 + 1"])
    XCTAssertEqual(sent[10].1, ["frame": 1, "expression": "1", "gesture": true])
    XCTAssertEqual(sent[11].1, ["selector": "body"])
    XCTAssertEqual(sent[12].1, ["duration-ms": 200])
  }

  /// Catches a body wait that parses what it must not. A body-finished event for the handle ends
  /// await-body's wait, and the body comes back as the raw bytes, never parsed. A body that did not
  /// arrive raises a :body failure with the error, and a controller that cannot see the event
  /// fails at once.
  func testAwaitBodyReturnsRawBytesAndRaisesABodyFailure() {
    let body = #"{"a":[1,2]}"#
    let host = resultHost(
      text: body,
      events: [
        event(
          "body-finished", 1,
          [
            "handle": .string("h1"), "size": .integer(UInt64(body.utf8.count)),
            "error": .bool(false),
          ])
      ], kinds: ["body-finished"])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def raw (browser/await-body reader "h1" 5000))
      (assert (string? raw))
      (assert (= raw "\(body.replacingOccurrences(of: "\"", with: "\\\""))"))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")

    let failed = resultHost(
      text: "",
      events: [
        event(
          "body-finished", 1,
          ["handle": .string("h1"), "size": .integer(0), "error": .bool(true)])
      ], kinds: ["body-finished"],
      readError: .record(["kind": .string("expired"), "message": .string("gone")]))
    let failedOutcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-body reader "h1" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :body) (string "kind " (failure :kind)))
      (assert (= ((failure :error) :kind) "expired"))
      """, host: failed)

    XCTAssertEqual(failedOutcome.status, UNITERM_SCRIPT_OK, failedOutcome.text)

    let hidden = resultHost(text: "", kinds: ["script-finished"])
    let hiddenOutcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-body reader "h1" 60000)))
      (assert (not ok))
      (assert (= (failure :kind) :hidden-kind))
      """, host: hidden)

    XCTAssertEqual(hiddenOutcome.status, UNITERM_SCRIPT_OK, hiddenOutcome.text)
  }

  /// Catches a cookie call that cannot be waited for. A cookies-finished event for the handle ends
  /// await-cookies' wait, and the list parses as one form with string keys and :null for a session
  /// cookie's expiry.
  func testAwaitCookiesTakesACookieHandleThroughACookiesFinishedEvent() {
    let host = resultHost(
      text: #"@[{"name" "a" "value" "1" "expires" :null}]"#,
      events: [
        event(
          "cookies-finished", 1,
          ["handle": .string("h1"), "size": .integer(40), "error": .bool(false)])
      ], kinds: ["cookies-finished"])
    let outcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def list (browser/await-cookies reader "h1" 5000))
      (assert (= (length list) 1))
      (assert (= ((list 0) "name") "a"))
      (assert (= ((list 0) "expires") :null))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(commands(host).last, "discard-result")
  }

  /// Catches a cookie wait on an event the controller cannot see. A controller whose permissions
  /// show only script-finished events fails at once with :hidden-kind, and a failed call raises a
  /// :cookies failure with the error. Each discards the handle.
  func testAwaitCookiesFailsAtOnceWhenHiddenAndRaisesACookiesFailure() {
    let hidden = resultHost(text: "", kinds: ["script-finished"])
    let hiddenOutcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-cookies reader "h1" 60000)))
      (assert (not ok))
      (assert (= (failure :kind) :hidden-kind) (string "kind " (failure :kind)))
      """, host: hidden)

    XCTAssertEqual(hiddenOutcome.status, UNITERM_SCRIPT_OK, hiddenOutcome.text)
    XCTAssertEqual(commands(hidden).last, "discard-result")

    let failed = resultHost(
      text: "",
      events: [
        event(
          "cookies-finished", 1,
          ["handle": .string("h1"), "size": .integer(0), "error": .bool(true)])
      ], kinds: ["cookies-finished"],
      readError: .record(["kind": .string("failed"), "message": .string("no store")]))
    let failedOutcome = run(
      """
      (def reader (browser/events "pane-7" "tab-3"))
      (def [ok failure] (protect (browser/await-cookies reader "h1" 5000)))
      (assert (not ok))
      (assert (= (failure :kind) :cookies) (string "kind " (failure :kind)))
      (assert (= ((failure :error) :message) "no store"))
      """, host: failed)

    XCTAssertEqual(failedOutcome.status, UNITERM_SCRIPT_OK, failedOutcome.text)
    XCTAssertEqual(commands(failed).last, "discard-result")
  }

  /// Catches a PDF, find, or cookie handle left behind by an interrupt, which the shim frees for
  /// run-script. Twenty forms that make one and are cut short leave none and never reach the tab's
  /// cap.
  func testAnInterruptedPdfFindOrCookieCallLeavesNoHandle() {
    let model = HandleHost()
    let host = handleHost(model)

    let calls = [
      "(browser/pdf \"tab-3\")", "(browser/find-text \"tab-3\" \"x\")",
      "(browser/get-cookies \"tab-3\" \"https://a.test\")",
      "(browser/set-cookie \"tab-3\" \"https://a.test\" \"n\" \"v\")",
    ]

    for index in 0..<20 {
      let call = calls[index % calls.count]
      let outcome = run(
        """
        (import uniterm)
        (def handle \(call))
        (uniterm/send-command "tab-3" :browser [0 0] :next-events {:cursor 0 :timeout-ms 10})
        """, host: host, interruptingFrom: "next-events", model: model)

      XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, "run \(index): \(outcome.text)")
    }

    XCTAssertTrue(model.held.isEmpty, "\(model.held)")
    XCTAssertEqual(model.discards.count, 20)
  }
}
