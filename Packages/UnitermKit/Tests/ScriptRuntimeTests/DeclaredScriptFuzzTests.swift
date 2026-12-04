import AppletKit
import CJanet
import ControllerPackage
import Foundation
import XCTest

@testable import ScriptRuntime

/// A seeded mutation fuzzer for the command's declaration reader and the lint, which run Janet's
/// parser over a file's bytes. Each input is a valid or near-valid file with bytes flipped, cut,
/// or inserted.
///
/// `make test-package` runs it at a small count. `make fuzz` runs it under the address sanitizer
/// at a large one, through `UNITERM_FUZZ_ITERATIONS`. `UNITERM_FUZZ_SEED` repeats a run.
///
/// It proves that no mutated file traps the reader or reads out of bounds, that a file reads the
/// same way twice, and that a declaration the reader passes is one the shared reader either reads
/// or refuses. It cannot prove that a refusal names the right fault, which the reader's own tests
/// hold.
final class DeclaredScriptFuzzTests: XCTestCase {
  private var iterations: Int {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_ITERATIONS"].flatMap(Int.init) ?? 400
  }

  private var seed: UInt64 {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_SEED"].flatMap(UInt64.init) ?? 0xDEC1
  }

  private struct Generator {
    var state: UInt64

    mutating func next() -> UInt64 {
      state = state &+ 0x9E37_79B9_7F4A_7C15

      var value = state

      value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
      value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB

      return value ^ (value >> 31)
    }
  }

  private let corpus = [
    """
    #!/usr/bin/env -S uniterm run
    # comment
    (declare-permissions {:id "dev.example.tidy" :name "Tidy"}
      {:kind :pane-control}
      {:kind :capability :name :fs-read}
      {:kind :host-launch :executable "/usr/bin/git" :directory "/tmp"
       :environment ["HOME" "PATH"]}
      {:kind :path-read :directories ["/tmp" "/tmp/x"]})
    (print "ok")
    """,
    """
    (declare-permissions {:id "dev.example.presenter" :name "Presenter"}
      {:kind :pane-control}
      {:kind :controller-commands
       :commands [{:name :next-slide :title "Next Slide" :keys [:right :cmd-shift-g :page-down]}
                  {:name :previous-slide :title "Previous Slide" :keys [:left]}
                  {:name :overview :title "Overview"}]})
    (print "ok")
    """,
    "(declare-permissions {:kind :pane-control :kind :pane-control})\n",
    "(declare-permissions {:kind :clipboard-read :version nil})\n(print 1)\n",
    "(print 1)\n(declare-permissions)\n",
    "(declare-permisions {:kind :pane-control})\n",
    "(def x {:a 1 :b @[1 2 3] :c @{:d \"e\"}})\n(print x)\n",
    "(declare-permissions {:kynd :pane-control})\n",
  ].map { [UInt8]($0.utf8) }

  /// Catches a mutated file that traps the reader, or whose second reading differs from its first.
  func testMutatedFilesReadWithoutTrapping() {
    var random = Generator(state: seed)

    for iteration in 0..<iterations {
      var bytes = corpus[Int(random.next() % UInt64(corpus.count))]

      for _ in 0..<Int(random.next() % 5) { mutate(&bytes, using: &random) }

      let data = Data(bytes)
      let reading = DeclaredScript.read(data)

      XCTAssertEqual(DeclaredScript.read(data), reading, "seed \(seed), iteration \(iteration)")

      if case .declared(let json) = reading {
        _ = try? FileDeclaration.parse(json)
      }
    }
  }

  private let lintCorpus = [
    """
    (declare-permissions {:kind :pane-control})
    (import uniterm :as u)
    (defmacro m [x] ~(do (u/send ,x "a" "b")))
    (use uniterm)
    (defn f [send] (each p [1 2] (loop [i :range [0 3] :let [q i]] (u/open-tab p))))
    (try (eval '(print 1)) ([err] (read-clipboard)))
    """,
    "(import uniterm)\n(def {:a x :b [y z]} @{:c uniterm/write-clipboard})\n(let [a 1] (a))\n",
  ].map { [UInt8]($0.utf8) }

  /// Catches a mutated file that traps the lint, overruns its form arrays, or lints differently
  /// the second time.
  func testMutatedFilesLintWithoutTrapping() {
    var random = Generator(state: seed ^ 0x11A7)

    for iteration in 0..<iterations {
      var bytes = (lintCorpus + corpus)[
        Int(random.next() % UInt64(lintCorpus.count + corpus.count))]

      for _ in 0..<Int(random.next() % 5) { mutate(&bytes, using: &random) }

      let data = Data(bytes)

      XCTAssertEqual(
        ScriptLint.lint(data), ScriptLint.lint(data), "seed \(seed), iteration \(iteration)")
    }
  }

  private static let punctuation = Array("(){}[]\"@~',;#\\ \n:".utf8)

  private func mutate(_ bytes: inout [UInt8], using random: inout Generator) {
    guard !bytes.isEmpty else { return }

    let at = Int(random.next() % UInt64(bytes.count))

    switch random.next() % 6 {
    case 0: bytes[at] ^= UInt8(truncatingIfNeeded: random.next())
    case 1: bytes[at] = Self.punctuation[Int(random.next() % UInt64(Self.punctuation.count))]
    case 2: bytes.removeSubrange(at..<min(bytes.count, at + 1 + Int(random.next() % 8)))
    case 3: bytes.insert(UInt8(truncatingIfNeeded: random.next()), at: at)
    case 4:
      let chunk = Array(bytes[at..<min(bytes.count, at + 1 + Int(random.next() % 24))])

      bytes.insert(contentsOf: chunk, at: at)

    default: bytes.append(contentsOf: [UInt8](repeating: 0x7D, count: Int(random.next() % 8)))
    }
  }

