import AppletKit
import Foundation

/// What a page's script returned, turned into a value both text forms can write.
///
/// WebKit hands a script's result over as Objective-C objects. A cyclic object, or one far past
/// the byte cap, must never reach it, so the script's body runs inside a wrapper that copies the
/// result into plain data first. This file reads that copy. It runs off the main thread, so a large
/// result never holds the window, and it stops at the same depth and size the text writers do.
enum ScriptResult {
  enum Failure: Error, Equatable {
    case tooDeep
    case tooLarge
    case unsupported
  }

  /// The most values one result may hold, so a result of a million empty arrays is refused after a
  /// bounded walk.
  static let maxValues = 500_000

  /// Reads the JSON text the wrapper's copy produced. The wrapper returns a string and never an
  /// object, so WebKit converts nothing the page built. A lone surrogate reaches Swift as U+FFFD,
  /// and that is the fixed rule in both text forms.
  static func value(fromJSON object: Any?) throws(Failure) -> ResultValue {
    if let text = object as? String, text.hasPrefix(ScriptWrapper.primitivePrefix) {
      return try primitive(String(text.dropFirst(ScriptWrapper.primitivePrefix.count)))
    }

    guard let text = object as? String, let data = Self.repairingSurrogates(in: text),
      let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    else { throw .unsupported }

    var budget = maxValues

    return try walk(parsed, depth: 0, budget: &budget)
  }

  /// Reads the text a run wrote on a document with no copier, after its prefix. NaN and the
  /// infinities read as the copier writes them, which is as strings.
  private static func primitive(_ text: String) throws(Failure) -> ResultValue {
    switch text.first {
    case "z": return .null

    case "b": return .bool(text == "b1")

    case "s": return .string(String(text.dropFirst()))

    case "n":
      let digits = String(text.dropFirst())

      switch digits {
      case "NaN", "Infinity", "-Infinity": return .string(digits)
      default:
        guard let number = Double(digits), number.isFinite else { throw .unsupported }

        return .number(number)
      }

    default: throw .unsupported
    }
  }

  /// The text as UTF-8, with each lone surrogate escape written as U+FFFD. JSON text from the page's
  /// own quoting writes a lone surrogate as an escape, which a JSON reader refuses.
  static func repairingSurrogates(in text: String) -> Data? {
    let bytes = Array(text.utf8)
    var out: [UInt8] = []

    out.reserveCapacity(bytes.count)

    func unit(at index: Int) -> UInt32? {
      guard index + 5 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
        return nil
      }

      return UInt32(String(decoding: bytes[(index + 2)...(index + 5)], as: UTF8.self), radix: 16)
    }

    var index = 0

    while index < bytes.count {
      guard bytes[index] == 0x5C else {
        out.append(bytes[index])
        index += 1
        continue
      }

      guard let value = unit(at: index) else {
        out.append(bytes[index])

        if index + 1 < bytes.count { out.append(bytes[index + 1]) }

        index += 2
        continue
      }

      if (0xD800...0xDBFF).contains(value), let low = unit(at: index + 6),
        (0xDC00...0xDFFF).contains(low)
      {
        out.append(contentsOf: bytes[index..<(index + 12)])
        index += 12
      } else if (0xD800...0xDFFF).contains(value) {
        out.append(contentsOf: Array("\\ufffd".utf8))
        index += 6
      } else {
        out.append(contentsOf: bytes[index..<(index + 6)])
        index += 6
      }
    }

    return Data(out)
  }

  private static func walk(_ object: Any?, depth: Int, budget: inout Int) throws(Failure)
    -> ResultValue
  {
    guard depth <= ResultText.maxDepth else { throw .tooDeep }

    budget -= 1

    guard budget >= 0 else { throw .tooLarge }

    switch object {
    case nil, is NSNull:
      return .null

    case let number as NSNumber:
      if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }

      return .number(number.doubleValue)

    case let text as String:
      return .string(text)

    case let date as Date:
      return .string(isoText(of: date))

    case let items as [Any]:
      var values: [ResultValue] = []

      values.reserveCapacity(items.count)

      for item in items { values.append(try walk(item, depth: depth + 1, budget: &budget)) }

      return .array(values)

    case let fields as [String: Any]:
      var values: [String: ResultValue] = [:]

      for (key, item) in fields { values[key] = try walk(item, depth: depth + 1, budget: &budget) }

      return .object(values)

    default:
      throw .unsupported
    }
  }

  private static func isoText(of date: Date) -> String {
    let formatter = ISO8601DateFormatter()

    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

    return formatter.string(from: date)
  }
}

