import WebKit
import XCTest

@testable import BrowserInspector

/// The startup probe, the compatibility record, and the adapter revision. Every check here is a
/// lookup or a parse, so the whole class runs in milliseconds with no web view.
final class PrivateCapabilityTests: XCTestCase {
  typealias Record = WebKitCompatibilityRecord

  private let build = Record.Tuple(
    macOSBuild: "99Z999", webKitVersion: "1.2.3 (4)", architecture: "arm64")
  private let revision = "rev-current"

  private func entry(
    _ outcomes: [PrivateCapability: Record.Outcome] = Dictionary(
      uniqueKeysWithValues: PrivateCapability.allCases.map { ($0, .pass) }),
    revision: String? = nil, build: Record.Tuple? = nil
  ) -> Record.Entry {
    let build = build ?? self.build

    return Record.Entry(
      macOSBuild: build.macOSBuild, webKitVersion: build.webKitVersion,
      architecture: build.architecture, adapterRevision: revision ?? self.revision,
      recorded: "2026-11-30",
      capabilities: Dictionary(
        uniqueKeysWithValues: outcomes.map {
          (
            $0.key.capabilityName,
            Record.CapabilityResult(
              outcome: $0.value, prerequisites: $0.key.prerequisites, detail: "test")
          )
        }))
  }

  private func probe(
    _ entries: [Record.Entry], relayAllowed: Set<PrivateCapability> = [],
    classNamed: @escaping (String) -> AnyClass? = { NSClassFromString($0) }
  ) -> PrivateCapabilityProbe {
    _ = WKWebView.self

    return PrivateCapabilityProbe(
      record: .success(Record(entries: entries)),
      relayAllowed: relayAllowed, classNamed: classNamed)
  }

  private func reason(_ report: PrivateCapabilityReport, _ capability: PrivateCapability)
    -> PrivateUnavailableReason?
  {
    if case .unavailable(let reason) = report.availability(of: capability) { return reason }

    return nil
  }

  private let direct: [PrivateCapability] = [
    .resourceLoads, .userGestureScript, .deviceScale, .timezone,
  ]

  // MARK: The probe

  func testADirectCapabilityIsAvailableForAPassingEntry() {
    let report = probe([entry()]).report()

    for capability in direct {
      XCTAssertEqual(report.availability(of: capability), .available, capability.rawValue)
    }
  }

  /// Catches a capability that turns off because of the macOS build, the WebKit version, or the
  /// architecture the app runs on. A pass recorded on any build counts on every build, so a point
  /// release the smoke tests never ran on keeps what it had.
  func testAPassRecordedOnAnotherBuildKeepsTheCapabilityOn() {
    var other = build

    other.macOSBuild = "11A111"

    for stranger in [
      other, Record.Tuple(macOSBuild: build.macOSBuild, webKitVersion: "9", architecture: "arm64"),
      Record.Tuple(
        macOSBuild: build.macOSBuild, webKitVersion: build.webKitVersion, architecture: "x86_64"),
    ] {
      let report = probe([entry(build: stranger)]).report()

      for capability in direct {
        XCTAssertEqual(report.availability(of: capability), .available, "\(capability)")
      }
    }

    XCTAssertTrue(probe([]).report().available.isEmpty, "a capability with no result at all")
  }

  /// Catches a change to the adapter's sources that turns every capability off until the smoke
  /// tests run again on each recorded build.
  func testAPassRecordedAtAnotherAdapterRevisionKeepsTheCapabilityOn() {
    let report = probe([entry(revision: "rev-old")]).report()

    for capability in direct {
      XCTAssertEqual(report.availability(of: capability), .available, "\(capability)")
    }
  }

  /// Catches a capability that one build's failure turns off everywhere, and one that no build
  /// passes turning on. A capability is off only when no recorded build passes it.
  func testACapabilityIsOffOnlyWhenNoRecordedBuildPassesIt() {
    var other = build

    other.macOSBuild = "11A111"

    let passing = Dictionary(uniqueKeysWithValues: direct.map { ($0, Record.Outcome.pass) })
    var mixed = passing

    mixed[.resourceLoads] = .fail
    mixed[.timezone] = .fail

    var alsoFailing = passing

    alsoFailing[.timezone] = .fail

    let report = probe([entry(mixed), entry(alsoFailing, build: other)]).report()

    XCTAssertEqual(
      report.availability(of: .resourceLoads), .available, "one build passes it, one fails it")

    guard case .notPassed? = reason(report, .timezone) else {
      return XCTFail("no build passes it: \(String(describing: reason(report, .timezone)))")
    }
  }

