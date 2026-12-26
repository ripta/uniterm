import AppKit
import AppletKit
import ControllerPackage
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import WindowKit

/// A host that holds commands for one connection, records the keys it is told of, and reports a
/// drop the first time only, as the real host does for a run.
@MainActor
private final class KeyAuthority: ControllerAuthority {
  var commands: [UInt64: [DeclaredCommand]] = [:]

  /// The connections whose process reads as stopped.
  var stopped: Set<UInt64> = []
  private(set) var recorded:
    [(command: String, pane: String, window: String, input: CommandInput)] = []
  private(set) var dropsTold: Set<ControllerKey> = []

  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> { [] }

  func controllers(actingIn window: UInt64) -> Set<UInt64> { [1] }

  func revokeControllers(_ ids: Set<UInt64>) {
    for id in ids { commands[id] = nil }
  }

  func controllerName(_ id: UInt64) -> String? { "Presenter, declared file (PID \(id))" }

  func controllerProcessState(_ id: UInt64) -> ControllerProcessState {
    .other(stopped: stopped.contains(id))
  }

  func controllerCommands(of connection: UInt64) -> [DeclaredCommand] { commands[connection] ?? [] }

  func recordCommandEvent(
    connection: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool {
    guard commands[connection]?.contains(where: { $0.name == command }) == true else {
      return false
    }

    recorded.append((command, pane, window, input))

    return true
  }

  func noteDroppedKey(connection: UInt64, key: ControllerKey) -> Bool {
    dropsTold.insert(key).inserted
  }

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? { nil }
}

/// A view that takes the keyboard and records the keys that reach it.
private final class KeyedView: NSView {
  private(set) var received: [String] = []

  override var acceptsFirstResponder: Bool { true }

  override func keyDown(with event: NSEvent) {
    received.append(event.charactersIgnoringModifiers ?? "")
  }
}

/// A body that opts in while `isOptedIn` holds, with `content` as the view that holds the keyboard.
private final class OptedInBody: NSView, ControllerKeyBody {
  let content = KeyedView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
  var isOptedIn = true

  var controllerKeyContent: NSView? { isOptedIn ? content : nil }

  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// The window's key route for a controller's keys, against real windows with fake applets, the
/// real menu, and a fake host. Real keyboard focus in a live app, and a user's App Shortcuts remap,
/// need the UI tests.
@MainActor
final class ControllerKeyRouteTests: XCTestCase {
  @MainActor
  private struct Rig {
    let fixture: ScriptingFixture
    let authority: KeyAuthority
    let window: MainWindowController
    let menu: CommandMenu
    let home: NodeID
    let member: NodeID
    let body: OptedInBody
    let outside: KeyedView
    let find: NSSearchField

    var applet: FakeApplet { window.paneArea.applet(for: member) as! FakeApplet }

    var palette: CommandPaletteView { window.contentController.commandPalette }

    var recordedCommands: [String] { authority.recorded.map(\.command) }

    var posted: [String] { window.statusCenter.history.map(\.text) }

    func make(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.window?.windowNumber ?? 0, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    /// The arrow keys carry the function and numeric-pad flags, as the system sends them.
    func arrow(_ code: UInt32, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try make(String(UnicodeScalar(code)!), flags.union([.function, .numericPad]))
    }

    /// Sends the key as AppKit does: a key equivalent first, then the plain key.
    @discardableResult
    func press(_ event: NSEvent) -> Bool {
      guard let window = window.window else { return false }

      if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
        if window.performKeyEquivalent(with: event) { return true }
      }

      window.sendEvent(event)

      return false
    }
  }

  private var savedMenu: NSMenu?

  override func setUp() async throws {
    savedMenu = NSApplication.shared.mainMenu
  }

  override func tearDown() async throws {
    NSApplication.shared.mainMenu = savedMenu
    MenuKeyMatch.isRemapped = MenuKeyMatch.hasUserKeyEquivalent
  }

