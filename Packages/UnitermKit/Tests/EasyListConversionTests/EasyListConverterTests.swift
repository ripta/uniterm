import XCTest

@testable import BrowserModel
@testable import EasyListConversion
@testable import ListWire

/// The converter's rules, one at a time, and the bytes it writes. Each test names the rule of the
/// WebKit subset or of EasyList that it holds the converter to.
final class EasyListConverterTests: XCTestCase {
  private typealias Rule = [String: Any]

  private func convert(
    _ lines: String..., options: ConversionOptions = ConversionOptions()
  ) -> (rules: [Rule], result: ConversionResult) {
    let result = EasyListConverter.convert(lines: lines, options: options)

    guard result.verdict == .accepted else { return ([], result) }

    let parsed = try? JSONSerialization.jsonObject(with: Data(result.output)) as? [Rule]

    XCTAssertNotNil(parsed, "the output is not a JSON list")

    return (parsed ?? [], result)
  }

  private func trigger(_ rule: Rule) -> [String: Any] { rule["trigger"] as? [String: Any] ?? [:] }
  private func action(_ rule: Rule) -> [String: Any] { rule["action"] as? [String: Any] ?? [:] }

  private func filter(_ rule: Rule) -> String { trigger(rule)["url-filter"] as? String ?? "" }
  private func actionType(_ rule: Rule) -> String { action(rule)["type"] as? String ?? "" }

  // MARK: WebKit's regular expression subset

  /// A url-filter outside the subset fails the compile of the whole list. This pins the characters
  /// the converter may write, over a spread of patterns.
  func testEveryURLFilterStaysInsideTheSubset() {
    let lines = [
      "||ads.example.com^", "|https://x.example/a?b=c|", "/banner/*/ad_*.gif", "*/pixel.gif?",
      "||x.example/a(b)[c]{2}|d", "-ad-banner-", "||cacheserve.*/promodisplay/", "&ad_type=",
    ]

    let rules = EasyListConverter.convert(lines: lines, options: ConversionOptions())
    let parsed = try? JSONSerialization.jsonObject(with: Data(rules.output)) as? [Rule]

    XCTAssertEqual(parsed?.count, lines.count)

    for rule in parsed ?? [] {
      let regex = filter(rule)

      XCTAssertTrue(regex.unicodeScalars.allSatisfy { $0.isASCII }, regex)

      var escaped = false
      var depth = 0
      var groups = 0

      for character in regex {
        if escaped {
          escaped = false
          continue
        }

        switch character {
        case "\\": escaped = true
        case "{": XCTFail("a counted repeat is outside the subset: \(regex)")
        case "(":
          depth += 1
          groups += 1
        case ")": depth -= 1
        case "|": XCTFail("an alternation is outside the subset: \(regex)")
        default: break
        }
      }

      XCTAssertEqual(depth, 0, regex)
      XCTAssertLessThanOrEqual(groups, 1, regex)
    }
  }

