import AppletKit
import DirectoryTestSupport
import XCTest

@testable import FileExplorerApplet

/// The saved description of a File Explorer pane, read through the restorer the app registers.
/// These cannot show that a layout file keeps a refused pane's bytes. The window's tests do.
@MainActor
final class FileExplorerDescriptionTests: XCTestCase {
  private let restorers = AppletRestorers([
    FileExplorerApplet.restoration(
      directories: .testing(), realPaths: FolderRealPaths(resolve: { _ in nil }), lister: .testing()
    )
  ])

  private func description(
    version: Int = 1, tabs: [JSONValue], selected: Double = 0
  ) -> AppletDescription {
    AppletDescription(
      type: "file-explorer", version: version,
      payload: .object(["tabs": .array(tabs), "selected": .number(selected)]))
  }

  private func tab(_ folder: String) -> JSONValue {
    .object(["folder": .string(folder)])
  }

  private func restore(_ description: AppletDescription) throws -> FileExplorerApplet {
    let applet = try restorers.prepare(description).build()

    return try XCTUnwrap(applet as? FileExplorerApplet)
  }

  /// Catches a description whose shape drifts from payload version 1, which an older build or a
  /// later one could then not read.
  func testANewPaneSavesItsFolderAsPayloadVersionOne() {
    let applet = FileExplorerApplet(
      start: .resolved(.testing("/synthetic/project")), directories: .testing(),
      realPaths: FolderRealPaths(resolve: { _ in nil }), lister: .testing())

    XCTAssertEqual(applet.describe(), description(tabs: [tab("/synthetic/project")]))
  }

  /// Catches a restore that loses the folder, or saves something other than what it read.
  func testARestoredPaneHoldsItsFolderAndSavesWhatItRead() throws {
    let saved = description(tabs: [tab("/synthetic/project")])
    let applet = try restore(saved)

    XCTAssertEqual(applet.currentDirectory, "/synthetic/project")
    XCTAssertEqual(applet.title, "project")
    XCTAssertEqual(applet.describe(), saved)
  }

  /// Catches a restore that drops a tab or the selection, or rewrites a tree. Every tree stays as
  /// it was given, and a change of folder writes the selected one only.
  func testAPaneWithSeveralTabsRestoresThemAllAndKeepsTheirTrees() async throws {
    let other = JSONValue.object(["folder": .string("/synthetic/one"), "later": .bool(true)])
    let saved = description(tabs: [other, tab("/synthetic/two")], selected: 1)
    let gate = DirectoryGate()
    defer { gate.openAll() }

    let applet = FileExplorerApplet(
      restoring: try FileExplorerDescription.restore(saved), directories: gate.resolver(),
      realPaths: FolderRealPaths(resolve: { _ in nil }), lister: .testing())

    XCTAssertEqual(applet.title, "two")
    XCTAssertEqual(applet.publishedTabs.all.map(\.title), ["one", "two"])
    XCTAssertEqual(applet.publishedTabs.selected, applet.publishedTabs.all[1].id)
    XCTAssertEqual(applet.describe(), saved)

    applet.start(origin: .restore)
    applet.tab.goHome()
    gate.openAll()
    await applet.settle()

    XCTAssertEqual(
      applet.describe(), description(tabs: [other, tab("/synthetic/home")], selected: 1))
  }

  /// Catches a description this build cannot read being read anyway, which a later save would
  /// rewrite.
  func testANewerVersionAndACorruptPayloadAreRefused() {
    XCTAssertThrowsError(try restore(description(version: 2, tabs: [tab("/a")]))) { error in
      XCTAssertEqual(error as? AppletRestoreError, .newerVersion(found: 2, supported: 1))
    }

    let corrupt: [(String, AppletDescription)] = [
      ("version 0", description(version: 0, tabs: [tab("/a")])),
      ("no tab list", AppletDescription(type: "file-explorer", version: 1, payload: .null)),
      ("no tab", description(tabs: [])),
      ("no such selection", description(tabs: [tab("/a")], selected: 1)),
      ("a tab with no folder", description(tabs: [.object([:])])),
      ("a folder that is not text", description(tabs: [.object(["folder": .number(1)])])),
      ("a relative folder", description(tabs: [tab("relative")])),
      ("a bad tab that is not selected", description(tabs: [tab("/a"), .null])),
    ]

    for (name, saved) in corrupt {
      XCTAssertThrowsError(try restore(saved), name) { error in
        guard case .corrupt? = error as? AppletRestoreError else {
          return XCTFail("\(name): \(error)")
        }
      }
    }
  }

  /// Catches another applet's description read as an explorer's.
  func testAnotherTypesDescriptionIsRefused() {
    let other = AppletDescription(type: "canvas", version: 1, payload: .object([:]))

    XCTAssertThrowsError(try FileExplorerDescription.restore(other)) { error in
      XCTAssertEqual(
        error as? AppletRestoreError, .wrongType(expected: "file-explorer", found: "canvas"))
    }
  }
}
