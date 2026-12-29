import AppKit
import AppletCatalog
import AppletKit
import XCTest

/// A tabbed applet that is none of the built-in ones, and records what a command asks of it.
@MainActor
private final class RecordingTabs: TabSelecting {
  let typeID = "recording"
  let view = NSView()
  let title = "Recording"
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Recording"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?

  var tabCount = 1
  private(set) var calls: [String] = []

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}

  func describe() -> AppletDescription {
    AppletDescription(type: "recording", version: 1, payload: .null)
  }

  func step(by step: Int) { calls.append("step \(step)") }
  func selectTab(number: Int) { calls.append("select \(number)") }
}

/// The tab commands of every applet the app ships that has tabs.
@MainActor
final class TabCommandsTests: XCTestCase {
  private struct Expected {
    let name: String
    let title: String
    let key: KeyChord
    let call: String
  }

  private let selection: [Expected] =
    [
      Expected(
        name: "next-tab", title: "Select Next Tab", key: KeyChord("\t", .control), call: "step 1"),
      Expected(
        name: "previous-tab", title: "Select Previous Tab",
        key: KeyChord("\t", [.control, .shift]), call: "step -1"),
    ]
    + (1...8).map {
      Expected(
        name: "tab-\($0)", title: "Select Tab \($0)", key: KeyChord(String($0)),
        call: "select \($0)")
    }
    + [Expected(name: "last-tab", title: "Select Last Tab", key: KeyChord("9"), call: "select 9")]

  /// The applets with tabs, each with the Cmd-number keys it uses for something of its own.
  private let tabbed: [(typeID: String, keysOff: Set<String>)] = [
    ("terminal", []),
    ("data-viewer", []),
    ("map-viewer", ["tab-1", "tab-2", "tab-3"]),
    ("browser", []),
    ("image-viewer", ["last-tab"]),
    ("text-viewer", []),
    ("questions", []),
    ("file-explorer", []),
  ]

  private var tabbedSets: [AppletCommandSet] {
    BuiltInApplets.commandSets.filter { $0.commands.contains { $0.name == "next-tab" } }
  }

  /// Catches an applet that declares its own copy of a selection command. A copy acts on its own
  /// applet type, so it is off for any other applet with tabs.
  func testEveryTabbedAppletUsesTheSharedSelectionCommands() throws {
    XCTAssertEqual(tabbedSets.map(\.typeID), tabbed.map(\.typeID))

    for set in tabbedSets {
      for expected in selection {
        let label = "\(set.typeID) \(expected.name)"
        let command = try XCTUnwrap(set.commands.first { $0.name == expected.name }, label)
        let applet = RecordingTabs()

        XCTAssertFalse(command.isAvailable(applet), label)

        applet.tabCount = 2
        XCTAssertTrue(command.isAvailable(applet), label)

        command.run(applet)
        XCTAssertEqual(applet.calls, [expected.call], label)
      }
    }
  }

  /// Catches a tab command that is renamed, retitled, rekeyed, moved, reordered, or listed in the
  /// palette differently in one applet. Only the Questions pane has no New Tab.
  func testEveryTabbedAppletShowsTheSameTabCommands() throws {
    XCTAssertEqual(tabbedSets.map(\.typeID), tabbed.map(\.typeID))

    let selectionNames = selection.map(\.name)

    for (set, applet) in zip(tabbedSets, tabbed) {
      let names = (applet.typeID == "questions" ? [] : ["new-tab"]) + selectionNames
      let commands = set.commands.filter {
        $0.name == "new-tab" || selectionNames.contains($0.name)
      }

      XCTAssertEqual(commands.map(\.name), names, set.typeID)

      for command in commands where command.name == "new-tab" {
        XCTAssertEqual(command.title, "New Tab", set.typeID)
        XCTAssertEqual(command.key, KeyChord("t"), set.typeID)
        XCTAssertEqual(command.home, .file, set.typeID)
        XCTAssertEqual(command.section, 1, set.typeID)
        XCTAssertTrue(command.listedInPalette, set.typeID)
      }

      for expected in selection {
        let label = "\(set.typeID) \(expected.name)"
        let command = try XCTUnwrap(commands.first { $0.name == expected.name }, label)
        let keyOff = applet.keysOff.contains(expected.name)

        XCTAssertEqual(command.title, expected.title, label)
        XCTAssertEqual(command.key, keyOff ? nil : expected.key, label)
        XCTAssertEqual(command.home, .window, label)
        XCTAssertEqual(command.section, 1, label)
        let numbered = expected.name != "next-tab" && expected.name != "previous-tab"
        XCTAssertEqual(command.listedInPalette, !numbered || keyOff, label)
      }
    }
  }
}
