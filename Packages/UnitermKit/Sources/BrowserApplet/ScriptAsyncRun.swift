import AppletKit
import BrowserInspector
import Foundation
import WebKit

/// How run-script awaits a promise without giving the page user activation.
///
/// WebKit's public `callAsyncJavaScript` awaits a promise, and it also runs the script with a
/// user's activation. The private evaluate can run with none, and it answers with the expression's
/// value, so a promise is an unsupported result. A run therefore starts the async function through
/// the private call, parks its outcome in a closure, and reads the outcome back with further
/// private calls that carry no activation either.
///
/// The closure hangs off the frame's `window` under a random name, as a property that is neither
/// writable nor configurable, so a page cannot replace or delete it. It answers only a caller that
/// holds the run's secret, which exists only in the start and read expressions that uniterm sends
/// and never in a scope the controller's source can see. The source runs in a function written
/// outside the machinery's scope, so its free names resolve to the page's globals as they would
/// under WebKit's own call. A read answers a string and nothing else, so no page-built object
/// reaches WebKit's native conversion.
///
/// An isolated-world run is out of the page's reach altogether. A page-world run shares its heap
/// with the page. The page can find the property by its name and learn that a run exists. It cannot
/// read the outcome or forge one without the secret. It can still patch a builtin before the run
/// starts, and uniterm captures the builtins it uses only when the run starts. A page that does
/// that sees the controller's own script as it runs, which the public call exposed as well.
///
/// A property stays on the page's `window` until the document goes. A finished or cancelled run
/// empties what the closure holds.
enum ScriptAsyncRun {
  /// The text a read of an unfinished run answers.
  static let pending = ""

  /// The text a read answers when the run's document is gone.
  static let gone = "g"

  /// The text a read answers when the script's result was not a string.
  static let unsupported = "x"

  /// The line a page's exception reports. WebKit's public call answers 0 for every exception on
  /// this build, a thrown Error and a thrown string alike, so the private route answers the same.
  static let reportedLine = 0

  /// A fresh name for a run's parked closure.
  static func freshName() -> String {
    "__uniterm_run_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
  }

  /// A fresh secret for a run.
  static func freshSecret() -> String {
    UUID().uuidString + UUID().uuidString
  }

  /// The expression that starts a run. It answers `started`, and the outcome waits behind `name`.
  ///
  /// `body` is `ScriptWrapper.body`, which runs as the body of an async function whose parameters
  /// are the named arguments. The arguments are written as literals built here, from values and
  /// never from page text. Objects use computed keys so a key such as `__proto__` stays an own
  /// property.
  static func start(name: String, secret: String, body: String, arguments: [String: JSONValue])
    -> String
  {
    let ordered = arguments.keys.sorted()
    let parameters = ordered.joined(separator: ", ")
    let values = ordered.map { literal(arguments[$0] ?? .null) }.joined(separator: ", ")

    return """
      (function (run) {
        var define = Object.defineProperty;
        var secret = \(literal(.string(secret)));
        var name = \(literal(.string(name)));
        var done = false;
        var cancelled = false;
        var text = '';
        function finish(value) {
          if (cancelled) { return; }
          done = true;
          text = value;
        }
        function describe(error) {
          var message = '';
          try { message = '' + error; } catch (ignored) {}
          return 'e' + message;
        }
        define(window, name, {
          value: function (key, cancel) {
            if (key !== secret) { return ''; }
            if (cancel === true) {
              cancelled = true;
              done = false;
              text = '';
              return '';
            }
            if (!done) { return ''; }
            var out = text;
            text = '';
            return out;
          },
          configurable: false, enumerable: false, writable: false
        });
        (async function () {
          try {
            var value = await run(\(values));
            finish(typeof value === 'string' ? 'o' + value : '\(unsupported)');
          } catch (error) { finish(describe(error)); }
        })();
        return 'started';
      })(async function (\(parameters)) {
      \(body)
      })
      """
  }

