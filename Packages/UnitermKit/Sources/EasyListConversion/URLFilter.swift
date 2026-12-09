import ListWire

/// Why a filter is left out, and what that does to the other rules.
struct Skip: Error {
  /// How far a skipped filter reaches. An inert one changes no other rule. An unbounded exception
  /// leaves a block active that the filter meant to lift, and the effect cannot be bounded.
  enum Effect {
    case inert
    case unbounded
  }

  let reason: SkipReason
  let effect: Effect

  init(_ reason: SkipReason, _ effect: Effect = .inert) {
    self.reason = reason
    self.effect = effect
  }
}

/// Turns an Adblock-style address pattern into the regular expression subset WebKit compiles.
///
/// One url-filter that is outside the subset fails the compile of the whole list, so this writes
/// only literals, `.`, `*`, `+`, `?`, one optional group, and character classes. It never writes
/// an alternation, a counted repeat, or a character past ASCII.
enum URLFilter {
  struct Built {
    let regex: String

    /// The host a `||host` pattern is anchored to, when it names one.
    let anchoredHost: String?

    /// The same pattern for an address that ends where the last separator would stand. A separator
    /// also matches the end of the address, and the class cannot say so. It is set only for a
    /// pattern that ends in a separator other than the one after a host.
    let atEnd: String?

    /// Every expression the pattern needs, the first one being `regex`.
    var all: [String] { [regex] + (atEnd.map { [$0] } ?? []) }
  }

  /// A character that ends the host in a `||host` pattern.
  private static let hostEnd: Set<Character> = ["^", "/", ":", "*", "?", "|", "$"]

  /// The class a separator stands for, after the first one that ends a host.
  private static let separator = "[^a-zA-Z0-9_.%-]"

  static func build(pattern: String, matchCase: Bool) throws(Skip) -> Built {
    for scalar in pattern.unicodeScalars where scalar.value <= 0x20 || scalar.value >= 0x7F {
      throw Skip(.patternCharacters)
    }

    var body = Substring(matchCase ? pattern : pattern.lowercased())
    var anchoredHost = false
    var anchoredStart = false
    var anchoredEnd = false

    if body.hasPrefix("||") {
      anchoredHost = true
      body = body.dropFirst(2)
    } else if body.hasPrefix("|") {
      anchoredStart = true
      body = body.dropFirst()
    }

    if body.hasSuffix("|") {
      anchoredEnd = true
      body = body.dropLast()
    }

    var host: String?

    if anchoredHost {
      let name = String(body.prefix { !hostEnd.contains($0) })

      host = Domain.normalized(name)
    }

    var regex = ""
    var sawSlash = false
    var sawSeparator = false

    for character in body {
      switch character {
      case "*":
        if !regex.hasSuffix(".*") { regex += ".*" }

      case "^":
        if anchoredHost, !sawSlash, !sawSeparator {
          regex += "[:/]"
        } else {
          regex += separator
        }

        sawSeparator = true

      case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|":
        regex += "\\" + String(character)

      default:
        if character == "/" { sawSlash = true }

        regex.append(character)
      }
    }

    if !anchoredHost, !anchoredStart {
      while regex.hasPrefix(".*") { regex.removeFirst(2) }
    }

    if !anchoredEnd {
      while regex.hasSuffix(".*") { regex.removeLast(2) }
    }

    var atEnd: String?

    if !anchoredEnd, regex.hasSuffix(separator), regex.count > separator.count {
      atEnd = String(regex.dropLast(separator.count)) + "$"
    }

    var prefix = ""

    if anchoredHost {
      prefix = "^[^:]+://([^/]+\\.)?"
    } else if anchoredStart {
      prefix = "^"
    }

    regex = prefix + regex
    atEnd = atEnd.map { prefix + $0 }

    if anchoredEnd { regex += "$" }

    if regex.isEmpty { regex = ".*" }

    return Built(regex: regex, anchoredHost: host, atEnd: atEnd)
  }
}

enum Domain {
  /// A domain WebKit can match: lowercase ASCII letters, digits, dots, and hyphens. An entity such
  /// as `example.*`, a name past ASCII, and a name with a path are not one.
  static func normalized(_ name: String) -> String? {
    let lowered = name.lowercased()

    guard let first = lowered.unicodeScalars.first, first != ".", first != "-",
      !lowered.hasSuffix("."),
      lowered.unicodeScalars.allSatisfy({
        ($0.value >= 0x61 && $0.value <= 0x7A) || ($0.value >= 0x30 && $0.value <= 0x39)
          || $0 == "." || $0 == "-"
      })
    else { return nil }

    return lowered
  }

  /// Whether one domain is the other or a subdomain of it, in either direction.
  static func overlap(_ first: String, _ second: String) -> Bool {
    first == second || first.hasSuffix("." + second) || second.hasSuffix("." + first)
  }
}