  private func makeRig(
    commands: [DeclaredCommand]? = nil, focused: Bool = true
  ) async throws -> Rig {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let authority = KeyAuthority()

    fixture.windows.controllerAuthority = authority

    let (window, reference) = try fixture.openWindow()

    window.commands.register(FakeApplet.commandSet)

    let home = window.focusedPane
    let member = try await fixture.openOwned(beside: reference)
    let applet = try XCTUnwrap(window.paneArea.applet(for: member) as? FakeApplet)
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
    let outside = KeyedView(frame: NSRect(x: 0, y: 90, width: 20, height: 20))
    let find = NSSearchField(frame: NSRect(x: 0, y: 120, width: 100, height: 22))

    applet.view.addSubview(body)
    applet.view.addSubview(outside)
    applet.view.addSubview(find)

    let menu = CommandMenu(registry: window.commands, activeController: { window })

    menu.keyController = { window }
    menu.install()

    func key(_ spelling: String) throws -> ControllerKey { try ControllerKey(spelling: spelling) }

    authority.commands[1] =
      try commands ?? [
        DeclaredCommand(
          name: "next-slide", title: "Next Slide", keys: [key("right"), key("space")]),
        DeclaredCommand(name: "previous-slide", title: "Previous Slide", keys: [key("left")]),
        DeclaredCommand(name: "new-tab", title: "Open More", keys: [key("cmd-t")]),
        DeclaredCommand(name: "chord", title: "Chord", keys: [key("ctrl-opt-y")]),
        DeclaredCommand(name: "letter", title: "Letter", keys: [key("j")]),
      ]

    let rig = Rig(
      fixture: fixture, authority: authority, window: window, menu: menu, home: home,
      member: member, body: body, outside: outside, find: find)

    window.window?.orderFrontRegardless()
    addTeardownBlock { @MainActor in window.window?.close() }

    if focused {
      window.paneArea.focus(member)
      XCTAssertEqual(window.window?.makeFirstResponder(body.content), true)
    }

    return rig
  }

  /// A second window that a run opened, holding one pane the run owns. Its body holds the keyboard.
  @MainActor
  private struct SecondWindow {
    let controller: MainWindowController
    let pane: NodeID
    let body: OptedInBody

    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }

    /// Sends the key as AppKit does: a key equivalent first, then the plain key.
    func press(_ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
      let event = try key(characters, flags)

      guard let window = controller.window else { return }

      if flags.contains(.command) || flags.contains(.control) {
        if window.performKeyEquivalent(with: event) { return }
      }

      window.sendEvent(event)
    }
  }

  private func openSecondWindow(_ rig: Rig) async throws -> SecondWindow {
    let primary = NSRect(x: 0, y: 0, width: 1200, height: 800)

    rig.fixture.windows.presenterDisplays = {
      PresenterDisplays(
        frames: [primary.offsetBy(dx: 1200, dy: 0), primary], mirrored: false,
        separateSpaces: false)
    }

    _ = try await rig.fixture.scripting.openWindow(
      layout: #"{"open":"terminal","control":"remote-controlled"}"#, caller: rig.fixture.caller,
      powers: { [] }, stillAllowed: {})

    let controller = try XCTUnwrap(rig.fixture.windows.controllers.last)

    XCTAssertFalse(controller === rig.window)

    let pane = try XCTUnwrap(controller.paneIDs.first)
    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? FakeApplet)
    let body = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    applet.view.addSubview(body)
    controller.window?.orderFrontRegardless()
    addTeardownBlock { @MainActor in controller.window?.close() }

    controller.paneArea.focus(pane)
    XCTAssertEqual(controller.window?.makeFirstResponder(body.content), true)

    return SecondWindow(controller: controller, pane: pane, body: body)
  }

  // MARK: A command's reason on the plain key route

  /// Puts Clear Screen on a plain key the controller also asks for, as a user's remap would. A
  /// plain key reaches the menu only through the window's own route.
  private func remapClear(onto key: String, in rig: Rig) throws {
    func find(in menu: NSMenu) -> CommandMenuItem? {
      for item in menu.items {
        if let found = item as? CommandMenuItem, found.commandID == .fakeClear { return found }
        if let submenu = item.submenu, let found = find(in: submenu) { return found }
      }

      return nil
    }

    let clear = try XCTUnwrap(find(in: rig.menu.menu))
    clear.keyEquivalent = key
    clear.keyEquivalentModifierMask = []
    MenuKeyMatch.isRemapped = { $0 === clear }
  }

