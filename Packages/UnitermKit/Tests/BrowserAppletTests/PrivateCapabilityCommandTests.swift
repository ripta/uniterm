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
    for capability in PrivateCapability.allCases {
      XCTAssertFalse(
        BrowserCapabilities.live.contains(capability.capabilityName),
        "\(capability.capabilityName) is off in this build, so the live set must not list it")

      let applet = CapabilityStandInFixture(
        needing: capability.capabilityName, listing: BrowserCapabilities.live)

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
    let listed = AppletCapabilitySet(BrowserCapabilities.live.names.union([name]))
    let applet = CapabilityStandInFixture(needing: name, listing: listed)

    guard case .success = submit(applet) else { return XCTFail("a listed capability must run") }

    XCTAssertEqual(applet.performed, 1)
  }

  func testTheLiveSetIsTheShippedSetUntilACommandNeedsAPrivateCapability() {
    XCTAssertEqual(BrowserCapabilities.live, BrowserCapabilities.shipped)
    XCTAssertEqual(
      BrowserCapabilities.set(adding: PrivateCapabilityReport.current),
      BrowserCapabilities.shipped)
    XCTAssertEqual(BrowserServices.testing().capabilities, BrowserCapabilities.live)
  }
}
