import CJanet
import Foundation
import ScriptWire
import XCTest

/// The command helpers, run in the real shim against a host that answers each read from a script.
/// They prove the cursor bookkeeping, the keyword names, the drop rule, and the refusal of a handler
/// for a command that was never declared. They cannot prove what the app records or when it
/// answers, which `ScriptCommandEventTests` proves.
final class ScriptCommandsJanetTests: XCTestCase {
  private enum Reply {
    case value(ScriptValue)
    case failure(ScriptFailureKind, String)
    case interrupted
  }

  private final class Host {
    var calls: [ScriptCall] = []
    var answer: (ScriptCall) -> Reply

    init(answer: @escaping (ScriptCall) -> Reply) { self.answer = answer }

    var reads: [(cursor: UInt64?, timeout: UInt32)] {
      calls.compactMap {
        if case .readCommandEvents(let cursor, let timeout) = $0 { return (cursor, timeout) }

        return nil
      }
    }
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

  private static func event(_ name: String, input: String = "palette") -> ScriptValue {
    .record(["name": .string(name), "pane": .string("p:1"), "input": .string(input)])
  }

  private static func reply(
    _ events: [ScriptValue] = [], cursor: UInt64, dropped: UInt64 = 0,
    commands: [String] = ["next-slide", "previous-slide"]
  ) -> Reply {
    .value(
      .record([
        "events": .array(events), "cursor": .integer(cursor), "dropped": .integer(dropped),
        "commands": .array(commands.map { .string($0) }),
      ]))
  }

  private func run(_ script: String, host: Host) -> (status: uniterm_script_status, text: String) {
    var failure = uniterm_script_failure()
    let source = Array(("(import uniterm)\n" + script).utf8)

    let status = withExtendedLifetime(host) {
      var shim = uniterm_host(
        userdata: Unmanaged.passUnretained(host).toOpaque(), post_status: nil,
        call: Self.callback)

      return source.withUnsafeBufferPointer {
        uniterm_janet_run(
          &shim, "commands-test", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
          &failure)
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  private func assertRuns(_ script: String, host: Host, line: UInt = #line) {
    let outcome = run(script, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text, line: line)
  }

  /// Catches a reader that starts from the beginning of the run instead of now, an event whose name
  /// is not a keyword, and a timeout that is not passed to the host in milliseconds. A read that
  /// times out with nothing returns nil.
  func testAReaderStartsFromNowAndReturnsEventsWithKeywordNames() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      switch cursor {
      case nil: return Self.reply(cursor: 7)
      case 7: return Self.reply([Self.event("next-slide", input: "right")], cursor: 8)
      default: return Self.reply(cursor: 8)
      }
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (assert (= (reader :commands) [:next-slide :previous-slide]))
      (def event (uniterm/next-command reader 250))
      (assert (= (event :name) :next-slide))
      (assert (= (event :input) :right))
      (assert (= (event :pane) "p:1"))
      (assert (nil? (uniterm/next-command reader 0)))
      """, host: host)

    XCTAssertEqual(host.reads.first?.cursor, nil)
    XCTAssertEqual(host.reads.first?.timeout, 0)
    XCTAssertEqual(host.reads[1].cursor, 7)
    XCTAssertEqual(host.reads[1].timeout, 250)
    XCTAssertEqual(host.reads.last?.timeout, 0)
  }

  /// Catches a drop that raises again on the next call, or that loses the events behind it. The
  /// reader moves past the drop, keeps the events the same reply carried, and raises once.
  func testADropRaisesOnceAndTheReaderHasAlreadyMovedPastIt() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      switch cursor {
      case nil: return Self.reply(cursor: 1)
      case 1: return Self.reply([Self.event("next-slide")], cursor: 300, dropped: 40)
      default: return Self.reply(cursor: 300)
      }
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (def first (protect (uniterm/next-command reader 100)))
      (assert (not (first 0)))
      (assert (= ((first 1) :kind) :dropped))
      (assert (= ((first 1) :dropped) 40))
      (assert (= (reader :cursor) 300))
      (def after (uniterm/next-command reader 100))
      (assert (= (after :name) :next-slide))
      (assert (nil? (uniterm/next-command reader 0)))
      """, host: host)

    XCTAssertEqual(host.reads.count, 3, "the second call went back to the host before it needed to")
  }

  /// Catches a handler for a name nobody declared, which would wait forever for an event that never
  /// comes. The refusal comes before any read, and a handler for a declared name runs until the
  /// stop rule ends it.
  func testEachCommandRefusesAnUndeclaredHandlerAndStopsByItsRule() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      if cursor == nil { return Self.reply(cursor: 0) }

      return Self.reply(
        [
          Self.event("next-slide"), Self.event("previous-slide"), Self.event("next-slide"),
          Self.event("previous-slide"),
        ], cursor: 4)
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (def refused (protect (uniterm/each-command reader {:go-to-slide (fn [e] nil)})))
      (assert (not (refused 0)))
      (assert (= ((refused 1) :kind) :bad-argument))
      (def seen @[])
      (def outcome
        (uniterm/each-command reader
          {:next-slide (fn [e] (array/push seen :n))
           :previous-slide (fn [e] (array/push seen :p))}
          :previous-slide))
      (assert (= outcome :stopped))
      (assert (deep= seen @[:n :p]))
      """, host: host)

    XCTAssertEqual(host.reads.count, 2, "the refused call read before it refused")
  }

  /// Catches a handler's own `:stop` being ignored, and a function stop rule.
  func testAHandlerMayStopTheLoopAndAFunctionMayBeTheRule() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      if cursor == nil { return Self.reply(cursor: 0) }

      return Self.reply(
        [Self.event("next-slide"), Self.event("next-slide"), Self.event("previous-slide")],
        cursor: 3)
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (def count @[0])
      (assert (= :stopped (uniterm/each-command reader
        {:next-slide (fn [e] (put count 0 (+ 1 (count 0))) :stop)})))
      (assert (= 1 (count 0)))
      (assert (= :stopped (uniterm/each-command reader {} |(= ($ :name) :previous-slide))))
      """, host: host)
  }