  func testAMissingFailedOrUnprovenResultKeepsTheCapabilityOff() {
    var outcomes = Dictionary(uniqueKeysWithValues: direct.map { ($0, Record.Outcome.pass) })

    outcomes[.resourceLoads] = .fail
    outcomes[.userGestureScript] = .unproven
    outcomes[.deviceScale] = nil

    let report = probe([entry(outcomes)]).report()

    guard case .notPassed(let failed)? = reason(report, .resourceLoads) else {
      return XCTFail("a failed result")
    }

    XCTAssertTrue(failed.hasPrefix("fail"), failed)

    guard case .notPassed(let unproven)? = reason(report, .userGestureScript) else {
      return XCTFail("an unproven result")
    }

    XCTAssertTrue(unproven.hasPrefix("unproven"), unproven)
    XCTAssertEqual(reason(report, .deviceScale), .noResult)
    XCTAssertEqual(report.availability(of: .timezone), .available)
  }

  func testAResultThatCheckedOtherPrerequisitesKeepsTheCapabilityOff() {
    var changed = entry()

    changed.capabilities[PrivateCapability.timezone.capabilityName]?.prerequisites.removeLast()

    let report = probe([changed]).report()

    XCTAssertEqual(reason(report, .timezone), .prerequisitesChanged)
    XCTAssertEqual(report.availability(of: .deviceScale), .available)
  }

  func testAMissingClassOrAChangedSelectorKeepsOnlyTheCapabilityThatNeedsItOff() {
    let withoutPoolConfiguration = probe([entry()]) { name in
      name == "_WKProcessPoolConfiguration" ? nil : NSClassFromString(name)
    }.report()

    XCTAssertEqual(
      reason(withoutPoolConfiguration, .timezone), .classMissing("_WKProcessPoolConfiguration"))
    XCTAssertEqual(withoutPoolConfiguration.availability(of: .deviceScale), .available)

    let wrongWebView = probe([entry()]) { name in
      name == "WKWebView" ? NSObject.self : NSClassFromString(name)
    }.report()

    guard case .selectorProblem(let why)? = reason(wrongWebView, .deviceScale) else {
      return XCTFail("a view that lacks the selector")
    }

    XCTAssertTrue(why.contains("_setOverrideDeviceScaleFactor:"), why)
    XCTAssertEqual(wrongWebView.availability(of: .timezone), .available)
  }

  func testAnInspectorCapabilityStaysOffUntilItsLimitsAreBuilt() {
    let report = probe([entry()], relayAllowed: PrivateIngress.relayAllowed).report()

    for capability in [PrivateCapability.networkThrottle, .heapSnapshot] {
      guard case .ingress(let why)? = reason(report, capability) else {
        return XCTFail("\(capability): \(String(describing: reason(report, capability)))")
      }

      XCTAssertEqual(why, PrivateIngress.reason)
    }

    XCTAssertEqual(report.availability(of: .inspectorConnection), .available)
    XCTAssertEqual(report.availability(of: .consoleEvents), .available)
    XCTAssertEqual(report.availability(of: .networkRead), .available)
    XCTAssertEqual(report.availability(of: .networkControl), .available)
    XCTAssertEqual(report.availability(of: .debugging), .available)
    XCTAssertEqual(report.availability(of: .cssRules), .available)
    XCTAssertEqual(report.availability(of: .profiler), .available)
    XCTAssertEqual(report.availability(of: .rawProtocol), .available)
  }

  func testNoRelayCapabilityMeansEveryInspectorCapabilityIsOff() {
    let report = probe([entry()]).report()

    for capability in PrivateCapability.allCases where capability.route == .inspector {
      guard case .ingress? = reason(report, capability) else { return XCTFail("\(capability)") }
    }

    XCTAssertNil(probe([entry()]).inspectorSupport(), "no token while the relay is not allowed")
  }

