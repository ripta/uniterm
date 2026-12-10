import Foundation

/// Why a filter is left out, or why an exception could not be written as it stands. The codes are
/// stable, since a saved report names them, and a code is never reused for another meaning.
public enum SkipReason: UInt8, CaseIterable, Sendable {
  case regularExpression = 1
  case patternCharacters = 2
  case patternMatchesEverything = 3
  case unsupportedOption = 4
  case unknownExceptionOption = 5
  case featureStopsNoRequest = 6
  case typeWebKitNeverLoads = 7
  case domainOutsideMatching = 8
  case domainOptionMixesDomains = 9
  case pageExceptionOtherConditions = 10
  case pageExceptionNotOneHost = 11
  case extendedCosmetic = 12
  case hidingLeftOutByOptions = 13
  case domainHidingLeftOutByOptions = 14
  case selectorNotPlain = 15
  case exceptionSelectorLeftOut = 16
  case hidingExceptionOnlyExcluded = 17
  case hidingMixesDomains = 18
  case hidingRemovedByException = 19

  /// The words for the manager and the text report.
  public var text: String {
    switch self {
    case .regularExpression: return "regular expression filter"
    case .patternCharacters: return "pattern holds a blank, control, or non-ASCII character"
    case .patternMatchesEverything: return "pattern matches every request"
    case .unsupportedOption: return "unsupported option"
    case .unknownExceptionOption: return "exception with an option the converter does not know"
    case .featureStopsNoRequest: return "exception for a feature that stops no request"
    case .typeWebKitNeverLoads: return "option for a type WebKit does not load"
    case .domainOutsideMatching: return "domain outside WebKit's matching"
    case .domainOptionMixesDomains: return "domain option mixes included and excluded domains"
    case .pageExceptionOtherConditions: return "page exception with other conditions"
    case .pageExceptionNotOneHost: return "page exception that does not name one host"
    case .extendedCosmetic: return "extended cosmetic filter"
    case .hidingLeftOutByOptions: return "hiding left out by the options"
    case .domainHidingLeftOutByOptions: return "domain-specific hiding left out by the options"
    case .selectorNotPlain: return "selector is not plain CSS"
    case .exceptionSelectorLeftOut: return "exception for a selector left out"
    case .hidingExceptionOnlyExcluded: return "hiding exception with only excluded domains"
    case .hidingMixesDomains: return "hiding filter mixes included and excluded domains"
    case .hidingRemovedByException: return "hiding filter removed by an exception"
    }
  }
}

/// One reason, how many filters met it, and a few of them as examples.
public struct ReasonEntry: Equatable, Sendable {
  public var reason: SkipReason
  public var count: Int
  public var examples: [String]

  public init(reason: SkipReason, count: Int, examples: [String] = []) {
    self.reason = reason
    self.count = count
    self.examples = examples
  }
}

/// What a conversion kept and left out, in the form that crosses the helper's socket and sits in a
/// saved report.
///
/// The list text is untrusted, so an example is a filter cut and escaped to printable ASCII. A
/// decoder refuses an unknown reason, more examples than the bound, and an example with any other
/// character. A summary is for display. Nothing acts on it.
public struct ConversionSummary: Equatable, Sendable {
  public var converter: Int
  public var filtersRead: Int
  public var filtersConverted: Int
  public var ruleCount: Int

  /// Filters left out. Each filter counts once.
  public var skipped: [ReasonEntry]

  /// Exceptions the converter wrote more broadly than the filter says, or whose hiding it removed,
  /// since the exact form is outside WebKit's rules. The effect is limited to what the filter's
  /// options lift, on the addresses its pattern names, and it never reaches another source.
  public var bounded: [ReasonEntry]

  /// Exceptions whose effect on the other rules cannot be bounded. Any of them rejects the list.
  public var unbounded: [ReasonEntry]

  public init(
    converter: Int, filtersRead: Int = 0, filtersConverted: Int = 0, ruleCount: Int = 0,
    skipped: [ReasonEntry] = [], bounded: [ReasonEntry] = [], unbounded: [ReasonEntry] = []
  ) {
    self.converter = converter
    self.filtersRead = filtersRead
    self.filtersConverted = filtersConverted
    self.ruleCount = ruleCount
    self.skipped = skipped
    self.bounded = bounded
    self.unbounded = unbounded
  }

  public var skippedFilters: Int { skipped.reduce(0) { $0 + $1.count } }
  public var boundedExceptions: Int { bounded.reduce(0) { $0 + $1.count } }
  public var unboundedExceptions: Int { unbounded.reduce(0) { $0 + $1.count } }