  /// Catches a plain key on a command with a reason that reaches the view or the controller, or
  /// that says nothing.
  func testAPlainKeyWithAConsumedReasonStopsThereAndSaysWhy() async throws {
    let rig = try await makeRig()
    try remapClear(onto: "j", in: rig)
    rig.applet.commandReason = AppletCommandUnavailable(reason: "Nothing to clear.", key: .consumed)

    rig.press(try rig.make("j"))

    XCTAssertEqual(rig.body.content.received, [])
    XCTAssertEqual(rig.recordedCommands, [])
    XCTAssertTrue(
      rig.posted.contains("\u{201C}Clear Screen\u{201D} did not run. Nothing to clear."),
      "\(rig.posted)")
  }

  /// Catches a plain key that a command passes on and that goes to the controller, or nowhere.
  func testAPlainKeyWithAPassedOnReasonReachesTheViewAlone() async throws {
    let rig = try await makeRig()
    try remapClear(onto: "j", in: rig)
    rig.applet.commandReason = AppletCommandUnavailable(reason: "A program has it.", key: .passedOn)

    rig.press(try rig.make("j"))

    XCTAssertEqual(rig.body.content.received, ["j"])
    XCTAssertEqual(rig.recordedCommands, [])
    XCTAssertFalse(rig.posted.contains { $0.contains("did not run") }, "\(rig.posted)")
  }

  // MARK: Delivery

  /// Catches a plain key, a modified key, and a letter that fail to reach the controller from a
  /// member's opted-in body, or that also reach the view. Each records one event naming the
  /// command, the member's identity, and the key in its canonical spelling, and the view sees none.
  func testKeysFromAMembersOptedInBodyRecordAndNeverReachTheView() async throws {
    let rig = try await makeRig()
    let identity = rig.window.placeIdentities.pane(rig.member, in: rig.window.scriptWindowID)

    rig.press(try rig.arrow(0xF703))
    rig.press(try rig.make(" "))
    rig.press(try rig.arrow(0xF702))
    rig.press(try rig.make("j"))
    rig.press(try rig.make("y", [.control, .option]))

    XCTAssertEqual(
      rig.recordedCommands, ["next-slide", "next-slide", "previous-slide", "letter", "chord"])
    XCTAssertEqual(
      rig.authority.recorded.map(\.input.text),
      ["right", "space", "left", "j", "ctrl-opt-y"])
    XCTAssertEqual(Set(rig.authority.recorded.map(\.pane)), [identity])
    XCTAssertEqual(
      Set(rig.authority.recorded.map(\.window)),
      [rig.fixture.windowIdentity(rig.window.scriptWindowID)])
    XCTAssertEqual(rig.body.content.received, [], "a key reached the view and the controller")
  }

  /// Catches a digit from the numeric keypad that stops matching a bound digit. The keypad sends
  /// the numeric-pad flag, which is not part of a key's match. The docs promise that keypad digits
  /// reach a controller on a layout whose digit row needs Shift. This sends the event as built here.
  /// What a real keypad sends on such a layout is AppKit's, and this cannot prove it.
  func testADigitFromTheNumericKeypadReachesTheControllerAsThePlainDigit() async throws {
    let rig = try await makeRig(commands: [
      DeclaredCommand(name: "digit", title: "Digit", keys: [try ControllerKey(spelling: "5")])
    ])

    rig.press(try rig.make("5", [.numericPad]))

    XCTAssertEqual(rig.recordedCommands, ["digit"])
    XCTAssertEqual(rig.authority.recorded.map(\.input.text), ["5"])
    XCTAssertEqual(rig.body.content.received, [], "the keypad digit reached the view too")
  }

