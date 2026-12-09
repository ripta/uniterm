import Foundation

/// What the catalog keeps about a source that refreshes from a web address.
///
/// The validators belong to the accepted version, the one whose bytes the source record names. A
/// response that fails never replaces them, so the next request never claims a version the browser
/// does not hold. `retry` is the earliest time of the next attempt, and every check, daily or after a
/// failure, waits for it. `failures` counts attempts that have not ended in success. It is written
/// when an attempt starts, so a crash during one meets a backoff after the relaunch.
public struct ContentBlockingSubscription: Equatable, Sendable {
  /// The kind of a catalog entry that holds a subscription.
  public static let kind = "webkit-json-subscription"

  /// The address as the user gave it, less the fragment. A redirect never changes it.
  public var url: String

  public var etag: String?
  public var modified: String?

  /// When a check last ended well, in seconds since 1970, whether it found new rules or not.
  public var updated: Int?

  /// When an attempt last started.
  public var checked: Int?

  public var failures: Int

  /// The earliest time of the next attempt, in seconds since 1970. Nil means due now.
  public var retry: Int?

  /// What the last failed attempt said, cleared by the next success.
  public var error: String?

  public init(
    url: String, etag: String? = nil, modified: String? = nil, updated: Int? = nil,
    checked: Int? = nil, failures: Int = 0, retry: Int? = nil, error: String? = nil
  ) {
    self.url = url
    self.etag = etag
    self.modified = modified
    self.updated = updated
    self.checked = checked
    self.failures = failures
    self.retry = retry
    self.error = error
  }

  static let extraKeys: Set<String> = [
    "checked", "error", "etag", "failures", "modified", "retry", "updated", "url",
  ]

  var dictionary: [String: Any] {
    func value(_ text: String?) -> Any { text ?? NSNull() }
    func value(_ number: Int?) -> Any { number ?? NSNull() }

    return [
      "checked": value(checked), "error": value(error), "etag": value(etag),
      "failures": failures, "modified": value(modified), "retry": value(retry),
      "updated": value(updated), "url": url,
    ]
  }

  /// Reads the fields a subscription adds to an entry. Any field outside its bound refuses the
  /// whole entry, so the build never acts on part of it.
  init?(entry: [String: Any]) {
    func text(_ key: String, maxBytes: Int) -> String?? {
      guard let raw = entry[key], !(raw is NSNull) else { return .some(nil) }

      guard let value = raw as? String, value.utf8.count <= maxBytes,
        value.utf8.allSatisfy({ (0x20...0x7E).contains($0) })
      else { return nil }

      return .some(value)
    }

    func number(_ key: String) -> Int?? {
      guard let raw = entry[key], !(raw is NSNull) else { return .some(nil) }

      guard let value = raw as? Int, value >= 0 else { return nil }

      return .some(value)
    }

    guard let address = entry["url"] as? String, SubscriptionURLPolicy.read(address) != nil,
      let etag = text("etag", maxBytes: ContentBlockingBounds.maxETagBytes),
      let modified = text("modified", maxBytes: ContentBlockingBounds.maxModifiedBytes),
      let updated = number("updated"), let checked = number("checked"), let retry = number("retry"),
      let failures = entry["failures"] as? Int,
      (0...ContentBlockingBounds.maxFailures).contains(failures),
      let error = entry["error"]
    else { return nil }

    let message: String?

    if error is NSNull {
      message = nil
    } else if let found = error as? String, found.count <= ContentBlockingBounds.maxErrorLength {
      message = found
    } else {
      return nil
    }

    self.init(
      url: address, etag: etag, modified: modified, updated: updated, checked: checked,
      failures: failures, retry: retry, error: message)
  }
}

/// Which addresses a subscription may name, and which redirects it may follow.
///
/// Production takes https only. The loopback exception exists so a test and a debug build reach a
/// local server, and it admits plain http for a loopback host only.
public enum SubscriptionURLPolicy: Equatable, Sendable {
  case httpsOnly
  case httpsOrLoopbackHTTP

  /// The address the user typed, checked and normalized. It never carries a fragment, user name,
  /// or password. The scheme and host are lower case.
  public func admit(_ text: String) throws(ContentBlockingError) -> URL {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !trimmed.isEmpty else { throw .subscriptionURL("The address is empty.") }

    guard trimmed.utf8.count <= ContentBlockingBounds.maxSubscriptionURLBytes else {
      throw .subscriptionURL(
        "The address is longer than \(ContentBlockingBounds.maxSubscriptionURLBytes) bytes.")
    }

    guard trimmed.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
      throw .subscriptionURL(
        "The address holds a space, a control character, or a non-ASCII character.")
    }

