/// One WebKit content rule, before it is written. The writer owns the bytes, so the output does not
/// move with Foundation's own JSON escaping or key order.
struct Rule: Hashable {
  enum Action: Hashable {
    case block
    case ignorePreviousRules
    case hide(selector: String)
  }

  var urlFilter: String
  var caseSensitive = false
  var resourceTypes: [String]?
  var loadType: String?
  var childFrameOnly = false
  var ifTopURL: [String] = []
  var ifDomains: [String] = []
  var unlessDomains: [String] = []
  var action: Action

  /// The rule as compact JSON. Keys come in one fixed order.
  var json: String {
    var text = "{\"trigger\":{\"url-filter\":" + RuleJSON.string(urlFilter)

    if caseSensitive { text += ",\"url-filter-is-case-sensitive\":true" }

    if let resourceTypes {
      text += ",\"resource-type\":" + RuleJSON.array(resourceTypes)
    }

    if let loadType { text += ",\"load-type\":[\"\(loadType)\"]" }

    if childFrameOnly { text += ",\"load-context\":[\"child-frame\"]" }

    if !ifTopURL.isEmpty { text += ",\"if-top-url\":" + RuleJSON.array(ifTopURL) }

    if !ifDomains.isEmpty {
      text += ",\"if-domain\":" + RuleJSON.array(ifDomains.map { "*" + $0 })
    }

    if !unlessDomains.isEmpty {
      text += ",\"unless-domain\":" + RuleJSON.array(unlessDomains.map { "*" + $0 })
    }

    text += "},\"action\":{\"type\":"

    switch action {
    case .block:
      text += "\"block\""

    case .ignorePreviousRules:
      text += "\"ignore-previous-rules\""

    case .hide(let selector):
      text += "\"css-display-none\",\"selector\":" + RuleJSON.string(selector)
    }

    return text + "}}"
  }
}

/// The few JSON pieces the converter writes by hand.
enum RuleJSON {
  /// A JSON string. Quotes, backslashes, and control characters are escaped. Other characters
  /// stay as they are, in UTF-8.
  static func string(_ value: String) -> String {
    var text = "\""

    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": text += "\\\""
      case "\\": text += "\\\\"
      case "\n": text += "\\n"
      case "\r": text += "\\r"
      case "\t": text += "\\t"

      case _ where scalar.value < 0x20 || scalar.value == 0x7F:
        let hex = String(scalar.value, radix: 16)

        text += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex

      default:
        text.unicodeScalars.append(scalar)
      }
    }

    return text + "\""
  }

  static func array(_ values: [String]) -> String {
    "[" + values.map(string).joined(separator: ",") + "]"
  }
}
