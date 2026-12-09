import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// What the Pane Inspector reads and when. The clock and the end of the turn are injected, so no
/// test sleeps and each can count reads and timers exactly.
@MainActor
final class PaneInspectorModelTests: XCTestCase {
  @MainActor
  private final class Turn {
    var pending: [@MainActor () -> Void] = []

    var schedule: PaneInspectorModel.Schedule {
      { [self] action in pending.append(action) }
    }

    func end() {
      let run = pending

      pending = []

      for action in run { action() }
    }
  }

  @MainActor
  private final class Timers {
    private(set) var started = 0
    private(set) var cancelled = 0
    private var actions: [@MainActor () -> Void] = []

    var start: PaneInspectorModel.StartTimer {
      { [self] _, action in
        started += 1
        actions.append(action)

        return { [self] in cancelled += 1 }
      }
    }

    var running: Int { started - cancelled }

    func tick() {
      guard running > 0, let last = actions.last else { return }

      last()
    }
  }

  private struct Rig {
    let fixture: ScriptingFixture
    let model: PaneInspectorModel
    let turn: Turn
    let timers: Timers
  }

  private func makeRig() -> Rig {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let turn = Turn()
    let timers = Timers()

    return Rig(
      fixture: fixture,
      model: PaneInspectorModel(
        windows: fixture.windows, schedule: turn.schedule, startTimer: timers.start),
      turn: turn, timers: timers)
  }

  private func field(_ id: String, in model: PaneInspectorModel) -> InspectorField.Value? {
    model.inspection.sections.flatMap(\.fields).first { $0.id == id }?.value
  }

  // MARK: Hidden means nothing runs

  /// Catches a poll or an observer that runs while the panel is hidden. A model that was never
  /// turned on starts no timer and reads nothing, however much changes. Turning it off cancels the
  /// timer and drops its observer, and a change after that reads nothing.
  func testNothingRunsWhileHidden() throws {
    let rig = makeRig()
    let (controller, _) = try rig.fixture.openWindow()
    let applet = try XCTUnwrap(rig.fixture.made.first)

    applet.title = "changed"
    controller.appletDidChange(applet)
    rig.turn.end()
    rig.timers.tick()

    XCTAssertEqual(rig.timers.started, 0)
    XCTAssertEqual(rig.model.readCount, 0)

    rig.model.setActive(true)

    XCTAssertEqual(rig.timers.running, 1)
    XCTAssertEqual(rig.model.readCount, 1)

    rig.model.setActive(false)

    XCTAssertEqual(rig.timers.running, 0)

    applet.title = "changed again"
    controller.appletDidChange(applet)
    rig.turn.end()
    rig.timers.tick()

    XCTAssertEqual(rig.model.readCount, 1, "a hidden model read")
    XCTAssertTrue(rig.turn.pending.isEmpty)
  }

  // MARK: Same turn, coalesced

  /// Catches a change that waits for the next poll, and a burst of changes that reads more than
  /// once. A title change, a tab change, and a control change in one turn make one read at the end
  /// of it, and the panel shows the new title then.
  func testAnnouncedChangesShowOnTheSameTurnInOneRead() throws {
    let rig = makeRig()
    let (controller, binding) = try rig.fixture.openWindow()
    let applet = try XCTUnwrap(rig.fixture.made.first)
    let pane = NodeID(rawValue: binding.pane)

    rig.model.setActive(true)

    let reads = rig.model.readCount

    applet.title = "New title"
    controller.appletDidChange(applet)
    controller.appletTabsDidChange(applet, change: .all)
    controller.refreshControlMarks()
    controller.enableRemoteControl(pane)

    XCTAssertEqual(rig.model.readCount, reads, "a read ran in the middle of the change")
    XCTAssertEqual(rig.turn.pending.count, 1, "a burst scheduled more than one read")

    rig.turn.end()

    XCTAssertEqual(rig.model.readCount, reads + 1)
    XCTAssertEqual(field("title", in: rig.model), .text("New title"))
  }

  /// Catches a focus move, a key window, and a closed window that the panel does not hear about.
  /// Each marks the model dirty, so the next read shows the pane that has focus now.
  func testFocusAndWindowChangesAreAnnounced() async throws {
    let rig = makeRig()
    let (first, binding) = try rig.fixture.openWindow()
    let firstPane = NodeID(rawValue: binding.pane)

    _ = try await rig.fixture.openPane(
      kind: "terminal", beside: binding, axis: nil, directory: nil)

    let second = try XCTUnwrap(first.paneArea.tree.paneIDs.last { $0 != firstPane })

    first.paneArea.focus(firstPane, keyboard: false)
    rig.model.setActive(true)

    XCTAssertEqual(field("node", in: rig.model), .text(String(firstPane.rawValue)))

    first.paneArea.focus(second, keyboard: false)
    XCTAssertFalse(rig.turn.pending.isEmpty, "a focus move was not announced")
    rig.turn.end()

    XCTAssertEqual(field("node", in: rig.model), .text(String(second.rawValue)))

    let other = try rig.fixture.windows.open()

    rig.fixture.windows.noteKey(other)
    rig.turn.end()

    XCTAssertEqual(field("window", in: rig.model), .text(String(other.scriptWindowID)))

    other.window?.close()
    rig.turn.end()

    XCTAssertEqual(field("window", in: rig.model), .text(String(first.scriptWindowID)))
  }