    guard var parts = URLComponents(string: trimmed), let scheme = parts.scheme?.lowercased(),
      let host = parts.host?.lowercased(), !host.isEmpty
    else { throw .subscriptionURL("The address is not a web address.") }

    guard parts.user == nil, parts.password == nil else {
      throw .subscriptionURL("The address names a user or a password, which uniterm never sends.")
    }

    guard scheme == "https" || (scheme == "http" && allowsPlainHTTP(host: host)) else {
      throw .subscriptionURL("Only https addresses are accepted.")
    }

    parts.scheme = scheme
    parts.host = host
    parts.fragment = nil

    guard let url = parts.url else { throw .subscriptionURL("The address is not a web address.") }

    return url
  }

  /// Whether a redirect may go to `url`. A redirect never lowers the scheme, and never names a user
  /// or a password.
  public func allows(redirectTo url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty,
      parts.user == nil, parts.password == nil
    else { return false }

    return scheme == "https" || (scheme == "http" && allowsPlainHTTP(host: host))
  }

  private func allowsPlainHTTP(host: String) -> Bool {
    guard self == .httpsOrLoopbackHTTP else { return false }

    return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
  }

  /// Reads an address from a catalog entry. It checks the shape and nothing the policy decides, so
  /// an entry stays readable under a stricter policy. The policy then decides what the refresh
  /// may send.
  static func read(_ text: String) -> URL? {
    guard text.utf8.count <= ContentBlockingBounds.maxSubscriptionURLBytes,
      text.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      let parts = URLComponents(string: text), let scheme = parts.scheme,
      scheme == "https" || scheme == "http", let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.fragment == nil
    else { return nil }

    return parts.url
  }
}

/// A server's `Retry-After`, as a delay in seconds.
public enum RetryAfter {
  /// The longest delay the browser honors. A server that asks for more is held to it.
  public static let cap: TimeInterval = 7 * 24 * 3600

  /// A count of seconds, or an HTTP date in the form RFC 9110 prefers. Any other text is not a
  /// valid delay and answers nil. A date in the past is no delay.
  public static func parse(_ value: String, now: Date) -> TimeInterval? {
    let text = value.trimmingCharacters(in: .whitespaces)

    guard !text.isEmpty else { return nil }

    if text.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
      guard text.utf8.count <= 10, let seconds = Double(text) else { return cap }

      return min(seconds, cap)
    }

    let formatter = DateFormatter()

    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"

    guard let date = formatter.date(from: text) else { return nil }

    return min(max(0, date.timeIntervalSince(now)), cap)
  }
}

/// When the next attempt may start.
public enum SubscriptionBackoff {
  /// The gap between checks that go well.
  public static let interval: TimeInterval = 24 * 3600

  private static let steps: [TimeInterval] = [1, 2, 4, 8, 16, 24].map { $0 * 3600 }

  /// The wait after the `failures`-th failure in a row: 1, 2, 4, 8, 16 hours, then 24.
  public static func delay(afterFailures failures: Int) -> TimeInterval {
    steps[min(max(failures, 1), steps.count) - 1]
  }

  /// The earliest time of the next attempt after a failure. A server's retry delay can lengthen the
  /// wait and never shorten it.
  public static func notBefore(
    now: Date, failures: Int, retryAfter: TimeInterval?
  ) -> Date {
    now.addingTimeInterval(max(delay(afterFailures: failures), retryAfter ?? 0))
  }

  /// The time after a check that went well.
  public static func nextDaily(now: Date) -> Date {
    now.addingTimeInterval(interval)
  }

  /// A persisted time read back, held to the longest delay the browser ever writes. A clock that
  /// was far ahead when the time was saved cannot hold the next check off for good.
  public static func clamp(persisted: Int?, now: Date) -> Int? {
    guard let persisted else { return nil }

    return min(persisted, Int(now.addingTimeInterval(RetryAfter.cap).timeIntervalSince1970))
  }
}

/// One request for a subscription. The validators come from the accepted version and from nowhere
/// else.
public struct SubscriptionRequest: Equatable, Sendable {
  public let url: URL
  public let etag: String?
  public let modified: String?

  /// The most decoded bytes the body may hold.
  public let maxBytes: Int

  public init(url: URL, etag: String?, modified: String?, maxBytes: Int) {
    self.url = url
    self.etag = etag
    self.modified = modified
    self.maxBytes = maxBytes
  }

  public var hasValidator: Bool { etag != nil || modified != nil }
}

