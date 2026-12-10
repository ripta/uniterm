import Foundation
import ListWire

/// Converts EasyList-style filters to a WebKit content rule list.
///
/// The conversion is declarative and runs offline. Filters WebKit cannot express are counted and
/// left out. A filter never changes meaning in the conversion: where a faithful rule is not
/// possible the conversion drops the filter, so an unsupported filter can only leave an ad
/// showing and never block a page's own content.
///
/// The same input and options give the same bytes. Nothing in the output depends on the
/// platform's dictionary order or JSON writer.
public enum EasyListConverter {
  /// The converter's own revision. It moves with any change that alters the output for an input,
  /// so a pin that records it cannot read an output another converter wrote.
  public static let converterVersion = 3

  public static func convert(lines: [String], options: ConversionOptions) -> ConversionResult {
    var state = ConversionState(options: options)

    for line in lines { state.read(line) }

    return state.finish()
  }

  /// Splits text on newlines the way a filter list is written, then converts it.
  public static func convert(text: String, options: ConversionOptions) -> ConversionResult {
    convert(
      lines: text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
        String.init),
      options: options)
  }
}

struct HideEntry {
  let line: String
  let selector: String
  let includes: [String]
  let excludes: [String]
}

struct HideException {
  let selector: String
  let domains: [String]
}

struct ConversionState {
  let options: ConversionOptions
  var report = ConversionReport()

  var blocks: [String] = []
  var exceptions: [String] = []
  var seenRules: Set<String> = []

  var hideEntries: [HideEntry] = []
  var hideExceptions: [HideException] = []
  var genericHideOff: [String] = []
  var elementHideOff: [String] = []
  var documentOff: [String] = []

  /// Regular expressions for the top-level addresses on which every earlier rule is lifted.
  var pageAddressOff: [String] = []

  /// Regular expressions for the page addresses on which generic hiding, or all hiding, is lifted.
  /// They become rules that match the page's own document alone, so no block is in reach.

  /// The filter being read, for the examples in the report.
  var currentLine = ""

  init(options: ConversionOptions) {
    self.options = options
  }

  mutating func read(_ raw: String) {
    let line = raw.trimmingCharacters(in: .whitespaces)

    if line.isEmpty || line.hasPrefix("!") || (line.hasPrefix("[") && line.hasSuffix("]")) {
      return
    }

    report.filtersRead += 1
    currentLine = line

    do throws(Skip) {
      if let cosmetic = CosmeticLine(line) {
        try readCosmetic(cosmetic)
      } else {
        try readNetwork(line)
      }
    } catch {
      switch error.effect {
      case .inert: report.skip(error.reason, line: line)
      case .unbounded: report.reject(error.reason, line: line)
      }
    }
  }

  // MARK: Network filters

  private mutating func readNetwork(_ line: String) throws(Skip) {
    var body = Substring(line)
    let isException = body.hasPrefix("@@")

    if isException { body = body.dropFirst(2) }

    var optionText = ""

    if let dollar = body.lastIndex(of: "$") {
      let tail = body[body.index(after: dollar)...]

      if tail.unicodeScalars.allSatisfy({ Self.optionCharacters.contains($0) }) {
        optionText = String(tail)
        body = body[..<dollar]
      }
    }

    let options = try NetworkOptions.parse(optionText, isException: isException)
    let pattern = String(body)

    if options.hasPageFlags {
      try readPageException(pattern: pattern, options: options)
      return
    }

    let built: URLFilter.Built

    do throws(Skip) {
      built = try Self.build(pattern: pattern, matchCase: options.matchCase)
    } catch {
      guard isException else { throw error }

      try boundUnconvertibleException(options, because: error.reason)
      return
    }

    if !isException, built.regex == ".*", options.ifDomains.isEmpty, options.unlessDomains.isEmpty {
      throw Skip(.patternMatchesEverything)
    }

    // A subdocument option names child frames only. WebKit's document type covers the main frame
    // too, so that part gets a rule of its own that is limited to child frames.
    var variants: [Rule] = []

    for regex in built.all {
      if !(options.subdocument && options.types.isEmpty) {
        variants.append(
          Rule(
            urlFilter: regex, caseSensitive: options.matchCase,
            resourceTypes: options.resourceTypes, loadType: options.loadType,
            ifDomains: options.ifDomains, unlessDomains: options.unlessDomains,
            action: isException ? .ignorePreviousRules : .block))
      }

      if options.subdocument {
        variants.append(
          Rule(
            urlFilter: regex, caseSensitive: options.matchCase, resourceTypes: ["document"],
            loadType: options.loadType, childFrameOnly: true, ifDomains: options.ifDomains,
            unlessDomains: options.unlessDomains,
            action: isException ? .ignorePreviousRules : .block))
      }
    }

    count(isException)

    if let widened = options.widened { report.bound(widened, line: currentLine) }

    for rule in variants {
      let json = rule.json

      guard seenRules.insert(json).inserted else { continue }

      if isException {
        exceptions.append(json)
      } else {
        blocks.append(json)
      }
    }
  }

