/// Decides whether a hiding selector is plain CSS that WebKit takes. One selector WebKit cannot
/// parse fails the whole list, so this accepts only a small, known set of forms and leaves
/// procedural and extended syntax out.
enum SelectorCheck {
  /// The pseudo-classes written plainly in a stylesheet. A name outside this set is left out.
  private static let pseudoClasses: Set<String> = [
    "first-child", "last-child", "only-child", "first-of-type", "last-of-type", "only-of-type",
    "nth-child", "nth-of-type", "nth-last-child", "nth-last-of-type", "not", "empty", "root",
  ]

  static func isPlain(_ selector: String) -> Bool {
    guard !selector.isEmpty, selector.utf8.count <= 2000 else { return false }

    var outside = ""
    var quote: Character?

    for character in selector {
      if let open = quote {
        if character == open { quote = nil }

        continue
      }

      if character == "\"" || character == "'" {
        quote = character
        outside.append("S")
        continue
      }

      outside.append(character)
    }

    guard quote == nil else { return false }

    for scalar in outside.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
      return false
    }

    if outside.contains("\\") || outside.contains("/*") || outside.contains("{")
      || outside.contains("}") || outside.contains(";") || outside.contains("@")
    {
      return false
    }

    guard let first = outside.first, first != "+", first != ">", first != "~", first != ",",
      let last = outside.last, last != ">", last != "+", last != "~", last != ","
    else { return false }

    var depthRound = 0
    var depthSquare = 0

    for character in outside {
      switch character {
      case "(": depthRound += 1
      case ")": depthRound -= 1
      case "[": depthSquare += 1
      case "]": depthSquare -= 1
      default: break
      }

      if depthRound < 0 || depthSquare < 0 { return false }
    }

    guard depthRound == 0, depthSquare == 0 else { return false }

    var index = outside.startIndex

    while index < outside.endIndex {
      if outside[index] == ":" {
        var cursor = outside.index(after: index)

        if cursor < outside.endIndex, outside[cursor] == ":" { return false }

        var name = ""

        while cursor < outside.endIndex,
          outside[cursor].isLetter || outside[cursor] == "-"
        {
          name.append(outside[cursor])
          cursor = outside.index(after: cursor)
        }

        guard pseudoClasses.contains(name) else { return false }

        let hasArguments = cursor < outside.endIndex && outside[cursor] == "("
        let takesArguments = name.hasPrefix("nth-") || name == "not"

        guard hasArguments == takesArguments else { return false }

        index = cursor
        continue
      }

      index = outside.index(after: index)
    }

    return true
  }
}