/// What a server answered. The body is as the server sent it, decoded from any content encoding.
public struct SubscriptionResponse: Equatable, Sendable {
  public var status: Int
  public var body: Data
  public var etag: String?
  public var modified: String?
  public var retryAfter: String?

  public init(
    status: Int, body: Data = Data(), etag: String? = nil, modified: String? = nil,
    retryAfter: String? = nil
  ) {
    self.status = status
    self.body = body
    self.etag = etag
    self.modified = modified
    self.retryAfter = retryAfter
  }
}

/// Why no response came back.
public enum SubscriptionFetchError: Error, Equatable, Sendable {
  /// The address or a redirect broke the policy, so nothing was sent.
  case refused(String)

  /// The body passed the bound, counted on decoded bytes.
  case tooLarge
  case cancelled
  case failed(String)
}

/// Fetches one subscription. The live one uses `URLSession`. A test supplies its own.
public protocol ContentBlockingFetching: Sendable {
  func fetch(_ request: SubscriptionRequest) async throws(SubscriptionFetchError)
    -> SubscriptionResponse
}

/// The validators a server named for a body, kept only when well formed.
public struct SubscriptionValidators: Equatable, Sendable {
  public var etag: String?
  public var modified: String?

  public init(etag: String?, modified: String?) {
    self.etag = Self.wellFormed(etag, maxBytes: ContentBlockingBounds.maxETagBytes)
    self.modified = Self.wellFormed(modified, maxBytes: ContentBlockingBounds.maxModifiedBytes)
  }

  private static func wellFormed(_ value: String?, maxBytes: Int) -> String? {
    guard let value, !value.isEmpty, value.utf8.count <= maxBytes,
      value.utf8.allSatisfy({ (0x20...0x7E).contains($0) })
    else { return nil }

    return value
  }
}

/// What a response means for the accepted version.
public enum SubscriptionOutcome: Equatable, Sendable {
  /// A body to validate and compile, with the validators the server named for it.
  case content(Data, SubscriptionValidators)

  /// The accepted version is current.
  case unchanged

  /// Nothing to accept. The delay is the server's, when it gave a valid one.
  case failed(String, retryAfter: TimeInterval?)

  /// Only a 200 brings content. A 304 counts only when the request carried a validator, and its
  /// entity tag, when it has one, matches the tag that was sent. A 304 to a request with no
  /// validator, or for another version, is an error, since it validates nothing the browser holds.
  public static func classify(
    _ response: SubscriptionResponse, to request: SubscriptionRequest, now: Date
  ) -> SubscriptionOutcome {
    switch response.status {
    case 200:
      return .content(
        response.body, SubscriptionValidators(etag: response.etag, modified: response.modified))

    case 304:
      guard request.hasValidator else {
        return .failed(
          "The server answered not modified to a request with no validator.", retryAfter: nil)
      }

      if let sent = request.etag, let named = response.etag,
        weakOpaque(sent) != weakOpaque(named)
      {
        return .failed("The server answered not modified for another version.", retryAfter: nil)
      }

      return .unchanged

    case 429, 503:
      return .failed(
        "The server answered \(response.status) and asked to wait.",
        retryAfter: response.retryAfter.flatMap { RetryAfter.parse($0, now: now) })

    default:
      return .failed(
        "The server answered \(response.status).",
        retryAfter: response.retryAfter.flatMap { RetryAfter.parse($0, now: now) })
    }
  }

  /// The tag without its weak marker, for the weak comparison RFC 9110 allows for a condition.
  private static func weakOpaque(_ tag: String) -> String {
    tag.hasPrefix("W/") ? String(tag.dropFirst(2)) : tag
  }
}

/// The lines the manager shows under a subscription. Dates are absolute, in the zone given, so the
/// text never depends on the moment it is read.
public enum SubscriptionDetail {
  public static func lines(
    for subscription: ContentBlockingSubscription, isChecking: Bool,
    timeZone: TimeZone = .current
  ) -> [String] {
    func stamp(_ seconds: Int) -> String {
      let formatter = DateFormatter()

      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = timeZone
      formatter.dateFormat = "yyyy-MM-dd HH:mm"

      return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    var lines = ["Address: \(subscription.url)"]

    lines.append(
      subscription.updated.map { "Last successful update: \($0 == 0 ? "never" : stamp($0))" }
        ?? "Last successful update: never")

    if let error = subscription.error { lines.append("Current error: \(error)") }

    if isChecking {
      lines.append("Checking now.")
    } else if let retry = subscription.retry {
      lines.append("Next check: \(stamp(retry))")
    }

    return lines
  }
}
