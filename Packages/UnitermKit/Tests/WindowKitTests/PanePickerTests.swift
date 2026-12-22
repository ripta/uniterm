import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// Pick mode's event filter, driven with real events and no event loop. Each test names the
/// regression it catches: an event that reaches a pane during a pick, a release that arrives with no
/// press, or a pick mode that outlives what should end it.
@MainActor
final class PanePickerTests: XCTestCase {
  private final class Probe {
    var picks: [PanePick] = []
    var ends = 0
    var cursorSets = 0
    var cursorRestores = 0
    var installs = 0
    var removals = 0
    var active = true
    var panel: Int?
    var pointer: Int?
    var windows: [NSWindow] = []
    var resolved: PanePick?
  }

  private struct Rig {
    let picker: PanePicker
    let probe: Probe
    let main: NSWindow
    let other: NSWindow
    let panel: NSWindow
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in window.close() }

    return window
  }

  private func makeRig() -> Rig {
    let probe = Probe()
    let main = makeWindow()
    let other = makeWindow()
    let panel = makeWindow()

    probe.panel = panel.windowNumber
    probe.windows = [main, other]
    probe.resolved = PanePick(window: 7, pane: NodeID(rawValue: 3), tab: nil)

    var environment = PanePicker.Environment.inert

    environment.isAppActive = { probe.active }
    environment.panelWindowNumber = { probe.panel }
    environment.windows = { probe.windows }
    environment.resolve = { window, _ in window === main ? probe.resolved : nil }
    environment.pointerWindowNumber = { probe.pointer }
    environment.setCursor = { probe.cursorSets += 1 }
    environment.restoreCursor = { probe.cursorRestores += 1 }
    environment.install = { _ in probe.installs += 1 }
    environment.remove = { probe.removals += 1 }

    let picker = PanePicker(environment: environment)

    picker.onPick = { probe.picks.append($0) }
    picker.onEnd = { probe.ends += 1 }

    return Rig(picker: picker, probe: probe, main: main, other: other, panel: panel)
  }

  private func mouse(_ type: NSEvent.EventType, in window: NSWindow, number: Int = 1) throws
    -> NSEvent
  {
    XCTAssertGreaterThan(window.windowNumber, 0, "the test window has no window number")

    return try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1,
        pressure: 1))
  }

  private func tracking(_ type: NSEvent.EventType, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1,
        userData: nil))
  }

  private func wheel() throws -> NSEvent {
    let cgEvent = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
    let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))

    return event
  }

  private func key(
    _ type: NSEvent.EventType, code: UInt16, flags: NSEvent.ModifierFlags = [],
    isRepeat: Bool = false
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: code == 53 ? "\u{1B}" : "a", charactersIgnoringModifiers: "a",
        isARepeat: isRepeat, keyCode: code))
  }

  // MARK: The picking click

  /// Catches a pick click that reaches the pane, or a release that arrives after the filter left.
  /// The press picks and is dropped. Its drag and release are dropped too, after pick mode ended,
  /// and the filter leaves only when the release has passed. A release with no matching press
  /// afterwards passes.
  func testThePickingClickIsDroppedWholeAndTheFilterLeavesAfterItsRelease() throws {
    let rig = makeRig()

    rig.picker.start()

    XCTAssertTrue(rig.picker.isArmed)
    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseDown, in: rig.main)))
    XCTAssertEqual(rig.probe.picks, [rig.probe.resolved].compactMap { $0 })
    XCTAssertFalse(rig.picker.isArmed, "one pick ends pick mode")
    XCTAssertEqual(rig.probe.ends, 1)
    XCTAssertTrue(rig.picker.isFiltering, "the filter left before the press ended")

    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseDragged, in: rig.main)))
    XCTAssertEqual(rig.probe.removals, 0)
    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseUp, in: rig.main)))
    XCTAssertEqual(rig.probe.removals, 1)
    XCTAssertFalse(rig.picker.isFiltering)

    let stray = try mouse(.leftMouseUp, in: rig.main)

    XCTAssertTrue(rig.picker.handle(stray) === stray, "a release with no dropped press was taken")
  }

  /// Catches a right click or another button that picks, or one that leaves pick mode. Each press is
  /// dropped with its drag and release, picks nothing, and leaves pick mode on, so no tab menu or
  /// applet action runs.
  func testARightOrOtherClickIsDroppedWholeAndPicksNothing() throws {
    let rig = makeRig()

    rig.picker.start()

    let gestures: [(NSEvent.EventType, NSEvent.EventType, NSEvent.EventType)] = [
      (.rightMouseDown, .rightMouseDragged, .rightMouseUp),
      (.otherMouseDown, .otherMouseDragged, .otherMouseUp),
    ]

    for (down, drag, up) in gestures {
      XCTAssertNil(rig.picker.handle(try mouse(down, in: rig.main)))
      XCTAssertNil(rig.picker.handle(try mouse(drag, in: rig.main)))
      XCTAssertNil(rig.picker.handle(try mouse(up, in: rig.main)))
    }

    XCTAssertTrue(rig.probe.picks.isEmpty)
    XCTAssertTrue(rig.picker.isArmed)
    XCTAssertEqual(rig.probe.ends, 0)
  }

  /// Catches a pick on a window that holds no pane. The click is dropped, nothing is picked, and
  /// pick mode stays on for the next click.
  func testAClickOnAWindowWithNoPaneIsDroppedAndPickModeStaysOn() throws {
    let rig = makeRig()

    rig.picker.start()

    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseDown, in: rig.other)))
    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseUp, in: rig.other)))
    XCTAssertTrue(rig.probe.picks.isEmpty)
    XCTAssertTrue(rig.picker.isArmed)
  }

  /// Catches a pick mode that swallows the panel's own controls. Presses, releases, motion, and
  /// scroll in the panel pass, and nothing in the panel picks.
  func testEventsInThePanelPass() throws {
    let rig = makeRig()

    rig.picker.start()

    let sets = rig.probe.cursorSets

    for event in [
      try mouse(.leftMouseDown, in: rig.panel), try mouse(.leftMouseUp, in: rig.panel),
      try mouse(.mouseMoved, in: rig.panel), try tracking(.mouseEntered, in: rig.panel),
      try tracking(.cursorUpdate, in: rig.panel),
    ] {
      XCTAssertTrue(rig.picker.handle(event) === event, "\(event.type) in the panel was dropped")
    }

    XCTAssertTrue(rig.picker.isArmed)
    XCTAssertTrue(rig.probe.picks.isEmpty)
    XCTAssertEqual(rig.probe.cursorSets, sets)
  }

  // MARK: Motion and scroll

  /// Catches pointer motion or a scroll that reaches a pane in pick mode. A terminal that reports
  /// the mouse would otherwise get motion for a pointer that is only choosing. Each is dropped, and
  /// each puts the pick pointer back.
  func testMotionEnterExitCursorUpdateAndScrollAreDroppedAndTheCursorIsKept() throws {
    let rig = makeRig()

    rig.picker.start()

    var sets = rig.probe.cursorSets

    for event in [
      try mouse(.mouseMoved, in: rig.main), try tracking(.mouseEntered, in: rig.main),
      try tracking(.mouseExited, in: rig.main), try tracking(.cursorUpdate, in: rig.other),
      try wheel(),
    ] {
      XCTAssertNil(rig.picker.handle(event), "\(event.type) reached a pane")
      sets += 1
      XCTAssertEqual(rig.probe.cursorSets, sets)
    }
  }

  /// Catches motion that is dropped after pick mode ended. Once the pick is done, motion passes,
  /// so the pane under the pointer hears it again.
  func testMotionPassesOnceThePickIsDone() throws {
    let rig = makeRig()

    rig.picker.start()
    _ = rig.picker.handle(try mouse(.leftMouseDown, in: rig.main))

    let moved = try mouse(.mouseMoved, in: rig.main)

    XCTAssertTrue(rig.picker.handle(moved) === moved)
  }

  // MARK: Esc

  /// Catches an Esc that reaches the focused applet. Esc leaves pick mode and is dropped, with its
  /// repeats and its release. Another key passes, and a modified Esc is not the way out.
  func testEscLeavesPickModeAndTheApplicationGetsNoKey() throws {
    let rig = makeRig()

    rig.picker.start()

    let other = try key(.keyDown, code: 0)

    XCTAssertTrue(rig.picker.handle(other) === other, "an ordinary key was taken")

    let command = try key(.keyDown, code: 53, flags: .command)

    XCTAssertTrue(rig.picker.handle(command) === command)
    XCTAssertTrue(rig.picker.isArmed)

    XCTAssertNil(rig.picker.handle(try key(.keyDown, code: 53)))
    XCTAssertFalse(rig.picker.isArmed)
    XCTAssertTrue(rig.probe.picks.isEmpty)
    XCTAssertEqual(rig.probe.ends, 1)
    XCTAssertTrue(rig.picker.isFiltering, "the release of Esc would have reached the applet")

    XCTAssertNil(rig.picker.handle(try key(.keyDown, code: 53, isRepeat: true)))
    XCTAssertNil(rig.picker.handle(try key(.keyUp, code: 53)))
    XCTAssertFalse(rig.picker.isFiltering)

    let later = try key(.keyDown, code: 53)

    XCTAssertTrue(rig.picker.handle(later) === later, "an Esc outside pick mode was taken")
  }

  // MARK: Ending from outside

  /// Catches a release that reaches a pane that never saw its press. When pick mode ends from
  /// outside while the app stays active, such as the window under the pointer closing, the press
  /// that was dropped stays drained until its release arrives.
  func testEndingWhileTheAppStaysActiveKeepsDrainingAHeldPress() throws {
    let rig = makeRig()

    rig.picker.start()
    _ = rig.picker.handle(try mouse(.leftMouseDown, in: rig.main))
    rig.picker.end()

    XCTAssertTrue(rig.picker.isFiltering, "the filter left with a press still held")
    XCTAssertNil(rig.picker.handle(try mouse(.leftMouseUp, in: rig.main)))
    XCTAssertFalse(rig.picker.isFiltering)
  }

  /// Catches a pick mode that survives the app deactivating mid-press. The release may never come,
  /// so ending for a deactivation forgets the press and removes the filter.
  func testEndingForADeactivationForgetsAPressInProgress() throws {
    let rig = makeRig()

    rig.picker.start()
    _ = rig.picker.handle(try mouse(.leftMouseDown, in: rig.main))
    XCTAssertTrue(rig.picker.isFiltering)

    rig.picker.end(forgettingPresses: true)

    XCTAssertFalse(rig.picker.isFiltering)

    let up = try mouse(.leftMouseUp, in: rig.main)

    XCTAssertTrue(rig.picker.handle(up) === up)
  }

  /// Catches a pick mode that starts while the app is inactive. The panel is hidden then, so a mode
  /// the user cannot see would swallow clicks.
  func testPickModeDoesNotStartWhileTheAppIsInactive() {
    let rig = makeRig()

    rig.probe.active = false
    rig.picker.start()

    XCTAssertFalse(rig.picker.isArmed)
    XCTAssertEqual(rig.probe.installs, 0)
  }

  /// Catches a pick mode that outlives the window under the pointer. Closing that window ends it,
  /// and closing another window does not. A window that is not one of the app's main windows, such
  /// as the pop-up that holds a menu the pointer is over, never ends it, so choosing from a menu in
  /// pick mode leaves pick mode on.
  func testTheWindowUnderThePointerClosingEndsPickMode() {
    let rig = makeRig()

    rig.probe.pointer = rig.panel.windowNumber
    rig.picker.start()

    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: rig.panel)
    RunLoop.main.run(mode: .default, before: .distantPast)

    XCTAssertTrue(rig.picker.isArmed, "a menu's window closing ended pick mode")

    rig.probe.pointer = rig.main.windowNumber

    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: rig.other)
    RunLoop.main.run(mode: .default, before: .distantPast)

    XCTAssertTrue(rig.picker.isArmed, "another window closing ended pick mode")

    NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: rig.main)
    RunLoop.main.run(mode: .default, before: .distantPast)

    XCTAssertFalse(rig.picker.isArmed)
    XCTAssertFalse(rig.picker.isFiltering)
  }

  // MARK: The pointer

  /// Catches a pointer that cursor rects take back while pick mode is on. A window's cursor rects
  /// are off from the start of pick mode to its end, each window reports motion meanwhile, and both
  /// are put back as they were.
  func testCursorRectsAreOffWhilePickingAndBackAfterwards() {
    let rig = makeRig()

    rig.other.acceptsMouseMovedEvents = false
    rig.main.acceptsMouseMovedEvents = true

    rig.picker.start()

    XCTAssertFalse(rig.main.areCursorRectsEnabled)
    XCTAssertFalse(rig.other.areCursorRectsEnabled)
    XCTAssertTrue(rig.other.acceptsMouseMovedEvents)
    XCTAssertGreaterThan(rig.probe.cursorSets, 0)

    rig.picker.end()

    XCTAssertTrue(rig.main.areCursorRectsEnabled)
    XCTAssertTrue(rig.other.areCursorRectsEnabled)
    XCTAssertFalse(rig.other.acceptsMouseMovedEvents)
    XCTAssertTrue(rig.main.acceptsMouseMovedEvents)
    XCTAssertEqual(rig.probe.cursorRestores, 1)
  }

  // MARK: The gate

  /// Catches a gate that does not drop what the picker drops. The app's `sendEvent` reads the gate,
  /// so an event the picker drops returns nil there and the app never dispatches it. With no filter
  /// installed every event passes.
  func testTheGateDropsWhatThePickerDropsAndNothingElse() throws {
    let rig = makeRig()
    var environment = PanePicker.Environment.inert

    environment.isAppActive = { true }
    environment.panelWindowNumber = { rig.panel.windowNumber }
    environment.windows = { [] }
    environment.resolve = { _, _ in rig.probe.resolved }
    environment.install = { PickEventGate.filter = $0 }
    environment.remove = { PickEventGate.filter = nil }

    let picker = PanePicker(environment: environment)

    addTeardownBlock { @MainActor in PickEventGate.filter = nil }

    try withExtendedLifetime(picker) {
      let before = try mouse(.leftMouseDown, in: rig.main)

      XCTAssertTrue(PickEventGate.apply(before) === before)

      picker.start()

      XCTAssertNil(PickEventGate.apply(try mouse(.leftMouseDown, in: rig.main)))
      XCTAssertNil(PickEventGate.apply(try mouse(.leftMouseUp, in: rig.main)))

      let after = try mouse(.leftMouseDown, in: rig.main)

      XCTAssertTrue(PickEventGate.apply(after) === after, "the gate kept filtering after the pick")
    }
  }

  /// Catches a program's key that ends the user's pick mode. WebKit sends a key a page left unhandled
  /// back through the application, so a program's Esc arrives here. It leaves pick mode on, and the
  /// user's own Esc still ends it. Outside pick mode a program's key is dropped as well, since the
  /// application would offer it to the menu.
  func testAProgramsKeyGoesNoFurtherAndLeavesPickModeAlone() throws {
    let rig = makeRig()
    var environment = PanePicker.Environment.inert

    environment.isAppActive = { true }
    environment.install = { PickEventGate.filter = $0 }
    environment.remove = { PickEventGate.filter = nil }

    let picker = PanePicker(environment: environment)

    addTeardownBlock { @MainActor in PickEventGate.filter = nil }

    func programs(_ type: NSEvent.EventType, code: UInt16) throws -> NSEvent {
      let event = try key(type, code: code)

      SynthesizedEvents.mark(event)

      return event
    }

    try withExtendedLifetime((picker, rig)) {
      picker.start()

      XCTAssertNil(PickEventGate.apply(try programs(.keyDown, code: 53)))
      XCTAssertNil(PickEventGate.apply(try programs(.keyUp, code: 53)))
      XCTAssertTrue(picker.isArmed, "a program's Esc ended the user's pick mode")

      XCTAssertNil(PickEventGate.apply(try key(.keyDown, code: 53)))
      XCTAssertFalse(picker.isArmed, "the user's Esc did not end pick mode")
      XCTAssertNil(PickEventGate.apply(try key(.keyUp, code: 53)))

      let typed = try key(.keyDown, code: 2)

      XCTAssertTrue(PickEventGate.apply(typed) === typed, "the user's key was dropped")
      XCTAssertNil(PickEventGate.apply(try programs(.keyDown, code: 2)), "a program's key went on")
    }
  }

  // MARK: Why the filter sits ahead of the monitors

  /// Guards the premise of the gate. It pins AppKit behavior the gate relies on, not a uniterm
  /// contract. Local monitors run inside `sendEvent`, and the order they run
  /// in is not the order they were added. One run of this test saw the first-added monitor first,
  /// and another saw it second. A monitor an applet added before pick mode began can therefore act
  /// before a monitor pick mode adds, so the filter sits in an `NSApplication` subclass, ahead of
  /// `super.sendEvent`, where it sees the event before every monitor. The test fails if monitors
  /// stop running inside `sendEvent`.
  func testLocalMonitorsRunInsideSendEventInNoPromisedOrder() throws {
    _ = NSApplication.shared

    let window = makeWindow()
    var order: [String] = []

    let first = try XCTUnwrap(
      NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
        order.append("added first")
        return event
      })
    let second = try XCTUnwrap(
      NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
        order.append("added second")
        return event
      })

    defer {
      NSEvent.removeMonitor(first)
      NSEvent.removeMonitor(second)
    }

    NSApp.sendEvent(try mouse(.leftMouseDown, in: window))
    order.append("sendEvent returned")

    XCTAssertEqual(order.last, "sendEvent returned")
    XCTAssertEqual(Set(order.dropLast()), ["added first", "added second"])
  }
}