  func testTheRelayIsAllowedOnlyWhereTheLimitsAreBuilt() {
    XCTAssertEqual(
      PrivateIngress.relayAllowed,
      [
        .inspectorConnection, .consoleEvents, .networkRead, .networkControl, .debugging, .cssRules,
        .profiler, .rawProtocol,
      ])
    XCTAssertEqual(PrivateIngress.bulkAllowed, [.networkRead, .profiler, .rawProtocol])
    XCTAssertTrue(InspectorConnection.bulkResultsAvailable(for: .networkRead))
    XCTAssertTrue(InspectorConnection.bulkResultsAvailable(for: .profiler))
    XCTAssertTrue(InspectorConnection.bulkResultsAvailable(for: .rawProtocol))

    for capability in PrivateCapability.allCases
    where capability != .networkRead && capability != .profiler && capability != .rawProtocol {
      XCTAssertFalse(InspectorConnection.bulkResultsAvailable(for: capability), "\(capability)")
    }

    for capability in PrivateIngress.relayAllowed {
      XCTAssertEqual(capability.route, .inspector)
    }

    let live = PrivateCapabilityReport.current

    for capability in [PrivateCapability.networkThrottle, .heapSnapshot] {
      XCTAssertFalse(live.isAvailable(capability), capability.rawValue)
    }
  }

  func testAnInspectorCapabilityNeedsTheConnectionAndATokenComesOnlyFromAPassingConnection() {
    var outcomes = Dictionary(
      uniqueKeysWithValues: PrivateCapability.allCases.map { ($0, Record.Outcome.pass) })
    let allowed = probe([entry(outcomes)], relayAllowed: PrivateIngress.relayAllowed)

    XCTAssertEqual(allowed.report().availability(of: .consoleEvents), .available)
    XCTAssertNotNil(allowed.inspectorSupport())

    outcomes[.inspectorConnection] = .fail

    let broken = probe([entry(outcomes)], relayAllowed: PrivateIngress.relayAllowed)

    XCTAssertEqual(
      reason(broken.report(), .consoleEvents), .dependsOn("browser/inspector"),
      "a command that rides the connection is off when the connection is")
    XCTAssertNil(broken.inspectorSupport())
  }

  func testTheConsoleNeedsItsOwnPassingResultAsWellAsTheConnection() {
    var outcomes = Dictionary(
      uniqueKeysWithValues: PrivateCapability.allCases.map { ($0, Record.Outcome.pass) })

    outcomes[.consoleEvents] = .unproven

    let report = probe([entry(outcomes)], relayAllowed: PrivateIngress.relayAllowed).report()

    XCTAssertEqual(report.availability(of: .inspectorConnection), .available)
    XCTAssertNotNil(reason(report, .consoleEvents))
    XCTAssertFalse(report.commandNames().contains("browser/console"))
    XCTAssertTrue(
      probe([entry()], relayAllowed: PrivateIngress.relayAllowed).report().commandNames()
        .contains("browser/console"))
  }

  func testAnUnreadableRecordTurnsEveryCapabilityOff() {
    _ = WKWebView.self

    let broken = PrivateCapabilityProbe(
      record: .failure(.missing),
      relayAllowed: Set(PrivateCapability.allCases),
      classNamed: { NSClassFromString($0) })
    let report = broken.report()

    XCTAssertTrue(report.available.isEmpty)

    for capability in PrivateCapability.allCases {
      guard case .recordUnreadable? = reason(report, capability) else {
        return XCTFail("\(capability)")
      }
    }
  }

  func testTheNameProbesRunInMilliseconds() {
    let clock = ContinuousClock()
    let elapsed = clock.measure { _ = PrivateCapabilityProbe.live().report() }

    XCTAssertLessThan(elapsed, .seconds(1))
  }

  func testEverySelectorInTheTableMatchesThisBuildsRuntime() {
    _ = WKWebView.self

    for selector in PrivateSelector.all {
      guard let owner = NSClassFromString(selector.owner) else {
        XCTFail("no class \(selector.owner)")

        continue
      }

      XCTAssertNoThrow(try PrivateWebKit.check(selector, in: owner), selector.descriptor)
    }
  }

  func testEveryCapabilityListsEverySelectorItCallsAndNameIsUnique() {
    let names = PrivateCapability.allCases.map(\.capabilityName)

    XCTAssertEqual(Set(names).count, names.count)

    for name in names {
      XCTAssertTrue(name.utf8.count <= 32 && name.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }, name)
    }

