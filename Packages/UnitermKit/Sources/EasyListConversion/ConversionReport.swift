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

  /// Filters left out, counted by the reason. Each filter counts once.
  public var skipped: [String: Int] = [:]

  /// Exceptions whose effect on the supported rules cannot be bounded. A conversion with any of
  /// these has no honest output, so the tool fails on it.
  public var unboundedExceptions = 0

  public var blockRules = 0
  public var exceptionRules = 0
  public var hidingRules = 0
  public var pageExceptionRules = 0

  public init() {}

  public var convertedFilters: Int {
    blockFilters + requestExceptionFilters + hidingFilters + hidingExceptionFilters
      + pageExceptionFilters
  }

  public var skippedFilters: Int { skipped.values.reduce(0, +) }

  public var ruleCount: Int { blockRules + exceptionRules + hidingRules + pageExceptionRules }

  mutating func skip(_ reason: String) {
    skipped[reason, default: 0] += 1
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
      "filters skipped: \(skippedFilters)",
    ]

    for reason in skipped.keys.sorted() { lines.append("  \(reason): \(skipped[reason] ?? 0)") }

    lines += [
      "rules written: \(ruleCount)",
      "  blocks: \(blockRules)",
      "  request exceptions: \(exceptionRules)",
      "  hiding: \(hidingRules)",
      "  page exceptions: \(pageExceptionRules)",
      "unbounded exceptions: \(unboundedExceptions)",
    ]

    return lines.joined(separator: "\n") + "\n"
  }
}

/// The bytes of a converted list, its rule count, and the report.
public struct ConversionResult: Equatable, Sendable {
  public let output: [UInt8]
  public let ruleCount: Int
  public let report: ConversionReport
}
