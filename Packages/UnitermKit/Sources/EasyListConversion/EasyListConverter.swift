import Foundation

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
  public static let converterVersion = 2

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

  init(options: ConversionOptions) {
    self.options = options
  }

  mutating func read(_ raw: String) {
    let line = raw.trimmingCharacters(in: .whitespaces)

    if line.isEmpty || line.hasPrefix("!") || (line.hasPrefix("[") && line.hasSuffix("]")) {
      return
    }

    report.filtersRead += 1

    do throws(Skip) {
      if let cosmetic = CosmeticLine(line) {
        try readCosmetic(cosmetic)
      } else {
        try readNetwork(line)
      }
    } catch {
      report.skip(error.reason)

      if error.reason == NetworkOptions.unboundedReason { report.unboundedExceptions += 1 }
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

    if body.count > 1, body.hasPrefix("/"), body.hasSuffix("/") {
      throw Skip("regular expression filter")
    }

    let options = try NetworkOptions.parse(optionText, isException: isException)
    let pattern = String(body)

    if options.hasPageFlags {
      try readPageException(pattern: pattern, options: options)
      return
    }

    let built = try URLFilter.build(pattern: pattern, matchCase: options.matchCase)

    if built.regex == ".*", options.ifDomains.isEmpty, options.unlessDomains.isEmpty {
      throw Skip("pattern matches every request")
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

  /// `$generichide`, `$elemhide`, and `$document` turn page-level features off for a site.
  private mutating func readPageException(
    pattern: String, options: NetworkOptions
  ) throws(Skip) {
    guard options.types.isEmpty, options.negatedTypes.isEmpty, options.ifDomains.isEmpty,
      options.unlessDomains.isEmpty
    else { throw Skip("page exception with other conditions") }

    let built = try URLFilter.build(pattern: pattern, matchCase: false)

    guard let host = built.anchoredHost, built.regex.hasPrefix("^[^:]+://") else {
      throw Skip("page exception that does not name one host")
    }

    if options.genericHide { genericHideOff.append(host) }

    if options.elementHide { elementHideOff.append(host) }

    if options.document { documentOff.append(host) }

    report.pageExceptionFilters += 1
  }

  // MARK: Output

  mutating func finish() -> ConversionResult {
    let hiding = buildHiding()
    var documentRules: [String] = []
    var seenHosts: Set<String> = []

    for host in documentOff where seenHosts.insert(host).inserted {
      documentRules.append(
        Rule(urlFilter: ".*", ifDomains: [host], action: .ignorePreviousRules).json)
    }

    report.blockRules = blocks.count
    report.exceptionRules = exceptions.count
    report.hidingRules = hiding.count
    report.pageExceptionRules = documentRules.count

    let rules = blocks + exceptions + hiding + documentRules
    let output = Array(("[" + rules.joined(separator: ",") + "]").utf8)

    return ConversionResult(output: output, ruleCount: rules.count, report: report)
  }
}