    let tabled = Set(PrivateSelector.all.map(\.descriptor))

    for capability in PrivateCapability.allCases {
      for selector in capability.selectors {
        XCTAssertTrue(tabled.contains(selector.descriptor), selector.descriptor)
      }
    }
  }

  // MARK: Calls

  @objc private final class Target: NSObject {
    var calls = 0

    @objc func ping() { calls += 1 }
  }

  func testAMismatchedSelectorIsNeverInvoked() throws {
    let target = Target()
    let right = PrivateSelector(owner: "Target", name: "ping", encoding: "v16@0:8")
    let wrong = PrivateSelector(owner: "Target", name: "ping", encoding: "v24@0:8q16")
    let missing = PrivateSelector(owner: "Target", name: "pong", encoding: "v16@0:8")

    XCTAssertThrowsError(try PrivateWebKit.callVoid(wrong, on: target))
    XCTAssertThrowsError(try PrivateWebKit.callVoid(missing, on: target))
    XCTAssertEqual(target.calls, 0, "a call that failed its check must not run")

    try PrivateWebKit.callVoid(right, on: target)

    XCTAssertEqual(target.calls, 1)
  }

  func testTheGateRefusesAnUnavailableCapabilityAndNamesIt() {
    let report = PrivateCapabilityReport(
      results: [.timezone: .unavailable(.noResult), .deviceScale: .available])
    let gate = PrivateCapabilityGate(report: report)
    var ran = 0

    XCTAssertThrowsError(try gate.run(.timezone) { ran += 1 }) {
      let error = $0 as? PrivateCapabilityError

      XCTAssertEqual(error?.capability, .timezone)
      XCTAssertTrue(error?.description.contains("browser/timezone") ?? false)
    }

    XCTAssertEqual(ran, 0, "an unavailable capability never reaches its call")
    XCTAssertNoThrow(try gate.run(.deviceScale) { ran += 1 })
    XCTAssertEqual(ran, 1)
  }

  func testTheGateTurnsARecoverableFailureIntoAStructuredErrorThatNamesTheCapability() {
    let gate = PrivateCapabilityGate(
      report: PrivateCapabilityReport(results: [.timezone: .available]))

    XCTAssertThrowsError(
      try gate.run(.timezone) {
        throw InspectorError.missingSelector(owner: "X", selector: "y")
      }
    ) {
      let error = $0 as? PrivateCapabilityError

      XCTAssertEqual(error?.capability, .timezone)
      XCTAssertEqual(
        error?.reason, InspectorError.missingSelector(owner: "X", selector: "y").description)
    }
  }

  // MARK: The record

  private func data(_ text: String) -> Data { Data(text.utf8) }

  private let goodRecord = """
    {"format":0,"entries":[{"macOSBuild":"1","webKitVersion":"2","architecture":"arm64",
    "adapterRevision":"abc","recorded":"2026-11-30","capabilities":{"browser/timezone":
    {"result":"pass","prerequisites":["x"],"detail":"d"}}}]}
    """

  func testTheParserReadsAWellFormedRecord() throws {
    let record = try Record.parse(data(goodRecord))

    XCTAssertEqual(record.entries.count, 1)
    XCTAssertEqual(record.entries[0].capabilities["browser/timezone"]?.outcome, .pass)
  }

  func testTheParserTurnsEverythingOffForAnythingItDoesNotKnow() {
    let cases: [(String, String)] = [
      ("format 1", goodRecord.replacingOccurrences(of: "\"format\":0", with: "\"format\":1")),
      (
        "format as a string",
        goodRecord.replacingOccurrences(of: "\"format\":0", with: "\"format\":\"0\"")
      ),
      (
        "format as a boolean",
        goodRecord.replacingOccurrences(of: "\"format\":0", with: "\"format\":false")
      ),
      (
        "an unknown top field",
        goodRecord.replacingOccurrences(of: "\"format\":0,", with: "\"format\":0,\"extra\":1,")
      ),
      (
        "an unknown entry field",
        goodRecord.replacingOccurrences(of: "\"recorded\"", with: "\"extra\":1,\"recorded\"")
      ),
      (
        "an unknown result field",
        goodRecord.replacingOccurrences(of: "\"detail\"", with: "\"extra\":1,\"detail\"")
      ),
      (
        "an unknown capability",
        goodRecord.replacingOccurrences(of: "browser/timezone", with: "browser/teleport")
      ),
      ("an unknown outcome", goodRecord.replacingOccurrences(of: "\"pass\"", with: "\"passed\"")),
      (
        "a number for a build",
        goodRecord.replacingOccurrences(of: "\"macOSBuild\":\"1\"", with: "\"macOSBuild\":1")
      ),
      (
        "a missing field",
        goodRecord.replacingOccurrences(of: "\"adapterRevision\":\"abc\",", with: "")
      ),
      ("prerequisites as a string", goodRecord.replacingOccurrences(of: "[\"x\"]", with: "\"x\"")),
      ("not JSON", "format 0"),
      ("an array", "[]"),
    ]

    for (label, text) in cases {
      XCTAssertThrowsError(try Record.parse(data(text)), label)
    }
  }

  func testTheParserRefusesARecordPastItsSizeCap() {
    let padding = String(repeating: "x", count: Record.maxBytes)
    let big = goodRecord.replacingOccurrences(
      of: "\"detail\":\"d\"", with: "\"detail\":\"\(padding)\"")

    XCTAssertThrowsError(try Record.parse(data(big))) {
      guard case Record.Failure.tooLarge? = $0 as? Record.Failure else { return XCTFail("\($0)") }
    }

    let longText = goodRecord.replacingOccurrences(
      of: "\"detail\":\"d\"", with: "\"detail\":\"\(String(repeating: "x", count: 600))\"")

    XCTAssertThrowsError(try Record.parse(data(longText)), "one field is capped too")
  }

  func testARecordSurvivesAWriteAndRead() throws {
    var record = Record(entries: [])

    record.record(entry(revision: "abc"))

    let again = try Record.parse(try record.encoded())

    XCTAssertEqual(again, record)
    XCTAssertEqual(try again.encoded(), try record.encoded(), "a rewrite changes no byte")
  }

  func testRecordingReplacesTheSameTupleAndKeepsEveryOtherBuild() {
    var other = build

    other.macOSBuild = "10A100"

    var record = Record(entries: [
      entry(revision: "old", build: other), entry(revision: "abc"),
    ])

    record.record(entry(revision: "new"))

    XCTAssertEqual(
      record.entries.map(\.macOSBuild), ["10A100", build.macOSBuild],
      "another build's entry was dropped, or the same tuple was not replaced")
    XCTAssertEqual(record.entries.map(\.adapterRevision), ["old", "new"])
  }

  func testAMissingBundleIsAFailureNotATrap() {
    XCTAssertEqual(Record.bundled(searching: []), .failure(.missing))
    XCTAssertEqual(
      Record.bundled(searching: [URL(fileURLWithPath: "/nonexistent-uniterm-test")]),
      .failure(.missing))
  }

  /// An entry may name an older adapter revision. A change to the adapter's sources does not make the
  /// record stale, so no entry is checked against the current one.
  func testTheShippedRecordLoadsAndEveryEntryNamesItsBuild() throws {
    let record = try Record.bundled().get()

    for entry in record.entries {
      XCTAssertFalse(entry.adapterRevision.isEmpty)
      XCTAssertFalse(entry.macOSBuild.isEmpty)
      XCTAssertTrue(["arm64", "x86_64"].contains(entry.architecture), entry.architecture)
    }
  }

  func testTheShippedRecordChecksTheSamePrerequisitesEachCapabilityNeeds() throws {
    let record = try Record.bundled().get()

    XCTAssertFalse(record.entries.isEmpty, "the record has no entry. Run `make test-webkit-smoke`")

    for entry in record.entries {
      for (name, result) in entry.capabilities {
        let capability = PrivateCapability.allCases.first { $0.capabilityName == name }

        XCTAssertEqual(
          result.prerequisites, capability?.prerequisites,
          "\(name) lists other prerequisites than this build needs")
      }
    }
  }

  // MARK: The revision

  func testTheHashFunctionIsSHA256() {
    XCTAssertEqual(
      AdapterRevision.hash("abc"),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  /// The expected lines are written out here, so a table that changes without this test changing
  /// is a change somebody meant.
  func testTheManifestHoldsTheSelectorTableAndEachCapabilitysPrerequisites() {
    let lines = Set(AdapterRevision.manifest.split(separator: "\n").map(String.init))
    let expected = [
      "selector WKWebView _setResourceLoadDelegate: v24@0:8@16",
      "selector WKWebView _setOverrideDeviceScaleFactor: v24@0:8d16",
      "selector WKWebView _evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:"
        + "completionHandler: v60@0:8@16@24@32@40B48@?52",
      "selector _WKProcessPoolConfiguration setTimeZoneOverride: v24@0:8@16",
      "selector _WKProcessPoolConfiguration timeZoneOverride @16@0:8",
      "selector WKProcessPool _initWithConfiguration: @24@0:8@16",
      "selector _WKResourceLoadInfo originalURL @16@0:8",
      "selector _WKResourceLoadInfo loadedFromCache B16@0:8",
      "selector _WKResourceLoadInfo parentFrame @16@0:8",
      "selector _WKFrameHandle frameID Q16@0:8", "selector WKFrameInfo _handle @16@0:8",
      "selector WKWebView _inspector @16@0:8",
      "selector _WKInspector connect v16@0:8",
      "selector WKHTTPCookieStore _flushCookiesToDiskWithCompletionHandler: v24@0:8@?16",
      "capability browser/device-scale direct WKWebView _setOverrideDeviceScaleFactor: v24@0:8d16",
      "proof admitted methods Console.getLoggingChannels",
      "proof admitted events Console.messageAdded,Debugger.breakpointResolved,Debugger.paused,"
        + "Debugger.resumed,Network.dataReceived,Network.loadingFailed,"
        + "Network.loadingFinished,Network.requestIntercepted,Network.requestServedFromMemoryCache,"
        + "Network.requestWillBeSent,Network.responseIntercepted,Network.responseReceived",
      "ingress bulk networkRead,profiler,rawProtocol",
      "ingress relay consoleEvents,cssRules,debugging,inspectorConnection,networkControl,"
        + "networkRead,profiler,rawProtocol",
    ]

    for line in expected { XCTAssertTrue(lines.contains(line), line) }

    XCTAssertEqual(
      lines.filter { $0.hasPrefix("selector ") }.count, 26, "a selector joined or left the table")
    XCTAssertEqual(lines.filter { $0.hasPrefix("capability ") }.count, 14)
    XCTAssertEqual(AdapterRevision.manifest, AdapterRevision.manifest, "the manifest is stable")
  }

  func testTheSourceDigestIsPartOfTheRevisionAndAMissingOneMatchesNothing() {
    let first = AdapterRevision.revision(sourceDigest: "aaa")
    let second = AdapterRevision.revision(sourceDigest: "bbb")
    let none = AdapterRevision.revision(sourceDigest: nil)

    XCTAssertEqual(Set([first, second, none]).count, 3)
    XCTAssertEqual(
      AdapterRevision.current, AdapterRevision.revision(sourceDigest: AdapterRevision.sourceDigest))
    XCTAssertNotNil(AdapterRevision.sourceDigest, "the bundle holds the digest")
    XCTAssertEqual(AdapterRevision.current.count, 64)
  }

  // MARK: The source digest

  private var moduleDirectory: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/BrowserInspector")
  }

  private func digestInSwift() throws -> String {
    var lines = ""
    let root = moduleDirectory
    let files = try XCTUnwrap(
      FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    var relative: [String] = []

    for case let file as URL in files where file.pathExtension == "swift" {
      relative.append("./" + file.path.dropFirst(root.path.count + 1))
    }

    for path in relative.sorted() {
      let content = try Data(contentsOf: root.appendingPathComponent(path))

      lines += "\(AdapterRevision.hash(data: content))  \(path)\n"
    }

    return AdapterRevision.hash(lines)
  }

  /// Fails when any Swift source in the module changed since the digest was written. Run
  /// `make update-adapter-digest`, then `make test-webkit-smoke`, and commit both files.
  func testTheCommittedDigestMatchesTheModulesSources() throws {
    let committed = try String(
      contentsOf: moduleDirectory.appendingPathComponent("Resources/adapter-source-digest.txt"),
      encoding: .utf8
    ).trimmingCharacters(in: .whitespacesAndNewlines)

    XCTAssertEqual(
      try digestInSwift(), committed,
      "the module's sources changed. Run `make update-adapter-digest`")
    XCTAssertEqual(AdapterRevision.sourceDigest, committed, "the bundle holds a stale digest")
  }

  /// The script and the test compute the digest apart, so a mistake in one shows against the other.
  func testTheScriptAndTheTestComputeTheSameDigest() throws {
    let root = moduleDirectory.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    let output = Pipe()

    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [root.appendingPathComponent("scripts/adapter-digest.sh").path]
    process.standardOutput = output

    try process.run()

    let data = output.fileHandleForReading.readDataToEndOfFile()

    process.waitUntilExit()

    XCTAssertEqual(process.terminationStatus, 0)
    XCTAssertEqual(
      String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
      try digestInSwift())
  }

  /// Catches a signature report whose tables fell behind the code. The script stands alone, so it
  /// carries copies of the selector table and the class names, and a method the code gained or
  /// changed must be in both.
  func testTheSignatureReportListsEverySelectorAndClassTheModuleNames() throws {
    let root = moduleDirectory.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let script = try String(
      contentsOf: root.appendingPathComponent("scripts/private-webkit-signatures.sh"),
      encoding: .utf8)

    func table(_ name: String) throws -> [String] {
      let start = try XCTUnwrap(script.range(of: "<<'\(name)'\n"), "no \(name) table")
      let end = try XCTUnwrap(
        script.range(of: "\n\(name)\n", range: start.upperBound..<script.endIndex))

      return script[start.upperBound..<end.lowerBound].split(separator: "\n").map(String.init)
    }

    XCTAssertEqual(try table("SELECTORS"), PrivateSelector.all.map(\.descriptor))
    XCTAssertEqual(
      try table("CLASSES"), Set(PrivateCapability.allCases.flatMap(\.classes)).sorted())
  }

  // MARK: Where the record is read from

  func testAnAppReadsOnlyItsOwnResourcesFolder() {
    let app = URL(fileURLWithPath: "/Users/x/Applications/uniterm.app")
    let directories = BundledResource.searchDirectories(
      mainBundleURL: app, mainResourceURL: app.appendingPathComponent("Contents/Resources"),
      anchorBundleURL: app, anchorResourceURL: app.appendingPathComponent("Contents/Resources"))

    XCTAssertEqual(
      directories.map(\.path),
      ["/Users/x/Applications/uniterm.app/Contents/Resources/UnitermKit_BrowserInspector.bundle"],
      "a bundle planted beside the app is never read")
  }

  func testATestHostAlsoReadsBesideItsExecutable() {
    let tool = URL(fileURLWithPath: "/Xcode/usr/bin/xctest")
    let tests = URL(fileURLWithPath: "/build/debug/Tests.xctest")
    let directories = BundledResource.searchDirectories(
      mainBundleURL: tool, mainResourceURL: nil, anchorBundleURL: tests, anchorResourceURL: nil
    ).map(\.path)

    XCTAssertTrue(directories.contains("/build/debug/UnitermKit_BrowserInspector.bundle"))
  }

  /// Catches an app that never finds its record. Xcode builds a package's resource bundle in the
  /// macOS layout, with the files under `Contents/Resources`, and a test host's bundle is flat. The
  /// reader looked only for the flat one, so a running app read no record, and every private
  /// capability was off in the app while the package tests passed.
  func testAnAppReadsTheRecordFromABundleInTheMacOSLayout() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "uniterm-record-\(UUID().uuidString)", isDirectory: true)
    let app = base.appendingPathComponent("uniterm.app", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    let deep = resources.appendingPathComponent(BundledResource.bundleName, isDirectory: true)
      .appendingPathComponent("Contents/Resources", isDirectory: true)

    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    try Data(goodRecord.utf8).write(to: deep.appendingPathComponent(Record.resourceName))

    let directories = BundledResource.searchDirectories(
      mainBundleURL: app, mainResourceURL: resources, anchorBundleURL: app, anchorResourceURL: nil)

    XCTAssertNoThrow(try Record.bundled(searching: directories).get())
  }

  func testAMissingBundleInAnAppIsAFailureEvenWithAPlantedOneBesideIt() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "uniterm-record-\(UUID().uuidString)", isDirectory: true)
    let app = base.appendingPathComponent("uniterm.app", isDirectory: true)
    let planted = base.appendingPathComponent(BundledResource.bundleName, isDirectory: true)

    try FileManager.default.createDirectory(
      at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    try Data(goodRecord.utf8).write(to: planted.appendingPathComponent(Record.resourceName))

    let directories = BundledResource.searchDirectories(
      mainBundleURL: app, mainResourceURL: app.appendingPathComponent("Contents/Resources"),
      anchorBundleURL: app, anchorResourceURL: nil)

    XCTAssertEqual(Record.bundled(searching: directories), .failure(.missing))
    XCTAssertNoThrow(try Record.bundled(searching: [planted]).get(), "the planted copy is valid")
  }
}

