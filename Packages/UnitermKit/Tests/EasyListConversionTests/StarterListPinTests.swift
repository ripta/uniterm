import CryptoKit
import XCTest

@testable import BrowserModel
@testable import EasyListConversion

/// The starter list's files against starter-list.pin. The pin names the snapshot, the converter,
/// the options, and the bytes the generator wrote. A bump to any of them is a reviewed change to the
/// pin and to the files together, so a file edited by hand, or a pin edited with no new file behind
/// it, fails here.
final class StarterListPinTests: XCTestCase {
  private var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
  }

  private var resources: URL {
    repositoryRoot.appendingPathComponent("Packages/UnitermKit/Sources/BrowserApplet/Resources")
  }

  private func pin() throws -> [String: String] {
    let text = try String(
      contentsOf: repositoryRoot.appendingPathComponent("starter-list.pin"), encoding: .utf8)
    var values: [String: String] = [:]

    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let parts = line.split(separator: "=", maxSplits: 1).map(String.init)

      if parts.count == 2 { values[parts[0]] = parts[1] }
    }

    return values
  }

  private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Catches an edit to the shipped list that the pin does not know about, and a pin edit with no
  /// new list behind it.
  func testTheShippedListMatchesItsPin() throws {
    let pins = try pin()
    let data = try Data(contentsOf: resources.appendingPathComponent("starter-list.json"))
    let checked = try ContentBlockingRules.validate(data)

    XCTAssertEqual(hash(data), pins["OUTPUT_SHA256"])
    XCTAssertEqual(String(data.count), pins["OUTPUT_BYTES"])
    XCTAssertEqual(String(checked.ruleCount), pins["OUTPUT_RULES"])
  }

  /// Catches a sidecar that names another list than the one beside it. A relaunch finds the
  /// compiled list from the sidecar's hash alone.
  func testTheSidecarMatchesTheListAndThePin() throws {
    let pins = try pin()
    let data = try Data(contentsOf: resources.appendingPathComponent("starter-list.json"))
    let sidecar = try Data(contentsOf: resources.appendingPathComponent("starter-list-meta.json"))

    let meta = try XCTUnwrap(try JSONSerialization.jsonObject(with: sidecar) as? [String: Any])

    XCTAssertEqual(Set(meta.keys), ["sha256", "bytes", "rules", "snapshot", "converter"])
    XCTAssertEqual(meta["sha256"] as? String, hash(data))
    XCTAssertEqual(meta["bytes"] as? Int, data.count)
    XCTAssertEqual(meta["rules"] as? Int, Int(pins["OUTPUT_RULES"] ?? ""))
    XCTAssertEqual(meta["snapshot"] as? String, pins["EASYLIST_COMMIT"])
    XCTAssertEqual(String(meta["converter"] as? Int ?? 0), pins["CONVERTER_VERSION"])
  }

  /// Catches a converter change that moved its output with no new pin, and a pin that names options
  /// the converter does not read.
  func testThePinNamesTheConverterAndOptionsThatWroteTheList() throws {
    let pins = try pin()

    XCTAssertEqual(pins["CONVERTER_VERSION"], String(EasyListConverter.converterVersion))
    XCTAssertEqual(
      ConversionOptions(canonical: pins["CONVERTER_OPTIONS"] ?? ""), ConversionOptions())
    XCTAssertEqual(pins["CONVERTER_OPTIONS"], ConversionOptions().canonical)
  }

  /// The sections the starter list is built from. They are EasyList proper with its adult ad
  /// sections, in the order its template includes them. A path outside this list is a decision to
  /// widen what the list covers, so it fails here until a person reads it.
  private static let allowedInputs = [
    "easylist/easylist_general_block.txt",
    "easylist/easylist_general_block_dimensions.txt",
    "easylist/easylist_general_block_popup.txt",
    "easylist/easylist_general_hide.txt",
    "easylist/easylist_allowlist_general_hide.txt",
    "easylist/easylist_adservers.txt",
    "easylist/easylist_adservers_popup.txt",
    "easylist_adult/adult_adservers.txt",
    "easylist_adult/adult_adservers_popup.txt",
    "easylist/easylist_thirdparty.txt",
    "easylist/easylist_thirdparty_popup.txt",
    "easylist_adult/adult_thirdparty.txt",
    "easylist_adult/adult_thirdparty_popup.txt",
    "easylist/easylist_specific_block.txt",
    "easylist/easylist_specific_block_popup.txt",
    "easylist_adult/adult_specific_block.txt",
    "easylist_adult/adult_specific_block_popup.txt",
    "easylist/easylist_specific_hide.txt",
    "easylist/easylist_specific_hide_abp.txt",
    "easylist_adult/adult_specific_hide.txt",
    "easylist/easylist_allowlist.txt",
    "easylist/easylist_allowlist_dimensions.txt",
    "easylist/easylist_allowlist_popup.txt",
    "easylist_adult/adult_allowlist.txt",
    "easylist_adult/adult_allowlist_popup.txt",
  ]

  func testThePinHoldsTheSnapshotAndExactlyTheExpectedInputs() throws {
    let pins = try pin()

    XCTAssertEqual(pins["EASYLIST_COMMIT"]?.count, 40)

    let count = try XCTUnwrap(Int(pins["INPUT_COUNT"] ?? ""))
    var paths: [String] = []

    for index in 1...count {
      let number = String(format: "%02d", index)
      let path = try XCTUnwrap(pins["INPUT_\(number)_PATH"])
      let digest = try XCTUnwrap(pins["INPUT_\(number)_SHA256"])

      XCTAssertEqual(digest.count, 64, path)

      paths.append(path)
    }

    XCTAssertEqual(paths, Self.allowedInputs)
  }

  /// A tripwire for a pin bump. The compile call takes about 90 ms of the main thread against a
  /// budget of 100 ms. That figure is measured only when `UNITERM_BROWSER_TAB_COST` is set, so
  /// this ungated check holds the size the measurement was taken at.
  ///
  /// Do not raise a ceiling to make this pass. Run `BrowserBlockingCostTests` with
  /// `UNITERM_BROWSER_TAB_COST` set on the new asset, record the compile call in the proposal's
  /// log, and raise the ceiling only when the call stays well inside the budget.
  func testTheShippedListStaysUnderTheCeilingItWasMeasuredAt() throws {
    let data = try Data(contentsOf: resources.appendingPathComponent("starter-list.json"))
    let checked = try ContentBlockingRules.validate(data)

    XCTAssertLessThanOrEqual(
      data.count, 8_050_000,
      "the starter list grew past 8,048,017 bytes, the size the compile call was measured at. Six runs in separate processes took 84.2 to 85.8 ms, median 84.9 ms, against the 100 ms budget. Rerun the gated cost test and record the result before raising this."
    )
    XCTAssertLessThanOrEqual(
      checked.ruleCount, 62_600,
      "the starter list grew past 62,573 rules, the count the compile call was measured at. Rerun the gated cost test and record the result before raising this."
    )
  }

  /// Catches a licence file that was edited or swapped, and a build that ships no attribution.
  func testTheLicenceTermsAndAttributionMatchTheirPin() throws {
    let pins = try pin()
    let folder = repositoryRoot.appendingPathComponent("ThirdParty/easylist")
    let license = try Data(contentsOf: folder.appendingPathComponent("LICENSE"))
    let notice = try String(
      contentsOf: folder.appendingPathComponent("NOTICE"), encoding: .utf8)

    XCTAssertEqual(hash(license), pins["LICENSE_SHA256"])
    XCTAssertEqual(pins["LICENCE_CHOSEN"], "CC-BY-SA-3.0")
    XCTAssertTrue(String(decoding: license, as: UTF8.self).contains("Attribution-ShareAlike 3.0"))
    XCTAssertTrue(notice.contains("The EasyList authors"))
    XCTAssertTrue(notice.contains("Attribution-ShareAlike 3.0"))
    XCTAssertTrue(notice.contains("starter-list.pin"))
  }
}