  /// Catches a key pressed in a second window that records under the first window's identity, or
  /// under none. The window layer names the window beside the pane, since a pane's node ID is
  /// unique only within its window. The fake host keeps what it is told, so a call that drops the
  /// window shows up as a missing field. The first window's keys still name the first window.
  func testAKeyInASecondWindowRecordsThatWindowsIdentity() async throws {
    let rig = try await makeRig()
    let second = try await openSecondWindow(rig)
    let identity = second.controller.placeIdentities.pane(
      second.pane, in: second.controller.scriptWindowID)

    XCTAssertNotEqual(second.controller.scriptWindowID, rig.window.scriptWindowID)

    try second.press("j")
    try second.press("y", [.control, .option])

    XCTAssertEqual(rig.recordedCommands, ["letter", "chord"])
    XCTAssertEqual(Set(rig.authority.recorded.map(\.pane)), [identity])
    XCTAssertEqual(
      Set(rig.authority.recorded.map(\.window)),
      [rig.fixture.windowIdentity(second.controller.scriptWindowID)])
    XCTAssertNotEqual(
      rig.fixture.windowIdentity(second.controller.scriptWindowID),
      rig.fixture.windowIdentity(rig.window.scriptWindowID))

    rig.press(try rig.make("j"))

    XCTAssertEqual(
      rig.authority.recorded.last?.window, rig.fixture.windowIdentity(rig.window.scriptWindowID))
  }

  /// Catches a key that records for both of AppKit's two delivery points. A chord offered as a key
  /// equivalent and then as a plain key records once, and a plain key records once.
  func testOneKeyRecordsOnceWhicheverPointSeesItFirst() async throws {
    let rig = try await makeRig()
    let chord = try rig.make("y", [.control, .option])

    XCTAssertTrue(rig.window.window?.performKeyEquivalent(with: chord) == true)

    rig.window.window?.sendEvent(chord)

    XCTAssertEqual(rig.recordedCommands, ["chord"])

    let plain = try rig.make("j")

    rig.window.window?.sendEvent(plain)

    XCTAssertEqual(rig.recordedCommands, ["chord", "letter"])
  }

  // MARK: Where keys stay with the pane

  /// Catches a key that reaches a controller from a pane that is no member, a pane split off inside
  /// the group's area, a disconnected member, a find field, a view outside the body, a body that
  /// does not opt in now, and the palette. In each the key stays with what holds the keyboard.
  func testKeysStayWithThePaneWhereTheControllerIsNotEntitled() async throws {
    let rig = try await makeRig()
    let window = try XCTUnwrap(rig.window.window)

    let home = try XCTUnwrap(rig.window.paneArea.applet(for: rig.home) as? FakeApplet)
    let homeBody = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    home.view.addSubview(homeBody)
    rig.window.paneArea.focus(rig.home)
    XCTAssertTrue(window.makeFirstResponder(homeBody.content))
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(homeBody.content.received.count, 1, "the source pane gave up a key")

    let split = try XCTUnwrap(rig.window.openPane(.terminalShell, axis: .row, from: rig.member))
    let splitApplet = try XCTUnwrap(rig.window.paneArea.applet(for: split) as? FakeApplet)
    let splitBody = OptedInBody(frame: NSRect(x: 0, y: 0, width: 80, height: 80))

    splitApplet.view.addSubview(splitBody)
    rig.window.paneArea.focus(split)
    XCTAssertTrue(window.makeFirstResponder(splitBody.content))
    XCTAssertNil(rig.window.owner(of: split), "a pane the user split off became a member")
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(splitBody.content.received.count, 1, "a split-off pane gave up a key")

    rig.window.paneArea.focus(rig.member)

    XCTAssertTrue(window.makeFirstResponder(rig.outside))
    rig.press(try rig.arrow(0xF703))
    XCTAssertEqual(rig.outside.received.count, 1, "a view outside the body gave up a key")

    XCTAssertTrue(window.makeFirstResponder(rig.find))
    rig.press(try rig.make("j"))
    XCTAssertEqual(rig.authority.recorded.count, 0, "a find field gave up a letter")

    XCTAssertTrue(window.makeFirstResponder(rig.body.content))
    rig.body.isOptedIn = false
    rig.press(try rig.make("j"))
    XCTAssertEqual(rig.body.content.received, ["j"], "a body that does not opt in gave up a key")
    rig.body.isOptedIn = true

    rig.window.disconnect(rig.member)
    XCTAssertTrue(window.makeFirstResponder(rig.body.content))
    rig.press(try rig.arrow(0xF703))
    XCTAssertEqual(rig.body.content.received.count, 2, "a disconnected member gave up a key")

    XCTAssertEqual(rig.authority.recorded.count, 0)
  }