  /// The expression that reads a run's outcome. The text it answers is `pending`, `gone`, `o` and
  /// the script's own result, `x`, or `e` and the exception's message.
  static func read(name: String, secret: String, cancelling: Bool = false) -> String {
    """
    (function () {
      var read = window[\(literal(.string(name)))];
      if (typeof read !== 'function') { return '\(gone)'; }
      var answer = read(\(literal(.string(secret))), \(cancelling ? "true" : "false"));
      return typeof answer === 'string' ? answer : '\(gone)';
    })()
    """
  }

  /// What a read's text means.
  enum Outcome: Equatable {
    case pending
    case gone
    case unsupported
    case value(String)
    case exception(message: String)
  }

  static func outcome(of text: String) -> Outcome {
    if text == pending { return .pending }

    if text == gone { return .gone }

    if text == unsupported { return .unsupported }

    if text.hasPrefix("o") { return .value(String(text.dropFirst())) }

    return .exception(message: String(text.dropFirst()))
  }

  /// The error WebKit's public call would have raised for the same outcome, so one mapping serves
  /// both routes.
  static func error(for outcome: Outcome) -> NSError? {
    switch outcome {
    case .gone:
      return NSError(
        domain: WKError.errorDomain, code: WKError.Code.javaScriptExceptionOccurred.rawValue,
        userInfo: ["WKJavaScriptExceptionMessage": ScriptWrapper.frameChanged])

    case .unsupported:
      return NSError(
        domain: WKError.errorDomain, code: WKError.Code.javaScriptResultTypeIsUnsupported.rawValue)

    case .exception(let message):
      return NSError(
        domain: WKError.errorDomain, code: WKError.Code.javaScriptExceptionOccurred.rawValue,
        userInfo: [
          "WKJavaScriptExceptionMessage": message,
          "WKJavaScriptExceptionLineNumber": reportedLine,
        ])

    case .pending, .value:
      return nil
    }
  }

  /// A JavaScript literal for `value`.
  static func literal(_ value: JSONValue) -> String {
    switch value {
    case .null: return "null"
    case .bool(let flag): return flag ? "true" : "false"
    case .number(let number): return number.isFinite ? "\(number)" : "null"
    case .string(let text): return quoted(text)
    case .array(let items): return "[" + items.map(literal).joined(separator: ",") + "]"
    case .object(let fields):
      let members = fields.keys.sorted().map { "[\(quoted($0))]:\(literal(fields[$0] ?? .null))" }

      return "{" + members.joined(separator: ",") + "}"
    }
  }

  private static func quoted(_ text: String) -> String {
    var out = "\""

    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\u{2028}", "\u{2029}": out += "\\u" + String(scalar.value, radix: 16)
      default:
        if scalar.value < 0x20 {
          out += "\\u" + String(format: "%04x", scalar.value)
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }

    return out + "\""
  }
}

/// One run of an async function through the private evaluate, from its start to its outcome.
@MainActor
final class PrivateScriptRun {
  private weak var view: WKWebView?
  private let frame: WKFrameInfo?
  private let world: WKContentWorld
  private let gate: PrivateCapabilityGate
  private let name = ScriptAsyncRun.freshName()
  private let secret = ScriptAsyncRun.freshSecret()
  private let viewIsCurrent: @MainActor () -> Bool
  private let isWanted: @MainActor () -> Bool
  private var finished = false

  /// - Parameters:
  ///   - viewIsCurrent: Whether the tab still shows the document the run started in.
  ///   - isWanted: Whether anyone still waits for the outcome. A discarded handle, a stopped run, and
  ///     a revoked grant make it false, and the run stops reading and cancels the page's closure.
  init(
    view: WKWebView, frame: WKFrameInfo?, world: WKContentWorld, gate: PrivateCapabilityGate,
    viewIsCurrent: @escaping @MainActor () -> Bool, isWanted: @escaping @MainActor () -> Bool
  ) {
    self.view = view
    self.frame = frame
    self.world = world
    self.gate = gate
    self.viewIsCurrent = viewIsCurrent
    self.isWanted = isWanted
  }

