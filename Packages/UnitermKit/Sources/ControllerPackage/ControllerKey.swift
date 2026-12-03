import Foundation

/// Why a key spelling is not one uniterm reads.
public struct ControllerKeyError: Error, Equatable, CustomStringConvertible, Sendable {
  public let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// A key a controller binds to a command, as one keyword spells it.
///
/// A spelling is the modifiers, each followed by a hyphen, then the key. The modifiers come in a
/// fixed order, `cmd`, `ctrl`, `opt`, `shift`, so `:cmd-shift-g` is Command-Shift-G. A letter, a
/// digit, and `- = . /` spell themselves, and `:cmd--` is Command-Minus. Any other key has a name:
/// `:space`, `:return`, `:page-down`, `:f5`, `:left-bracket`. The modifiers are a closed set, so a
/// trailing hyphen after one never reads as part of a name.
///
/// Two spellings of one key are one key. Modifiers may come in any order, a letter's case folds into
/// Shift, and a shifted symbol is its base key with Shift, so `:cmd-right-brace` and
/// `:cmd-shift-right-bracket` are equal. A key's stored spelling is the canonical one, and a
/// canonical spelling never changes meaning. A build that folds keys another way moves the
/// permission kind's edition, so an old approval asks again.
public struct ControllerKey: Hashable, Comparable, Sendable {
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
      self.rawValue = rawValue
    }