  private mutating func count(_ isException: Bool) {
    if isException {
      report.requestExceptionFilters += 1
    } else {
      report.blockFilters += 1
    }
  }

  private static let optionCharacters: Set<Unicode.Scalar> = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_,=|.~*-:".unicodeScalars)

  /// A pattern as the converter reads it. A regular expression filter and a pattern WebKit cannot
  /// match are refused here.
  static func build(pattern: String, matchCase: Bool) throws(Skip) -> URLFilter.Built {
    if pattern.count > 1, pattern.hasPrefix("/"), pattern.hasSuffix("/") {
      throw Skip(.regularExpression)
    }

    return try URLFilter.build(pattern: pattern, matchCase: matchCase)
  }

  /// An exception whose pattern cannot be converted. Its effect is bounded only when the filter
  /// names the pages it applies to, so every rule on those pages is lifted. The exception then
  /// covers more than it says, and never blocks anything. Otherwise the block it meant to lift
  /// stays active with no bound, and the list is rejected.
  private mutating func boundUnconvertibleException(
    _ options: NetworkOptions, because reason: SkipReason
  ) throws(Skip) {
    guard options.widened == nil, !options.ifDomains.isEmpty, options.unlessDomains.isEmpty else {
      throw Skip(reason, .unbounded)
    }

    documentOff.append(contentsOf: options.ifDomains)
    report.pageExceptionFilters += 1
    report.bound(reason, line: currentLine)
  }

  /// `$generichide`, `$elemhide`, and `$document` turn page-level features off for a site.
  ///
  /// A pattern that is one host keeps its exact form. A `$domain` list with no pattern names the
  /// pages, and each domain is treated as a host. Any other pattern names the pages whose top
  /// address matches it. A `$document` filter lifts every earlier rule there. Other conditions on the filter are dropped, so the exception covers its
  /// whole pattern or its listed domains.
  ///
  /// A hiding option on a pattern that is not one host is left out, and the hiding stays. A rule
  /// that lifts hiding names no resource type, so it would lift the blocks before it too. The
  /// other way to lift it is a page address on each generic hiding rule, which repeats the
  /// address for every one of them and takes the starter list past its size bound.
  ///
  /// A `$document` pattern has to be anchored to the start of the address, to a host, or to the
  /// scheme. Otherwise it matches anywhere in the address, so a page could name it in its query.
  /// Such a pattern is rejected.
  ///
  /// A filter that names no page, or one that WebKit cannot name, lifts every rule on every page if
  /// it is written as it reads. That has no bound, so the list is rejected.
  private mutating func readPageException(
    pattern: String, options: NetworkOptions
  ) throws(Skip) {
    let built: URLFilter.Built

    do throws(Skip) {
      built = try Self.build(pattern: pattern, matchCase: false)
    } catch {
      try boundUnconvertibleException(options, because: error.reason)
      return
    }

    let typed = !(options.types.isEmpty && options.negatedTypes.isEmpty)
    let otherConditions = typed || !(options.ifDomains.isEmpty && options.unlessDomains.isEmpty)

    if !otherConditions, let host = built.anchoredHost, Self.namesOnlyHost(pattern, host: host) {
      turnOff(host: host, options)
      report.pageExceptionFilters += 1

      return
    }

    let namesEveryAddress = built.regex == ".*"

    if namesEveryAddress, !typed, options.unlessDomains.isEmpty, !options.ifDomains.isEmpty {
      for host in options.ifDomains { turnOff(host: host, options) }

      report.pageExceptionFilters += 1

      return
    }

    if namesEveryAddress {
      throw Skip(
        otherConditions ? .pageExceptionOtherConditions : .pageExceptionNotOneHost, .unbounded)
    }

    if !typed, options.unlessDomains.isEmpty, !options.ifDomains.isEmpty {
      for host in options.ifDomains { turnOff(host: host, options) }

      report.pageExceptionFilters += 1
      report.bound(.pageExceptionOtherConditions, line: currentLine)

      return
    }

    let lowered = pattern.lowercased()
    let startsWithScheme = lowered.hasPrefix("://")
    let anchored = lowered.hasPrefix("|") || startsWithScheme

    if options.document, !anchored {
      throw Skip(.pageExceptionNotOneHost, .unbounded)
    }

    if !options.document {
      throw Skip(otherConditions ? .pageExceptionOtherConditions : .pageExceptionNotOneHost)
    }

    for regex in try Self.pageAddresses(of: lowered, built: built) {
      if !pageAddressOff.contains(regex) { pageAddressOff.append(regex) }
    }

    report.pageExceptionFilters += 1
    report.bound(
      otherConditions ? .pageExceptionOtherConditions : .pageExceptionNotOneHost,
      line: currentLine)
  }