  /// Starts the run and reads its outcome until it finishes. The completion runs once. A run
  /// whose view left, whose tab closed, or that nobody waits for stops reading and answers a
  /// view-invalidated error.
  func start(
    body: String, arguments: [String: JSONValue],
    completion: @escaping @MainActor (Result<Any, any Error>) -> Void
  ) throws {
    let source = ScriptAsyncRun.start(
      name: name, secret: secret, body: body, arguments: arguments)

    try send(source) { [self] result in
      switch result {
      case .failure(let error): finish(.failure(relined(error)), completion)
      case .success: poll(attempt: 0, completion)
      }
    }
  }

  /// The run holds its view weakly. A view that a pending call kept alive would outlive the tab's
  /// own replacement of it, and WebKit then ends its process under a page nobody closed.
  private func send(
    _ source: String, _ answer: @escaping @MainActor (Result<Any?, any Error>) -> Void
  ) throws {
    guard let view else {
      throw NSError(domain: WKError.errorDomain, code: WKError.Code.webViewInvalidated.rawValue)
    }

    try DirectWebKit.evaluate(
      source, in: world, frame: frame, withUserGesture: false, on: view, gate: gate,
      completion: answer)
  }

  /// A compile error in the whole expression names a line of it. The public call answers line 0 for
  /// every exception, so this route does too.
  private func relined(_ error: any Error) -> any Error {
    let nsError = error as NSError

    guard nsError.domain == WKError.errorDomain,
      nsError.code == WKError.Code.javaScriptExceptionOccurred.rawValue
    else { return error }

    var info = nsError.userInfo

    info["WKJavaScriptExceptionLineNumber"] = ScriptAsyncRun.reportedLine

    return NSError(domain: nsError.domain, code: nsError.code, userInfo: info)
  }

  private func finish(
    _ result: Result<Any, any Error>,
    _ completion: @escaping @MainActor (Result<Any, any Error>) -> Void
  ) {
    guard !finished else { return }

    finished = true
    completion(result)
  }

  private func stop(_ completion: @escaping @MainActor (Result<Any, any Error>) -> Void) {
    if viewIsCurrent() {
      try? send(ScriptAsyncRun.read(name: name, secret: secret, cancelling: true)) { _ in }
    }

    finish(
      .failure(
        NSError(domain: WKError.errorDomain, code: WKError.Code.webViewInvalidated.rawValue)),
      completion)
  }

  private func poll(
    attempt: Int, _ completion: @escaping @MainActor (Result<Any, any Error>) -> Void
  ) {
    guard viewIsCurrent(), isWanted() else { return stop(completion) }

    do {
      try send(ScriptAsyncRun.read(name: name, secret: secret)) { [self] result in
        switch result {
        case .failure(let error):
          finish(.failure(error), completion)

        case .success(let value):
          let outcome = ScriptAsyncRun.outcome(of: value as? String ?? ScriptAsyncRun.gone)

          switch outcome {
          case .pending:
            Task { @MainActor [self] in
              try? await Task.sleep(for: .milliseconds(attempt < 20 ? 5 : 40))
              poll(attempt: attempt + 1, completion)
            }

          case .value(let text):
            finish(.success(text), completion)

          case .gone, .unsupported, .exception:
            finish(
              .failure(ScriptAsyncRun.error(for: outcome) ?? CocoaError(.fileReadUnknown)),
              completion)
          }
        }
      }
    } catch {
      finish(.failure(error), completion)
    }
  }
}

extension JSONValue {
  /// The Foundation value WebKit binds to a script's variable.
  var foundationValue: Any {
    switch self {
    case .null: return NSNull()
    case .bool(let flag): return NSNumber(value: flag)
    case .number(let number): return NSNumber(value: number)
    case .string(let text): return text
    case .array(let items): return items.map { $0.foundationValue }
    case .object(let fields): return fields.mapValues { $0.foundationValue }
    }
  }
}