    public static let command = Modifiers(rawValue: 1)
    public static let control = Modifiers(rawValue: 2)
    public static let option = Modifiers(rawValue: 4)
    public static let shift = Modifiers(rawValue: 8)
  }

  public let modifiers: Modifiers

  /// The key as a key chord holds it, folded: a lowercase letter, a base symbol, or a function key's
  /// character.
  public let base: String

  /// The longest spelling, in UTF-8 bytes, a declaration may hold.
  public static let maxSpellingBytes = 48

  /// Folds a key and its modifiers as a menu item's key chord does, then checks that the key has a
  /// spelling.
  public init(key: String, modifiers: Modifiers = []) throws(ControllerKeyError) {
    var flags = modifiers
    var folded = key == "\u{7F}" ? "\u{8}" : key

    if folded == "\u{19}" {
      folded = "\t"
      flags.insert(.shift)
    } else if let base = Self.shiftedSymbols[folded] {
      folded = base
      flags.insert(.shift)
    } else {
      let lower = folded.lowercased()

      if lower != folded {
        folded = lower
        flags.insert(.shift)
      }
    }

    guard folded.unicodeScalars.count == 1, Self.isSpellable(folded) else {
      throw ControllerKeyError("the key \(Self.shown(key)) has no spelling uniterm reads")
    }

    self.modifiers = flags
    base = folded
  }

  /// Reads a keyword's text, without its colon. A refusal writes the key with `sigil` before it,
  /// which is the colon a Janet keyword has. A caller whose keys are plain strings passes none.
  public init(spelling: String, sigil: String = ":") throws(ControllerKeyError) {
    guard !spelling.isEmpty, spelling.utf8.count <= Self.maxSpellingBytes else {
      throw ControllerKeyError(
        "a key's spelling is at most \(Self.maxSpellingBytes) bytes, such as \(sigil)cmd-shift-g")
    }

    var rest = Substring(spelling)
    var flags: Modifiers = []

    reading: while true {
      for (name, flag) in Self.modifierSpellings {
        let prefix = name + "-"

        guard rest.hasPrefix(prefix), rest.count > prefix.count else { continue }

        guard !flags.contains(flag) else {
          throw ControllerKeyError("the key \(sigil)\(spelling) names \(name) twice")
        }

        flags.insert(flag)
        rest = rest.dropFirst(prefix.count)

        continue reading
      }

      break
    }

    if let named = Self.namedKeys[String(rest)] {
      try self.init(key: named, modifiers: flags)

      return
    }

    guard rest.unicodeScalars.count == 1, Self.isLiteral(String(rest)) else {
      throw ControllerKeyError(
        "the key \(sigil)\(spelling) is not one uniterm reads. Spell a modifier as cmd-, ctrl-, "
          + "opt-, or shift-, then a letter, a digit, or a name such as space, return, page-down, "
          + "f5, or left-bracket")
    }

    try self.init(key: String(rest), modifiers: flags)
  }

  /// The canonical spelling, without a colon.
  public var spelling: String {
    var text = ""

    for (name, flag) in Self.modifierNames where modifiers.contains(flag) { text += name + "-" }

    return text + (Self.names[base] ?? base)
  }

  public static func < (lhs: ControllerKey, rhs: ControllerKey) -> Bool {
    lhs.spelling < rhs.spelling
  }

  /// The modifiers in the order a spelling writes them. Each name also has aliases the reader
  /// takes.
  private static let modifierNames: [(String, Modifiers)] = [
    ("cmd", .command), ("ctrl", .control), ("opt", .option), ("shift", .shift),
  ]

  /// Every name the reader takes for a modifier, the canonical ones and their aliases.
  private static let modifierSpellings: [(String, Modifiers)] =
    modifierNames + [
      ("command", .command), ("control", .control), ("option", .option), ("alt", .option),
    ]

  private static let shiftedSymbols: [String: String] = [
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9",
    ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",",
    ">": ".", "?": "/", "~": "`",
  ]

  /// The characters that spell themselves. Each is a letter, a digit, or a symbol a Janet keyword
  /// may hold. The shifted ones fold to their base key.
  private static let literalSymbols: Set<String> = Set(
    "!$%&*+-./:<=>?@^_".map { String($0) })

  /// The names for the keys a keyword cannot spell, and for the function and navigation keys.
  private static let namedKeys: [String: String] = {
    var table: [String: String] = [
      "space": " ", "return": "\r", "enter": "\u{3}", "tab": "\t", "escape": "\u{1B}",
      "delete": "\u{8}", "forward-delete": "\u{F728}", "insert": "\u{F727}", "up": "\u{F700}",
      "down": "\u{F701}", "left": "\u{F702}", "right": "\u{F703}", "home": "\u{F729}",
      "end": "\u{F72B}", "page-up": "\u{F72C}", "page-down": "\u{F72D}",
      "left-bracket": "[", "right-bracket": "]", "left-paren": "(", "right-paren": ")",
      "left-brace": "{", "right-brace": "}", "comma": ",", "semicolon": ";", "quote": "'",
      "double-quote": "\"", "backtick": "`", "tilde": "~", "backslash": "\\", "pipe": "|",
      "hash": "#",
    ]

    for number in 1...20 {
      table["f\(number)"] = String(UnicodeScalar(0xF703 + number)!)
    }

    return table
  }()

  /// The canonical name of each key that has one. A shifted symbol is never here, since it folds
  /// to its base key before it is named.
  private static let names: [String: String] = {
    var table: [String: String] = [:]
    let canonical: Set<String> = Set([
      "space", "return", "enter", "tab", "escape", "delete", "forward-delete", "insert", "up",
      "down", "left", "right", "home", "end", "page-up", "page-down", "left-bracket",
      "right-bracket", "comma", "semicolon", "quote", "backtick", "backslash",
    ]).union((1...20).map { "f\($0)" })

    for name in canonical { table[namedKeys[name]!] = name }

    return table
  }()

  /// True for a character that spells itself: a lowercase letter, a digit, a literal symbol, or a
  /// letter outside ASCII.
  private static func isLiteral(_ text: String) -> Bool {
    guard let scalar = text.unicodeScalars.first else { return false }

    if scalar.isASCII {
      return (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A) || literalSymbols.contains(text)
    }

    return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
  }

  /// True when a folded key has a canonical spelling.
  private static func isSpellable(_ folded: String) -> Bool {
    if names[folded] != nil { return true }

    guard let scalar = folded.unicodeScalars.first else { return false }

    if scalar.isASCII {
      let letter = scalar.value >= 0x61 && scalar.value <= 0x7A
      let digit = scalar.value >= 0x30 && scalar.value <= 0x39

      return letter || digit || folded == "-" || folded == "=" || folded == "." || folded == "/"
    }

    return isLiteral(folded)
  }

  private static func shown(_ key: String) -> String {
    let text = key.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")

    return text.isEmpty ? "(empty)" : text
  }
}