/// The JavaScript that wraps a controller's script.
///
/// The wrapper checks the frame inside the same call and before the body runs, so the check cannot
/// race a navigation. A controller-world run checks the token the frame reporter keeps in that
/// world, which page script cannot read. A page-world run checks the frame's origin, which page
/// script cannot override. The body runs inside its own async function, so `return` and `await` work.
///
/// The result is copied into JSON text, and the call returns that string. WebKit therefore never
/// converts an object the page built, which a hostile page could make crash it. The copier is made
/// from builtins captured before any page script runs. A page-world run takes it from a function a
/// document-start user script defined, under a name that is never writable or configurable. An
/// isolated run builds it in the isolated world, which the page cannot reach. The copier reads a
/// page object only through those captured builtins, and writes only strings it built itself.
enum ScriptWrapper {
  /// Raised as plain strings, since a page can replace `Error`. The tab tells its own refusals
  /// from the page's exceptions by these.
  static let refusalPrefix = "uniterm-result:"
  static let frameChanged = "uniterm-frame:changed"

  /// Starts the text a page-world run returns on a document that has no copier. The copier's own
  /// JSON text never starts with a letter other than the words `true`, `false`, and `null`, so the
  /// prefix cannot be mistaken for it. After it come one tag letter and the value as text: `z` for
  /// null or undefined, `b0` or `b1`, `n` and a number, or `s` and the string.
  static let primitivePrefix = "uniterm-primitive:"

  /// The source of a function that returns the copier. It runs once per document in the page world,
  /// at document start, and once per call in the isolated world.
  static let copierFactory = """
    (function () {
      var uncurry = Function.prototype.bind.bind(Function.prototype.call);
      var isArray = Array.isArray;
      var keys = Object.keys;
      var quote = JSON.stringify;
      var dateTime = uncurry(Date.prototype.getTime);
      var dateISO = uncurry(Date.prototype.toISOString);
      var setAdd = uncurry(WeakSet.prototype.add);
      var setDelete = uncurry(WeakSet.prototype.delete);
      var setHas = uncurry(WeakSet.prototype.has);
      var NewSet = WeakSet;
      var nodeType = null;
      try {
        nodeType = uncurry(Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get);
      } catch (error) {}
      return function (value, limit, maxDepth, maxValues) {
        var values = 0;
        var chars = 0;
        var stack = new NewSet();
        function fail(kind) { throw '\(refusalPrefix)' + kind; }
        function isNode(x) {
          if (nodeType === null) { return false; }
          try { nodeType(x); return true; } catch (error) { return false; }
        }
        function walk(x, depth) {
          if (depth > maxDepth) { fail('deep'); }
          if (++values > maxValues) { fail('large'); }
          if (x === null || x === undefined) { return 'null'; }
          var kind = typeof x;
          if (kind === 'boolean') { return x ? 'true' : 'false'; }
          if (kind === 'number') {
            if (x !== x) { return '"NaN"'; }
            if (x === Infinity) { return '"Infinity"'; }
            if (x === -Infinity) { return '"-Infinity"'; }
            if (x === 0 && 1 / x < 0) { return '-0.0'; }
            return '' + x;
          }
          if (kind === 'string') {
            chars += x.length;
            if (chars > limit) { fail('large'); }
            return quote(x);
          }
          if (kind !== 'object') { fail('unsupported'); }
          if (isNode(x)) { fail('unsupported'); }
          if (setHas(stack, x)) { fail('cycle'); }
          var time = 0;
          var isDate = true;
          try { time = dateTime(x); } catch (error) { isDate = false; }
          if (isDate) {
            if (time !== time) { return 'null'; }
            return quote(dateISO(x));
          }
          setAdd(stack, x);
          var text = '';
          if (isArray(x)) {
            var length = x.length;
            if (typeof length !== 'number' || !(length >= 0)) { fail('unsupported'); }
            if (length > maxValues) { fail('large'); }
            for (var index = 0; index < length; index++) {
              var item = x[index];
              var itemType = typeof item;
              if (itemType === 'bigint') { fail('unsupported'); }
              var piece = itemType === 'function' || itemType === 'symbol' ? 'null' : walk(item, depth + 1);
              text = text + (index > 0 ? ',' : '') + piece;
            }
            text = '[' + text + ']';
          } else {
            var names = keys(x);
            var first = true;
            for (var position = 0; position < names.length; position++) {
              var name = names[position];
              var field = x[name];
              var fieldType = typeof field;
              if (fieldType === 'undefined' || fieldType === 'function' || fieldType === 'symbol') {
                continue;
              }
              chars += name.length;
              if (chars > limit) { fail('large'); }
              text = text + (first ? '' : ',') + quote(name) + ':' + walk(field, depth + 1);
              first = false;
            }
            text = '{' + text + '}';
          }
          setDelete(stack, x);
          return text;
        }
        return walk(value, 0);
      };
    })()
    """

