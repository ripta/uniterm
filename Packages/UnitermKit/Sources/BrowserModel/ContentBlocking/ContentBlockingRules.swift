import CryptoKit
import Foundation

/// A rule list that passed the checks the browser makes before WebKit sees it.
public struct ValidatedRuleList: Equatable, Sendable {
  /// The list as text, for the compile call.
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
      text: text, byteCount: data.count, ruleCount: rules.count, hash: hexDigest(of: data))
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