  // MARK: Result text

  /// Runs Janet over `script`, which ends in `error`, so the text it wants to report comes back as
  /// the failure's message.
  private func janet(_ script: String) -> String {
    var failure = uniterm_script_failure()
    let source = Array(script.utf8)
    var shim = uniterm_host(userdata: nil, post_status: nil, call: nil)

    _ = source.withUnsafeBufferPointer {
      uniterm_janet_run(
        &shim, "result-text", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
        &failure)
    }

    return withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  /// The Janet source that reads `text` the way `await-result` does: exactly one complete form,
  /// through the parser and never evaluated. It reports the bytes of the string it read.
  private func reading(_ text: Data) -> String {
    var literal = Data()

    ResultText.janetStringLiteral(String(decoding: text, as: UTF8.self), into: &literal)

    return """
      (def p (parser/new))
      (parser/consume p \(String(decoding: literal, as: UTF8.self)))
      (parser/consume p "\\n")
      (assert (= (parser/status p) :root) "the text is not one complete form")
      (assert (parser/has-more p) "the text holds no form")
      (def v (parser/produce p))
      (assert (not (parser/has-more p)) "the text holds more than one form")
      """
  }

  /// Catches an escape the Janet reader does not reverse. Any text, whatever bytes it holds, is
  /// written as one literal and parsed back to the same bytes.
  func testEveryStringEscapesAndParsesBackToTheSameBytes() {
    var random = Generator(state: seed ^ 0x57A1)

    for iteration in 0..<max(iterations / 4, 50) {
      var scalars = String.UnicodeScalarView()
      let length = Int(random.next() % 24)

      for _ in 0..<length {
        switch random.next() % 5 {
        case 0: scalars.append(Unicode.Scalar(UInt8(random.next() % 0x20)))
        case 1: scalars.append(contentsOf: "\"\\\u{7F}".unicodeScalars)
        case 2: scalars.append(Unicode.Scalar(UInt32(random.next() % 0x2FF)) ?? "?")
        case 3: scalars.append(Unicode.Scalar(UInt32(0x10000 + random.next() % 0x1000)) ?? "?")
        default: scalars.append(Unicode.Scalar(UInt8(0x20 + random.next() % 0x5F)))
        }
      }

      let text = String(scalars)

      guard let written = try? ResultText.write(.string(text), as: .script, maxBytes: 1 << 20)
      else { return XCTFail("seed \(seed), iteration \(iteration): not written") }

      let expected = Array(text.utf8).map(String.init).joined(separator: " ")
      let script =
        reading(written)
        + "\n(assert (= (string/bytes v) [\(expected)]) \"different bytes\")\n(error \"ok\")"

      XCTAssertEqual(
        janet(script), "ok", "seed \(seed), iteration \(iteration): \(Array(text.utf8))")
    }
  }

  /// Janet's reader drops the sign of a negative zero, so a JavaScript -0 reaches a script as 0.
  /// This pins that, so the loss is a known one and the exact check above skips it.
  func testNegativeZeroReadsAsZeroInJanet() {
    let written = try? ResultText.write(.number(-0.0), as: .script, maxBytes: 64)

    XCTAssertEqual(written.map { String(decoding: $0, as: UTF8.self) }, "-0.0")
    XCTAssertEqual(janet(reading(written ?? Data()) + "\n(error (string/format \"%.17g\" v))"), "0")
  }

  /// Catches a number whose text reads back as another double. Each is compared as 17 significant
  /// digits, which tell two doubles apart, so a value that loses a digit differs.
  func testEveryDoubleParsesBackToTheSameValue() {
    var random = Generator(state: seed ^ 0xD0B1)
    var values: [Double] = [0.1, 5e-324, 1.7976931348623157e308, 1e16, 123.456, -1e-300]

    for _ in 0..<max(iterations / 4, 50) {
      let value = Double(bitPattern: random.next())

      if value.isFinite { values.append(value) }
    }

    for value in values {
      guard let written = try? ResultText.write(.number(value), as: .script, maxBytes: 64)
      else { return XCTFail("\(value) not written") }

      let script =
        reading(written)
        + "\n(error (string/format \"%.17g\" v))"

      XCTAssertEqual(janet(script), String(format: "%.17g", value), "\(value)")
    }
  }

  /// Catches a reader that takes text with a second form, a missing close, or nothing, as the
  /// result. The reading Janet gives `await-result` must refuse each.
  func testTextThatIsNotExactlyOneCompleteFormIsRefused() {
    for text in ["1 2", "(1", "", "  ", "1 )", "\"a\" \"b\"", "[1 2"] {
      let script = reading(Data(text.utf8)) + "\n(error \"accepted\")"

      XCTAssertNotEqual(janet(script), "accepted", "\(text)")
    }

    XCTAssertEqual(
      janet(reading(Data("{\"a\" :null}".utf8)) + "\n(error \"accepted\")"), "accepted")
  }
}
