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
}
