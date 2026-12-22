/// RFC 5321's `Mailbox` rule, from section 4.1.2, with the address literals of section 4.1.3 and
/// the length limits of section 4.5.3.1.
///
/// One forward pass over the bytes, with no backtracking. Every split is at the first byte that
/// the part before it cannot hold.
public enum MailboxGrammar {
  public enum Failure: Equatable, Sendable {
    case tooLong
    case localPartTooLong
    case notASCII
    case malformed
  }

  /// Why `text` is no mailbox, or nil when it is one.
  public static func failure(in text: String) -> Failure? {
    guard text.utf8.count <= FormLimits.maxEmailAddressBytes else { return .tooLong }

    let bytes = Array(text.utf8)

    guard bytes.allSatisfy({ $0 < 0x80 }) else { return .notASCII }

    guard let at = localPartEnd(bytes), at < bytes.count, bytes[at] == UInt8(ascii: "@") else {
      return .malformed
    }

    guard at <= FormLimits.maxEmailLocalPartBytes else { return .localPartTooLong }

    let domain = bytes[(at + 1)...]

    guard domain.first == UInt8(ascii: "[") else {
      return isDomain(domain) ? nil : .malformed
    }

    guard domain.count > 1, domain.last == UInt8(ascii: "]"),
      isLiteral(domain.dropFirst().dropLast())
    else { return .malformed }

    return nil
  }

  /// Where the local part ends, as a dot string or a quoted string, or nil when it is neither.
  private static func localPartEnd(_ bytes: [UInt8]) -> Int? {
    var at = 0

    guard bytes.first == UInt8(ascii: "\"") else {
      while true {
        let start = at

        while at < bytes.count, isAtomByte(bytes[at]) { at += 1 }

        guard at > start else { return nil }

        guard at < bytes.count, bytes[at] == UInt8(ascii: ".") else { return at }

        at += 1
      }
    }

    at = 1

    while at < bytes.count {
      if bytes[at] == UInt8(ascii: "\"") { return at + 1 }

      // A backslash quotes the printable byte or space after it.
      if bytes[at] == UInt8(ascii: "\\") {
        at += 1

        guard at < bytes.count else { return nil }
      }

      guard (0x20...0x7E).contains(bytes[at]) else { return nil }

      at += 1
    }

    return nil
  }

  private static func isAtomByte(_ byte: UInt8) -> Bool {
    ASCII.isLetterOrDigit(byte) || "!#$%&'*+-/=?^_`{|}~".utf8.contains(byte)
  }

  /// Labels of letters, digits, and inner hyphens, joined by single dots.
  private static func isDomain(_ bytes: ArraySlice<UInt8>) -> Bool {
    bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).allSatisfy {
      label in
      label.first.map(ASCII.isLetterOrDigit) == true
        && label.last.map(ASCII.isLetterOrDigit) == true && label.allSatisfy(isLabelByte)
    }
  }

  private static func isLabelByte(_ byte: UInt8) -> Bool {
    ASCII.isLetterOrDigit(byte) || byte == UInt8(ascii: "-")
  }

  /// What sits between the brackets: an IPv4 address, or a tag, a colon, and its content. The
  /// `IPv6` tag takes only an IPv6 address.
  private static func isLiteral(_ bytes: ArraySlice<UInt8>) -> Bool {
    guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")) else {
      return IPGrammar.isIPv4(bytes, allowsLeadingZeros: true)
    }

    let tag = bytes[..<colon]
    let content = bytes[(colon + 1)...]

    guard tag.last.map(ASCII.isLetterOrDigit) == true, tag.allSatisfy(isLabelByte) else {
      return false
    }

    if String(decoding: tag, as: UTF8.self).lowercased() == "ipv6" {
      return IPGrammar.isIPv6(content, .mail)
    }

    // `dcontent` is every printable byte but the space, the brackets, and the backslash.
    return !content.isEmpty
      && content.allSatisfy { (0x21...0x5A).contains($0) || (0x5E...0x7E).contains($0) }
  }
}

/// RFC 3986's `URI` rule, from section 3 and appendix A: a scheme is required, and a fragment is
/// allowed. It checks the grammar and nothing about what a scheme means.
///
/// One forward pass over each part, with no backtracking.
public enum URIGrammar {
  public enum Failure: Equatable, Sendable {
    case noScheme
    case notASCII
    case malformed
  }

  /// Why `text` is no URI, or nil when it is one.
  public static func failure(in text: String) -> Failure? {
    let bytes = Array(text.utf8)

    guard bytes.allSatisfy({ $0 < 0x80 }) else { return .notASCII }

    guard let first = bytes.first, ASCII.isLetter(first),
      let colon = bytes.firstIndex(where: { !isSchemeByte($0) }),
      bytes[colon] == UInt8(ascii: ":")
    else { return .noScheme }

    var rest = bytes[(colon + 1)...]

    // The first `#` starts the fragment, and the first `?` before it starts the query.
    for delimiter in [UInt8(ascii: "#"), UInt8(ascii: "?")] {
      guard let at = rest.firstIndex(of: delimiter) else { continue }

      guard holds(rest[(at + 1)...], { isPathByte($0) || $0 == UInt8(ascii: "?") }) else {
        return .malformed
      }

      rest = rest[..<at]
    }

    if rest.starts(with: "//".utf8) {
      let hierarchy = rest.dropFirst(2)
      let end = hierarchy.firstIndex(of: UInt8(ascii: "/")) ?? hierarchy.endIndex

      guard isAuthority(hierarchy[..<end]) else { return .malformed }

      rest = hierarchy[end...]
    }

    return holds(rest, isPathByte) ? nil : .malformed
  }

