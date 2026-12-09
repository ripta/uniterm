import ListWire

/// The options after `$` on a network filter, read into what the rule needs.
struct NetworkOptions {
  var types: [String] = []
  var negatedTypes: Set<String> = []
  var subdocument = false
  var loadType: String?
  var ifDomains: [String] = []
  var unlessDomains: [String] = []
  var matchCase = false

  /// Set on an exception whose domain condition WebKit cannot express. The condition is dropped, so
  /// the exception covers its whole address pattern. The report counts it as bounded.
  var widened: SkipReason?

  /// Page-level exceptions that the rule form cannot express as a request rule.
  var genericHide = false
  var elementHide = false
  var document = false

  var hasPageFlags: Bool { genericHide || elementHide || document }

  /// What a filter with no type option matches. Documents are left out, and so are popups. A
  /// filter that names a negated type starts from this set.
  static let everyRequestType = [
    "image", "style-sheet", "script", "font", "raw", "fetch", "svg-document", "media", "ping",
    "websocket", "other",
  ]

  private static let typeNames: [String: [String]] = [
    "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"],
    "css": ["style-sheet"], "font": ["font"], "media": ["media"],
    "xmlhttprequest": ["raw", "fetch"], "xhr": ["raw", "fetch"], "other": ["other"],
    "ping": ["ping"], "websocket": ["websocket"], "popup": ["popup"],
    "document": ["document"], "doc": ["document"],
  ]

  /// Options that matter only to a feature this converter has no part of. An exception that names
  /// one cannot stop a request block, so leaving it out leaves every supported rule as written.
  static let inertOnExceptions: Set<String> = [
    "csp", "inline-script", "inline-font", "rewrite", "removeparam", "redirect", "redirect-rule",
    "replace", "empty",
  ]

  /// Plugin content. WKWebView loads none, so a filter for it matches nothing, and leaving the
  /// negation of it out changes nothing either.
  static let typesWebKitNeverLoads: Set<String> = ["object", "object-subrequest", "plugin"]

  static func parse(_ text: String, isException: Bool) throws(Skip) -> NetworkOptions {
    var options = NetworkOptions()

    for raw in text.split(separator: ",", omittingEmptySubsequences: true) {
      var item = String(raw).lowercased()
      let negated = item.hasPrefix("~")

      if negated { item.removeFirst() }

      let name: String
      var value: String?

      if let equals = item.firstIndex(of: "=") {
        name = String(item[..<equals])
        value = String(item[item.index(after: equals)...])
      } else {
        name = item
      }

      switch name {
      case "third-party", "3p":
        options.loadType = negated ? "first-party" : "third-party"

      case "first-party", "1p":
        options.loadType = negated ? "third-party" : "first-party"

      case "match-case":
        options.matchCase = !negated

      case "subdocument", "frame":
        if negated {
          options.negatedTypes.insert("document")
        } else {
          options.subdocument = true
        }

      case "domain":
        guard let value, !negated else {
          throw isException ? Skip(.unknownExceptionOption, .unbounded) : Skip(.unsupportedOption)
        }

        do throws(Skip) {
          try options.readDomains(value)
        } catch {
          guard isException else { throw error }

          options.widened = error.reason
          options.ifDomains = []
          options.unlessDomains = []
        }

      case "generichide" where isException && !negated:
        options.genericHide = true

      case "elemhide" where isException && !negated:
        options.elementHide = true

      case "document" where isException && !negated:
        options.document = true

      case _ where typesWebKitNeverLoads.contains(name):
        if !negated { throw Skip(.typeWebKitNeverLoads) }

      default:
        if let mapped = typeNames[name] {
          if negated {
            options.negatedTypes.formUnion(mapped)
          } else {
            options.types.append(contentsOf: mapped)
          }
        } else if isException, inertOnExceptions.contains(name) {
          throw Skip(.featureStopsNoRequest)
        } else if isException {
          throw Skip(.unknownExceptionOption, .unbounded)
        } else {
          throw Skip(.unsupportedOption)
        }
      }
    }

    return options
  }

  private mutating func readDomains(_ value: String) throws(Skip) {
    var included: [String] = []
    var excluded: [String] = []

    for part in value.split(separator: "|", omittingEmptySubsequences: true) {
      var name = String(part)
      let negated = name.hasPrefix("~")

      if negated { name.removeFirst() }

      guard let domain = Domain.normalized(name) else {
        throw Skip(.domainOutsideMatching)
      }

      if negated {
        excluded.append(domain)
      } else {
        included.append(domain)
      }
    }

    guard included.isEmpty || excluded.isEmpty else {
      throw Skip(.domainOptionMixesDomains)
    }

    ifDomains = included
    unlessDomains = excluded
  }

  /// The resource types of the rule, or nil for every type. A negated type starts from the set of
  /// every request type.
  var resourceTypes: [String]? {
    if !types.isEmpty {
      var seen: Set<String> = []

      return types.filter { seen.insert($0).inserted }
    }

    if !negatedTypes.isEmpty {
      return Self.everyRequestType.filter { !negatedTypes.contains($0) }
    }

    return nil
  }
}