  func testAHostAnchorKeepsAMatchInsideTheHostName() throws {
    let (rules, _) = convert("||ads.example.com^")
    let regex = filter(try XCTUnwrap(rules.first))

    XCTAssertEqual(regex, #"^[^:]+://([^/]+\.)?ads\.example\.com[:/]"#)

    let expression = try NSRegularExpression(pattern: regex)

    func matches(_ url: String) -> Bool {
      expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    XCTAssertTrue(matches("https://ads.example.com/x.js"))
    XCTAssertTrue(matches("https://cdn.ads.example.com/x.js"))
    XCTAssertTrue(matches("https://ads.example.com:8080/x.js"))
    XCTAssertFalse(matches("https://notads.example.com/x.js"))
    XCTAssertFalse(matches("https://example.org/ads.example.com/x.js"))
  }

  /// ABP's separator also matches the end of the address. The class cannot say so, so a pattern
  /// that ends in one gets a second rule that ends the address there. The separator after a host
  /// needs none, since an address always has a path.
  func testATrailingSeparatorAlsoMatchesTheEndOfTheAddress() throws {
    let (rules, _) = convert(
      "@@||example.com/files/promo.png^", "/ads/banner^", "||host.example^", "||h.example^x^")

    let filters = rules.map(filter)

    XCTAssertEqual(filters.filter { $0.hasSuffix("promo\\.png$") }.count, 1)
    XCTAssertEqual(filters.filter { $0.hasSuffix("/ads/banner$") }.count, 1)
    XCTAssertEqual(filters.filter { $0.hasSuffix("host\\.example[:/]") }.count, 1)
    XCTAssertEqual(filters.filter { $0.contains("host\\.example$") }.count, 0)
    XCTAssertEqual(filters.filter { $0.hasSuffix("x$") }.count, 1)
    XCTAssertEqual(rules.count, 7)

    let exception = try XCTUnwrap(rules.first { filter($0).hasSuffix("promo\\.png$") })

    XCTAssertEqual(actionType(exception), "ignore-previous-rules")

    let block = try XCTUnwrap(rules.first { filter($0).hasSuffix("/ads/banner$") })
    let expression = try NSRegularExpression(pattern: filter(block))

    func matches(_ url: String) -> Bool {
      expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    XCTAssertTrue(matches("http://a.test/ads/banner"))
    XCTAssertFalse(matches("http://a.test/ads/banners"))
  }

  func testAFilterOutsideTheSubsetIsSkippedAndCounted() {
    let (rules, result) = convert(
      "/ads?[0-9]+/", "||b\u{00FC}cher.example^", "||ok.example^", "||has space.example^")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(result.report.skippedCount(.regularExpression), 1)
    XCTAssertEqual(result.report.skippedCount(.patternCharacters), 2)
  }

  func testAPatternWithNoRestrictionIsSkippedSinceItWouldBlockEverything() {
    let (rules, result) = convert("*", "$third-party")

    XCTAssertTrue(rules.isEmpty)
    XCTAssertEqual(result.report.skippedCount(.patternMatchesEverything), 2)
  }

  // MARK: Types and load type

  func testABlockWithNoTypeNamesNoResourceType() throws {
    let (rules, _) = convert("||ads.example^")
    let rule = try XCTUnwrap(rules.first)

    XCTAssertNil(trigger(rule)["resource-type"])
    XCTAssertNil(trigger(rule)["load-type"])
  }

  func testAThirdPartyBlockCoversEveryTypeIncludingFrames() throws {
    let (rules, _) = convert("||ads.example^$third-party")
    let rule = try XCTUnwrap(rules.first)

    XCTAssertNil(trigger(rule)["resource-type"])
    XCTAssertEqual(trigger(rule)["load-type"] as? [String], ["third-party"])
  }

  func testTypesMapToWebKitNames() throws {
    let (rules, _) = convert(
      "||a.example^$script,image", "||b.example^$stylesheet", "||c.example^$xmlhttprequest",
      "||d.example^$popup")

    XCTAssertEqual(trigger(rules[0])["resource-type"] as? [String], ["script", "image"])
    XCTAssertEqual(trigger(rules[1])["resource-type"] as? [String], ["style-sheet"])
    XCTAssertEqual(trigger(rules[2])["resource-type"] as? [String], ["raw", "fetch"])
    XCTAssertEqual(trigger(rules[3])["resource-type"] as? [String], ["popup"])
  }

  func testANegatedTypeStartsFromEveryRequestType() throws {
    let (rules, _) = convert("||a.example^$~script")
    let types = try XCTUnwrap(trigger(try XCTUnwrap(rules.first))["resource-type"] as? [String])

    XCTAssertFalse(types.contains("script"))
    XCTAssertFalse(types.contains("document"))
    XCTAssertFalse(types.contains("popup"))
    XCTAssertTrue(types.contains("image"))
  }

  func testASubdocumentBlockIsLimitedToChildFrames() throws {
    let (rules, _) = convert("||a.example^$subdocument", "||b.example^$script,subdocument")

    XCTAssertEqual(rules.count, 3)

    for index in [0, 2] {
      XCTAssertEqual(trigger(rules[index])["resource-type"] as? [String], ["document"])
      XCTAssertEqual(trigger(rules[index])["load-context"] as? [String], ["child-frame"])
    }

    XCTAssertEqual(trigger(rules[1])["resource-type"] as? [String], ["script"])
    XCTAssertNil(trigger(rules[1])["load-context"])
  }

  func testFirstPartyAndMatchCase() throws {
    let (rules, _) = convert("||a.example/Ad$~third-party,match-case")
    let rule = try XCTUnwrap(rules.first)

    XCTAssertEqual(trigger(rule)["load-type"] as? [String], ["first-party"])
    XCTAssertEqual(trigger(rule)["url-filter-is-case-sensitive"] as? Bool, true)
    XCTAssertTrue(filter(rule).contains("/Ad"))
  }

  func testAFilterIsMatchedWithoutCaseUnlessItAsks() throws {
    let (rules, _) = convert("||A.Example/AD")

    XCTAssertEqual(filter(try XCTUnwrap(rules.first)), #"^[^:]+://([^/]+\.)?a\.example/ad"#)
    XCTAssertNil(trigger(try XCTUnwrap(rules.first))["url-filter-is-case-sensitive"])
  }

  // MARK: Domains

  func testDomainsBecomeIfOrUnlessDomain() throws {
    let (rules, result) = convert(
      "||a.example^$domain=One.com|two.org", "||b.example^$domain=~one.com|~two.org",
      "||c.example^$domain=one.com|~two.org", "||d.example^$domain=example.*")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(trigger(rules[0])["if-domain"] as? [String], ["*one.com", "*two.org"])
    XCTAssertEqual(trigger(rules[1])["unless-domain"] as? [String], ["*one.com", "*two.org"])
    XCTAssertEqual(result.report.skippedCount(.domainOptionMixesDomains), 1)
    XCTAssertEqual(result.report.skippedCount(.domainOutsideMatching), 1)
  }

  func testAnyOtherOptionOnABlockSkipsIt() {
    let (rules, result) = convert(
      "||a.example^$redirect=noop.js", "||b.example^$important", "||c.example^$badfilter")

    XCTAssertTrue(rules.isEmpty)
    XCTAssertEqual(result.report.skippedCount(.unsupportedOption), 3)
  }

  // MARK: Order and exceptions

  func testBlocksComeFirstThenRequestExceptionsThenHidingThenPageExceptions() {
    let (rules, _) = convert(
      "##.ad", "@@||x.example^$document", "@@||ads.example/ok.js", "||ads.example^",
      "site.example##.promo", "||other.example^")

    XCTAssertEqual(
      rules.map(actionType),
      [
        "block", "block", "ignore-previous-rules", "css-display-none", "css-display-none",
        "ignore-previous-rules",
      ])
    XCTAssertEqual(
      trigger(rules[5])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?x\.example(:[0-9]*)?[/?#]"#])
  }

  func testARequestExceptionKeepsItsConditions() throws {
    let (rules, _) = convert("@@||ads.example/ok.js$script,domain=news.example")
    let rule = try XCTUnwrap(rules.first)

    XCTAssertEqual(actionType(rule), "ignore-previous-rules")
    XCTAssertEqual(trigger(rule)["resource-type"] as? [String], ["script"])
    XCTAssertEqual(trigger(rule)["if-domain"] as? [String], ["*news.example"])
  }

  func testAnExceptionForAFeatureThatStopsNoRequestIsIgnoredAndNotUnbounded() {
    let (rules, result) = convert("@@||google.com/recaptcha/$csp,subdocument")

    XCTAssertTrue(rules.isEmpty)
    XCTAssertEqual(result.report.unboundedExceptions, 0)
    XCTAssertEqual(
      result.report.skippedCount(.featureStopsNoRequest), 1)
  }

  func testAnObjectFilterIsLeftOutAndItsNegationChangesNothing() {
    let (rules, result) = convert(
      "||a.example^$object", "@@||b.example^$object", "||c.example^$~object")

    XCTAssertEqual(rules.count, 1)
    XCTAssertNil(trigger(rules[0])["resource-type"])
    XCTAssertEqual(result.report.unboundedExceptions, 0)
    XCTAssertEqual(result.report.skippedCount(.typeWebKitNeverLoads), 2)
  }

  func testAnExceptionThatCannotBeBoundedRejectsTheWholeList() {
    let (rules, result) = convert("@@||x.example^$genericblock", "||ads.example^")

    XCTAssertTrue(rules.isEmpty)
    XCTAssertEqual(result.verdict, .rejectedUnbounded)
    XCTAssertTrue(result.output.isEmpty)
    XCTAssertEqual(result.ruleCount, 0)
    XCTAssertEqual(result.report.unboundedExceptions, 1)
    XCTAssertEqual(result.report.unboundedCount(.unknownExceptionOption), 1)
  }

  // MARK: Hiding

  func testGenericSelectorsShareOneRuleAndChunkAtTheOptionBound() {
    let (rules, _) = convert(
      "##.a", "##.b", "##.a", "##div > .c", options: ConversionOptions(selectorsPerRule: 2))

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(action(rules[0])["selector"] as? String, ".a,.b")
    XCTAssertEqual(action(rules[1])["selector"] as? String, "div > .c")
    XCTAssertEqual(filter(rules[0]), ".*")
  }

  func testDomainSpecificSelectorsGroupByDomain() throws {
    let (rules, _) = convert("one.example##.a", "one.example##.b", "one.example,two.example##.c")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(trigger(rules[0])["if-domain"] as? [String], ["*one.example"])
    XCTAssertEqual(action(rules[0])["selector"] as? String, ".a,.b")
    XCTAssertEqual(
      trigger(rules[1])["if-domain"] as? [String], ["*one.example", "*two.example"])
  }

  func testProceduralAndExtendedSelectorsAreSkipped() {
    let (rules, result) = convert(
      "##.a:-abp-has(.b)", "##.a:has-text(Ad)", "##.a:xpath(//div)", "example.com#?#.a:has(.b)",
      "##+js(abort-on-property-read, x)", "##.a::before", "##div:contains(ad)", "##.ok")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(result.report.skippedCount(.selectorNotPlain), 6)
    XCTAssertEqual(result.report.skippedCount(.extendedCosmetic), 1)
  }

  func testPlainSelectorsKeepTheirQuotedValues() {
    let (rules, _) = convert(#"##a[href^="https://ads.example/"]:not(.keep)"#, "##.a:first-child")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(
      action(rules[0])["selector"] as? String,
      #"a[href^="https://ads.example/"]:not(.keep),.a:first-child"#)
  }

  func testACosmeticExceptionExcludesOnlyThatSelectorsDomains() {
    let (rules, result) = convert("##.a", "##.b", "news.example#@#.a")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(action(rules[0])["selector"] as? String, ".a")
    XCTAssertEqual(trigger(rules[0])["unless-domain"] as? [String], ["*news.example"])
    XCTAssertEqual(action(rules[1])["selector"] as? String, ".b")
    XCTAssertNil(trigger(rules[1])["unless-domain"])
    XCTAssertEqual(result.report.hidingExceptionFilters, 1)
  }

  func testAnExceptionForEveryDomainRemovesTheSelector() {
    let (rules, result) = convert("##.a", "site.example##.a", "##.b", "#@#.a")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(action(rules[0])["selector"] as? String, ".b")
    XCTAssertEqual(result.report.skippedCount(.hidingRemovedByException), 2)
  }

  func testGenericHideAndElementHideExceptionsExcludeTheirSiteFromGenericRules() {
    let (rules, result) = convert(
      "##.a", "site.example##.specific", "@@||plain.example^$generichide",
      "@@||both.example^$elemhide")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(
      trigger(rules[0])["unless-domain"] as? [String], ["*both.example", "*plain.example"])
    XCTAssertEqual(trigger(rules[1])["if-domain"] as? [String], ["*site.example"])
    XCTAssertEqual(result.report.pageExceptionFilters, 2)
  }

  func testAnElementHideExceptionRemovesSpecificHidingOnThatSite() {
    let (rules, _) = convert(
      "site.example,other.example##.a", "@@||sub.site.example^$elemhide")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(trigger(rules[0])["if-domain"] as? [String], ["*other.example"])
  }

  func testADocumentExceptionIsAFinalIgnoreRuleOnThatSite() throws {
    let (rules, _) = convert("@@||safe.example^$document", "||ads.example^")

    XCTAssertEqual(rules.map(actionType), ["block", "ignore-previous-rules"])
    XCTAssertEqual(filter(rules[1]), ".*")
    XCTAssertEqual(
      trigger(rules[1])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?safe\.example(:[0-9]*)?[/?#]"#])
  }

  func testTheHidingOptionDropsDomainSpecificHidingThenAllHiding() {
    let lines = ["##.a", "site.example##.b", "||ads.example^"]

    XCTAssertEqual(convert(lines[0], lines[1], lines[2]).rules.count, 3)

    let generic = convert(
      lines[0], lines[1], lines[2], options: ConversionOptions(hiding: .generic))

    XCTAssertEqual(generic.rules.map(actionType), ["block", "css-display-none"])

    let none = convert(lines[0], lines[1], lines[2], options: ConversionOptions(hiding: .none))

    XCTAssertEqual(none.rules.map(actionType), ["block"])
  }

  // MARK: Bytes

  func testTheOptionsReadBackFromTheirCanonicalForm() {
    let options = ConversionOptions(hiding: .generic, selectorsPerRule: 40)

    XCTAssertEqual(options.canonical, "hiding=generic;selectors-per-rule=40")
    XCTAssertEqual(ConversionOptions(canonical: options.canonical), options)
    XCTAssertNil(ConversionOptions(canonical: "selectors-per-rule=40;hiding=generic"))
    XCTAssertNil(ConversionOptions(canonical: "hiding=most;selectors-per-rule=40"))
    XCTAssertNil(ConversionOptions(canonical: "hiding=all;selectors-per-rule=0"))
  }

  /// Pins the exact bytes for a small input. The JSON writer is hand-rolled so the bytes do not
  /// move with Foundation, so a change here is a change to what the pin hashes.
  func testTheOutputBytesAreFixedForAnInput() {
    let input = [
      "! a comment", "[Adblock Plus 2.0]", "||ads.example.com^$third-party",
      "/banner/*$image,domain=a.com|b.com", "@@||ads.example.com/ok.js^$script", "##.ad-box",
      "site.com##.promo",
    ]

    let expected =
      #"[{"trigger":{"url-filter":"^[^:]+://([^/]+\\.)?ads\\.example\\.com[:/]","load-type":["third-party"]},"action":{"type":"block"}},"#
      + #"{"trigger":{"url-filter":"/banner/","resource-type":["image"],"if-domain":["*a.com","*b.com"]},"action":{"type":"block"}},"#
      + #"{"trigger":{"url-filter":"^[^:]+://([^/]+\\.)?ads\\.example\\.com/ok\\.js[^a-zA-Z0-9_.%-]","resource-type":["script"]},"action":{"type":"ignore-previous-rules"}},"#
      + #"{"trigger":{"url-filter":"^[^:]+://([^/]+\\.)?ads\\.example\\.com/ok\\.js$","resource-type":["script"]},"action":{"type":"ignore-previous-rules"}},"#
      + #"{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","selector":".ad-box"}},"#
      + #"{"trigger":{"url-filter":".*","if-domain":["*site.com"]},"action":{"type":"css-display-none","selector":".promo"}}]"#

    let first = EasyListConverter.convert(lines: input, options: ConversionOptions())
    let second = EasyListConverter.convert(lines: input, options: ConversionOptions())

    XCTAssertEqual(String(decoding: first.output, as: UTF8.self), expected)
    XCTAssertEqual(first, second)
    XCTAssertEqual(first.ruleCount, 6)
  }

  func testTheWriterEscapesWhatJSONRequires() throws {
    let (rules, _) = convert(#"##a[title="x\y"]"#, "##a[title='caf\u{00E9}']")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(
      action(rules[0])["selector"] as? String, "a[title=\"x\\y\"],a[title='caf\u{00E9}']")
  }

  func testTheOutputPassesTheBrowsersOwnChecks() throws {
    let (_, result) = convert(
      "||ads.example^", "##.ad", "site.example##.b", "@@||ads.example/ok.js^")

    let checked = try ContentBlockingRules.validate(Data(result.output))

    XCTAssertEqual(checked.ruleCount, result.ruleCount)
  }

  func testAReportCountsEveryFilterOnce() {
    let (_, result) = convert(
      "! comment", "||a.example^", "||a.example^", "/re+/", "##.a", "x.example#?#.b")

    let report = result.report

    XCTAssertEqual(report.filtersRead, 5)
    XCTAssertEqual(report.convertedFilters + report.skippedFilters, report.filtersRead)
    XCTAssertEqual(report.blockFilters, 2)
    XCTAssertEqual(report.blockRules, 1, "an identical rule is written once")
    XCTAssertTrue(report.text.contains("filters read: 5"))
  }

  // MARK: Exceptions WebKit cannot express

  func testARequestExceptionWithAnUnmatchableDomainCoversItsWholePattern() throws {
    let (rules, result) = convert(
      "||ads.example^", "@@||ads.example/ok.js$script,domain=news.example|site.*",
      "@@||ads.example/two.js$domain=~one.example|~two.*")

    XCTAssertEqual(
      rules.map(actionType), ["block", "ignore-previous-rules", "ignore-previous-rules"])

    for rule in rules.dropFirst() {
      XCTAssertNil(trigger(rule)["if-domain"])
      XCTAssertNil(trigger(rule)["unless-domain"])
    }

    XCTAssertEqual(result.report.boundedCount(.domainOutsideMatching), 2)
    XCTAssertEqual(result.report.unboundedExceptions, 0)
    XCTAssertEqual(result.verdict, .accepted)
  }

  func testAnExceptionThatMixesIncludedAndExcludedDomainsCoversItsWholePattern() {
    let (rules, result) = convert("||a.example^", "@@||a.example/x$domain=one.com|~two.com")

    XCTAssertEqual(rules.count, 2)
    XCTAssertNil(trigger(rules[1])["if-domain"])
    XCTAssertEqual(result.report.boundedCount(.domainOptionMixesDomains), 1)
  }

  func testAnExceptionWithAPatternWebKitCannotMatchLiftsRulesOnThePagesItNames() {
    let (rules, result) = convert(
      "||ads.example^", "@@/ads?[0-9]+/$domain=news.example|other.example",
      "@@||b\u{00FC}cher.example/x$domain=shop.example")

    XCTAssertEqual(
      rules.map(actionType),
      ["block", "ignore-previous-rules", "ignore-previous-rules", "ignore-previous-rules"])
    XCTAssertEqual(
      trigger(rules[1])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?news\.example(:[0-9]*)?[/?#]"#])
    XCTAssertEqual(filter(rules[1]), ".*")
    XCTAssertEqual(result.report.boundedCount(.regularExpression), 1)
    XCTAssertEqual(result.report.boundedCount(.patternCharacters), 1)
    XCTAssertEqual(result.verdict, .accepted)
  }

  func testAnExceptionWithAPatternWebKitCannotMatchAndNoPagesRejectsTheList() {
    for line in [
      "@@/ads?[0-9]+/", "@@/ads?[0-9]+/$domain=~news.example", "@@||b\u{00FC}cher.example/x",
    ] {
      let (rules, result) = convert("||ads.example^", line)

      XCTAssertTrue(rules.isEmpty, line)
      XCTAssertEqual(result.verdict, .rejectedUnbounded, line)
      XCTAssertEqual(result.report.unboundedExceptions, 1, line)
      XCTAssertTrue(result.output.isEmpty, line)
    }
  }

  func testAnExceptionWithAnUnknownOptionRejectsTheList() {
    let (_, result) = convert("||ads.example^", "@@||ads.example/x^$somethingnew")

    XCTAssertEqual(result.verdict, .rejectedUnbounded)
    XCTAssertEqual(result.report.unboundedCount(.unknownExceptionOption), 1)
  }

  func testAPageExceptionThatNamesNoHostIsBoundedByTheTopAddress() throws {
    let (rules, result) = convert(
      "||ads.example^", "##.ad", "@@://10.0.0.$generichide",
      "@@||shop.example/cart/$document", "@@||keep.example^$elemhide,domain=a.com")

    XCTAssertEqual(rules.map(actionType), ["block", "css-display-none", "ignore-previous-rules"])
    XCTAssertEqual(trigger(rules[1])["unless-domain"] as? [String], ["*a.com"])
    XCTAssertEqual(filter(rules[2]), ".*")
    XCTAssertEqual(
      trigger(rules[2])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?shop\.example/cart/"#])
    XCTAssertEqual(result.report.boundedCount(.pageExceptionNotOneHost), 1)
    XCTAssertEqual(result.report.boundedCount(.pageExceptionOtherConditions), 1)
    XCTAssertEqual(result.report.skippedCount(.pageExceptionNotOneHost), 1)
    XCTAssertEqual(result.report.pageExceptionFilters, 2)
  }

  /// Catches a page exception that names pages only through its domains and is written as an
  /// ignore rule on every address. That would lift every block on every page.
  func testAPageExceptionWithOnlyDomainsNamesThosePagesAndNeverEveryPage() {
    let (rules, result) = convert(
      "||ads.example^", "##.ad", "@@$generichide,domain=a.com|b.com", "@@$document,domain=c.com")

    XCTAssertEqual(
      rules.map(actionType), ["block", "css-display-none", "ignore-previous-rules"])
    XCTAssertEqual(trigger(rules[1])["unless-domain"] as? [String], ["*a.com", "*b.com"])
    XCTAssertEqual(
      trigger(rules[2])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?c\.com(:[0-9]*)?[/?#]"#])
    XCTAssertNil(trigger(rules[2])["if-domain"])
    XCTAssertEqual(result.report.boundedExceptions, 0)
    XCTAssertEqual(result.report.pageExceptionFilters, 2)
  }

  /// Catches a `$document` exception whose pattern could match inside a query or a longer host.
  /// The list is refused, since a lift that reaches other pages is not bounded.
  func testAUnanchoredDocumentExceptionRejectsTheList() {
    for line in ["@@/page/exempt$document", "@@localhost/$document"] {
      let (_, result) = convert("||ads.example^", line)

      XCTAssertEqual(result.verdict, .rejectedUnbounded, line)
    }
  }

  /// Catches a hiding-only page exception by address that becomes a rule of its own. Such a rule
  /// names no resource type, so it would lift the blocks before it. The exception is left out and
  /// the hiding stays.
  func testAHidingOnlyPageExceptionByAddressIsLeftOutAndNeverALift() {
    let (rules, result) = convert("||ads.example^", "##.ad", "@@://localhost/$generichide")

    XCTAssertEqual(rules.map(actionType), ["block", "css-display-none"])
    XCTAssertEqual(result.report.skippedCount(.pageExceptionNotOneHost), 1)
  }

  /// Catches a `$document` pattern that stops inside a host, such as `|http://10.0.0.`, which
  /// names `http://10.0.0.1.example.test/` too. It has no bound, so the list is refused.
  func testADocumentExceptionThatStopsInsideAHostRejectsTheList() {
    for line in ["@@|http://10.0.0.$document", "@@||10.0.0.$document", "@@://10.0.0.$document"] {
      let (_, result) = convert("||ads.example^", line)

      XCTAssertEqual(result.verdict, .rejectedUnbounded, line)
    }
  }

  /// Catches a `$document` pattern with a port that has no end bound, so `||host:8080` also
  /// names `host:80801`. The expression has to end the port and the host.
  func testADocumentExceptionWithAPortEndsAtTheEndOfThePort() {
    let (rules, _) = convert("||ads.example^", "@@||host.example:8080$document")

    XCTAssertEqual(rules.map(actionType), ["block", "ignore-previous-rules"])
    XCTAssertEqual(
      trigger(rules[1])["if-top-url"] as? [String],
      [#"^[^:]+://([^/@]+\.)?host\.example:8080[/?#]"#])
  }

  /// Catches a host expression that a userinfo before the real host can satisfy. The prefix keeps
  /// `@` out, and the host ends at an optional port and a path, query, or fragment.
  func testAHostAddressKeepsUserinfoOutAndEndsTheHost() {
    XCTAssertEqual(
      ConversionState.hostAddress("optout.example"),
      [#"^[^:]+://([^/@]+\.)?optout\.example(:[0-9]*)?[/?#]"#])
  }

  func testAPageExceptionThatNamesNoPageRejectsTheList() {
    for line in ["@@$document", "@@$generichide,domain=~a.com", "@@$generichide,domain=a.*"] {
      let (_, result) = convert("||ads.example^", line)

      XCTAssertEqual(result.verdict, .rejectedUnbounded, line)
    }
  }

  func testACosmeticExceptionBesideAnUnrelatedSelectorRemovesOnlyItsOwnSelector() {
    let (rules, result) = convert(
      "##.a", "##.b", "##.c", "##.d", "other.example#@#.a", "~one.example#@#.b",
      "site.*#@#.c")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(action(rules[0])["selector"] as? String, ".a")
    XCTAssertEqual(trigger(rules[0])["unless-domain"] as? [String], ["*other.example"])
    XCTAssertEqual(action(rules[1])["selector"] as? String, ".d")
    XCTAssertEqual(result.report.skippedCount(.hidingRemovedByException), 2)
    XCTAssertEqual(result.report.boundedCount(.hidingExceptionOnlyExcluded), 1)
    XCTAssertEqual(result.report.boundedCount(.domainOutsideMatching), 1)
    XCTAssertEqual(result.verdict, .accepted)
  }

  func testAnExceptionForASelectorThatIsNotPlainIsInert() {
    let (rules, result) = convert("##.a", "site.example#@#.a:has-text(x)", "site.example#@?#.a")

    XCTAssertEqual(rules.count, 1)
    XCTAssertEqual(result.report.skippedCount(.exceptionSelectorLeftOut), 1)
    XCTAssertEqual(result.report.skippedCount(.extendedCosmetic), 1)
    XCTAssertEqual(result.report.unboundedExceptions, 0)
  }

  func testAnExceptionThatMatchesEveryRequestIsKeptAsWritten() {
    let (rules, _) = convert("||ads.example^$script", "@@$script,domain=trusted.example")

    XCTAssertEqual(rules.count, 2)
    XCTAssertEqual(filter(rules[1]), ".*")
    XCTAssertEqual(trigger(rules[1])["if-domain"] as? [String], ["*trusted.example"])
  }

  func testAListThatConvertsToNoRuleIsRejectedAsEmpty() {
    for lines in [[""], ["! only a comment"], ["Not Found", "404 page"]] {
      let result = EasyListConverter.convert(lines: lines, options: ConversionOptions())

      XCTAssertEqual(result.verdict, .rejectedEmpty, "\(lines)")
      XCTAssertEqual(result.ruleCount, 0)
    }
  }

  /// Catches hiding groups that are copied for every filter. A list with 150,000 selectors under one
  /// set of domains took 200 seconds that way and takes a second or two now.
  func testAGroupOfManyHidingSelectorsConvertsInLinearTime() {
    var lines = ["site.example.com##.first"]

    for index in 0..<150_000 { lines.append("##.sponsored-\(index)") }

    let start = ContinuousClock.now
    let result = EasyListConverter.convert(lines: lines, options: ConversionOptions())
    let elapsed = ContinuousClock.now - start

    XCTAssertEqual(result.verdict, .accepted)
    XCTAssertEqual(result.report.hidingFilters, 150_001)
    XCTAssertLessThan(elapsed, .seconds(20))
  }

  // MARK: The report

  func testAReportKeepsFewEscapedAndCutExamplesForEachReason() {
    let long = "||ads.example/" + String(repeating: "a", count: 300) + "^$redirect=x"
    let lines = [
      "||a.example^$redirect=1", "||b.example^$redirect=2", "||c.example^$redirect=3",
      "||d.example^$redirect=4", "||a.example^$redirect=1", long, "||caf\u{00E9}.example^",
      "/re+/",
    ]

    let result = EasyListConverter.convert(lines: lines, options: ConversionOptions())
    let summary = result.report.summary(converter: EasyListConverter.converterVersion)

    let unsupported = summary.skipped.first { $0.reason == .unsupportedOption }

    XCTAssertEqual(unsupported?.count, 6)
    XCTAssertEqual(
      unsupported?.examples,
      ["||a.example^$redirect=1", "||b.example^$redirect=2", "||c.example^$redirect=3"])

    let characters = summary.skipped.first { $0.reason == .patternCharacters }

    XCTAssertEqual(characters?.examples, ["||caf\\u{e9}.example^"])

    let tail = ConversionSummary.example(from: long)

    XCTAssertEqual(tail.count, ListProtocol.maxExampleLength)

    for entry in summary.skipped {
      for example in entry.examples {
        XCTAssertTrue(example.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) })
      }
    }
  }

  func testTheSummaryEncodesAndDecodesToItself() throws {
    let result = EasyListConverter.convert(
      lines: ["||a.example^", "||b.example^$redirect=x", "@@||c.example/x$domain=d.*", "##.a"],
      options: ConversionOptions())

    let summary = result.report.summary(converter: EasyListConverter.converterVersion)

    XCTAssertEqual(try ConversionSummary.decode(summary.encoded()), summary)
    XCTAssertEqual(summary.filtersRead, 4)
    XCTAssertEqual(summary.filtersConverted + summary.skippedFilters, 4)
  }

  func testTheWireAndTheConverterAgreeOnTheConverterVersion() {
    XCTAssertEqual(Int(ListProtocol.converterVersion), EasyListConverter.converterVersion)
    XCTAssertEqual(ListProtocol.maxTextBytes, ContentBlockingBounds.maxListBytes)
    XCTAssertEqual(ListProtocol.maxJSONBytes, ContentBlockingBounds.maxListBytes)
  }
}