final class PrivateCapabilityNamesTests: XCTestCase {
  func testOnlyAnAvailableCapabilityWithACommandJoinsTheCapabilitySet() {
    let report = PrivateCapabilityReport(
      results: [
        .timezone: .available, .deviceScale: .available,
        .resourceLoads: .unavailable(.noResult),
      ])

    XCTAssertEqual(
      report.commandNames(), ["browser/timezone", "browser/device-scale"],
      "each direct capability has a command, so an available one joins the set")
    XCTAssertEqual(
      report.commandNames(named: { $0.capabilityName }),
      ["browser/timezone", "browser/device-scale"])
    XCTAssertEqual(
      report.commandNames(named: { $0 == .timezone ? "browser/timezone" : nil }),
      ["browser/timezone"])
  }

  func testAReportBuiltFromAListHoldsExactlyThoseCapabilities() {
    let report = PrivateCapabilityReport(available: [.deviceScale, .resourceLoads])

    XCTAssertEqual(Set(report.available), [.deviceScale, .resourceLoads])
    XCTAssertFalse(report.isAvailable(.userGestureScript))
    XCTAssertEqual(report.availability(of: .timezone), .unavailable(.noResult))
  }

  func testOnlyTheDirectAndTheNamedInspectorCapabilitiesHaveACommandName() {
    let named: Set<PrivateCapability> = [
      .consoleEvents, .networkRead, .networkControl, .networkThrottle, .debugging, .cssRules,
      .profiler, .heapSnapshot, .rawProtocol,
    ]

    for capability in PrivateCapability.allCases {
      XCTAssertEqual(
        capability.commandCapabilityName,
        capability.route == .direct || named.contains(capability) ? capability.capabilityName : nil,
        capability.capabilityName)
    }
  }
}

