import ProcessInspection
import XCTest

@testable import ScriptHost

/// The one question the palette, the keys, and the menu bar all ask of a controller: is its process
/// stopped. This proves its answer for each kind of controller. It cannot prove that each surface
/// asks it, which the window and menu bar tests do.
final class ControllerProcessStateTests: XCTestCase {
  /// Catches a stop that reads as running, or a stop uniterm only signalled that reads as stopped.
  /// A program a shell started is stopped when its watch says so. A helper uniterm started is
  /// stopped only once the process is observed stopped, whoever stopped it, so a signal still in
  /// flight changes nothing, and an observed continue clears it.
  func testAControllerIsStoppedOnlyWhenItsProcessIsObservedStopped() {
    XCTAssertTrue(ControllerProcessState.other(stopped: true).isStopped)
    XCTAssertFalse(ControllerProcessState.other(stopped: false).isStopped)

    var state = SuspensionState()

    XCTAssertFalse(ControllerProcessState.spawned(state).isStopped)

    state.stopSent()

    XCTAssertFalse(
      ControllerProcessState.spawned(state).isStopped, "a stop that was not seen reads as stopped")

    state.observe(stopped: true)

    XCTAssertTrue(ControllerProcessState.spawned(state).isStopped)

    state.continueSent()
    state.observe(stopped: false)

    XCTAssertFalse(ControllerProcessState.spawned(state).isStopped)

    var outside = SuspensionState()

    outside.observe(stopped: true)

    XCTAssertTrue(
      ControllerProcessState.spawned(outside).isStopped, "a stop from outside did not count")
  }
}