  private static func isAuthority(_ bytes: ArraySlice<UInt8>) -> Bool {
    var host = bytes

    if let at = bytes.firstIndex(of: UInt8(ascii: "@")) {
      guard holds(bytes[..<at], { isNameByte($0) || $0 == UInt8(ascii: ":") }) else {
        return false
      }

      host = bytes[(at + 1)...]
    }

    let port: ArraySlice<UInt8>

    if host.first == UInt8(ascii: "[") {
      guard let close = host.firstIndex(of: UInt8(ascii: "]")),
        isIPLiteral(host[(host.startIndex + 1)..<close])
      else { return false }

      port = host[(close + 1)...]
    } else {
      let colon = host.firstIndex(of: UInt8(ascii: ":")) ?? host.endIndex

      guard holds(host[..<colon], isNameByte) else { return false }

      port = host[colon...]
    }

    guard let separator = port.first else { return true }

    return separator == UInt8(ascii: ":") && port.dropFirst().allSatisfy(ASCII.isDigit)
  }

  /// What sits between the brackets of a host: an IPv6 address, or an address of a later version.
  private static func isIPLiteral(_ bytes: ArraySlice<UInt8>) -> Bool {
    guard let first = bytes.first, first == UInt8(ascii: "v") || first == UInt8(ascii: "V") else {
      return IPGrammar.isIPv6(bytes, .uri)
    }

    let body = bytes.dropFirst()

    guard let dot = body.firstIndex(of: UInt8(ascii: ".")) else { return false }

    let version = body[..<dot]
    let address = body[(dot + 1)...]

    return !version.isEmpty && version.allSatisfy(ASCII.isHexDigit) && !address.isEmpty
      && address.allSatisfy { isNameByte($0) || $0 == UInt8(ascii: ":") }
  }

  /// Whether every byte is allowed or is part of a `%` and two hex digits.
  private static func holds(_ bytes: ArraySlice<UInt8>, _ allows: (UInt8) -> Bool) -> Bool {
    var at = bytes.startIndex

    while at < bytes.endIndex {
      if bytes[at] == UInt8(ascii: "%") {
        guard bytes.endIndex - at > 2, ASCII.isHexDigit(bytes[at + 1]),
          ASCII.isHexDigit(bytes[at + 2])
        else { return false }

        at += 3
      } else {
        guard allows(bytes[at]) else { return false }

        at += 1
      }
    }

    return true
  }

  private static func isSchemeByte(_ byte: UInt8) -> Bool {
    ASCII.isLetterOrDigit(byte) || "+-.".utf8.contains(byte)
  }

  /// The unreserved bytes and the sub-delimiters.
  private static func isNameByte(_ byte: UInt8) -> Bool {
    ASCII.isLetterOrDigit(byte) || "-._~!$&'()*+,;=".utf8.contains(byte)
  }

  /// A `pchar` or the slash between two segments.
  private static func isPathByte(_ byte: UInt8) -> Bool {
    isNameByte(byte) || ":@/".utf8.contains(byte)
  }
}

/// The IP addresses both rules write inside brackets. The two RFCs differ in how many groups may
/// stand beside a `::`, and in whether a number of an IPv4 address may start with a zero.
private enum IPGrammar {
  struct Rules {
    /// The most groups beside a `::`, with no IPv4 tail and with one.
    let compressedMax: Int
    let compressedWithTailMax: Int
    let allowsLeadingZeros: Bool

    /// RFC 5321 section 4.1.3, where a `::` stands for at least two groups.
    static let mail = Rules(compressedMax: 6, compressedWithTailMax: 4, allowsLeadingZeros: true)

    /// RFC 3986 section 3.2.2, where a `::` stands for at least one group.
    static let uri = Rules(compressedMax: 7, compressedWithTailMax: 5, allowsLeadingZeros: false)
  }

  static func isIPv6(_ bytes: ArraySlice<UInt8>, _ rules: Rules) -> Bool {
    let colon = UInt8(ascii: ":")
    var at = bytes.startIndex
    var groups = 0
    var isCompressed = false
    var hasTail = false

    if bytes.starts(with: "::".utf8) {
      isCompressed = true
      at += 2
    }

    while at < bytes.endIndex {
      var end = at

      while end < bytes.endIndex, ASCII.isHexDigit(bytes[end]) { end += 1 }

      if end < bytes.endIndex, bytes[end] == UInt8(ascii: ".") {
        guard isIPv4(bytes[at...], allowsLeadingZeros: rules.allowsLeadingZeros) else {
          return false
        }

        hasTail = true
        break
      }

      guard (1...4).contains(end - at) else { return false }

      groups += 1
      at = end

      if at == bytes.endIndex { break }

      guard bytes[at] == colon else { return false }

      at += 1

      // A single colon at the end leads to no group.
      guard at < bytes.endIndex else { return false }

      if bytes[at] == colon {
        guard !isCompressed else { return false }

        isCompressed = true
        at += 1
      }
    }

    guard isCompressed else { return groups == (hasTail ? 6 : 8) }

    return groups <= (hasTail ? rules.compressedWithTailMax : rules.compressedMax)
  }

  static func isIPv4(_ bytes: ArraySlice<UInt8>, allowsLeadingZeros: Bool) -> Bool {
    let numbers = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)

    return numbers.count == 4
      && numbers.allSatisfy { digits in
        guard (1...3).contains(digits.count), digits.allSatisfy(ASCII.isDigit),
          allowsLeadingZeros || digits.count == 1 || digits.first != UInt8(ascii: "0")
        else { return false }

        return digits.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) } <= 255
      }
  }
}

private enum ASCII {
  static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }

  static func isLetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }

  static func isLetterOrDigit(_ byte: UInt8) -> Bool { isLetter(byte) || isDigit(byte) }

  static func isHexDigit(_ byte: UInt8) -> Bool {
    isDigit(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
  }
}
