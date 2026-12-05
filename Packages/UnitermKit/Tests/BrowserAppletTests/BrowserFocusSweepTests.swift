import AppKit
import AppletKit
import BrowserTestSupport
import StatusKit
import XCTest

@testable import BrowserApplet

/// Every browser command a program can send, swept from the applet's own schema.
@MainActor
final class BrowserFocusSweepTests: XCTestCase {
  /// Commands that still move the keyboard or the selection, or open a tab, without the gate. The
  /// budget's later kinds take each one, and the entry goes then.
  private static let ungated: Set<String> = ["open", "navigate", "select"]

  /// What a command answers when its own example is wrong, or its power is missing.
  /// Any other answer means the command got as far as the applet.
  private static let early: Set<AppletCommandError.Code> = [
    .badArgument, .unknownCommand, .permissionMissing, .unsupportedApplet, .unsupportedVersion,
  ]

  /// Catches a command that takes the keyboard from another view without passing through the gate.
  /// The schema lists every command, so a command added later is swept with no edit here. Each
  /// runs with the powers and the example arguments the schema gives, while another view holds the
  /// keyboard. A command that declares no budget kind must leave that view the keyboard. One that
  /// declares a kind must be a command the gate serves, which `BrowserInputTests` proves by name.
  func testNoBrowserCommandMovesTheKeyboardWithoutDeclaringItsBudget() async throws {
    let schema = BrowserApplet.remoteSchema
    let capabilities = AppletCapabilitySet(Set(schema.commands.compactMap(\.capability)))
    let harness = try await BrowserHarness.make(
      services: .testing(capabilities: capabilities), hosting: .window)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)

    driver.powers = Set(AppletCommandPermission.allCases)
    driver.budget = ProgramBudgetSource(key: "sweep", name: "sweep", window: 1, pane: 1)

    let (tab, owned) = try driver.open("/")

    await harness.host.until("the page loads") { !owned.isLoading }

    let window = try XCTUnwrap(harness.window)

    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertGreaterThan(schema.commands.count, 40, "the sweep read the schema")
    XCTAssertEqual(
      Set(schema.commands.filter { $0.takes != nil }.map(\.name)),
      ["click", "scroll", "press-key", "type-text"])

    var refusedEarly: [String] = []
    var unavailable: [String] = []
    var ran = 0

    for command in schema.commands where !Self.ungated.contains(command.name) {
      let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

      harness.applet.content.addSubview(elsewhere)

      XCTAssertTrue(window.makeFirstResponder(elsewhere))

      guard case .object(let arguments) = command.example else { continue }

      let result = driver.send(command.name, arguments, on: command.actsOnPane ? nil : tab)

      if case .failure(let error)? = result, error.code == .unsupportedCapability {
        unavailable.append(command.name)
      } else if case .failure(let error)? = result, Self.early.contains(error.code) {
        refusedEarly.append("\(command.name): \(error.code.rawValue) \(error.message)")
      } else {
        ran += 1
      }

      if command.takes == nil {
        XCTAssertTrue(
          window.firstResponder === elsewhere,
          "\(command.name) moved the keyboard and declares no budget kind")
      }

      elsewhere.removeFromSuperview()
    }

    XCTAssertEqual(
      refusedEarly, [], "a command refused its own example, so the sweep proved nothing")

    // The inspector-backed commands need a private WebKit capability that the record of this
    // macOS build may lack. Such a command never reaches the applet here, so the sweep cannot run
    // it. Each one acts inside the page through the inspector and never calls the window.
    XCTAssertGreaterThan(ran, 30, "the sweep ran too few commands: \(unavailable)")
  }
}

private final class Elsewhere: NSView {
  override var acceptsFirstResponder: Bool { true }
}
