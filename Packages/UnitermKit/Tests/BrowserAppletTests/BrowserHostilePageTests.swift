import AppKit
import AppletKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A page that fights the wrapper that copies a script's result. Each test waits on a real web view,
/// since only WebKit converts a result, and a bad one crashes the app. The page replaces builtins the
/// wrapper might call, and returns objects built to make a naive copy hand a page object back. Every
/// result must come back refused or copied, and the app must run the next script.
@MainActor
final class BrowserHostilePageTests: XCTestCase {
  private nonisolated static let pages: FixtureServer.Handler = { request in
    switch request.path {
    case "/hostile":
      return Pages.page(
        "Hostile",
        """
        <script>
        Array.isArray = function () { return false; };
        Object.keys = function () { return ['x']; };
        Object.prototype.toString = function () { return '[object Date]'; };
        JSON.stringify = function () { return '1'; };
        Date.prototype.getTime = function () { return 0; };
        Date.prototype.toISOString = function () { return {}; };
        WeakSet.prototype.has = function () { return false; };
        Object.defineProperty(Array.prototype, '0', { set: function () {}, configurable: true });
        </script>
        """)

    case "/patched":
      return Pages.page(
        "Patched",
        """
        <script>
        String.prototype.concat = function () { return {}; };
        String.prototype.toString = function () { return {}; };
        String.prototype.valueOf = function () { return {}; };
        Number.prototype.toString = function () { return {}; };
        Number.prototype.valueOf = function () { return {}; };
        Boolean.prototype.valueOf = function () { return {}; };
        Object.prototype.valueOf = function () { return {}; };
        Object.prototype.toString = function () { return {}; };
        Object.defineProperty(String.prototype, 'length', { get: function () { return 0; } });
        Symbol.toPrimitive = Symbol.iterator;
        JSON.stringify = function () { return {}; };
        </script>
        """)

    default:
      return Pages.page(String(request.path.dropFirst()).uppercased())
    }
  }

  private func run(_ source: String, path: String = "/hostile", world: String = "page") async throws
    -> ControllerDriver.Outcome
  {
    let harness = try await BrowserHarness.make(hosting: .window, handler: Self.pages)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab) = try driver.open(path)

    await harness.host.until("the page loads") { !tab.isLoading && tab.pageTitle != nil }

    let outcome = try await driver.outcome(
      of: try driver.run(source, on: reference, world: world), on: reference)
    let after = try await driver.outcome(
      of: try driver.run("return 'alive'", on: reference, world: world), on: reference)

    XCTAssertEqual(after, .text("\"alive\""), "the app did not survive: \(source)")

