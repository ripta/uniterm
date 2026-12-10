import Foundation
import ListWire

/// A line that splits at a cosmetic marker, such as `example.com##.banner`.
struct CosmeticLine {
  enum Kind {
    case hide
    case exception
    case extended(String)
  }

  let domains: String
  let kind: Kind
  let selector: String

  private static let markers: [(String, Kind)] = [
    ("#@?#", .extended("#@?#")), ("#@$#", .extended("#@$#")), ("#@%#", .extended("#@%#")),
    ("#?#", .extended("#?#")), ("#$#", .extended("#$#")), ("#%#", .extended("#%#")),
    ("#@#", .exception), ("##", .hide),
  ]

  private static let domainCharacters: Set<Unicode.Scalar> = Set(
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,~*_-/".unicodeScalars)

  /// Nil when the line is a network filter. A `#` inside an address pattern leaves the text
  /// before it with characters that no domain list holds.
  init?(_ line: String) {
    var from = line.startIndex

    while let hash = line[from...].firstIndex(of: "#") {
      let prefix = line[..<hash]

      guard prefix.unicodeScalars.allSatisfy({ Self.domainCharacters.contains($0) }) else {
        return nil
      }

      let rest = line[hash...]

      for (marker, kind) in Self.markers where rest.hasPrefix(marker) {
        self.domains = String(prefix)
        self.kind = kind
        self.selector = String(rest.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)

        return
      }

      from = line.index(after: hash)
    }

    return nil
  }
}

extension ConversionState {
  mutating func readCosmetic(_ line: CosmeticLine) throws(Skip) {
    if case .extended = line.kind { throw Skip(.extendedCosmetic) }

    if options.hiding == .none { throw Skip(.hidingLeftOutByOptions) }

    var includes: [String] = []
    var excludes: [String] = []
    var unmatchable = false

    for part in line.domains.split(separator: ",", omittingEmptySubsequences: true) {
      var name = String(part)
      let negated = name.hasPrefix("~")

      if negated { name.removeFirst() }

      guard let domain = Domain.normalized(name) else {
        unmatchable = true
        continue
      }

      if negated {
        excludes.append(domain)
      } else {
        includes.append(domain)
      }
    }

    guard SelectorCheck.isPlain(line.selector) else {
      if case .exception = line.kind { throw Skip(.exceptionSelectorLeftOut) }

      throw Skip(.selectorNotPlain)
    }

    switch line.kind {
    case .hide:
      if unmatchable { throw Skip(.domainOutsideMatching) }

      if options.hiding == .generic, !includes.isEmpty {
        throw Skip(.domainHidingLeftOutByOptions)
      }

      hideEntries.append(
        HideEntry(
          line: currentLine, selector: line.selector, includes: includes, excludes: excludes))

    case .exception:
      // A domain WebKit cannot name, or a list of excluded domains alone, leaves the places the
      // exception applies unknown. Removing the selector's hiding everywhere bounds it, since a
      // removed hide never blocks content.
      if unmatchable || (includes.isEmpty && !excludes.isEmpty) {
        report.bound(
          unmatchable ? .domainOutsideMatching : .hidingExceptionOnlyExcluded, line: currentLine)

        hideExceptions.append(HideException(selector: line.selector, domains: []))
      } else {
        hideExceptions.append(HideException(selector: line.selector, domains: includes))
      }

      report.hidingExceptionFilters += 1

    case .extended:
      break
    }
  }

  /// Groups the hiding filters into few rules. A hiding rule holds either `if-domain` or
  /// `unless-domain`, never both, and every selector of a rule shares its domains.
  ///
  /// An exception that WebKit cannot express as a per-rule exclusion removes the hiding it names.
  /// Removing a hide never blocks content, so the exception stays faithful in the direction that
  /// matters.
  mutating func buildHiding() -> (generic: [String], specific: [String]) {
    var everywhereOff: Set<String> = []
    var exceptedOn: [String: Set<String>] = [:]

    for exception in hideExceptions {
      if exception.domains.isEmpty {
        everywhereOff.insert(exception.selector)
      } else {
        exceptedOn[exception.selector, default: []].formUnion(exception.domains)
      }
    }

    let pageOff = Set(genericHideOff + elementHideOff)

    var order: [String] = []
    var groups: [String: (rule: Rule, selectors: [String], seen: Set<String>)] = [:]

    for entry in hideEntries {
      guard !everywhereOff.contains(entry.selector) else {
        report.skip(.hidingRemovedByException, line: entry.line)
        continue
      }

      var template = Rule(urlFilter: ".*", action: .hide(selector: ""))

      if entry.includes.isEmpty {
        let unless = Set(entry.excludes).union(exceptedOn[entry.selector] ?? []).union(pageOff)

        template.unlessDomains = unless.sorted()
      } else {
        guard entry.excludes.isEmpty else {
          report.skip(.hidingMixesDomains, line: entry.line)
          continue
        }

        let blocked = (exceptedOn[entry.selector] ?? []).union(elementHideOff)

        let kept = entry.includes.filter { domain in
          !blocked.contains { Domain.overlap(domain, $0) }
        }

        guard !kept.isEmpty else {
          report.skip(.hidingRemovedByException, line: entry.line)
          continue
        }

        template.ifDomains = Set(kept).sorted()
      }

      let key =
        template.ifDomains.isEmpty
        ? "u:" + template.unlessDomains.joined(separator: ",")
        : "i:" + template.ifDomains.joined(separator: ",")

      if groups[key] == nil {
        order.append(key)
        groups[key] = (template, [], [])
      }

      // The group is changed where it sits. A copy taken out and put back would copy a group of
      // many selectors for every filter, which takes minutes for a list at the size bound.
      if groups[key]!.seen.insert(entry.selector).inserted {
        groups[key]!.selectors.append(entry.selector)
      }

      report.hidingFilters += 1
    }

    var generic: [String] = []
    var specific: [String] = []

    for key in order {
      guard let group = groups[key] else { continue }

      let isGeneric = key.hasPrefix("u:")

      var start = 0

      while start < group.selectors.count {
        let end = min(start + options.selectorsPerRule, group.selectors.count)
        var rule = group.rule

        rule.action = .hide(selector: group.selectors[start..<end].joined(separator: ","))

        if isGeneric { generic.append(rule.json) } else { specific.append(rule.json) }

        start = end
      }
    }

    return (generic, specific)
  }
}
