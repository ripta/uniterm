import AppKit
import AppletKit
import DirectoryTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import Synchronization
import XCTest

@testable import FileExplorerApplet
@testable import WindowKit

/// A File Explorer pane as a window and a program see it: opened by `open-pane` and by a layout
/// request, listed under a read scope, and kept when its description is refused.
@MainActor
final class FileExplorerWindowTests: XCTestCase {
  private func liveLister() -> FolderLister { FolderLister(looking: liveLookupPool()) }

  private var folders: [String: String] = [:]
  private var explorers: [FileExplorerApplet] = []

  private func makeFixture(
    lister: FolderLister? = nil,
    directoryExists: @escaping @Sendable (String) -> Bool = { _ in true }
  ) -> ScriptingFixture {
    let fixture = ScriptingFixture(
      directoryExists: directoryExists,
      declarations: ScriptingFixture.declarations + [FileExplorerApplet.typeDeclaration])

    let lister = lister ?? liveLister()
    fixture.makeReal = { [unowned self, unowned fixture] choice in
      guard choice == .fileExplorer else { return nil }

      let applet = FileExplorerApplet(
        start: fixture.requestedStarts.last ?? nil, home: fixture.directories.home,
        lister: lister)
      explorers.append(applet)

      return applet
    }

    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  /// A lister whose helper lists as `list` says.
  private func faking(_ list: @escaping FakeListing) -> FolderLister {
    FolderLister(looking: LookupPool.fake(FakeLookups(list: list)))
  }

  private func record(_ value: ScriptValue) throws -> [String: ScriptValue] {
    guard case .record(let fields) = value else {
      throw ScriptCallError.failed("not a record: \(value)")
    }

    return fields
  }

  /// Catches a kind `open-pane` does not know, a type that refuses a program's remote control, a
  /// pane that ignores the directory named, and a terminal beside it that starts elsewhere.
  func testAProgramOpensAnExplorerAndATerminalBesideItStartsInItsFolder() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    let created = try record(
      try await fixture.openPane(
        kind: "file-explorer", beside: pane, axis: nil, directory: "/synthetic/project",
        access: .remoteControlled))

    let opened = try XCTUnwrap(fixture.pane(of: created["pane-id"]))

    XCTAssertEqual(fixture.choices.last, .fileExplorer)
    XCTAssertNotNil(fixture.tab(of: created["tab-id"]))
    XCTAssertEqual(controller.control(of: opened).access, .remoteControlled)
    XCTAssertTrue(controller.paneArea.applet(for: opened) === explorers.first)
    XCTAssertEqual(explorers.first?.currentDirectory, "/synthetic/project")
    XCTAssertNil(controller.capturingApplet(in: opened), "an explorer pane cannot be captured")

    _ = try await fixture.openPane(
      kind: "terminal",
      beside: ScriptPaneReference(window: controller.scriptWindowID, pane: opened.rawValue),
      axis: nil, directory: nil)

    XCTAssertEqual(fixture.requested.last, "/synthetic/project")
  }

  /// Catches a layout request that cannot name the explorer.
  func testALayoutRequestOpensAnExplorer() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    _ = try await fixture.scripting.requestLayout(
      anchor: fixture.target(pane),
      layout: #"{"split":"row","children":[\#(fixture.leaf(controller.focusedPane)),"#
        + #"{"open":"file-explorer"}]}"#,
      caller: fixture.caller, budget: .testing, stillAllowed: {})