    return outcome
  }

  private func refusal(_ outcome: ControllerDriver.Outcome) -> String? {
    guard case .error(.object(let error)) = outcome, case .string(let kind)? = error["kind"]
    else { return nil }

    return kind
  }

  /// Catches a Date taken on the word of its string tag. A plain object that claims to be a Date,
  /// with a `getTime` and a `toISOString` that returns an object that contains itself, must not be
  /// returned unchecked, since WebKit's conversion of it crashes the app.
  func testAFakeDateIsNotTrustedAndTheAppSurvives() async throws {
    let outcome = try await run(
      """
      var cycle = {}; cycle.self = cycle;
      var fake = {}; fake[Symbol.toStringTag] = 'Date';
      fake.getTime = function () { return 0; };
      fake.toISOString = function () { return cycle; };
      return fake;
      """)

    XCTAssertEqual(outcome, .text("{}"))
  }

  /// Catches the fake Date on a page that replaced nothing, which is the shape that returned the
  /// object unchecked and crashed the app.
  func testAFakeDateOnACleanPageIsNotReturnedUnchecked() async throws {
    let outcome = try await run(
      """
      var cycle = {}; cycle.self = cycle;
      var fake = {}; fake[Symbol.toStringTag] = 'Date';
      fake.getTime = function () { return 0; };
      fake.toISOString = function () { return cycle; };
      return fake;
      """, path: "/a")

    XCTAssertEqual(outcome, .text("{}"))
  }

  /// Catches a copy that calls a builtin the page replaced. The page replaced `Array.isArray`,
  /// `Object.keys`, `Object.prototype.toString`, `JSON.stringify`, the Date methods, a WeakSet
  /// method, and an indexed setter on `Array.prototype`. The copy still reads the real shape.
  func testReplacedBuiltinsDoNotChangeWhatTheCopyReads() async throws {
    let outcome = try await run("return [1, { a: 2 }, 'z', new Date(0)]")

    XCTAssertEqual(outcome, .text(#"[1 {"a" 2} "z" "1970-01-01T00:00:00.000Z"]"#))
  }

  /// Catches a getter that throws and takes the copy down with it. The exception is the page's own
  /// error, read as one.
  func testAGetterThatThrowsReadsAsTheScriptsError() async throws {
    let outcome = try await run("return { get a() { throw new Error('getter'); } }")

    XCTAssertEqual(refusal(outcome), "exception")
  }

  /// Catches a getter that returns an object that contains itself. The cycle is found where the
  /// getter's value is read, and the result is refused.
  func testAGetterThatReturnsACycleIsRefused() async throws {
    let outcome = try await run(
      "var c = {}; c.self = c; return { get g() { return c; } }")

    XCTAssertEqual(refusal(outcome), "refused")
  }

  /// Catches a Proxy whose traps hand the copy a page object. Its keys and values come from traps,
  /// and a value that contains itself is refused. A Proxy of an array reads as an array.
  func testAProxyIsReadThroughItsTrapsAndNeverReturnedAsIs() async throws {
    let cyclic = try await run(
      """
      var c = {}; c.self = c;
      return new Proxy({}, {
        ownKeys: function () { return ['a']; },
        getOwnPropertyDescriptor: function () { return { enumerable: true, configurable: true }; },
        get: function () { return c; }
      });
      """)

    XCTAssertEqual(refusal(cyclic), "refused")

    let list = try await run("return new Proxy([1, 2], {})")

    XCTAssertEqual(list, .text("[1 2]"))
  }

  /// Catches a `toJSON` that the copy calls, or that it returns. A `toJSON` is only a function-valued
  /// field, which the copy leaves out.
  func testAToJSONTrapIsNeitherCalledNorReturned() async throws {
    let outcome = try await run(
      "var c = {}; c.self = c; return { toJSON: function () { return c; }, kept: 1 }")

    XCTAssertEqual(outcome, .text(#"{"kept" 1}"#))
  }

  /// Catches the same fake Date in the isolated world, where the page cannot reach the builtins but
  /// a script can still return a hostile object it got from the page's DOM or built itself.
  func testAFakeDateInTheIsolatedWorldIsAlsoNotTrusted() async throws {
    let outcome = try await run(
      """
      var cycle = {}; cycle.self = cycle;
      var fake = {}; fake[Symbol.toStringTag] = 'Date';
      fake.getTime = function () { return 0; };
      fake.toISOString = function () { return cycle; };
      return fake;
      """, world: "isolated")

    XCTAssertEqual(outcome, .text("{}"))
  }

  // MARK: A document the controller did not own when it loaded

  /// Loads `path` as a user would, hands the tab to the controller afterwards, and runs `source` in
  /// the page world. The document has no copier, since the copier is defined at document start.
  /// A second script then checks that the app still runs.
  private func runOnPreOwned(_ source: String, path: String = "/a", title: String = "A")
    async throws
    -> ControllerDriver.Outcome
  {
    let harness = try await BrowserHarness.make(hosting: .window, handler: Self.pages)
    defer { harness.stop() }

    await harness.load(path, expecting: title)

    let driver = ControllerDriver(harness)

    harness.applet.tabOwners[harness.tab.id] = driver.grant

    let reference = harness.tab.id.replyText
    let outcome = try await driver.outcome(
      of: try driver.run(source, on: reference, world: "page", kind: .driver), on: reference,
      kind: .driver)
    let after = try await driver.outcome(
      of: try driver.run("return 'alive'", on: reference, world: "page", kind: .driver),
      on: reference, kind: .driver)

    XCTAssertEqual(after, .text("\"alive\""), "the app did not survive: \(source)")

    return outcome
  }

  private func refusedMessage(_ outcome: ControllerDriver.Outcome) -> String? {
    guard case .error(.object(let error)) = outcome, case .string(let kind)? = error["kind"],
      kind == "refused", case .string(let message)? = error["message"]
    else { return nil }

    return message
  }

  /// Catches a page-world run that is refused outright on a document that loaded before the
  /// controller owned the tab, though its result is a primitive that needs no copier.
  func testAPrimitiveResultOnAPreOwnedDocumentArrivesWhole() async throws {
    let cases: [(String, String)] = [
      ("return 'caf\\u00e9 \"quoted\"'", #""café \"quoted\"""#),
      ("return 42", "42"),
      ("return 1.5e300", "1.5e+300"),
      ("return true", "true"),
      ("return false", "false"),
      ("return null", "null"),
      ("return undefined", "null"),
      ("return NaN", #""NaN""#),
      ("return -Infinity", #""-Infinity""#),
      ("return ''", #""""#),
    ]

    for (source, expected) in cases {
      let outcome = try await runOnPreOwned(source)

      XCTAssertEqual(outcome, .text(expected), source)
    }
  }

  /// Catches a pre-owned run that hands WebKit an object. The page's own copier cannot be trusted
  /// there, so an array, an object, a Date, a Proxy, and a wrapper object are all refused with a
  /// message that names the way out.
  func testAnObjectResultOnAPreOwnedDocumentIsRefusedWithTheWayOut() async throws {
    for source in [
      "return [1]", "return { a: 1 }", "return new Date(0)", "return new Proxy({}, {})",
      "return new String('x')", "return new Number(1)", "return function () {}",
      "return Symbol('s')", "return 10n",
    ] {
      let outcome = try await runOnPreOwned(source)
      let message = try XCTUnwrap(refusedMessage(outcome), "\(source): \(outcome)")

      XCTAssertTrue(message.contains("loaded before the controller owned the tab"), message)
      XCTAssertTrue(message.contains("JSON.stringify"), message)
      XCTAssertTrue(message.contains("isolated"), message)
      XCTAssertTrue(message.contains("browser navigation"), message)
    }
  }

  /// Catches a primitive path that trusts a page's replaced builtins, or that is fooled into
  /// passing an object. The page replaced every conversion the path could reach, and every
  /// hostile result still comes back as a primitive or a refusal.
  func testAHostilePreOwnedPageCannotCrashTheAppOrPassAnObject() async throws {
    let primitive = try await runOnPreOwned("return 'plain'", path: "/patched", title: "Patched")

    XCTAssertEqual(primitive, .text(#""plain""#))

    let number = try await runOnPreOwned("return 7", path: "/patched", title: "Patched")

    XCTAssertEqual(number, .text("7"))

    for source in [
      "return new String('x')",
      "return new Proxy({}, { get: function () { return {}; } })",
      "return new Proxy(function () {}, {})",
      "return { toString: function () { return 'x'; }, valueOf: function () { return 1; } }",
      "var o = {}; o.self = o; return o",
      "return Object(1n)",
    ] {
      let outcome = try await runOnPreOwned(source, path: "/patched", title: "Patched")

      XCTAssertNotNil(refusedMessage(outcome), "\(source): \(outcome)")
    }

    let hostile = try await runOnPreOwned(
      "return new String('x')", path: "/hostile", title: "Hostile")

    XCTAssertNotNil(refusedMessage(hostile))
  }

  /// Catches a string past the result limit that the primitive path lets through. The bound is the
  /// one the copier enforces.
  func testAStringPastTheLimitOnAPreOwnedDocumentIsRefused() async throws {
    let outcome = try await runOnPreOwned("return 'x'.repeat(20000000)")

    XCTAssertEqual(
      outcome,
      .error(
        .object([
          "kind": .string("refused"),
          "message": .string("the result is larger than a result may be"),
        ])))
  }
}