  // MARK: Poll

  /// Catches a description change that shows only on an announced event. A description that changes
  /// with no announcement shows on the next poll tick.
  func testTheTimerShowsAChangeNothingAnnounced() throws {
    let rig = makeRig()
    _ = try rig.fixture.openWindow()
    let applet = try XCTUnwrap(rig.fixture.made.first)

    applet.fixedDescription = AppletDescription(type: "fake", version: 1, payload: .string("one"))
    rig.model.setActive(true)

    XCTAssertEqual(field("description-payload", in: rig.model), .json(.string("one")))

    applet.fixedDescription = AppletDescription(type: "fake", version: 1, payload: .string("two"))
    rig.timers.tick()
    rig.turn.end()

    XCTAssertEqual(field("description-payload", in: rig.model), .json(.string("two")))
  }

  /// Catches a poll that redraws when nothing changed. Ten ticks over an unchanged pane read ten
  /// times and tell the panel nothing.
  func testAPollThatReadsNothingNewRedrawsNothing() throws {
    let rig = makeRig()
    _ = try rig.fixture.openWindow()
    var redraws = 0

    rig.model.onChange = { redraws += 1 }
    rig.model.setActive(true)

    XCTAssertEqual(redraws, 1)

    let reads = rig.model.readCount

    for _ in 0..<10 {
      rig.timers.tick()
      rig.turn.end()
    }

    XCTAssertEqual(rig.model.readCount, reads + 10)
    XCTAssertEqual(redraws, 1, "an unchanged read redrew")
  }

  // MARK: Target

  /// Catches a target held by something a new window can take over. A picked pane is held by its
  /// window's script ID and node ID. When its window closes and another opens, the target shows as
  /// gone and never moves to the new window.
  func testAPickedTargetIsHeldByIdentityAndShowsAsGoneWhenItsWindowCloses() throws {
    let rig = makeRig()
    let (first, binding) = try rig.fixture.openWindow()
    let pane = NodeID(rawValue: binding.pane)
    let id = first.scriptWindowID

    rig.model.pick(window: id, pane: pane)
    rig.model.setActive(true)

    XCTAssertEqual(rig.model.inspection.state, .shown(window: id, pane: pane))

    first.window?.close()

    let replacement = try rig.fixture.windows.open()

    XCTAssertNotEqual(replacement.scriptWindowID, id, "a window ID was reused")

    rig.turn.end()

    XCTAssertEqual(rig.model.inspection.state, .gone(window: id, pane: pane))
    XCTAssertTrue(rig.model.inspection.sections.isEmpty)
  }

  /// Catches a picked tab that opens only if it is selected. A background tab starts expanded and
  /// says it is picked. The selected tab stays expanded, and no tab is selected by the pick.
  func testAPickedBackgroundTabStartsExpandedAndTheSelectedTabStaysOpen() throws {
    let rig = makeRig()
    let (controller, binding) = try rig.fixture.openWindow()
    let applet = try XCTUnwrap(rig.fixture.made.first)

    applet.tabCount = 3
    applet.selectedTabIndex = 2

    rig.model.pick(
      window: controller.scriptWindowID, pane: NodeID(rawValue: binding.pane), tab: applet.tabID(0))
    rig.model.setActive(true)

    let tabs = rig.model.inspection.sections.filter(\.isCollapsible)

    XCTAssertEqual(tabs.map(\.heading), ["Tab 1 (picked)", "Tab 2", "Tab 3 (selected)"])
    XCTAssertEqual(tabs.map(\.isExpanded), [true, false, true])
    XCTAssertEqual(applet.selectedTabIndex, 2, "the pick selected a tab")
  }

