import AppKit
import XCTest

@testable import AppletKit

/// An applet that overrides neither inspection member.
@MainActor
private final class PlainApplet: Applet {
  let typeID = "plain"
  let view = NSView()
  let title = "Plain"
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Plain"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}
  func describe() -> AppletDescription {
    AppletDescription(type: "plain", version: 1, payload: .null)
  }
}

/// An applet that publishes through the contract, reached as `any Applet`.
@MainActor
private final class PublishingApplet: Applet {
  let typeID = "publishing"
  let view = NSView()
  let title = "Publishing"
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Publishing"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}
  func describe() -> AppletDescription { AppletDescription(type: "x", version: 1, payload: .null) }

  func inspectionSections() -> [AppletInspectionSection] {
    [AppletInspectionSection(id: "p", heading: "P", fields: [.text("a", "A", "pane")])]
  }

  func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    guard tab == publishedTabs.selected else { return [] }

    return [AppletInspectionSection(id: "t", heading: "T", fields: [.flag("b", "B", true)])]
  }
}

/// An applet whose description carries an undo-only part, to show what the default drops.
@MainActor
private final class UndoApplet: Applet {
  let typeID = "undo"
  let view = NSView()
  let title = "Undo"
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Undo"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}
  func describe() -> AppletDescription {
    AppletDescription(
      type: "undo", version: 1, payload: .string("saved"),
      undoState: AppletUndoState(JSONValue.string("undo only")))
  }
}

@MainActor
final class AppletInspectionTests: XCTestCase {
  /// Catches a default saved description that keeps the undo-only part, which a layout file never
  /// holds, and a default revision that is not nil, which would stop the window from comparing
  /// descriptions for an applet that keeps none.
  func testTheSavedDescriptionDefaultsToTheDescriptionWithoutItsUndoPartAndNoRevision() {
    let applet: any Applet = UndoApplet()

    XCTAssertNotNil(applet.describe().undoState)
    XCTAssertNil(applet.savedDescription().undoState)
    XCTAssertEqual(applet.savedDescription(), applet.describe().withoutUndoState)
    XCTAssertEqual(applet.savedDescription().payload, .string("saved"))
    XCTAssertNil(applet.savedStateRevision)
  }

  /// Catches a default that publishes something, and a contract call that skips an override. An
  /// applet that overrides nothing answers empty at both levels. One that overrides both is
  /// reached through the existential.
  func testBothMembersDefaultToEmptyAndOverridesAreReached() {
    let plain: any Applet = PlainApplet()

    XCTAssertEqual(plain.inspectionSections(), [])
    XCTAssertEqual(plain.inspectionSections(of: plain.publishedTabs.selected), [])

    let publishing: any Applet = PublishingApplet()

    XCTAssertEqual(publishing.inspectionSections().map(\.id), ["p"])
    XCTAssertEqual(
      publishing.inspectionSections(of: publishing.publishedTabs.selected).map(\.id), ["t"])
    XCTAssertEqual(publishing.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
  }

  /// Catches a field that cannot show its value. Each helper maps its value to the case the panel
  /// draws, and a missing value is `none`, never an empty string.
  func testFieldHelpersMapValues() {
    XCTAssertEqual(AppletInspectionField.text("a", "A", "x").value, .text("x"))
    XCTAssertEqual(AppletInspectionField.text("a", "A", nil).value, .none)
    XCTAssertEqual(AppletInspectionField.number("a", "A", 42 as Int).value, .text("42"))
    XCTAssertEqual(AppletInspectionField.number("a", "A", nil as Int?).value, .none)
    XCTAssertEqual(AppletInspectionField.flag("a", "A", false).value, .flag(false))
    XCTAssertEqual(
      AppletInspectionField.list("a", "A", ["x"]).value, .json(.array([.string("x")])))
    XCTAssertEqual(
      AppletInspectionField.encoded("a", "A", ["k": 1]).value, .json(.object(["k": .number(1)])))
    XCTAssertEqual(AppletInspectionField.encoded("a", "A", nil as [String: Int]?).value, .none)
  }

  /// Catches a section that is not safe to hand to a background task. The types are `Sendable` by
  /// declaration, and this fails to compile when one stops being.
  func testSectionsAreSendableAndEquatable() async {
    let section = AppletInspectionSection(
      id: "s", heading: "S", fields: [.text("a", "A", "x")])

    let echoed = await Task.detached { section }.value

    XCTAssertEqual(echoed, section)
  }
}