  /// Catches the palette's field passing a key on to a controller. The palette holds the keyboard
  /// while it is open, so a letter typed into it never records.
  func testTheOpenPaletteKeepsItsKeys() async throws {
    let rig = try await makeRig()

    rig.window.showCommandPalette()
    rig.press(try rig.make("j"))

    XCTAssertEqual(rig.authority.recorded.count, 0)
  }

  // MARK: The palette across a body change

  /// Catches a palette that loses the controller's rows when the body under it changes. The rows
  /// depend on where the palette opened, not on the body kind, so a program's body swap under the
  /// open palette, and a step from one document to the next, leave them listed.
  func testABodyChangeUnderTheOpenPaletteKeepsTheRows() async throws {
    let rig = try await makeRig()

    rig.window.showCommandPalette()

    let before = rig.palette.entries.filter { $0.kind == .controller }.map(\.title)

    XCTAssertFalse(before.isEmpty)

    rig.body.isOptedIn = false
    rig.body.content.removeFromSuperview()

    let next = KeyedView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))

    rig.body.addSubview(next)
    rig.body.isOptedIn = true
    rig.window.updateCommandPaletteInPlace()
    rig.window.refreshControlMarks()

    XCTAssertEqual(rig.palette.entries.filter { $0.kind == .controller }.map(\.title), before)

    let row = try XCTUnwrap(rig.palette.entries.first { $0.kind == .controller })

    rig.palette.onChoose?(row)

    XCTAssertEqual(rig.authority.recorded.count, 1)
  }

  // MARK: Order

  /// Catches a controller's key that wins over the applet's. With the applet's New Tab enabled,
  /// Cmd-T runs it and the controller gets nothing. With it disabled, the key stays dropped and goes
  /// on to the view. Each press is told to the user once, naming the controller and the key.
  func testTheAppletsKeyWinsWhetherItsItemIsEnabledOrNot() async throws {
    let rig = try await makeRig()
    let baseline = rig.window.statusCenter.history.count

    rig.applet.canOpenTab = true

    XCTAssertTrue(rig.press(try rig.make("t", .command)))
    XCTAssertEqual(rig.applet.openedTabs, 1)
    XCTAssertEqual(rig.authority.recorded.count, 0)

    rig.applet.canOpenTab = false

    XCTAssertFalse(rig.press(try rig.make("t", .command)))
    XCTAssertEqual(rig.applet.openedTabs, 1)
    XCTAssertEqual(rig.authority.recorded.count, 0, "a disabled item let the controller's key by")
    XCTAssertEqual(rig.body.content.received, ["t"], "the dropped key did not go on to the view")

    let told = rig.window.statusCenter.history.dropFirst(baseline).map(\.text)

    XCTAssertEqual(told.count, 1, "a repeated drop was told again")
    XCTAssertTrue(told[0].contains("Presenter, declared file (PID 1)"))
    XCTAssertTrue(told[0].contains("\u{2318}T"))
    XCTAssertTrue(told[0].contains("Open More"))
    XCTAssertTrue(told[0].contains("New Tab"))
  }

  /// Catches a drop that is told on every press. Two presses of one losing key post one message, and
  /// a second key that loses posts its own.
  func testASecondLosingPressPostsNoSecondMessage() async throws {
    let rig = try await makeRig()
    let baseline = rig.window.statusCenter.history.count

    rig.applet.canOpenTab = false
    rig.press(try rig.make("t", .command))

    XCTAssertEqual(rig.window.statusCenter.history.count, baseline + 1)

    rig.press(try rig.make("t", .command))
    rig.press(try rig.make("t", .command))

    XCTAssertEqual(rig.window.statusCenter.history.count, baseline + 1, "a repeat was told again")
    XCTAssertEqual(rig.authority.recorded.count, 0)
  }

  /// Catches a key that reaches a controller while a sheet is attached. The sheet holds the user's
  /// attention, so nothing is recorded.
  func testAnAttachedSheetMeansNoKeyReachesTheController() async throws {
    let rig = try await makeRig()
    let window = try XCTUnwrap(rig.window.window)
    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)
    defer { window.endSheet(sheet) }

    rig.press(try rig.arrow(0xF703))
    rig.press(try rig.make("y", [.control, .option]))

    XCTAssertEqual(rig.authority.recorded.count, 0)
  }

  /// Catches a user's remap that loses to a controller's plain arrow. A menu item the user remapped
  /// onto the right arrow runs and the controller gets nothing, though the arrow reaches the window
  /// as a plain key. The user is told.
  func testARemapOntoAPlainArrowWinsAndIsTold() async throws {
    let rig = try await makeRig()
    let item = try XCTUnwrap(
      rig.menu.menu.items.compactMap { top -> NSMenuItem? in
        top.submenu?.items.first { ($0 as? CommandMenuItem)?.commandID == .focusNextPane }
      }.first)

    item.keyEquivalent = "\u{F703}"
    item.keyEquivalentModifierMask = []
    MenuKeyMatch.isRemapped = { $0 === item }
    defer { MenuKeyMatch.isRemapped = MenuKeyMatch.hasUserKeyEquivalent }

    let baseline = rig.window.statusCenter.history.count

    rig.press(try rig.arrow(0xF703))
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.authority.recorded.count, 0, "a remap lost to a controller's arrow")
    XCTAssertEqual(rig.window.statusCenter.history.count, baseline + 1)
    XCTAssertTrue(rig.window.statusCenter.history.last?.text.contains("Your shortcut") == true)
  }

  /// Catches a Control chord that a controller cannot get, or one that AppKit's delivery order
  /// decides. A Control-Option chord no item holds reaches the controller as a key equivalent.
  func testAControlChordNoItemHoldsReachesTheController() async throws {
    let rig = try await makeRig()

    XCTAssertTrue(rig.press(try rig.make("y", [.control, .option])))
    XCTAssertEqual(rig.recordedCommands, ["chord"])
    XCTAssertEqual(rig.authority.dropsTold, [])
  }

  /// Catches a synthesized key that reaches a controller. A program's own key is never a user's.
  func testASynthesizedKeyNeverReachesTheController() async throws {
    let rig = try await makeRig()
    let event = try rig.arrow(0xF703)

    SynthesizedEvents.mark(event)
    rig.window.window?.sendEvent(event)

    XCTAssertEqual(rig.authority.recorded.count, 0)
  }

  /// Catches a run that ended whose key still goes nowhere. With the controller revoked, the key
  /// reaches the view as before.
  func testARevokedControllerGetsNoKeys() async throws {
    let rig = try await makeRig()

    rig.authority.revokeControllers([1])
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.authority.recorded.count, 0)
    XCTAssertEqual(rig.body.content.received.count, 1)
  }

  /// Catches a stopped controller whose keys still go to it, or whose indicator still shows. While
  /// the process is stopped, its keys reach the pane's view as if unbound, nothing is recorded for
  /// it, and the badge's key line goes away. When the process runs again, the keys and the line
  /// return, with no focus change between.
  func testAStoppedControllersKeysReachThePaneAndComeBackWhenItRuns() async throws {
    let rig = try await makeRig()
    let view = try XCTUnwrap(rig.window.paneArea.paneView(for: rig.member))

    rig.window.refreshKeyIndicator()
    XCTAssertNotNil(view.controlMark?.keys)

    rig.authority.stopped = [1]
    rig.window.refreshControlMarks()

    XCTAssertNil(view.controlMark?.keys, "a stopped controller's keys stayed on the badge")

    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.authority.recorded.count, 0, "a stopped controller was handed a key")
    XCTAssertEqual(rig.body.content.received.count, 1, "the key did not reach the pane")

    rig.authority.stopped = []
    rig.window.refreshControlMarks()

    XCTAssertNotNil(view.controlMark?.keys)

    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.recordedCommands, ["next-slide"])
    XCTAssertEqual(rig.body.content.received.count, 1)
  }

  /// Catches a command that is live in the palette but not for keys, or the reverse. A member that
  /// takes the keyboard when it becomes a member has its keys at once, with no click first.
  func testKeysAreLiveAtOnceInAPaneThatBecomesAMember() async throws {
    let rig = try await makeRig()

    rig.authority.commands[1] = nil
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.authority.recorded.count, 0)

    rig.authority.commands[1] = [
      DeclaredCommand(
        name: "next-slide", title: "Next Slide", keys: [try ControllerKey(spelling: "right")])
    ]
    rig.press(try rig.arrow(0xF703))

    XCTAssertEqual(rig.recordedCommands, ["next-slide"])
  }

  // MARK: The indicator

  /// Catches an indicator that shows where the keys are not live, or misses where they are. It shows
  /// on the member while its opted-in body holds the keyboard, and leaves when a find field, a view
  /// outside the body, or another pane has it. The badge's accessibility value says so.
  func testTheIndicatorFollowsTheKeyboard() async throws {
    let rig = try await makeRig()
    let window = try XCTUnwrap(rig.window.window)
    let view = try XCTUnwrap(rig.window.paneArea.paneView(for: rig.member))

    rig.window.refreshKeyIndicator()

    XCTAssertNotNil(view.controlMark?.keys)
    XCTAssertTrue(
      (view.controlBadge.accessibilityValue() as? String)?.contains("controller taking keys")
        == true)

    XCTAssertTrue(window.makeFirstResponder(rig.find))
    rig.window.refreshKeyIndicator()

    XCTAssertNil(view.controlMark?.keys)
    XCTAssertFalse(
      (view.controlBadge.accessibilityValue() as? String)?.contains("taking keys") == true)
    XCTAssertTrue(
      (view.controlBadge.accessibilityValue() as? String)?.hasPrefix("remote-controlled") == true)

    XCTAssertTrue(window.makeFirstResponder(rig.body.content))
    rig.window.refreshKeyIndicator()
    XCTAssertNotNil(view.controlMark?.keys)

    let home = try XCTUnwrap(rig.window.paneArea.applet(for: rig.home))
    let elsewhere = KeyedView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))

    home.view.addSubview(elsewhere)
    rig.window.paneArea.focus(rig.home)
    XCTAssertTrue(window.makeFirstResponder(elsewhere))
    rig.window.refreshKeyIndicator()

    XCTAssertNil(view.controlMark?.keys)
    XCTAssertNil(rig.window.paneArea.paneView(for: rig.home)?.controlMark?.keys)
  }

  /// Catches a badge menu that hides the commands, drops the kind word, grows without a bound, or
  /// loses Revoke All Controllers. Each command is a disabled item with the "Controller" kind word
  /// and its keys. Past eight, the rest are counted.
  func testTheBadgeMenuListsTheCommandsBoundedAndKeepsRevoke() async throws {
    let many = try (1...11).map {
      DeclaredCommand(
        name: "c\($0)", title: "Command \($0)",
        keys: [try ControllerKey(spelling: "ctrl-\($0 % 10)")])
    }
    let rig = try await makeRig(commands: many)
    let view = try XCTUnwrap(rig.window.paneArea.paneView(for: rig.member))

    rig.window.refreshKeyIndicator()

    let menu = view.controlMenu()
    let listed = menu.items.filter { $0.accessibilityIdentifier().hasPrefix("pane-control-key-") }
    let more = menu.items.first { $0.accessibilityIdentifier() == "pane-control-keys-more" }

    XCTAssertEqual(listed.count, 8)
    XCTAssertEqual(listed.first?.title, "Command 1")
    XCTAssertTrue(listed.first?.subtitle?.hasPrefix("Controller") == true)
    XCTAssertTrue(listed.allSatisfy { !$0.isEnabled })
    XCTAssertEqual(more?.title, "and 3 more")
    XCTAssertTrue(menu.items.contains { $0.title == "Revoke All Controllers" })
    XCTAssertTrue(menu.items.contains { $0.title.hasPrefix("Keys taken by") })
  }

  /// Catches a dropped-key message that leaves out who, what, or what to do, or that a controller's
  /// own words can dress up.
  func testTheDroppedKeyTextNamesTheControllerTheCommandTheKeyAndTheWay() throws {
    let text = MainWindowController.droppedKeyText(
      controller: "Presenter\u{202E} (PID 9)", title: "Next\u{2029}Slide",
      key: try ControllerKey(spelling: "cmd-f"), winner: .applet("Find\u{2026}"))

    XCTAssertTrue(text.contains("Presenter (PID 9)"))
    XCTAssertTrue(text.contains("Next Slide"))
    XCTAssertTrue(text.contains("\u{2318}F"))
    XCTAssertTrue(text.contains("Find\u{2026}"))
    XCTAssertTrue(text.contains("Remap"))
    XCTAssertTrue(text.contains("revoke"))
    XCTAssertFalse(text.contains("\u{202E}"))
  }
}