  /// Catches an interrupt that reads as an empty reply, and a refusal that loses its kind.
  func testAnInterruptAndAnEndedRunRaiseStructuredFailures() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      switch cursor {
      case nil: return Self.reply(cursor: 0)
      case 0: return .interrupted
      default: return .failure(.ended, "the run ended")
      }
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (def interrupted (protect (uniterm/next-command reader 100)))
      (assert (= ((interrupted 1) :kind) :interrupted))
      (def raw (protect (uniterm/read-command-events 5 0)))
      (assert (= ((raw 1) :kind) :ended))
      (assert (not ((protect (uniterm/read-command-events 5 30001)) 0)))
      (assert (not ((protect (uniterm/read-command-events -1 0)) 0)))
      """, host: host)
  }

  // MARK: The menu bar's events and layout

  /// Catches a menu bar event that gains a pane or a window, loses its value, or reads its input as
  /// a string. The reader returns `:menu-bar`, the entry's string value, and no `:pane` or
  /// `:window` key at all, and an event with no entry has no `:value` key.
  func testAMenuBarEventHasTheMenuBarInputItsValueAndNoPaneOrWindow() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      switch cursor {
      case nil: return Self.reply(cursor: 1, commands: ["open-build", "rerun"])

      case 1:
        return Self.reply(
          [
            .record(
              ["name": .string("open-build"), "input": .string("menu-bar"), "value": .string("41")]
            ),
            .record(["name": .string("rerun"), "input": .string("menu-bar")]),
          ], cursor: 3, commands: ["open-build", "rerun"])

      default: return Self.reply(cursor: 3, commands: ["open-build", "rerun"])
      }
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (def chosen (uniterm/next-command reader 100))
      (assert (= (chosen :name) :open-build))
      (assert (= (chosen :input) :menu-bar))
      (assert (= (chosen :value) "41"))
      (assert (nil? (chosen :pane)))
      (assert (nil? (chosen :window)))
      (assert (= (length (keys chosen)) 3))
      (def action (uniterm/next-command reader 100))
      (assert (nil? (action :value)))
      (assert (= (length (keys action)) 2))
      """, host: host)
  }

  /// Catches an `each-command` that refuses a name declared only under the menu bar, or one that
  /// skips the guard for a name nobody declared.
  func testEachCommandAcceptsAMenuBarNameAndStillRefusesAnUndeclaredOne() {
    let host = Host { call in
      guard case .readCommandEvents(let cursor, _) = call else { return .value(.null) }

      if cursor == nil { return Self.reply(cursor: 1, commands: ["rerun"]) }

      return Self.reply(
        [.record(["name": .string("rerun"), "input": .string("menu-bar")])], cursor: 2,
        commands: ["rerun"])
    }

    assertRuns(
      """
      (def reader (uniterm/command-events))
      (var seen nil)
      (uniterm/each-command reader {:rerun (fn [e] (set seen (e :input)) :stop)})
      (assert (= seen :menu-bar))
      (def refused (protect (uniterm/each-command reader {:go-away (fn [e] :stop)})))
      (assert (not (first refused)))
      (assert (= ((refused 1) :kind) :bad-argument))
      """, host: host)
  }

  /// Catches an adopt call that sends another tag, takes an argument, or loses the reply. It sends
  /// call 27 with no fields and returns the host's record.
  func testAdoptGroupSendsCall27() throws {
    let host = Host { call in
      if case .adoptGroup = call { return .value(.record(["outcome": .string("none-waiting")])) }

      return .value(.null)
    }

    assertRuns(
      """
      (def reply (uniterm/adopt-group))
      (assert (= (reply :outcome) "none-waiting"))
      (assert (not (first (protect (uniterm/adopt-group 1)))))
      """, host: host)

    XCTAssertEqual(host.calls.filter { $0 == .adoptGroup }.count, 1)
  }

  /// Catches a layout that reaches the wire in another shape, a keyword where a string belongs, and
  /// a layout past its bound that is sent. Elements keep their order, `:separator` is the bare
  /// string, and the shim refuses `:41` as a value before anything is sent.
  func testSetMenuBarMenuSendsTheLayoutAsJSONAndRefusesAKeywordValue() throws {
    let host = Host { call in
      if case .setMenuBarMenu = call { return .value(.record(["outcome": .string("replaced")])) }

      return .value(.null)
    }

    assertRuns(
      """
      (def reply
        (uniterm/set-menu-bar-menu
          [{:title "Build" :value "Failing"} :separator {:action :rerun}
           {:choices :mode :selected "save"
            :entries [{:title "On Save" :symbol "bolt" :value "save"}]}]))
      (assert (= (reply :outcome) "replaced"))
      (def keyword-value (protect (uniterm/set-menu-bar-menu [{:list :open-build :entries [{:title "A" :value :41}]}])))
      (assert (not (first keyword-value)))
      (def keyword-selected (protect (uniterm/set-menu-bar-menu [{:choices :mode :selected :save :entries []}])))
      (assert (not (first keyword-selected)))
      (def huge (protect (uniterm/set-menu-bar-menu [{:status (string/repeat "a" 40000)}])))
      (assert (not (first huge)))
      (def not-a-list (protect (uniterm/set-menu-bar-menu {:status "a"})))
      (assert (not (first not-a-list)))
      """, host: host)

    let sent = host.calls.compactMap { call -> String? in
      if case .setMenuBarMenu(let layout) = call { return layout }

      return nil
    }

    XCTAssertEqual(sent.count, 1, "a refused layout reached the wire")

    let parsed = try JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? [Any]

    XCTAssertEqual(parsed?.count, 4)
    XCTAssertEqual(parsed?[1] as? String, "separator")
    XCTAssertEqual((parsed?[2] as? [String: String])?["action"], "rerun")
  }
}
