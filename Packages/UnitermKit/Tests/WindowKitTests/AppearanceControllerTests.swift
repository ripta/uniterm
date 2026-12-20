import AppKit
import DefaultsTestSupport
import Preferences
import Theme
import XCTest

@testable import WindowKit

@MainActor
final class AppearanceControllerTests: XCTestCase {
  private func makeController(_ preference: AppearancePreference) -> AppearanceController {
    let testDefaults = TestDefaults(prefix: "uniterm-appearance-test")
    addTeardownBlock { @MainActor in testDefaults.discard() }

    let store = SettingsStore(defaults: testDefaults.defaults)
    store.set(preference, for: .appearance)

    return AppearanceController(store: store)
  }

  private func restoreApplicationAppearance() {
    let original = NSApplication.shared.appearance
    addTeardownBlock { @MainActor in NSApplication.shared.appearance = original }
  }

  /// Gives every refresh an appearance change queued its turn on the main actor, and any refresh
  /// those queue in turn.
  private func drainRefreshes() async {
    for _ in 0..<50 { await Task.yield() }
  }

  /// Catches a controller that writes its own setting back when another one changes the app's
  /// appearance. Two with different settings then undo each other for as long as both live, and
  /// nothing else on the main actor gets a turn.
  ///
  /// Such a pair would hang this test, so the tenth change releases one of them.
  func testTwoControllersWithDifferentSettingsDoNotUndoEachOther() async {
    restoreApplicationAppearance()

    var light: AppearanceController? = makeController(.light)
    await drainRefreshes()

    var changes = 0
    let observation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { _, _ in
      MainActor.assumeIsolated {
        changes += 1
        if changes == 10 { light = nil }
      }
    }
    defer { observation.invalidate() }

    let dark = makeController(.dark)
    await drainRefreshes()

    XCTAssertEqual(changes, 1, "the controllers kept changing the appearance")
    XCTAssertEqual(NSApplication.shared.appearance?.name, .darkAqua)
    XCTAssertEqual(light?.palette, .latte)
    XCTAssertEqual(dark.palette, .mocha)
  }

  /// Catches a controller on the system setting that stops following the app's appearance. The
  /// test changes the app's own appearance, since it cannot change the system's.
  func testTheSystemSettingFollowsAnAppearanceChange() async {
    restoreApplicationAppearance()

    let controller = makeController(.system)

    for (name, palette) in [
      (NSAppearance.Name.darkAqua, ThemePalette.mocha), (.aqua, .latte), (.darkAqua, .mocha),
    ] {
      NSApplication.shared.appearance = NSAppearance(named: name)
      await drainRefreshes()

      XCTAssertEqual(controller.palette, palette)
    }
  }
}
