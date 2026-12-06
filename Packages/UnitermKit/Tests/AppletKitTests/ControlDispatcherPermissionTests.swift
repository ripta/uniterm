import AppKit
import AppletFixtures
import XCTest

@testable import AppletKit

/// The per-command permission check in shared dispatch. The queue is stepped by hand.
///
/// These prove that a command whose power the caller lacks is refused before the applet sees it,
/// at submission and again at delivery, that one power never unlocks the other's commands, and
/// that the applet is handed the caller and the tab the host resolved. They cannot prove who the
/// caller is. The window's tests prove how its powers are found.
@MainActor
final class ControlDispatcherPermissionTests: XCTestCase {
  private var pending: [@MainActor () -> Void] = []

  private func dispatcher() -> ControlDispatcher {
    ControlDispatcher { [weak self] body in self?.pending.append(body) }
  }

  private func turn() {
    let bodies = pending
    pending = []
    for body in bodies { body() }
  }

  private func submission(_ name: String) -> AppletCommandSubmission {
    AppletCommandSubmission(
      appletType: PoweredFixture.typeID, schemaVersion: AppletSchemaVersion(0, 0), name: name,
      arguments: .object([:]))
  }

  private let grant = AppletCaller(grant: "connection 7")

  /// Catches a command that reaches the applet without its power, or one power that unlocks the
  /// other's commands.
  func testEachPowerUnlocksOnlyItsOwnCommands() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()

    var results: [String: Result<JSONValue, AppletCommandError>] = [:]

    func send(_ name: String, holding powers: Set<AppletCommandPermission>) {
      dispatch.submit(
        submission(name), to: applet, authority: { nil },
        caller: { CommandCaller(identity: self.grant, permissions: powers) },
        reply: { results[name + powers.map(\.rawValue).sorted().joined()] = $0 })
    }

    send("go", holding: [])
    send("go", holding: [.browserRead])
    send("look", holding: [.browserNavigation])
    send("go", holding: [.browserNavigation])
    send("look", holding: [.browserRead])
    send("free", holding: [])
    turn()

