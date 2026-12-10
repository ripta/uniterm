import ListWire

/// What a conversion kept and what it left out. The counts come from the filters, so a pin bump
/// shows what changed in coverage.
public struct ConversionReport: Equatable, Sendable {
  /// Lines that held a filter, after comments and the header are set aside.
  public var filtersRead = 0

  public var blockFilters = 0
  public var requestExceptionFilters = 0
  public var hidingFilters = 0
  public var hidingExceptionFilters = 0
  public var pageExceptionFilters = 0

  /// One reason, how many filters met it, and the first few of them. An example is cut and escaped
  /// by `ConversionSummary.example`, so a report never carries a character of the input that is not
  /// printable ASCII.
  struct Bucket: Equatable, Sendable {
    var count = 0
    var examples: [String] = []

    mutating func add(_ line: String) {
      count += 1

      guard examples.count < ListProtocol.maxExamples else { return }

      let example = ConversionSummary.example(from: line)

      if !examples.contains(example) { examples.append(example) }
    }
  }

  /// Filters left out. Each filter counts once. A reason that is inert leaves the other rules as
  /// they are.
  var skipped: [SkipReason: Bucket] = [:]

  /// Exceptions written more broadly than the filter says, or whose hiding was removed, because the
  /// exact form is outside WebKit's rules. The effect is limited to what the filter's options lift, on
  /// the addresses its pattern names, and it never reaches another source.
  var bounded: [SkipReason: Bucket] = [:]

  /// Exceptions whose effect on the supported rules cannot be bounded. A conversion with any of
  /// these has no honest output, so it is rejected.
  var unbounded: [SkipReason: Bucket] = [:]

  public var blockRules = 0
  public var exceptionRules = 0
  public var hidingRules = 0
  public var pageExceptionRules = 0

  public init() {}

  public var convertedFilters: Int {
    blockFilters + requestExceptionFilters + hidingFilters + hidingExceptionFilters
      + pageExceptionFilters
  }

  public var skippedFilters: Int { skipped.values.reduce(0) { $0 + $1.count } }
  public var boundedExceptions: Int { bounded.values.reduce(0) { $0 + $1.count } }
  public var unboundedExceptions: Int { unbounded.values.reduce(0) { $0 + $1.count } }

  public var ruleCount: Int { blockRules + exceptionRules + hidingRules + pageExceptionRules }

  public func skippedCount(_ reason: SkipReason) -> Int { skipped[reason]?.count ?? 0 }
  public func boundedCount(_ reason: SkipReason) -> Int { bounded[reason]?.count ?? 0 }
  public func unboundedCount(_ reason: SkipReason) -> Int { unbounded[reason]?.count ?? 0 }

  mutating func skip(_ reason: SkipReason, line: String) {
    skipped[reason, default: Bucket()].add(line)
  }

  mutating func bound(_ reason: SkipReason, line: String) {
    bounded[reason, default: Bucket()].add(line)
  }

  mutating func reject(_ reason: SkipReason, line: String) {
    unbounded[reason, default: Bucket()].add(line)
  }

  private static func entries(_ buckets: [SkipReason: Bucket]) -> [ReasonEntry] {
    buckets.keys.sorted { $0.rawValue < $1.rawValue }.map {
      ReasonEntry(reason: $0, count: buckets[$0]?.count ?? 0, examples: buckets[$0]?.examples ?? [])
    }
  }

  /// The report in the form that crosses the helper's socket.
  public func summary(converter: Int) -> ConversionSummary {
    ConversionSummary(
      converter: converter, filtersRead: filtersRead, filtersConverted: convertedFilters,
      ruleCount: ruleCount, skipped: Self.entries(skipped), bounded: Self.entries(bounded),
      unbounded: Self.entries(unbounded))
  }

  /// A plain text form, in a fixed order, so the same conversion prints the same report.
  public var text: String {
    var lines = [
      "filters read: \(filtersRead)",
      "filters converted: \(convertedFilters)",
      "  blocks: \(blockFilters)",
      "  request exceptions: \(requestExceptionFilters)",
      "  hiding: \(hidingFilters)",
      "  hiding exceptions: \(hidingExceptionFilters)",
      "  page exceptions: \(pageExceptionFilters)",
    ]

    func section(_ title: String, _ buckets: [SkipReason: Bucket], total: Int) {
      lines.append("\(title): \(total)")

      for entry in Self.entries(buckets) {
        lines.append("  \(entry.reason.text): \(entry.count)")

        for example in entry.examples { lines.append("    example: \(example)") }
      }
    }

    section("filters skipped", skipped, total: skippedFilters)
    section("exceptions written more broadly", bounded, total: boundedExceptions)

    lines += [
      "rules written: \(ruleCount)",
      "  blocks: \(blockRules)",
      "  request exceptions: \(exceptionRules)",
      "  hiding: \(hidingRules)",
      "  page exceptions: \(pageExceptionRules)",
    ]

    section("unbounded exceptions", unbounded, total: unboundedExceptions)

    return lines.joined(separator: "\n") + "\n"
  }
}

/// Whether the conversion's output may be used.
public enum ConversionVerdict: Equatable, Sendable {
  case accepted

  /// An exception cannot be bounded, so no list is written.
  case rejectedUnbounded

  /// No filter converted, so the list would hold no rule.
  case rejectedEmpty
}

/// The bytes of a converted list, its rule count, the report, and whether the list may be used.
/// A rejected conversion has no bytes.
public struct ConversionResult: Equatable, Sendable {
  public let output: [UInt8]
  public let ruleCount: Int
  public let report: ConversionReport
  public let verdict: ConversionVerdict
}