/// The direct calls refuse before they reach WebKit when their capability is off or the argument
/// is out of range. A plain view stands in, so no call needs a page.
@MainActor
final class DirectWebKitGateTests: XCTestCase {
  func testADeviceScaleOutsideTheRangeIsRefusedBeforeTheCall() {
    let view = WKWebView(frame: .zero)
    let gate = PrivateCapabilityGate(report: PrivateCapabilityReport(available: [.deviceScale]))

    for bad in [0.1, 4.01, -1] {
      XCTAssertThrowsError(try DirectWebKit.setDeviceScale(bad, on: view, gate: gate), "\(bad)") {
        XCTAssertEqual(($0 as? PrivateCapabilityError)?.capability, .deviceScale)
      }
    }
  }

  func testEachDirectCallNamesItsCapabilityWhenTheReportHasNone() {
    let view = WKWebView(frame: .zero)
    let gate = PrivateCapabilityGate(report: PrivateCapabilityReport(available: []))
    var marks = 0

    XCTAssertThrowsError(try DirectWebKit.setDeviceScale(2, on: view, gate: gate)) {
      XCTAssertEqual(($0 as? PrivateCapabilityError)?.capability, .deviceScale)
    }

    XCTAssertThrowsError(
      try DirectWebKit.observeResourceLoads(on: view, gate: gate) { _ in }
    ) {
      XCTAssertEqual(($0 as? PrivateCapabilityError)?.capability, .resourceLoads)
    }

    XCTAssertThrowsError(
      try DirectWebKit.evaluate(
        "1", in: .page, activation: .forProgram(mark: { marks += 1 }), on: view, gate: gate,
        completion: { _ in })
    ) {
      XCTAssertEqual(($0 as? PrivateCapabilityError)?.capability, .userGestureScript)
    }

    XCTAssertEqual(marks, 0, "a refused call marked the tab")
  }
}
