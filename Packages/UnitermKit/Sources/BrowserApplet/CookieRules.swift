import Darwin
import Foundation

/// An origin a cookie call names: a scheme, a host, and a port, as the address bar shows them.
///
/// Only http and https origins have one. The host is lowercased and loses a trailing dot, so two
/// spellings of one host compare equal. A default port is filled in, so `https://a.test` and
/// `https://a.test:443` are the same origin.
struct CookieOrigin: Hashable, Sendable {
  let scheme: String
  let host: String
  let port: Int

  init?(_ url: URL) {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.user == nil, url.password == nil,
      var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty
    else { return nil }

    if host.hasSuffix(".") { host.removeLast() }

    guard !host.isEmpty else { return nil }

    self.scheme = scheme
    self.host = host
    self.port = url.port ?? (scheme == "https" ? 443 : 80)
  }

  init?(text: String) {
    guard let url = URL(string: text) else { return nil }

    self.init(url)
  }

  var isSecure: Bool { scheme == "https" }
}

/// Why a cookie write was refused. The text names what to change.
struct CookieRefusal: Error, Equatable {
  let message: String
}

/// What a caller may say about a cookie it writes.
struct CookieDraft: Equatable {
  var name: String
  var value: String
  var domain: String?
  var path: String?
  var secure = false
  var httpOnly = false
  var sameSite: String?
  var expires: Date?
}

/// Which cookies an origin sees and which a write may make.
///
/// The cookie store trusts what it is given. WebKit's own store stores a cookie for `com` or for a
/// host the page never loaded, so every rule here is the app's.
///
/// A write is always host-only. A cookie with a `Domain=` attribute reaches the host's subdomains,
/// and the host's siblings when the attribute names a parent, so it would reach hosts that the
/// controller's tabs have not loaded. A write that names a domain is refused.
enum CookieRules {
  static let nameBytes = 256
  static let valueBytes = 4096
  static let domainBytes = 253
  static let pathBytes = 1024

  /// The most the name and the value may take together, as RFC 6265bis sets it.
  static let pairBytes = 4096

  /// RFC 6265 section 5.1.3. A host domain-matches a domain when the two are identical, or when
  /// the host ends with the domain, the character before that ending is a dot, and the host is not
  /// an address. `domain` has no leading dot.
  static func domainMatches(host: String, domain: String) -> Bool {
    if host == domain { return true }

    guard !domain.isEmpty, !isAddress(host), host.hasSuffix(domain) else { return false }

    let before = host.index(host.endIndex, offsetBy: -domain.count - 1, limitedBy: host.startIndex)

    return before.map { host[$0] == "." } ?? false
  }

  /// Whether a cookie the store holds is one the origin sees.
  ///
  /// Its domain matches, a secure cookie meets a secure origin, and a host-only cookie meets
  /// exactly its host. A path is not matched, so a caller reads what the origin holds whatever the
  /// page's own path.
  static func applies(_ cookie: HTTPCookie, to origin: CookieOrigin) -> Bool {
    if cookie.isSecure && !origin.isSecure { return false }

    var domain = cookie.domain.lowercased()

    if domain.hasPrefix(".") {
      domain.removeFirst()

      return domainMatches(host: origin.host, domain: domain)
    }

    return domain == origin.host
  }

  static func isAddress(_ host: String) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()

    return inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1
  }

  // MARK: Writing

  /// The cookie a write makes, or why it is refused. The origin is one a controller's tab has
  /// loaded, which the caller has already checked.
  ///
  /// The cookie belongs to the origin's host alone. A draft that names a domain, even the host
  /// itself, is refused.
  static func cookie(
    for draft: CookieDraft, at origin: CookieOrigin, now: Date = Date()
  ) throws(CookieRefusal) -> HTTPCookie {
    if draft.domain != nil {
      throw CookieRefusal(
        message:
          "a cookie with a domain would reach hosts that this controller's tabs have not loaded, "
          + "such as the host's subdomains. Leave domain out to write a cookie for \(origin.host) "
          + "alone")
    }

    try validate(name: draft.name, value: draft.value)

    var properties: [HTTPCookiePropertyKey: Any] = [
      .name: draft.name, .value: draft.value, .path: try path(draft.path),
      .domain: origin.host,
    ]

    if draft.secure {
      guard origin.isSecure else {
        throw CookieRefusal(
          message: "a secure cookie can be set only for an https origin, and this one is http")
      }

      properties[.secure] = "TRUE"
    }

    if draft.httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }

    switch draft.sameSite {
    case "lax": properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
    case "strict": properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
    default: break
    }

    if let expires = draft.expires {
      guard expires > now else {
        throw CookieRefusal(
          message: "the expiry is in the past, and the store keeps a cookie that already expired "
            + "as it was, so nothing would change")
      }

      properties[.expires] = expires
    }

    guard let cookie = HTTPCookie(properties: properties) else {
      throw CookieRefusal(message: "the cookie could not be made from those fields")
    }

    return cookie
  }

  private static func validate(name: String, value: String) throws(CookieRefusal) {
    let separators = Set("()<>@,;:\\\"/[]?={} \t")

    guard !name.isEmpty, name.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }),
      !name.contains(where: separators.contains)
    else {
      throw CookieRefusal(
        message: "the name must be printable ASCII with no space or separator such as ; = or ,")
    }

    guard value.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F && $0 != 0x3B }) else {
      throw CookieRefusal(message: "the value must be printable ASCII with no semicolon")
    }

    guard name.utf8.count + value.utf8.count <= pairBytes else {
      throw CookieRefusal(
        message: "the name and value together may take at most \(pairBytes) bytes")
    }
  }

  private static func path(_ path: String?) throws(CookieRefusal) -> String {
    guard let path else { return "/" }

    guard path.hasPrefix("/"), path.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F && $0 != 0x3B })
    else {
      throw CookieRefusal(
        message: "the path must start with / and be printable ASCII with no semicolon")
    }

    return path
  }
}