  /// A filter as an example: cut to `maxExampleLength` characters, with every character outside
  /// printable ASCII written as `\u{...}`.
  public static func example(from line: String) -> String {
    var text = ""

    for scalar in line.unicodeScalars {
      if text.count >= ListProtocol.maxExampleLength { break }

      if (0x20...0x7E).contains(scalar.value) {
        text.unicodeScalars.append(scalar)
      } else {
        text += "\\u{" + String(scalar.value, radix: 16) + "}"
      }
    }

    return String(text.prefix(ListProtocol.maxExampleLength))
  }

  // MARK: Coding

  public func encoded() -> Data {
    var body = ByteWriter()

    body.put(UInt16(clamping: converter))
    body.put(UInt32(clamping: filtersRead))
    body.put(UInt32(clamping: filtersConverted))
    body.put(UInt32(clamping: ruleCount))

    for list in [skipped, bounded, unbounded] {
      body.put(UInt16(list.count))

      for entry in list {
        body.put(entry.reason.rawValue)
        body.put(UInt32(clamping: entry.count))
        body.put(UInt8(min(entry.examples.count, ListProtocol.maxExamples)))

        for example in entry.examples.prefix(ListProtocol.maxExamples) {
          body.put(string: example, limit: ListProtocol.maxExampleLength)
        }
      }
    }

    return body.bytes
  }

  public static func decode(_ data: Data) throws -> ConversionSummary {
    guard data.count <= ListProtocol.maxReportBytes else {
      throw WireError.tooLong(declared: data.count, limit: ListProtocol.maxReportBytes)
    }

    var reader = ByteReader(data)

    var summary = ConversionSummary(
      converter: Int(try reader.u16()), filtersRead: Int(try reader.u32()),
      filtersConverted: Int(try reader.u32()), ruleCount: Int(try reader.u32()))

    var lists: [[ReasonEntry]] = []

    for _ in 0..<3 {
      let count = Int(try reader.u16())

      guard count <= SkipReason.allCases.count else {
        throw WireError.tooLong(declared: count, limit: SkipReason.allCases.count)
      }

      var seen: Set<SkipReason> = []
      var entries: [ReasonEntry] = []

      for _ in 0..<count {
        guard let reason = SkipReason(rawValue: try reader.u8()) else {
          throw WireError.badValue("an unknown reason")
        }

        guard seen.insert(reason).inserted else {
          throw WireError.badValue("a reason twice in one list")
        }

        let filters = Int(try reader.u32())
        let exampleCount = Int(try reader.u8())

        guard exampleCount <= ListProtocol.maxExamples else {
          throw WireError.tooLong(declared: exampleCount, limit: ListProtocol.maxExamples)
        }

        var examples: [String] = []

        for _ in 0..<exampleCount {
          let example = try reader.string(limit: ListProtocol.maxExampleLength)

          guard example.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) else {
            throw WireError.badValue("an example outside printable ASCII")
          }

          examples.append(example)
        }

        entries.append(ReasonEntry(reason: reason, count: filters, examples: examples))
      }

      lists.append(entries)
    }

    try reader.finished()

    summary.skipped = lists[0]
    summary.bounded = lists[1]
    summary.unbounded = lists[2]

    return summary
  }

  // MARK: Display

  /// The lines the manager shows. The reasons come most frequent first, at most `limit` of them,
  /// each with one example.
  public func lines(reasonLimit limit: Int = 8) -> [String] {
    var lines = [
      "Converted by converter \(converter): \(filtersConverted) of \(filtersRead) "
        + (filtersRead == 1 ? "filter" : "filters") + ", \(ruleCount) "
        + (ruleCount == 1 ? "rule" : "rules") + "."
    ]

    if skippedFilters > 0 {
      lines.append(
        skippedFilters == 1 ? "1 filter was left out." : "\(skippedFilters) filters were left out.")
    }

    if boundedExceptions > 0 {
      lines.append(
        boundedExceptions == 1
          ? "1 exception was written more broadly than the filter says."
          : "\(boundedExceptions) exceptions were written more broadly than the filter says.")
    }

    if unboundedExceptions > 0 {
      lines.append(
        unboundedExceptions == 1
          ? "1 exception could not be bounded."
          : "\(unboundedExceptions) exceptions could not be bounded.")
    }

    func byCount(_ entries: [(String, ReasonEntry)]) -> [(String, ReasonEntry)] {
      entries.enumerated().sorted {
        $0.element.1.count != $1.element.1.count
          ? $0.element.1.count > $1.element.1.count : $0.offset < $1.offset
      }.map(\.element)
    }

    let ranked =
      byCount(unbounded.map { ("Cannot be bounded", $0) })
      + byCount(bounded.map { ("Broadened", $0) } + skipped.map { ("Left out", $0) })

    for item in ranked.prefix(limit) {
      var line = "\(item.0): \(item.1.reason.text), \(item.1.count)"

      if let first = item.1.examples.first { line += ". Example: \(first)" }

      lines.append(line)
    }

    if ranked.count > limit { lines.append("and \(ranked.count - limit) more reasons.") }

    return lines
  }
}
