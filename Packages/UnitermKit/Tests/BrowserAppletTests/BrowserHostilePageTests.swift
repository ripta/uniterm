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
}
