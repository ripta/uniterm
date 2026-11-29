import CJanet
import Foundation
import ScriptWire
import XCTest

/// `uniterm/capture`, `read-capture`, and `discard-capture`, run in the real shim against a host that
/// records each call. They prove what each function sends, how it reads the answer, and what a script
/// sees of a failure. They cannot prove what the app answers, which the window layer's tests prove.
final class ScriptCaptureJanetTests: XCTestCase {
  private final class Host {
    var calls: [ScriptCall] = []
    var answer: (ScriptCall) -> Result<ScriptValue, ScriptCallFailure>

    init(answer: @escaping (ScriptCall) -> Result<ScriptValue, ScriptCallFailure>) {
      self.answer = answer
    }
  }

  private struct ScriptCallFailure: Error {
    let kind: ScriptFailureKind
    let text: String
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
      case .failure(let failure):
        if let error, capacity > 0 { _ = strlcpy(error, failure.text, capacity) }

        return Int32(UNITERM_JANET_APP_FAILURE_BASE) + Int32(failure.kind.rawValue)

      case .success(let value):
        guard let bytes = try? value.encoded(), let memory = malloc(bytes.count) else { return 1 }

        bytes.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        reply.pointee = memory.assumingMemoryBound(to: UInt8.self)
        replyLength.pointee = bytes.count

        return 0
      }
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
          &shim, "capture-test", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
          &failure)
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  private let reply: ScriptValue = .record([
    "handle": .string("h4"), "size": .integer(120_000), "clamped": .bool(false),
    "scale": .number(2),
  ])

  /// Catches a function that sends the wrong target, the wrong place, or reads the answer into a
  /// shape a script cannot use. A tab is the default, and `:of :pane` and `:of :full-page` each name
  /// their own byte. The answer is a struct keyed by keyword.
  func testCaptureSendsItsTargetAndPlaceAndReturnsAKeywordStruct() {
    let host = Host { _ in .success(self.reply) }

    let outcome = run(
      """
      (def a (uniterm/capture "t:1"))
      (def b (uniterm/capture "p:1" :of :pane))
      (def c (uniterm/capture :own-tab :of :full-page))
      (assert (= (a :handle) "h4"))
      (assert (= (a :size) 120000))
      (assert (= (a :clamped) false))
      (assert (= (a :scale) 2))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(
      host.calls,
      [
        .capture(of: .tab, place: .place("t:1")), .capture(of: .pane, place: .place("p:1")),
        .capture(of: .fullPage, place: .ownTab),
      ])
  }

  /// Catches a script that passes a bad option, a bad target, or a place that is not an identity. Each
  /// is refused in the shim, before anything is sent.
  func testBadArgumentsAreRefusedBeforeAnythingIsSent() {
    let host = Host { _ in .success(self.reply) }

    for script in [
      #"(uniterm/capture "t:1" :of :window)"#, #"(uniterm/capture "t:1" :to :pane)"#,
      #"(uniterm/capture "t:1" :of)"#, "(uniterm/capture 4)", "(uniterm/capture)",
      #"(uniterm/read-capture 4)"#, #"(uniterm/read-capture "h1" -1)"#,
      #"(uniterm/discard-capture :h1)"#,
      #"(uniterm/read-capture "\#(String(repeating: "h", count: 33))")"#,
    ] {
      let outcome = run(script, host: host)

      XCTAssertNotEqual(outcome.status, UNITERM_SCRIPT_OK, script)
    }

    XCTAssertTrue(host.calls.isEmpty, "\(host.calls)")
  }

  /// Catches a read that loses its bytes or its offset, and a loop that cannot join a PNG. A chunk's
  /// data is an immutable string of any bytes, a PNG's header included.
  func testAChunkReachesAScriptAsBytesAndAnOffset() {
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0xFF])
    let host = Host { call in
      guard case .readCapture(_, let offset) = call else { return .success(.null) }

      let start = Int(offset)
      let end = min(png.count, start + 4)

      return .success(
        .record(["data": .bytes(png.subdata(in: start..<end)), "offset": .integer(offset)]))
    }

    let outcome = run(
      """
      (def chunks @[])
      (var offset 0)
      (forever
        (def chunk (uniterm/read-capture "h4" offset))
        (when (empty? (chunk :data)) (break))
        (assert (= (chunk :offset) offset))
        (array/push chunks (chunk :data))
        (+= offset (length (chunk :data))))
      (def joined (string ;chunks))
      (assert (= (length joined) 10))
      (assert (= (string/slice joined 0 4) "\\x89PNG"))
      (uniterm/discard-capture "h4")
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(host.calls.last, .discardCapture(handle: "h4"))
    XCTAssertEqual(host.calls.count, 5, "four reads, then the discard: \(host.calls)")
  }

  /// Catches a failure that reaches a script as text alone. The refusal is a struct of its kind and
  /// message, and the message begins with the reason a script switches on.
  func testAFailureIsAStructWhoseMessageBeginsWithTheReason() {
    let host = Host { _ in
      .failure(
        ScriptCallFailure(
          kind: .refused,
          text: "outside-tab-scope: the image would show a tab the caller does not own."))
    }

    let outcome = run(
      """
      (def result (protect (uniterm/capture "t:1")))
      (assert (not (result 0)))
      (def failure (result 1))
      (assert (= (failure :kind) :refused))
      (assert (string/has-prefix? "outside-tab-scope:" (failure :message)))
      """, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
  }
}