  /// The expression for the addresses whose host is `host` or a subdomain of it. It starts at the
  /// scheme, keeps `@` out of what comes before the host, and ends the host at an optional port and
  /// one of `/`, `?`, or `#`. So an address that holds the host only in its query, in its userinfo,
  /// or as the start of a longer host never matches. A web address always has a path, and WebKit
  /// takes no alternation, so there is no second form for an address that ends at the host.
  static func hostAddress(_ host: String) -> [String] {
    ["^[^:]+://([^/@]+\\.)?" + host.replacingOccurrences(of: ".", with: "\\.") + "(:[0-9]*)?[/?#]"]
  }

  /// The expressions of a `$document` pattern. The pattern has to start at the scheme or at a host,
  /// and has to end where a host ends: at a `/`, a `^`, a `?`, or a `#`, or at a port. A pattern
  /// that stops inside a host, such as `|http://10.0.0.`, also names a longer host, so it has no
  /// bound. A pattern that ends at a port takes the end of the host as its own.
  private static func pageAddresses(
    of pattern: String, built: URLFilter.Built
  ) throws(Skip) -> [String] {
    let hostStart = "^[^:]+://([^/@]+\\.)?"
    let prefix: String
    let rest: Substring

    if pattern.hasPrefix("||") {
      prefix = hostStart
      rest = pattern.dropFirst(2)
    } else if pattern.hasPrefix("://") {
      prefix = "^[^:]+://"
      rest = pattern.dropFirst(3)
    } else if pattern.hasPrefix("|"), let scheme = pattern.dropFirst().range(of: "://") {
      prefix = "^" + pattern.dropFirst()[..<scheme.lowerBound] + "://"
      rest = pattern.dropFirst()[scheme.upperBound...]
    } else {
      throw Skip(.pageExceptionNotOneHost, .unbounded)
    }

    let hostPart = rest.prefix { !"/^?*|#".contains($0) }

    if let next = rest.dropFirst(hostPart.count).first, "/^?#".contains(next) {
      return built.all.map { expression in
        if expression.hasPrefix("^[^:]+://([^/]+\\.)?") {
          return hostStart + expression.dropFirst("^[^:]+://([^/]+\\.)?".count)
        }

        return pattern.hasPrefix("://") ? "^[^:]+" + expression : expression
      }
    }

    let parts = hostPart.split(separator: ":", omittingEmptySubsequences: false)

    guard rest.count == hostPart.count, parts.count == 2, !parts[1].isEmpty,
      parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber),
      parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
    else { throw Skip(.pageExceptionNotOneHost, .unbounded) }

    let host = parts[0].replacingOccurrences(of: ".", with: "\\.")

    return [prefix + host + ":" + parts[1] + "[/?#]"]
  }

  private mutating func turnOff(host: String, _ options: NetworkOptions) {
    if options.genericHide { genericHideOff.append(host) }

    if options.elementHide { elementHideOff.append(host) }

    if options.document { documentOff.append(host) }
  }

  /// Whether the pattern is `||host`, optionally followed by a separator or a slash and nothing
  /// else.
  private static func namesOnlyHost(_ pattern: String, host: String) -> Bool {
    let lowered = pattern.lowercased()

    return lowered == "||" + host || lowered == "||" + host + "^" || lowered == "||" + host + "/"
  }

  // MARK: Output

  mutating func finish() -> ConversionResult {
    let hiding = buildHiding()
    var documentRules: [String] = []
    var seenHosts: Set<String> = []

    for host in documentOff where seenHosts.insert(host).inserted {
      documentRules.append(
        Rule(urlFilter: ".*", ifTopURL: Self.hostAddress(host), action: .ignorePreviousRules).json)
    }

    for regex in pageAddressOff {
      documentRules.append(
        Rule(urlFilter: ".*", ifTopURL: [regex], action: .ignorePreviousRules).json)
    }

    report.blockRules = blocks.count
    report.exceptionRules = exceptions.count
    report.hidingRules = hiding.generic.count + hiding.specific.count
    report.pageExceptionRules =
      documentRules.count

    // Only `$document` lifts blocks, so its rules come last, where they reach everything.
    let rules = blocks + exceptions + hiding.generic + hiding.specific + documentRules

    if report.unboundedExceptions > 0 {
      return ConversionResult(output: [], ruleCount: 0, report: report, verdict: .rejectedUnbounded)
    }

    if rules.isEmpty {
      return ConversionResult(output: [], ruleCount: 0, report: report, verdict: .rejectedEmpty)
    }

    let output = Array(("[" + rules.joined(separator: ",") + "]").utf8)

    return ConversionResult(
      output: output, ruleCount: rules.count, report: report, verdict: .accepted)
  }
}
