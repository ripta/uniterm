import AppKit
import ScriptHost
import XCTest

@testable import WindowKit

/// When uniterm tells the user that macOS hid a menu bar icon. The screen and the item's window
/// are injected, and so is the recheck timer, so no test waits on a real one. They prove the
/// judgment and the reporting, and cannot prove what macOS does with a real status item, which the
/// UI tests capture.
@MainActor
final class StatusItemMenuBarTests: XCTestCase {
  private typealias Observation = StatusItemMenuBar.Observation

  private let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
  private let offScreen = CGRect(x: -1480, y: 1084, width: 36, height: 33)

  private func observation(
    frame: CGRect? = CGRect(x: 1100, y: 1084, width: 36, height: 33), showing: Bool = true,
    barShowing: Bool = true, itemVisible: Bool = true
  ) -> Observation {
    Observation(
      itemVisible: itemVisible, windowFrame: frame, windowShowing: showing, screens: [screen],
      barShowing: barShowing)
  }

  private var seen = Observation(
    itemVisible: true, windowFrame: nil, windowShowing: false, screens: [], barShowing: true)
  private var fire: (@MainActor () -> Void)?
  private var waits: [TimeInterval] = []
  private var hidden: [UInt64] = []

  private func makeBar() throws -> StatusItemMenuBar {
    let bar = StatusItemMenuBar(
      observe: { [unowned self] _ in seen },
      schedule: { [unowned self] seconds, run in
        waits.append(seconds)
        fire = run

        return { [weak self] in self?.fire = nil }
      })

    bar.onHidden = { [unowned self] in hidden.append($0) }
    seen = observation()

    return bar
  }

  private func tick() {
    let run = fire

    fire = nil
    run?()
  }

  /// Catches the judgment drifting: an icon off every screen is hidden, one on a screen is shown,
  /// an item the user turned off is hidden, and an icon macOS has not placed yet is unknown.
  func testTheJudgmentOfHiddenShownAndNotYetPlaced() {
    XCTAssertEqual(StatusItemMenuBar.isShown(observation(frame: offScreen)), false)
    XCTAssertEqual(StatusItemMenuBar.isShown(observation()), true)
    XCTAssertEqual(StatusItemMenuBar.isShown(observation(itemVisible: false)), false)
    XCTAssertNil(StatusItemMenuBar.isShown(observation(frame: .zero)))
    XCTAssertNil(StatusItemMenuBar.isShown(observation(frame: nil)))
  }

  /// Catches a hide that is never reported, one reported on every recheck, and a shown icon that is
  /// reported. The hide is reported once, and again only after the icon has shown in between.
  func testAHiddenIconIsReportedOnceUntilItShowsAgain() throws {
    let bar = try makeBar()

    bar.show(icon: 4, state: MenuBarIconState(symbol: "hammer", tint: nil), label: "Run")
    tick()
    XCTAssertEqual(hidden, [])

    seen = observation(frame: offScreen)
    tick()
    tick()
    XCTAssertEqual(hidden, [4])

    seen = observation()
    tick()
    seen = observation(frame: offScreen)
    tick()
    XCTAssertEqual(hidden, [4, 4])

    bar.remove(icon: 4)
  }

  /// Catches a false report while the whole menu bar is off screen, as when the bar auto-hides in a
  /// full screen window, the display sleeps, or the screen is locked. The icon's window is off
  /// every screen then, and the bar is not showing, so nothing is reported.
  func testNothingIsReportedWhileTheMenuBarItselfIsNotShowing() throws {
    let bar = try makeBar()

    bar.show(icon: 4, state: MenuBarIconState(symbol: "hammer", tint: nil), label: "Run")
    tick()

    seen = observation(
      frame: offScreen, showing: false, barShowing: false)
    tick()

    XCTAssertEqual(hidden, [], "a hidden menu bar was read as a hidden icon")

    seen = observation(frame: offScreen)
    tick()

    XCTAssertEqual(hidden, [4], "the bar came back and the icon was still off it")

    bar.remove(icon: 4)
  }

  /// Catches a recheck that is left running with no icon up, or that never starts.
  func testTheRecheckRunsOnlyWhileAnIconIsUp() throws {
    let bar = try makeBar()

    XCTAssertNil(fire)

    bar.show(icon: 4, state: MenuBarIconState(symbol: "hammer", tint: nil), label: "Run")
    XCTAssertNotNil(fire)
    XCTAssertEqual(waits, [StatusItemMenuBar.recheckInterval])

    tick()
    XCTAssertNotNil(fire, "the recheck did not run again")

    bar.remove(icon: 4)
    XCTAssertNil(fire)
  }
}
