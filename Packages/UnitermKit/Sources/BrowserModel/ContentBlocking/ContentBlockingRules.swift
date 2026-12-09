import CryptoKit
import Foundation

/// A rule list that passed the checks the browser makes before WebKit sees it.
public struct ValidatedRuleList: Equatable, Sendable {
  /// The list as text for the compile call. It is the source with the exemption for top-frame
  /// documents added. The byte count, rule count, and hash describe the source alone.
  public let text: String
  public let byteCount: Int
  public let ruleCount: Int

  /// The SHA-256 of the bytes, in lowercase hexadecimal.
  public let hash: String
}

/// The checks on a list's bytes. They run off the main thread, since parsing a list the size of
/// the bound takes tens of milliseconds.
///
/// The checks are shallow on purpose. They catch a file that is not a list of rules and a list
/// that is too big. WebKit's compile owns the rest and reports its own error for a rule it cannot
/// take.
public enum ContentBlockingRules {
  public static func validate(_ data: Data) throws(ContentBlockingError) -> ValidatedRuleList {
    guard !data.isEmpty else { throw .empty }

    guard data.count <= ContentBlockingBounds.maxListBytes else {
      throw .tooLarge(bytes: data.count)
    }

    guard let text = String(data: data, encoding: .utf8) else { throw .notUTF8 }

    let parsed: Any

    do {
      parsed = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw .invalidJSON(describe(error))
    }

    guard let rules = parsed as? [Any] else { throw .notARuleList("the top level is not a list") }

    guard !rules.isEmpty else { throw .notARuleList("the list holds no rules") }

    guard rules.count <= ContentBlockingBounds.maxRules else { throw .tooManyRules(rules.count) }

    for (index, rule) in rules.enumerated() {
      guard let rule = rule as? [String: Any],
        let trigger = rule["trigger"] as? [String: Any], trigger["url-filter"] is String,
        let action = rule["action"] as? [String: Any], action["type"] is String
      else {
        throw .notARuleList(
          "rule \(index + 1) has no trigger with a url-filter, or no action with a type")
      }
    }

    return ValidatedRuleList(
      text: try compileText(rules: rules, text: text), byteCount: data.count,
      ruleCount: rules.count, hash: hexDigest(of: data))
  }

  /// The version of the text a list is compiled from. It is part of the compiled name, so a copy
  /// compiled from other text is never reused.
  public static let compileFormat = 1

  /// The rule that stops a list's blocks from reaching a page's own document. WebKit matches a
  /// rule that names no resource type against the top document too, and against a pop-up's. So
  /// without it a bare rule would stop a page from loading as the top document. Filter lists mean
  /// such a rule for what the page asks for.
  ///
  /// `ignore-previous-rules` reaches the rules of its own list, and every kind of rule in it, so a
  /// hiding rule that stood before it would lose to it on the same page. Hiding rules from before
  /// the last `block` therefore move to just after the rule. A rule that names a resource type
  /// does not reach hiding, and the hiding lifts of a list have no type, so the converter keeps
  /// them apart from the blocks with a condition on the page address instead of with order.
  public static let topDocumentExemption =
    #"{"trigger":{"url-filter":".*","resource-type":["document","popup"],"#
    + #""load-context":["top-frame"]},"action":{"type":"ignore-previous-rules"}}"#

  /// The text WebKit compiles for the list `text`, whose parsed rules are `rules`, or `text` when
  /// no rule blocks. Each rule keeps the bytes it was written with, so a rule that the check and
  /// WebKit might read differently, such as one that repeats a key, reaches WebKit as written.
  static func compileText(rules: [Any], text: String) throws(ContentBlockingError) -> String {
    func action(_ rule: Any) -> String? {
      ((rule as? [String: Any])?["action"] as? [String: Any])?["type"] as? String
    }

    guard let last = rules.lastIndex(where: { action($0) == "block" }) else { return text }

    let bytes = Array(text.utf8)
    let spans = elementSpans(of: bytes)

    guard spans.count == rules.count else {
      throw .notARuleList("the list could not be prepared for the compile")
    }

    func hides(_ index: Int) -> Bool { action(rules[index]) == "css-display-none" }

    var order: [ArraySlice<UInt8>] = []

    for index in 0...last where !hides(index) { order.append(bytes[spans[index]]) }

    order.append(ArraySlice(Array(topDocumentExemption.utf8)))

    for index in 0...last where hides(index) { order.append(bytes[spans[index]]) }

    for index in (last + 1)..<spans.count { order.append(bytes[spans[index]]) }

    var result: [UInt8] = [UInt8(ascii: "[")]

    for (position, slice) in order.enumerated() {
      if position > 0 { result.append(UInt8(ascii: ",")) }

      result.append(contentsOf: slice)
    }

    result.append(UInt8(ascii: "]"))

    return String(decoding: result, as: UTF8.self)
  }

  /// The byte range of each element of the top-level array in `bytes`, trimmed of white space. The
  /// bytes have already parsed as JSON, so the scan only has to follow strings and nesting.
  static func elementSpans(of bytes: [UInt8]) -> [Range<Int>] {
    var spans: [Range<Int>] = []
    var depth = 0
    var inString = false
    var escaped = false
    var start: Int?
    var end = 0

    func close() {
      if let begin = start, end > begin { spans.append(begin..<end) }

      start = nil
    }

    for (index, byte) in bytes.enumerated() {
      if inString {
        if escaped {
          escaped = false
        } else if byte == UInt8(ascii: "\\") {
          escaped = true
        } else if byte == UInt8(ascii: "\"") {
          inString = false
        }

        end = index + 1
        continue
      }

      switch byte {
      case UInt8(ascii: "\""):
        inString = true

        if depth >= 1, start == nil { start = index }

        end = index + 1

      case UInt8(ascii: "["), UInt8(ascii: "{"):
        depth += 1

        if depth >= 2, start == nil { start = index }

        if depth >= 2 { end = index + 1 }

      case UInt8(ascii: "]"), UInt8(ascii: "}"):
        if depth == 1 { close() }

        if depth >= 2 { end = index + 1 }

        depth -= 1

      case UInt8(ascii: ","):
        if depth == 1 { close() } else { end = index + 1 }

      case 0x20, 0x09, 0x0A, 0x0D:
        break

      default:
        if depth >= 1, start == nil { start = index }

        end = index + 1
      }
    }

    return spans
  }

  public static func hexDigest(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// A name for a list from the file it came from, with the extension, leading dots, and control
  /// characters removed and the length bounded.
  public static func displayName(fromFile name: String) -> String {
    let stem = (name as NSString).deletingPathExtension

    let cleaned = String(
      stem.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    ).trimmingCharacters(in: .whitespaces).drop(while: { $0 == "." })

    guard !cleaned.isEmpty else { return "Imported list" }

    return String(cleaned.prefix(ContentBlockingBounds.maxNameLength))
  }

  private static func describe(_ error: any Error) -> String {
    let message = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String

    return message ?? "it could not be parsed"
  }
}