  /// Catches a closed picked tab that takes the pane down with it, or one that moves the target to
  /// another tab. The pane's sections stay, and a section says the tab is gone. The target keeps its
  /// ID.
  func testAPickedTabThatClosesShowsAsGoneAndThePaneStaysShown() throws {
    let rig = makeRig()
    let (controller, binding) = try rig.fixture.openWindow()
    let pane = NodeID(rawValue: binding.pane)
    let applet = try XCTUnwrap(rig.fixture.made.first)

    applet.tabCount = 3

    let tab = applet.tabID(1)

    rig.model.pick(window: controller.scriptWindowID, pane: pane, tab: tab)
    rig.model.setActive(true)

    XCTAssertNil(rig.model.inspection.sections.first { $0.id == "picked-tab-gone" })

    applet.removeTab(at: 1)
    rig.model.markDirty()
    rig.turn.end()

    let sections = rig.model.inspection.sections

    XCTAssertEqual(
      rig.model.inspection.state, .shown(window: controller.scriptWindowID, pane: pane))
    XCTAssertTrue(sections.contains { $0.id == "pane" })
    XCTAssertEqual(
      sections.first { $0.id == "picked-tab-gone" }?.fields.map(\.value),
      [.note("The picked tab is gone")])
    XCTAssertEqual(
      rig.model.target, .picked(window: controller.scriptWindowID, pane: pane, tab: tab))
  }

  /// Catches a picked pane that closes and lets the panel land somewhere else. The panel shows the
  /// pane as gone, the target stays the picked pane, and following only resumes by asking.
  func testAPickedPaneThatClosesShowsAsGoneAndTheTargetStays() async throws {
    let rig = makeRig()
    let (controller, binding) = try rig.fixture.openWindow()
    let first = NodeID(rawValue: binding.pane)

    _ = try await rig.fixture.openPane(
      kind: "terminal", beside: binding, axis: nil, directory: nil)

    let second = try XCTUnwrap(controller.paneArea.tree.paneIDs.last { $0 != first })
    let id = controller.scriptWindowID

    rig.model.pick(window: id, pane: second)
    rig.model.setActive(true)

    XCTAssertEqual(rig.model.inspection.state, .shown(window: id, pane: second))

    controller.closePane(second, appletEnded: true)
    rig.turn.end()

    XCTAssertEqual(rig.model.inspection.state, .gone(window: id, pane: second))
    XCTAssertEqual(rig.model.target, .picked(window: id, pane: second, tab: nil))

    rig.model.read()

    XCTAssertEqual(rig.model.inspection.state, .gone(window: id, pane: second))
  }

  /// Catches a follow toggle that waits for the next poll. After a pick, following and one read
  /// show the focused pane in the same turn.
  func testFollowingAfterAPickShowsTheFocusedPaneAtOnce() async throws {
    let rig = makeRig()
    let (controller, binding) = try rig.fixture.openWindow()
    let first = NodeID(rawValue: binding.pane)

    _ = try await rig.fixture.openPane(
      kind: "terminal", beside: binding, axis: nil, directory: nil)

    let second = try XCTUnwrap(controller.paneArea.tree.paneIDs.last { $0 != first })

    controller.paneArea.focus(second, keyboard: false)
    rig.model.pick(window: controller.scriptWindowID, pane: first)
    rig.model.setActive(true)

    XCTAssertEqual(field("node", in: rig.model), .text(String(first.rawValue)))

    rig.model.follow()
    rig.model.read()

    XCTAssertEqual(rig.model.target, .following)
    XCTAssertEqual(field("node", in: rig.model), .text(String(second.rawValue)))
  }

  /// Catches a panel that has nothing to say when no window is open. It says so and holds no stale
  /// pane.
  func testWithNoWindowThereIsNothingToShow() throws {
    let rig = makeRig()

    rig.model.setActive(true)

    XCTAssertEqual(rig.model.inspection.state, .noWindow)
  }

  // MARK: Directory on a mount that does not answer

  /// Catches a panel read that checks the file system. The pane's directory sits on a mount that
  /// would not answer, which the resolver would be asked about. The panel shows the held path, the
  /// applet's getter is read once, and the resolver is never asked.
  func testTheDirectoryOfAPaneOnADeadMountIsShownWithNoCheck() throws {
    let asked = Counter()
    let fixture = ScriptingFixture(directoryExists: { _ in
      asked.bump()

      return false
    })
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let model = PaneInspectorModel(windows: fixture.windows)

    _ = try fixture.openWindow()

    let applet = try XCTUnwrap(fixture.made.first)

    applet.currentDirectory = "/Volumes/dead-mount/nonexistent/place"
    applet.directoryReads = 0
    asked.reset()

    model.setActive(true)
    defer { model.setActive(false) }

    XCTAssertEqual(
      model.inspection.sections.flatMap(\.fields).first { $0.id == "directory" }?.value,
      .text("/Volumes/dead-mount/nonexistent/place"))
    XCTAssertEqual(applet.directoryReads, 1)
    XCTAssertEqual(asked.count, 0, "the panel's read checked the file system")
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func bump() {
    lock.lock()
    defer { lock.unlock() }
    value += 1
  }

  func reset() {
    lock.lock()
    defer { lock.unlock() }
    value = 0
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
