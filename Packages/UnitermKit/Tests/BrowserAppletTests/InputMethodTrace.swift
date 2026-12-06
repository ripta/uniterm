import AppKit
import ObjectiveC
import WebKit

/// Counts, while one test runs, what happens to each key between the web view and the page's
/// process. A typed-text test that loses the end of its burst prints this, so the failure names
/// the step the lost keys stopped at.
///
/// WebKit takes one of two paths for a key. While it does not yet know that the focused element
/// takes text, it sends the key straight to the page. It learns that from the page's process a
/// moment after the click that focused the field. From then on it hands every key to the input
/// method first, and sends it on only once the input method answers. A burst typed right after a
/// click takes the first path, and the same burst 20 to 30 ms later takes the second. Zero keys
/// asked means the first path.
///
/// It replaces two methods of system classes for the test's length, and puts them back. Both are
/// looked up by name and checked by their type encoding, and a system without them traces nothing.
/// WebKit logs no key at a level a system build keeps, so nothing else in the process sees these
/// steps.
///
/// It cannot see the page's process. A key the input method answered and the page never saw
/// stopped in WebKit's own queue to that process.
final class InputMethodTrace: @unchecked Sendable {
  private typealias Completion = @convention(block) (Bool) -> Void
  private typealias Handle = @convention(c) (AnyObject, Selector, NSEvent, Completion?) -> Void
  private typealias Insert = @convention(c) (AnyObject, Selector, AnyObject, NSRange) -> Void

  private struct Asked {
    let key: String
    let at: ContinuousClock.Instant
    var answered: Duration?
  }

  private struct Replaced {
    let method: Method
    let original: IMP
    let replacement: IMP
  }

  private let lock = NSLock()
  private var asked: [Asked] = []
  private var inserted = 0
  private var replaced: [Replaced] = []

  private static let handleName = "handleEventByInputMethod:completionHandler:"
  private static let insertSelector = NSSelectorFromString("insertText:replacementRange:")

  /// Starts counting. `remove` must run before the test ends.
  init() {
    replaceHandle()
    replaceInsert()
  }

  func remove() {
    let all = lock.withLock { () -> [Replaced] in
      defer { replaced = [] }

      return replaced
    }

    for entry in all {
      method_setImplementation(entry.method, entry.original)
      imp_removeBlock(entry.replacement)
    }
  }

  var report: String {
    lock.withLock {
      guard replaced.count == 2 else {
        return
          "The input method trace found \(replaced.count) of its 2 methods, so it is not whole."
      }

      let now = ContinuousClock.now
      var lines: [String] = []

      for kind in ["keyDown", "keyUp"] {
        let matching = asked.filter { $0.key.hasPrefix(kind) }
        let answered = matching.filter { $0.answered != nil }.count

        lines.append(
          "The input method was asked about \(matching.count) \(kind) events and answered "
            + "\(answered).")
      }

      lines.append("The web view was handed text \(inserted) times.")

      let waiting = asked.filter { $0.answered == nil }.map {
        "\($0.key), asked \(Self.milliseconds($0.at.duration(to: now))) ms ago"
      }

      if !waiting.isEmpty { lines.append("Never answered: \(waiting.joined(separator: "; ")).") }

      if let slowest = asked.filter({ $0.answered != nil }).max(by: {
        ($0.answered ?? .zero) < ($1.answered ?? .zero)
      }) {
        lines.append(
          "The slowest answer was \(slowest.key), at "
            + "\(Self.milliseconds(slowest.answered ?? .zero)) ms.")
      }

      return lines.joined(separator: " ")
    }
  }

  private static func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components

    return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
  }

  private func replaceHandle() {
    let selector = NSSelectorFromString(Self.handleName)

    guard
      let method = class_getInstanceMethod(NSTextInputContext.self, selector),
      let encoding = method_getTypeEncoding(method), String(cString: encoding) == "v32@0:8@16@?24"
    else { return }

    let original = method_getImplementation(method)
    let call = unsafeBitCast(original, to: Handle.self)

    let block: @convention(block) (AnyObject, NSEvent, Completion?) -> Void = {
      [weak self] context, event, completion in
      let index = self?.noteAsked(event)

      call(context, selector, event) { handled in
        if let index { self?.noteAnswered(index) }

        completion?(handled)
      }
    }

    let replacement = imp_implementationWithBlock(block)

    method_setImplementation(method, replacement)
    lock.withLock {
      replaced.append(Replaced(method: method, original: original, replacement: replacement))
    }
  }

  private func replaceInsert() {
    guard
      let method = class_getInstanceMethod(WKWebView.self, Self.insertSelector),
      let encoding = method_getTypeEncoding(method),
      String(cString: encoding) == "v40@0:8@16{_NSRange=QQ}24"
    else { return }

    let original = method_getImplementation(method)
    let call = unsafeBitCast(original, to: Insert.self)
    let selector = Self.insertSelector

    let block: @convention(block) (AnyObject, AnyObject, NSRange) -> Void = {
      [weak self] view, text, range in
      self?.lock.withLock { self?.inserted += 1 }

      call(view, selector, text, range)
    }

    let replacement = imp_implementationWithBlock(block)

    method_setImplementation(method, replacement)
    lock.withLock {
      replaced.append(Replaced(method: method, original: original, replacement: replacement))
    }
  }

  private func noteAsked(_ event: NSEvent) -> Int {
    let kind = event.type == .keyDown ? "keyDown" : event.type == .keyUp ? "keyUp" : "other"

    return lock.withLock {
      let typed = event.type == .keyDown || event.type == .keyUp ? event.characters ?? "" : ""

      asked.append(Asked(key: "\(kind) \(asked.count) \"\(typed)\"", at: .now, answered: nil))

      return asked.count - 1
    }
  }

  private func noteAnswered(_ index: Int) {
    lock.withLock {
      guard asked.indices.contains(index), asked[index].answered == nil else { return }

      asked[index].answered = asked[index].at.duration(to: .now)
    }
  }
}
