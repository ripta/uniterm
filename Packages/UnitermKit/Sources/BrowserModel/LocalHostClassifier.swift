import Darwin
import Foundation

/// Why a web address's host may resolve on this Mac rather than on the host that printed it.
public enum LocalHostKind: Equatable, Sendable {
  /// `localhost`, a name under `.localhost`, 127.0.0.0/8, or `::1`.
  case loopback

  /// 0.0.0.0/8 or `::`, which the system connects to as this Mac.
  case unspecified

  /// 169.254.0.0/16 or fe80::/10.
  case linkLocal

  /// 10/8, 172.16/12, 192.168/16, the shared range 100.64/10, fc00::/7, or the old site-local
  /// fec0::/10.
  case privateRange

  /// The host could not be read the way WebKit reads it. A reading this parser cannot make may
  /// still be one WebKit makes, so it counts as local.
  case unreadable
}

/// Reads the host of an `http` or `https` address the way WebKit does, by the WHATWG URL rules for
/// special schemes, and says whether it may resolve on this Mac.
///
/// Foundation's URL parser is not WebKit's. It finds no host in `http:127.1`, and it reads `127.1`
/// as a name. WebKit loads 127.0.0.1 for both. So the host is read here, by WebKit's rules.
///
/// The host mapping is close to UTS 46, not the whole table. Wherever this reading may part from
/// WebKit's, the answer leans toward local. A wrong notice costs a sentence. A missing one hides a
/// local request.
///
/// A name that resolves to a local address gets no answer here. Resolving it would send a lookup.
public enum LocalHostClassifier {
  /// The kind of local host `address` names, or nil when it is not local or not a web address.
  public static func kind(ofWebAddress address: String) -> LocalHostKind? {
    guard let authority = authority(of: address) else { return nil }

    return kind(ofHost: authority.host)
  }

  /// True when the address carries a user name or a password before its host.
  public static func carriesCredentials(_ address: String) -> Bool {
    authority(of: address)?.credentials ?? false
  }

  /// The address from its scheme through the end of its authority, which holds the host WebKit
  /// will load and its port. Nil when `address` is not a web address, or when WebKit would first
  /// strip spaces or line breaks from it, since the prefix of the text would then not be the
  /// prefix WebKit reads.
  public static func authorityPrefix(ofWebAddress address: String) -> String? {
    guard let authority = authority(of: address), !authority.cleaned else { return nil }

    return String(String.UnicodeScalarView(address.unicodeScalars.prefix(authority.end)))
  }

  // MARK: Authority

  private static func authority(
    of address: String
  ) -> (credentials: Bool, host: [Unicode.Scalar], end: Int, cleaned: Bool)? {
    let original = Array(address.unicodeScalars)
    var scalars = original.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }

    while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
    while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }

    let cleaned = scalars.count != original.count

    guard let colon = scalars.firstIndex(of: ":") else { return nil }

    let scheme = String(String.UnicodeScalarView(scalars[..<colon])).lowercased()

    guard scheme == "http" || scheme == "https" else { return nil }

    let rest = scalars[(colon + 1)...].drop { $0 == "/" || $0 == "\\" }
    let end = rest.firstIndex { "/\\?#".unicodeScalars.contains($0) } ?? rest.endIndex
    var hostAndPort = rest[..<end]
    var credentials = false

    if let at = hostAndPort.lastIndex(of: "@") {
      credentials = true
      hostAndPort = hostAndPort[(at + 1)...]
    }

    var insideBrackets = false
    var hostEnd = hostAndPort.endIndex

    for index in hostAndPort.indices {
      switch hostAndPort[index] {
      case "[": insideBrackets = true
      case "]": insideBrackets = false
      case ":" where !insideBrackets: hostEnd = index
      default: continue
      }

      if hostEnd != hostAndPort.endIndex { break }
    }

    return (credentials, Array(hostAndPort[..<hostEnd]), end, cleaned)
  }

  // MARK: Host

  private static func kind(ofHost host: [Unicode.Scalar]) -> LocalHostKind? {
    guard !host.isEmpty else { return .unreadable }

    if host.first == "[" {
      guard host.count >= 2, host.last == "]" else { return .unreadable }

      let inner = String(String.UnicodeScalarView(host.dropFirst().dropLast()))
      var address = in6_addr()

      // libc takes a zone after `%`, and the WHATWG parser takes none.
      guard !inner.contains("%"), inet_pton(AF_INET6, inner, &address) == 1 else {
        return .unreadable
      }

      return kind(ofIPv6: withUnsafeBytes(of: &address) { Array($0) })
    }

    guard let decoded = percentDecoded(String(String.UnicodeScalarView(host))) else {
      return .unreadable
    }

    let mapped = mappedLikeUTS46(decoded)

    guard !mapped.isEmpty else { return .unreadable }

    var labels = mapped.split(separator: ".", omittingEmptySubsequences: false)

    if labels.count > 1, labels.last?.isEmpty == true { labels.removeLast() }

    let last = labels.last ?? ""

    // UTS 46 maps a few digit-like code points that NFKC leaves alone. Such a label may be a
    // number to WebKit.
    if last.unicodeScalars.contains(where: { !$0.isASCII && $0.properties.numericType != nil }) {
      return .unreadable
    }

    let endsInNumber =
      !last.isEmpty && (last.allSatisfy { $0.isASCII && $0.isNumber } || ipv4Number(last) != nil)

    if endsInNumber {
      guard let address = ipv4(mapped) else { return .unreadable }

      return kind(ofIPv4: address)
    }

    var name = Substring(mapped)

    while name.hasSuffix(".") { name.removeLast() }

    return name == "localhost" || name.hasSuffix(".localhost") ? .loopback : nil
  }

  /// The host with its percent escapes decoded, or nil when the bytes are not UTF-8.
  private static func percentDecoded(_ host: String) -> String? {
    let bytes = Array(host.utf8)
    var decoded: [UInt8] = []
    var index = 0

    while index < bytes.count {
      if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
        let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2])
      {
        decoded.append(high << 4 | low)
        index += 3
      } else {
        decoded.append(bytes[index])
        index += 1
      }
    }

    return String(bytes: decoded, encoding: .utf8)
  }

  private static func hexValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
    default: return nil
    }
  }

  /// NFKC with case folding, the default-ignorable code points dropped, and the ideographic full
  /// stop read as a dot. UTS 46 maps every one of these the same way.
  private static func mappedLikeUTS46(_ host: String) -> String {
    let folded = host.precomposedStringWithCompatibilityMapping.lowercased()
      .precomposedStringWithCompatibilityMapping

    var scalars = String.UnicodeScalarView()

    for scalar in folded.unicodeScalars where !scalar.properties.isDefaultIgnorableCodePoint {
      scalars.append(scalar == "\u{3002}" ? "." : scalar)
    }

    return String(scalars)
  }

  // MARK: IPv4

  /// One part of a WHATWG IPv4 address: decimal, hex after `0x`, or octal after a leading `0`. A
  /// bare `0x` is zero. A value too large for 64 bits reads as the largest, which every caller
  /// refuses.
  private static func ipv4Number(_ part: Substring) -> UInt64? {
    var digits = part
    var radix = 10

    guard !digits.isEmpty else { return nil }

    if digits.count >= 2, digits.hasPrefix("0x") || digits.hasPrefix("0X") {
      digits = digits.dropFirst(2)
      radix = 16
    } else if digits.count >= 2, digits.hasPrefix("0") {
      digits = digits.dropFirst()
      radix = 8
    }

    guard !digits.isEmpty else { return 0 }

    guard digits.allSatisfy({ $0.isASCII && ($0.hexDigitValue ?? radix) < radix }) else {
      return nil
    }

    return UInt64(digits, radix: radix) ?? .max
  }

  /// The address the WHATWG IPv4 parser reads, or nil where it fails. At most four parts, every
  /// part but the last at most 255, and the last filling the bytes the others left.
  private static func ipv4(_ host: String) -> UInt32? {
    var parts = host.split(separator: ".", omittingEmptySubsequences: false)

    if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }

    guard parts.count <= 4 else { return nil }

    var numbers: [UInt64] = []

    for part in parts {
      guard let number = ipv4Number(part) else { return nil }

      numbers.append(number)
    }

    guard let last = numbers.last, numbers.dropLast().allSatisfy({ $0 <= 255 }) else { return nil }
    guard last < UInt64(1) << (8 * (5 - numbers.count)) else { return nil }

    var address = UInt64(last)

    for (index, number) in numbers.dropLast().enumerated() {
      address += number << (8 * (3 - index))
    }

    return UInt32(address)
  }

  private static func kind(ofIPv4 address: UInt32) -> LocalHostKind? {
    if address >> 24 == 127 { return .loopback }
    if address >> 24 == 0 { return .unspecified }
    if address >> 16 == 0xA9FE { return .linkLocal }

    let isPrivate =
      address >> 24 == 10 || address >> 20 == 0xAC1 || address >> 16 == 0xC0A8
      || address >> 22 == 0x191

    return isPrivate ? .privateRange : nil
  }

  // MARK: IPv6

  private static func kind(ofIPv6 bytes: [UInt8]) -> LocalHostKind? {
    let embedded =
      UInt32(bytes[12]) << 24 | UInt32(bytes[13]) << 16 | UInt32(bytes[14]) << 8
      | UInt32(bytes[15])

    if bytes.allSatisfy({ $0 == 0 }) { return .unspecified }
    if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return .loopback }

    if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
      return kind(ofIPv4: embedded)
    }

    // An IPv4-compatible address is deprecated, and how the system routes it is not certain.
    if bytes[0..<12].allSatisfy({ $0 == 0 }) { return kind(ofIPv4: embedded) }

    if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return .linkLocal }
    if bytes[0] & 0xFE == 0xFC { return .privateRange }
    if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0xC0 { return .privateRange }

    return nil
  }
}