    XCTAssertEqual(results["go"]?.failureCode, .permissionMissing)
    XCTAssertEqual(results["gobrowser-read"]?.failureCode, .permissionMissing)
    XCTAssertEqual(results["lookbrowser-navigation"]?.failureCode, .permissionMissing)
    XCTAssertNil(results["gobrowser-navigation"]?.failureCode)
    XCTAssertNil(results["lookbrowser-read"]?.failureCode)
    XCTAssertNil(results["free"]?.failureCode)
    XCTAssertEqual(applet.performed, 3, "only the three permitted commands reached the applet")
  }

  /// Catches a refusal that is not answered at once, or one that queues work.
  func testAMissingPowerIsAnsweredAtOnceAndNeverQueued() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("go"), to: applet, authority: { nil }, caller: { .none },
      reply: { result = $0 })

    XCTAssertEqual(result?.failureCode, .permissionMissing)
    XCTAssertEqual(dispatch.queuedCount, 0)
    XCTAssertTrue(pending.isEmpty)

    if case .failure(let error)? = result {
      XCTAssertTrue(error.message.contains("browser-navigation"), error.message)
    }
  }

  /// Catches a power revoked between validation and delivery that still takes effect.
  func testAPowerLostAfterValidationLeavesNoEffect() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()
    var held: Set<AppletCommandPermission> = [.browserNavigation]
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("go"), to: applet, authority: { nil },
      caller: { CommandCaller(identity: self.grant, permissions: held) },
      reply: { result = $0 })

    XCTAssertNil(result)
    XCTAssertEqual(dispatch.queuedCount, 1)

    held = []
    turn()

    XCTAssertEqual(result?.failureCode, .permissionMissing)
    XCTAssertEqual(applet.performed, 0)
  }

  /// Catches a caller or tab the host named that the applet is not handed, and a tab handed to a
  /// command that named none.
  func testTheAppletIsHandedTheGrantAndTheTabTheHostResolved() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()
    let tab = AppletTabID(epoch: 1, serial: 5)

    dispatch.submit(
      submission("go"), to: applet, authority: { nil },
      caller: { CommandCaller(identity: self.grant, permissions: [.browserNavigation]) },
      tab: tab, reply: { _ in })
    turn()

    XCTAssertEqual(applet.lastCaller, grant)
    XCTAssertEqual(applet.lastTab, tab)

    dispatch.submit(
      submission("free"), to: applet, authority: { nil }, reply: { _ in })
    turn()

    XCTAssertNil(applet.lastCaller)
    XCTAssertNil(applet.lastTab)
  }

  /// Catches a new power that unlocks another's commands, or a command that runs without its own
  /// power. Each power added with the browser's automation opens only its command.
  func testEachNewPowerUnlocksOnlyItsOwnCommand() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()
    let pairs: [(command: String, power: AppletCommandPermission)] = [
      ("script", .browserScript), ("input", .browserInput), ("cookies", .browserCookies),
      ("capture", .paneCapture), ("network", .browserNetworkRead),
      ("emulation", .browserEmulation), ("console", .browserConsole),
      ("netcontrol", .browserNetworkControl), ("debug", .browserDebug),
      ("raw", .browserInspectorRaw),
    ]

    for (command, power) in pairs {
      for held in Set(AppletCommandPermission.allCases) {
        var result: Result<JSONValue, AppletCommandError>?

        dispatch.submit(
          submission(command), to: applet, authority: { nil },
          caller: { CommandCaller(identity: self.grant, permissions: [held]) },
          reply: { result = $0 })
        turn()

        if held == power {
          XCTAssertNil(result?.failureCode, "\(command) with \(held.rawValue)")
        } else {
          XCTAssertEqual(
            result?.failureCode, .permissionMissing, "\(command) with \(held.rawValue)")
        }
      }
    }
  }

  /// Catches a command whose capability is off that reaches the applet, one that answers with
  /// another code, or a message that does not name the capability. The test builds the pane
  /// without the capability, and the command runs on a pane that lists it.
  func testACommandWhoseCapabilityIsOffIsRefusedByNameAndNeverRuns() {
    let dispatch = dispatcher()
    let off = PoweredFixture(capabilities: AppletCapabilitySet([]))
    let on = PoweredFixture()
    var refused: Result<JSONValue, AppletCommandError>?
    var allowed: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("gated"), to: off, authority: { nil }, reply: { refused = $0 })
    dispatch.submit(
      submission("gated"), to: on, authority: { nil }, reply: { allowed = $0 })
    turn()

    XCTAssertEqual(refused?.failureCode, .unsupportedCapability)
    XCTAssertEqual(AppletCommandError.Code.unsupportedCapability.rawValue, "unsupported-capability")
    XCTAssertEqual(
      AppletCommandError.Code.rateLimited.rawValue, "rate-limited",
      "the exec wire sends the code as its error code")
    XCTAssertEqual(off.performed, 0)
    XCTAssertEqual(dispatch.queuedCount, 0)
    XCTAssertNil(allowed?.failureCode)
    XCTAssertEqual(on.performed, 1)

    if case .failure(let error)? = refused {
      XCTAssertTrue(error.message.contains(PoweredFixture.gatedCapability), error.message)
    }
  }

  /// Catches a listed capability that cannot run now answered as unsupported. The set lists it, so
  /// the failure is the applet's own `failed`, which also means nothing ran.
  func testAListedCapabilityThatCannotRunNowFailsAndIsNotUnsupported() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("gated-fails"), to: applet, authority: { nil }, reply: { result = $0 })
    turn()

    XCTAssertEqual(result?.failureCode, .failed)
  }

  /// Catches a capability check that runs before the permission check and tells a caller with no
  /// power which capabilities are off.
  func testAMissingPowerIsRefusedBeforeTheCapabilityIsRevealed() {
    let dispatch = dispatcher()
    let applet = PoweredFixture(capabilities: AppletCapabilitySet([]))
    var result: Result<JSONValue, AppletCommandError>?

    dispatch.submit(
      submission("gated-powered"), to: applet, authority: { nil }, caller: { .none },
      reply: { result = $0 })

    XCTAssertEqual(result?.failureCode, .permissionMissing)
  }

  /// Catches a tab reference that does not read back as the ID it came from.
  func testATabReferenceRoundTrips() {
    let tab = AppletTabID(epoch: 0xDEAD_BEEF_0000_0001, serial: 42)

    XCTAssertEqual(AppletTabID(reply: tab.replyText), tab)

    for bad in ["", "1", "x-1", "1-x", "1-2-3", "-1"] {
      XCTAssertNil(AppletTabID(reply: bad), bad)
    }
  }

  /// Catches a command that takes either of two powers and refuses one of them, or runs for a
  /// caller that holds neither. Browser read and browser script each serve it, and browser
  /// navigation does not.
  func testACommandThatTakesEitherOfTwoPowersRunsForEachAndNeitherElse() {
    let dispatch = dispatcher()
    let applet = PoweredFixture()

    for held in Set(AppletCommandPermission.allCases) {
      var result: Result<JSONValue, AppletCommandError>?

      dispatch.submit(
        submission("either"), to: applet, authority: { nil },
        caller: { CommandCaller(identity: self.grant, permissions: [held]) },
        reply: { result = $0 })
      turn()

      if held == .browserRead || held == .browserScript {
        XCTAssertNil(result?.failureCode, held.rawValue)
      } else {
        XCTAssertEqual(result?.failureCode, .permissionMissing, held.rawValue)
      }
    }
  }
}

extension Result where Failure == AppletCommandError {
  fileprivate var failureCode: AppletCommandError.Code? {
    if case .failure(let error) = self { return error.code }

    return nil
  }
}