  /// The user script that defines the copier in the page world, at document start in every frame,
  /// before any page script runs. The property is neither writable nor configurable, so the page can
  /// find it and call it and can never replace it.
  static func definition(named name: String) -> String {
    """
    (function () {
      try {
        Object.defineProperty(window, '\(name)', {
          value: \(copierFactory), writable: false, configurable: false, enumerable: false
        });
      } catch (error) {}
    })();
    """
  }

  /// The body of a call.
  ///
  /// - Parameters:
  ///   - source: The controller's script. It runs as the body of an async function.
  ///   - resultLimit: The most characters of strings the copy holds before it refuses.
  ///   - world: Where the call runs. A page-world call finds the copier under `copierName`.
  ///   - copierName: The name the page-world copier was defined under.
  static func body(source: String, resultLimit: Int, world: ScriptWorld, copierName: String)
    -> String
  {
    let copier =
      world == .page ? "window['\(copierName)']" : copierFactory

    let withoutCopier = world == .page ? primitiveFallback(resultLimit: resultLimit) : ""

    return """
      if (typeof __uniterm_token === 'string' && window.unitermFrameToken !== __uniterm_token) {
        throw '\(frameChanged)';
      }
      if (typeof __uniterm_origin === 'string' && location.origin !== __uniterm_origin) {
        throw '\(frameChanged)';
      }
      var __uniterm_value = await (async function () {
      \(source)
      })();
      var __uniterm_copy = \(copier);
      if (typeof __uniterm_copy !== 'function') {
      \(withoutCopier)
      }
      return __uniterm_copy(
        __uniterm_value, \(resultLimit), \(ResultText.maxDepth), \(ScriptResult.maxValues));
      """
  }

  /// The expression of a synchronous call, for the private evaluate that takes an expression and
  /// does not await. The source runs as the body of a function and its return value is copied as in
  /// `body`. A promise copies as an empty object, so a script that needs `await` uses run-script.
  static func synchronousExpression(
    source: String, resultLimit: Int, world: ScriptWorld, copierName: String
  ) -> String {
    let copier = world == .page ? "window['\(copierName)']" : copierFactory
    let withoutCopier = world == .page ? primitiveFallback(resultLimit: resultLimit) : ""

    return """
      (function () {
      var __uniterm_value = (function () {
      \(source)
      })();
      var __uniterm_copy = \(copier);
      if (typeof __uniterm_copy !== 'function') {
      \(withoutCopier)
      }
      return __uniterm_copy(
        __uniterm_value, \(resultLimit), \(ResultText.maxDepth), \(ScriptResult.maxValues));
      })()
      """
  }

  /// What a page-world run does on a document with no copier, which is a document that loaded
  /// before the controller owned the tab. The copier's builtins were captured before any page
  /// script ran, and there is nothing like that to lean on here.
  ///
  /// So the run touches no builtin the page can replace. It tests the result with `typeof`, which
  /// no page code can change. It joins a primitive to a tag with `+`, which converts a primitive
  /// without calling a method. It reads `length` only on a primitive string, whose length the page
  /// cannot patch. A wrapper object such as `new String` and a Proxy are objects to `typeof`, so
  /// they are refused. The call returns a string it built, and never a page object.
  private static func primitiveFallback(resultLimit: Int) -> String {
    """
        var __uniterm_kind = typeof __uniterm_value;
        if (__uniterm_value === null || __uniterm_kind === 'undefined') {
          return '\(primitivePrefix)z';
        }
        if (__uniterm_kind === 'boolean') {
          return '\(primitivePrefix)' + (__uniterm_value ? 'b1' : 'b0');
        }
        if (__uniterm_kind === 'number') {
          if (__uniterm_value === 0 && 1 / __uniterm_value < 0) { return '\(primitivePrefix)n-0'; }
          return '\(primitivePrefix)n' + __uniterm_value;
        }
        if (__uniterm_kind === 'string') {
          if (__uniterm_value.length > \(resultLimit)) { throw '\(refusalPrefix)large'; }
          return '\(primitivePrefix)s' + __uniterm_value;
        }
        throw '\(refusalPrefix)unavailable';
    """
  }
}
