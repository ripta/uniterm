import AppKit
import AppletKit
import ControllerPackage
import DirectoryTestSupport
import ImageViewerApplet
import MapViewerApplet
import PaneModel
import ScriptHost
import ScriptWire
import SourceTestSupport
import StatusKit
import TextViewerApplet
import XCTest

@testable import WindowKit

/// Every command of the viewers, swept from each applet's own schema, in a real window. A command
/// that declares no budget kind leaves the keyboard, the pane set, and the tabs and their selection
/// as they were. The browser's sweep lives with its harness.
@MainActor
final class ProgramFocusSweepTests: XCTestCase {
  private final class Elsewhere: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  /// What a command came to in half a second, or nil while it still waits. A command that waits has
  /// passed the schema, the powers, and the target, which is all the sweep needs of it.
  private func outcome(
    _ call: @escaping @MainActor () async throws -> ScriptValue
  ) async -> Result<ScriptValue, Error>? {
    final class Box { var result: Result<ScriptValue, Error>? }
    let box = Box()

    Task { @MainActor in box.result = await Task { @MainActor in try await call() }.result }

    let deadline = Date().addingTimeInterval(0.5)

    while box.result == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }

    return box.result
  }

  private func json(_ value: JSONValue) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }

  private func sweep(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, pane: NodeID,
    schema: AppletCommandSchema, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let window = try XCTUnwrap(controller.window)
    let everything = Set(
      AppletCommandPermission.allCases.map { WindowScripting.controllerPermission(for: $0) })
    var refusedEarly: [String] = []

    XCTAssertGreaterThan(
      schema.commands.count, 3, "the sweep read no commands", file: file, line: line)

    for command in schema.commands {
      let elsewhere = Elsewhere(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

      window.contentView?.addSubview(elsewhere)

      XCTAssertTrue(window.makeFirstResponder(elsewhere), file: file, line: line)

      guard case .object = command.example else { continue }

      let body = try json(command.example)
      let treeBefore = controller.paneArea.tree
      let tabsBefore = controller.paneArea.applet(for: pane)?.publishedTabs
      let result = await outcome {
        try await fixture.command(
          controller, pane, command.name, body, type: schema.appletType,
          powers: { everything })
      }

      if case .failure(let error as ScriptCallError)? = result,
        error.kind == .badArgument || error.kind == .unsupported
      {
        refusedEarly.append("\(command.name): \(error.text)")
      }

      if command.takes == nil {
        XCTAssertTrue(
          window.firstResponder === elsewhere,
          "\(schema.appletType) \(command.name) moved the keyboard and declares no budget kind",
          file: file, line: line)
      }
      if command.takes == nil {
        XCTAssertEqual(
          controller.paneArea.tree, treeBefore,
          "\(schema.appletType) \(command.name) changed the pane set and declares no budget kind",
          file: file, line: line)

        let tabsAfter = controller.paneArea.applet(for: pane)?.publishedTabs

        XCTAssertEqual(
          tabsAfter?.selected, tabsBefore?.selected,
          "\(schema.appletType) \(command.name) changed the selection and declares no budget kind",
          file: file, line: line)
        XCTAssertEqual(
          tabsAfter.map { [$0.first] + $0.rest }?.map(\.id),
          tabsBefore.map { [$0.first] + $0.rest }?.map(\.id),
          "\(schema.appletType) \(command.name) changed the tab set and declares no budget kind",
          file: file, line: line)
      }

      elsewhere.removeFromSuperview()
    }

    XCTAssertEqual(
      refusedEarly, [], "a command refused its own example, so the sweep proved nothing",
      file: file, line: line)
  }

  /// Catches a text viewer command that takes the keyboard with no budget kind declared.
  func testNoTextViewerCommandMovesTheKeyboardWithoutDeclaringItsBudget() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    controller.openPane(.textViewer, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    try await sweep(fixture, controller, pane: pane, schema: TextViewerApplet.remoteSchema)
  }

  /// Catches an image viewer command that takes the keyboard with no budget kind declared.
  func testNoImageViewerCommandMovesTheKeyboardWithoutDeclaringItsBudget() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    fixture.nextApplet = {
      ImageViewerApplet(startDirectory: nil, directories: .testing(), sources: .testing())
    }
    controller.openPane(.imageViewer, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    try await sweep(fixture, controller, pane: pane, schema: ImageViewerApplet.remoteSchema)
  }

  /// Catches a map viewer command that takes the keyboard with no budget kind declared.
  func testNoMapViewerCommandMovesTheKeyboardWithoutDeclaringItsBudget() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()

    fixture.nextIsMap = true
    controller.openPane(.mapViewer(region: nil), axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    try await sweep(fixture, controller, pane: pane, schema: MapViewerApplet.remoteSchema)
  }
}