    XCTAssertEqual(fixture.choices.last, .fileExplorer)
    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertEqual(explorers.count, 1)
  }

  /// Catches a pane list that tells a program the title or the folder of a pane its read scope does
  /// not hold, and one that checks the folder as typed, so a link inside the scope shows a folder
  /// outside it.
  func testThePaneListHidesAFolderTheReadScopeDoesNotHold() async throws {
    let base = try makeRealFolder()
    let scopeFolder = base + "/scope"
    let manager = FileManager.default

    for folder in [scopeFolder + "/inside", base + "/outside"] {
      try manager.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    try manager.createSymbolicLink(
      atPath: scopeFolder + "/link", withDestinationPath: base + "/outside")

    let access = ReadAccess(scope: try ReadScope(directories: [scopeFolder]))
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    var opened: [NodeID] = []

    for folder in [scopeFolder + "/inside", scopeFolder + "/link", base + "/outside"] {
      let created = try record(
        try await fixture.openPane(
          kind: "file-explorer", beside: pane, axis: nil, directory: folder,
          access: .remoteControlled))

      opened.append(try XCTUnwrap(fixture.pane(of: created["pane-id"])))
    }

    for explorer in explorers { await explorer.settle() }

    let reply = try fixture.scripting.listPanes(
      window: fixture.windowIdentity(controller.scriptWindowID), caller: fixture.caller,
      access: access)

    guard case .array(let entries) = reply else { return XCTFail("\(reply)") }

    var listed: [NodeID: [String: ScriptValue]] = [:]

    for entry in entries {
      let fields = try record(entry)
      listed[try XCTUnwrap(fixture.pane(of: fields["pane-id"]))] = fields
    }

    let inside = try XCTUnwrap(listed[opened[0]])
    XCTAssertEqual(inside["title"], .string("inside"))
    XCTAssertEqual(inside["held-directory"], .string(scopeFolder + "/inside"))

    for hidden in opened[1...] {
      let fields = try XCTUnwrap(listed[hidden])
      XCTAssertEqual(fields["title"], .string(""))
      XCTAssertNil(fields["held-directory"])

      guard case .array(let tabs)? = fields["tabs"] else { return XCTFail("\(fields)") }

      for tab in tabs {
        let title = try record(tab)["title"]
        XCTAssertEqual(title, .string(""))
      }
    }
  }

  /// Catches a view above the table whose `isFlipped` belongs to the main actor. AppKit reads it on
  /// other threads while it converts the frames of dragged rows, which then ends the app.
  func testEveryViewAboveTheListingAnswersItsOrientationOffTheMainThread() async throws {
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()

    _ = try await fixture.openPane(
      kind: "file-explorer", beside: pane, axis: nil, directory: try makeRealFolder(),
      access: .remoteControlled)

    let explorer = try XCTUnwrap(explorers.first)
    await explorer.settle()
    let window = try XCTUnwrap(controller.window)
    try XCTUnwrap(window.contentView).layoutSubtreeIfNeeded()

    var views: [NSView] = [explorer.explorer.listing.tableView]
    while let next = views.last?.superview { views.append(next) }
    XCTAssertTrue(views.contains(explorer.explorer))
    XCTAssertTrue(views.contains(try XCTUnwrap(window.contentView)), "the pane is in no window")

    for view in views {
      let answered = expectation(description: "\(type(of: view))")

      // Through the Objective-C runtime, as AppKit asks. A main-actor override traps here.
      DispatchQueue.global().async {
        _ = view.value(forKey: "isFlipped")
        answered.fulfill()
      }

      await fulfillment(of: [answered])
    }
  }

  /// Catches a click that moves the keyboard into an explorer pane without listing its folder
  /// again. The frame calls `focus()` only for a press that leaves the keyboard outside the pane,
  /// and AppKit has moved it in before the press reaches the frame.
  func testAClickIntoAnExplorerListsItsFolderAgain() async throws {
    let folder = try makeRealFolder()
    XCTAssertTrue(FileManager.default.createFile(atPath: folder + "/entry", contents: nil))

    let asked = Mutex<[String]>([])
    let fixture = makeFixture(
      lister: FolderLister(
        looking: liveLookupPool(sent: { message in
          if case .list(_, _, let path, _) = message {
            asked.withLock { $0.append(path.text ?? "") }
          }
        })))
    let (controller, pane) = try fixture.openWindow()

    _ = try await fixture.openPane(
      kind: "file-explorer", beside: pane, axis: nil, directory: folder,
      access: .remoteControlled)

    let explorer = try XCTUnwrap(explorers.first)
    await explorer.settle()

    let window = try XCTUnwrap(controller.window)
    let content = try XCTUnwrap(window.contentView)
    content.layoutSubtreeIfNeeded()

    XCTAssertTrue(window.makeFirstResponder(nil))
    let before = asked.withLock { $0.count }

    // What `sendEvent` does with a press: the view under it takes the keyboard if it accepts it,
    // and then gets the press.
    let point = explorer.view.convert(
      NSPoint(x: explorer.view.bounds.midX, y: explorer.view.bounds.midY), to: nil)
    let hit = try XCTUnwrap(content.hitTest(content.superview?.convert(point, from: nil) ?? point))

    let table = explorer.explorer.listing.tableView
    XCTAssertTrue(hit.isDescendant(of: table), "the click landed on \(hit)")
    XCTAssertTrue(window.makeFirstResponder(table))

    let press = { (type: NSEvent.EventType) in
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))
    }

    // A table tracks a press until its release, so the release is queued first.
    NSApplication.shared.postEvent(try press(.leftMouseUp), atStart: false)
    table.mouseDown(with: try press(.leftMouseDown))

    await explorer.settle()

    XCTAssertEqual(asked.withLock { $0.count }, before + 1)
  }

  /// Catches a window that becomes key without its explorer listing again, and one that lists for a
  /// pane that does not hold the keyboard.
  func testAWindowBecomingKeyListsTheExplorerThatHoldsTheKeyboard() async throws {
    let asked = Mutex(0)
    let fixture = makeFixture(
      lister: faking { path, _, report in
        asked.withLock { $0 += 1 }
        report(.opened(realPath: path))
        return 0
      })
    let (controller, pane) = try fixture.openWindow()

    _ = try await fixture.openPane(
      kind: "file-explorer", beside: pane, axis: nil, directory: "/synthetic/project",
      access: .remoteControlled)

    let explorer = try XCTUnwrap(explorers.first)
    await explorer.settle()

    let window = try XCTUnwrap(controller.window)

    for (holdsKeyboard, listings) in [(true, 1), (false, 0)] {
      if holdsKeyboard { explorer.focus() } else { XCTAssertTrue(window.makeFirstResponder(nil)) }

      await explorer.settle()
      let before = asked.withLock { $0 }

      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
      await explorer.settle()

      XCTAssertEqual(asked.withLock { $0 } - before, listings, "keyboard: \(holdsKeyboard)")
    }
  }

  /// Catches a pane list that tells a program about a folder whose real path is not known yet, or
  /// could not be resolved. Both folders are inside the read scope, so only that hides them.
  func testThePaneListHidesAFolderWhoseRealPathIsNotKnown() async throws {
    let base = try makeRealFolder()
    let folder = base + "/inside"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

    let access = ReadAccess(scope: try ReadScope(directories: [base]))
    let released = DispatchSemaphore(value: 0)
    defer { released.signal() }

    let pending = faking { path, _, report in
      _ = released.wait(timeout: .now() + 10)
      report(.opened(realPath: path))
      return 0
    }
    let failed = faking { _, _, report in
      report(.opened(realPath: nil))
      return 0
    }

    for (lister, state) in [(pending, "pending"), (failed, "failed")] {
      explorers = []

      let fixture = makeFixture(lister: lister)
      let (controller, pane) = try fixture.openWindow()
      let created = try record(
        try await fixture.openPane(
          kind: "file-explorer", beside: pane, axis: nil, directory: folder,
          access: .remoteControlled))
      let opened = try XCTUnwrap(fixture.pane(of: created["pane-id"]))
      let explorer = try XCTUnwrap(explorers.first)

      if state == "failed" { await explorer.settle() }

      XCTAssertEqual(explorer.folder.state, .shown, state)

      let reply = try fixture.scripting.listPanes(
        window: fixture.windowIdentity(controller.scriptWindowID), caller: fixture.caller,
        access: access)

      guard case .array(let entries) = reply else { return XCTFail("\(reply)") }

      let fields = try XCTUnwrap(
        try entries.map { try record($0) }.first { fixture.pane(of: $0["pane-id"]) == opened })

      XCTAssertEqual(fields["title"], .string(""), state)
      XCTAssertNil(fields["held-directory"], state)
    }
  }

  /// Catches a pane list or a tab search that tells a program the longer title of a tab, which
  /// names a folder beside it that the program may not read, a tab outside the read scope that is
  /// told at all, and a directory that does not follow the selected tab.
  func testAProgramIsToldPlainTitlesOfTheTabsItsReadScopeHolds() async throws {
    let base = try makeRealFolder()
    let scopeFolder = base + "/scope"

    for folder in [scopeFolder + "/spec", base + "/hush/spec"] {
      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    try FileManager.default.createSymbolicLink(
      atPath: scopeFolder + "/way", withDestinationPath: base + "/hush")

    let access = ReadAccess(scope: try ReadScope(directories: [scopeFolder]))
    let fixture = makeFixture()
    let (controller, pane) = try fixture.openWindow()
    let created = try record(
      try await fixture.openPane(
        kind: "file-explorer", beside: pane, axis: nil, directory: scopeFolder + "/spec",
        access: .remoteControlled))
    let opened = try XCTUnwrap(fixture.pane(of: created["pane-id"]))
    let explorer = try XCTUnwrap(explorers.first)

    for folder in [base + "/hush/spec", scopeFolder + "/way/spec"] {
      _ = explorer.openTab(startingIn: .testing(folder))
    }

    _ = explorer.selectTab(id: explorer.publishedTabs.all[0].id)
    await explorer.settle()

    XCTAssertEqual(
      explorer.publishedTabs.all.map(\.title), ["scope/spec", "hush/spec", "way/spec"])

    func listed() throws -> [String: ScriptValue] {
      let reply = try fixture.scripting.listPanes(
        window: fixture.windowIdentity(controller.scriptWindowID), caller: fixture.caller,
        access: access)

      guard case .array(let entries) = reply else { throw ScriptCallError.failed("\(reply)") }

      return try XCTUnwrap(
        try entries.map { try record($0) }.first { fixture.pane(of: $0["pane-id"]) == opened })
    }

    func titles(_ fields: [String: ScriptValue]) throws -> [ScriptValue?] {
      guard case .array(let tabs)? = fields["tabs"] else { throw ScriptCallError.failed("no tabs") }

      return try tabs.map { try record($0)["title"] }
    }

    var fields = try listed()
    XCTAssertEqual(try titles(fields), [.string("spec"), .string(""), .string("")])
    XCTAssertEqual(fields["title"], .string("spec"))
    XCTAssertEqual(fields["held-directory"], .string(scopeFolder + "/spec"))

    let finder = PlaceFinder(
      grant: AppletCaller(grant: "connection 1"), owner: GroupOwner(connection: 1),
      sourcePane: opened, sourceTab: nil, drivesAllTabsOfSourcePane: true,
      mayAddress: { _ in true })

    func found(_ title: String) throws -> [String] {
      try controller.find(
        PlaceQuery(subject: .tabs, title: title), for: finder, access: access
      ).map(\.title)
    }

    XCTAssertEqual(try found("spec"), ["spec"])
    XCTAssertEqual(try found("scope/spec"), [])

    _ = explorer.selectTab(id: explorer.publishedTabs.all[1].id)
    await explorer.settle()

    fields = try listed()
    XCTAssertEqual(fields["title"], .string(""))
    XCTAssertNil(fields["held-directory"])
    XCTAssertEqual(try titles(fields), [.string("spec"), .string(""), .string("")])
  }

  /// Catches an `open-tab` that names no directory and has the shared resolver check the folder, so a
  /// folder on a dead mount holds the call and one of the slots terminals check through.
  func testAnOpenTabWithNoDirectoryNeverAsksTheSharedResolver() async throws {
    let shared = Mutex<[String]>([])
    let own = Mutex<[String]>([])
    let checking = FakeLookups(
      list: { path, _, report in
        report(.opened(realPath: path))
        return 0
      },
      info: { path, _ in
        own.withLock { $0.append(path) }
        return .success(FakeLookups.folder(path))
      })
    let fixture = makeFixture(
      lister: FolderLister(looking: LookupPool.fake(checking)),
      directoryExists: { path in
        shared.withLock { $0.append(path) }
        return true
      })
    let (_, pane) = try fixture.openWindow()
    let created = try record(
      try await fixture.openPane(
        kind: "file-explorer", beside: pane, axis: nil, directory: "/synthetic/project",
        access: .remoteControlled))
    let opened = try XCTUnwrap(fixture.pane(of: created["pane-id"]))
    let explorer = try XCTUnwrap(explorers.first)
    await explorer.settle()
    shared.withLock { $0 = [] }
    own.withLock { $0 = [] }

    _ = try await fixture.openTab(
      pane: ScriptPaneReference(window: pane.window, pane: opened.rawValue), directory: nil)
    await explorer.settle()

    XCTAssertEqual(explorer.publishedTabs.count, 2)
    XCTAssertEqual(shared.withLock { $0 }, [])
    XCTAssertEqual(own.withLock { $0 }, ["/synthetic/project"])
  }

  /// Catches a change that the window never saves. The window saves an explorer pane when the
  /// pane's revision moves, so each kind of change has to move it: another folder, another selected
  /// tab, and another folder of the same name, which changes no tab entry.
  func testAMoveAndASelectionAreEachSaved() async throws {
    let lister = faking { path, _, report in
      report(.opened(realPath: path))
      return 0
    }
    let fixture = makeFixture(lister: lister)
    let (controller, pane) = try fixture.openWindow()
    _ = try await fixture.openPane(
      kind: "file-explorer", beside: pane, axis: nil, directory: "/synthetic/a/spec",
      access: .remoteControlled)
    let explorer = try XCTUnwrap(explorers.first)
    await explorer.settle()

    var changes = 0
    fixture.windows.onLayoutChange = { changes += 1 }

    func assertSaved(_ step: String, after change: () throws -> Void) async throws {
      _ = controller.savedWindow()
      changes = 0

      try change()
      await explorer.settle()

      XCTAssertGreaterThan(changes, 0, step)
    }

    try await assertSaved("a folder of the same name") {
      explorer.tab.go(to: "/synthetic/b/spec")
    }
    XCTAssertEqual(explorer.publishedTabs.all.map(\.title), ["spec"])

    try await assertSaved("another folder") { explorer.tab.go(to: "/synthetic/b/notes") }

    let first = explorer.publishedTabs.all[0].id
    _ = explorer.openTab(startingIn: .testing("/synthetic/c"))
    await explorer.settle()

    try await assertSaved("a selection alone") {
      XCTAssertTrue(explorer.selectTab(id: first))
    }
  }

  /// Catches a description this build cannot read being dropped or rewritten. The pane becomes a
  /// placeholder that writes back the exact bytes.
  func testARefusedDescriptionKeepsItsExactBytes() throws {
    let restorers = AppletRestorers([
      FileExplorerApplet.restoration(
        home: DirectoryResolver.testing().home,
        lister: liveLister())
    ])

    for (raw, version, payload) in [
      (#"{"type":"file-explorer","version":2,  "payload":{"later":[ 1 ]}}"#, 2, JSONValue.null),
      (#"{"type":"file-explorer","version":1,  "payload":{ }}"#, 1, .object([:])),
    ] {
      let saved = AppletDescription(
        type: "file-explorer", version: version, payload: payload, verbatim: Data(raw.utf8))
      let result = PaneRestoration.applet(for: saved, prepared: nil, restorers: restorers)

      XCTAssertTrue(result.isPlaceholder, raw)
      XCTAssertEqual(result.applet.describe().verbatim, Data(raw.utf8), raw)
    }
  }

  /// A folder by the path `realpath` gives it, removed after the test.
  private func makeRealFolder() throws -> String {
    let folder = NSTemporaryDirectory() + "uniterm-explorer-window-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

    let pointer = try XCTUnwrap(realpath(folder, nil))
    defer { free(pointer) }

    let real = String(cString: pointer)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: real) }

    return real
  }
}
