import BrowserModel
import EasyListConversion
import Foundation
import HelperHost
import XCTest

@testable import BrowserApplet

/// Checks the list converter against the macOS sandbox. The agent's shell cannot prove the app's
/// sandbox profile, so `make test-helper-sandbox` runs these against the helper built into the app,
/// named by `UNITERM_LIST_HELPER`. Without the variable the shipped-helper tests skip, and the probe
/// test runs against the unsandboxed package build.
///
/// The profile is the App Sandbox alone, with no file, network, or exception entitlement. The
/// converter reads text from its socket and writes JSON to it, so it needs nothing else.
@MainActor
final class ListHelperSandboxTests: XCTestCase {
  private var shippedHelper: URL? {
    ProcessInfo.processInfo.environment["UNITERM_LIST_HELPER"].flatMap {
      $0.isEmpty ? nil : URL(fileURLWithPath: $0)
    }
  }

  private func requireShipped() throws -> URL {
    guard let helper = shippedHelper else {
      throw XCTSkip("UNITERM_LIST_HELPER names no shipped helper. Run make test-helper-sandbox.")
    }

    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: helper.path), "no helper at \(helper.path)")

    return helper
  }

  private func probe(_ helper: URL, path: String) throws -> (status: Int32, output: String) {
    let process = Process()
    let pipe = Pipe()

    process.executableURL = helper
    process.arguments = ["--probe-sandbox", path]
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()

    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private func probeFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-list-probe-\(UUID().uuidString).txt")

    try Data("x".utf8).write(to: url)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    return url
  }

  /// Catches a probe that always says denied. Run unsandboxed, the probe opens a file by path.
  func testTheProbeReportsAFileOpenWhenNothingDeniesIt() throws {
    let result = try probe(ListConverterJobTests.packageHelper(), path: try probeFile().path)

    XCTAssertTrue(result.output.contains("file: opened"), result.output)
    XCTAssertNotEqual(result.status, 0)
  }

  /// Catches a shipped helper that can open a file by path or make a network connection.
  func testTheShippedHelperCannotOpenAFileByPathOrConnect() throws {
    let helper = try requireShipped()
    let result = try probe(helper, path: try probeFile().path)

    XCTAssertTrue(result.output.contains("file: denied"), result.output)
    XCTAssertTrue(result.output.contains("network: denied"), result.output)
    XCTAssertEqual(result.status, 0)
  }

  /// Catches a converter that cannot run under the sandbox, or one that answers with other bytes
  /// than the library. A list of every filter kind converts through the shipped helper.
  func testTheShippedHelperConvertsLikeTheLibrary() async throws {
    let helper = try requireShipped()

    let text = Data(
      """
      [Adblock Plus 2.0]
      ||ads.example^$third-party
      @@||ads.example/ok.js$script
      /banner/*/img^
      example.com##.ad
      ##.sponsored
      example.com#@#.sponsored
      """.utf8)

    let settings = ListConverterSettings(location: HelperLocation(url: helper))
    let converted = try await LiveListConverter(settings: settings).convert(text)
    let direct = EasyListConverter.convert(
      text: String(decoding: text, as: UTF8.self), options: ConversionOptions())

    XCTAssertEqual(converted.json, Data(direct.output))
  }

  /// Catches a sandbox that is too small for a real list. The text is the size of the starter list's
  /// inputs, and the conversion must end inside the app's time and footprint bounds.
  func testTheShippedHelperConvertsAStarterSizedListInsideTheBounds() async throws {
    let helper = try requireShipped()

    var text = "[Adblock Plus 2.0]\n"
    var index = 0

    while text.utf8.count < 2 << 20 {
      text += index % 2 == 0 ? "||host\(index).example^$third-party\n" : "##.promo-\(index)\n"
      index += 1
    }

    let settings = ListConverterSettings(location: HelperLocation(url: helper))
    let job = ListConverterJob(settings: settings, scheduler: BrowserServices.realWaitScheduler)
    let clock = ContinuousClock()
    let start = clock.now
    let result = await job.run(text: Data(text.utf8))
    let elapsed = clock.now - start

    guard case .success(let converted) = result else {
      return XCTFail("the shipped helper did not convert: \(result)")
    }

    XCTAssertGreaterThan(converted.summary.ruleCount, 0)
    XCTAssertLessThan(elapsed, settings.timeBound)
    XCTAssertLessThan(job.peakFootprint ?? 0, settings.footprintCap)

    print(
      "LIST HELPER SANDBOX: \(text.utf8.count) bytes in; \(converted.json.count) bytes out; "
        + "wall \(elapsed); peak footprint \((job.peakFootprint ?? 0) >> 20) MiB")
  }
}
