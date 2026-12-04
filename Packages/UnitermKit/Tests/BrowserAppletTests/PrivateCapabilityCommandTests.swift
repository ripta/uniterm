import AppKit
import AppletFixtures
import AppletKit
import BrowserInspector
import XCTest

@testable import BrowserApplet

/// What a script sees when a private capability is off. The browser's own commands do not declare
/// private capabilities yet, so a stand-in pane declares one and runs through the real dispatcher
/// with the set the browser reports.
@MainActor
final class PrivateCapabilityCommandTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []

  private func submit(_ applet: CapabilityStandInFixture) -> Result<JSONValue, AppletCommandError> {
    let dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
    var result: Result<JSONValue, AppletCommandError>?

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: CapabilityStandInFixture.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "use", arguments: .object([:])),
      to: applet, authority: { nil }, reply: { result = $0 })

    let bodies = turns

    turns = []

    for body in bodies { body() }

    return result ?? .failure(AppletCommandError(.failed, "no reply"))
  }

  /// Catches a private capability that is off yet reaches its command, an error that is not the
  /// unsupported-capability code, and a message that does not name the capability.
  func testACommandNeedingAnUnavailablePrivateCapabilityIsRefusedByNameAndNeverRuns() {
    let off = BrowserCapabilities.set(adding: PrivateCapabilityReport(available: []))

    for capability in PrivateCapability.allCases {
      XCTAssertFalse(
        off.contains(capability.capabilityName),
        "\(capability.capabilityName) is off in a report that lists nothing")

      let applet = CapabilityStandInFixture(needing: capability.capabilityName, listing: off)

      guard case .failure(let error) = submit(applet) else {
        XCTFail("\(capability.capabilityName) ran")

        continue
      }

      XCTAssertEqual(error.code, .unsupportedCapability, capability.capabilityName)
      XCTAssertTrue(error.message.contains(capability.capabilityName), error.message)
      XCTAssertEqual(applet.performed, 0)
    }
  }

  func testTheSameCommandRunsOnceTheSetListsItsCapability() {
    let name = PrivateCapability.timezone.capabilityName
    let listed = AppletCapabilitySet(BrowserCapabilities.shipped.names.union([name]))
    let applet = CapabilityStandInFixture(needing: name, listing: listed)

    guard case .success = submit(applet) else { return XCTFail("a listed capability must run") }

    XCTAssertEqual(applet.performed, 1)
  }

  /// The live set is the shipped set plus the names of the capabilities the bundled record passes
  /// on this machine, so it never lists a name the probe did not clear.
  func testTheLiveSetAddsOnlyNamesThatTheProbeClearedAndACommandNeeds() {
    let report = PrivateCapabilityReport.current
    let extra = BrowserCapabilities.live.names.subtracting(BrowserCapabilities.shipped.names)
    let cleared = Set(report.available.compactMap(\.commandCapabilityName))

    XCTAssertEqual(extra, cleared)
    XCTAssertEqual(
      BrowserCapabilities.set(adding: PrivateCapabilityReport(available: [])),
      BrowserCapabilities.shipped)
    XCTAssertEqual(
      BrowserServices.testing(privateCapabilities: PrivateCapabilityReport(available: []))
        .capabilities,
      BrowserCapabilities.shipped)
  }

  /// Catches a capability name that joins the set while no command needs it, which a script would
  /// trust and then fail to run. Catches a command that needs a private name no capability can
  /// supply. With every capability available, the names the set gains over the shipped set are
  /// exactly the private names the browser's commands declare.
  func testTheNamesAReportAddsAreExactlyThePrivateNamesTheCommandsNeed() {
    let all = PrivateCapabilityReport(available: Set(PrivateCapability.allCases))
    let added = BrowserCapabilities.set(adding: all).names.subtracting(
      BrowserCapabilities.shipped.names)
    let needed = Set(BrowserApplet.remoteSchema.commands.compactMap(\.capability))
      .subtracting(BrowserCapabilities.shipped.names)

    XCTAssertEqual(added, needed)
    XCTAssertFalse(
      added.contains(PrivateCapability.inspectorConnection.capabilityName),
      "the connection is not a thing a script calls")
  }
}
