import AppKit
import AppletKit
import PaneModel
import XCTest

@testable import WindowKit

/// A second fake applet type, so a window can hold panes of two types with commands of the same
/// title. Its commands record the focus count they ran at, so a test can tell focus first from
/// focus after.
extension FakeApplet {
  static let otherCommandSet = AppletCommandSet(
    typeID: "other", menuTitle: "Other",
    commands: [
      AppletCommand(
        name: "clear", title: "Clear Screen", home: .applet,
        isAvailable: { ($0 as? FakeApplet)?.canPerformText == true },
        unavailable: { ($0 as? FakeApplet)?.commandReason },
        run: { applet in
          guard let fake = applet as? FakeApplet else { return }

          fake.textActions.append("clear@\(fake.focusCount)")
        }),
      AppletCommand(
        name: "reload", title: "Reload", home: .applet,
        run: { applet in (applet as? FakeApplet)?.textActions.append("reload") }),
    ])

  static let otherType = AppletTypeDeclaration(
    typeID: "other", displayName: "Other", symbolName: "doc", opens: [])
}

extension CommandID {
  static let otherClear: CommandID = "other.clear"
  static let otherReload: CommandID = "other.reload"
}

/// The palette's walk to the nearest pane of a command's type, in a window of fake applets. These
/// prove which pane a row names, how the rows rank and read, what choosing does, and how the
/// outline follows the selection. Real pointer events, the outline's look, and VoiceOver need the
/// app, so the UI tests and the hand checks cover them.
@MainActor
final class PaletteWalkTests: XCTestCase {
  private var fixture: WindowFixture!
  private var controller: MainWindowController { fixture.controller }
  private var palette: CommandPaletteView { controller.contentController.commandPalette }

  override func setUp() async throws {
    fixture = try makeFixture()
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    fixture = nil
  }

  private func makeFixture() throws -> WindowFixture {
    let registry = CommandRegistry.testing()
    registry.register(FakeApplet.otherCommandSet)

    return try WindowFixture(
      commands: registry, appletTypes: [WindowFixture.fakeType, FakeApplet.otherType])
  }

  private func applet(_ pane: NodeID) throws -> FakeApplet {
    try XCTUnwrap(controller.paneArea.applet(for: pane) as? FakeApplet)
  }

  /// Opens a pane of the given type beside `origin`, and gives the keyboard back to `origin`.
  @discardableResult
  private func open(_ typeID: String, from origin: NodeID) throws -> NodeID {
    let pane = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: origin))
    try applet(pane).typeID = typeID
    controller.paneArea.focus(origin)

    return pane
  }

  private func type(_ text: String) {
    palette.field.stringValue = text
    palette.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  }

  private func entry(_ id: CommandID) -> PaletteEntry? {
    palette.entries.first { $0.id == .command(id) }
  }

  @discardableResult
  private func press(_ selector: Selector) -> Bool {
    palette.control(palette.field, textView: NSTextView(), doCommandBy: selector)
  }

  private func choose(_ id: CommandID) throws {
    palette.onChoose?(try XCTUnwrap(entry(id)))
  }

  private var lastMessage: String? { fixture.center.history.last?.text }

  // MARK: Rows

  /// Catches a command row that does not name its applet type, a uniterm row that stops saying
  /// "Command", or a value that leaves out the kind or the pane a foreign command runs in.
  func testCommandRowsNameTheirTypeAndUnitermRowsSayCommand() throws {
    let origin = controller.focusedPane

    try open("other", from: origin)
    controller.showCommandPalette()

    XCTAssertEqual(entry(.fakeClear)?.label, "Fake")
    XCTAssertEqual(entry(.otherClear)?.label, "Other")
    XCTAssertEqual(entry(.splitRight)?.label, "Command")

    XCTAssertEqual(entry(.splitRight)?.spokenValue, "Command, enabled")
    XCTAssertEqual(entry(.fakeClear)?.spokenValue, "Fake command, enabled")
    XCTAssertEqual(entry(.otherClear)?.spokenValue, "Other command, runs in Other 1 of 1, enabled")

    let tab = try XCTUnwrap(palette.entries.first { $0.kind == .tab })

    XCTAssertEqual(tab.spokenValue, "Fake tab, enabled")
  }

  /// Catches a row that names a layout position from a program-set title, or a reason the query
  /// can match. The target name counts panes of the type in reading order, and the walk never reads
  /// a title.
  func testTheTargetNameIsTheLayoutPositionAndNeverATitle() throws {
    let origin = controller.focusedPane
    let first = try open("other", from: origin)
    let second = try open("other", from: first)
    controller.paneArea.focus(origin)

    try applet(first).title = "Forged \u{201C}Reload\u{201D}"
    try applet(second).title = "Another"

    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.walkTarget, first)
    XCTAssertEqual(entry(.otherClear)?.targetName, "Other 1 of 2")
    XCTAssertEqual(controller.layoutName(of: second), "Other 2 of 2")

    type("Other 1 of 2")

    XCTAssertNil(entry(.otherClear), "the query matched the target name")
  }

  // MARK: Choosing

  /// Catches a foreign command that runs before its pane has focus, or in the wrong pane. The
  /// nearest pane of the type is focused first, then the command runs there, and the palette is
  /// gone. The command checks the focus count it ran at.
  func testAForeignCommandFocusesThenRunsInTheNearestPaneOfItsType() throws {
    let origin = controller.focusedPane
    let near = try open("other", from: origin)
    let far = try open("other", from: near)
    controller.paneArea.focus(origin)

    let before = try applet(near).focusCount

    controller.showCommandPalette()
    try choose(.otherClear)

    XCTAssertFalse(controller.isPaletteVisible)
    XCTAssertEqual(controller.focusedPane, near)
    XCTAssertEqual(try applet(near).textActions, ["clear@\(before + 1)"])
    XCTAssertEqual(try applet(far).textActions, [])
    XCTAssertEqual(try applet(origin).textActions, [])
  }

  /// Catches a tie between equally near panes that resolves by reading order. In a flat row of
  /// three with the origin last, the first pane is two edges away and the middle one is adjacent.
  func testPaletteTiesResolveByNearestOrder() throws {
    let first = controller.focusedPane
    let middle = try open("other", from: first)
    let origin = try open("fake", from: middle)

    try applet(first).typeID = "other"
    controller.paneArea.focus(origin)
    controller.showCommandPalette()

    XCTAssertEqual(
      controller.paneArea.tree.paneIDs, [first, middle, origin], "the row is in reading order")
    XCTAssertEqual(entry(.otherClear)?.walkTarget, middle)
  }

  /// Catches a command that acts in another window, or a row that offers a pane of the type that
  /// only another window holds. This window has no pane of the type, so the row says why and
  /// choosing it runs nothing anywhere.
  func testAForeignRowWithNoPaneInThisWindowStaysDimmedThoughAnotherWindowHasOne() throws {
    let other = try makeFixture()
    defer { other.cleanUp() }

    let elsewhere = try XCTUnwrap(
      other.controller.openPane(.terminalShell, axis: .row, from: other.controller.focusedPane))
    let elsewhereApplet = try XCTUnwrap(
      other.controller.paneArea.applet(for: elsewhere) as? FakeApplet)
    elsewhereApplet.typeID = "other"

    let focused = elsewhereApplet.focusCount

    controller.showCommandPalette()

    let row = try XCTUnwrap(entry(.otherClear))

    XCTAssertFalse(row.isEnabled)
    XCTAssertNil(row.walkTarget)
    XCTAssertEqual(row.reason, "No Other pane in this window")
    XCTAssertEqual(row.spokenValue, "Other command, No Other pane in this window, disabled")

    palette.onChoose?(row)

    XCTAssertTrue(controller.isPaletteVisible)
    XCTAssertEqual(elsewhereApplet.textActions, [])
    XCTAssertEqual(elsewhereApplet.focusCount, focused)
    XCTAssertEqual(
      lastMessage, "\u{201C}Clear Screen\u{201D} did not run. No Other pane in this window.")
  }

  /// Catches a reason the query matches. "No Other pane in this window" holds the letters of many
  /// queries, so a match on it would list a dimmed row for a query that names nothing of it.
  func testTheNoPaneReasonIsNeverMatched() {
    controller.showCommandPalette()
    type("pane in this window")

    XCTAssertNil(entry(.otherClear))
    XCTAssertNil(entry(.otherReload))
  }

  /// Catches a walk into a controller's group. The nearer pane is owned, so the farther plain pane
  /// of the type is the target, even from an origin inside a group. When every pane of the type is
  /// owned, the row says so, and the owner ending updates the row in place.
  func testTheWalkSkipsControllerGroupsEvenFromInsideOne() throws {
    let owner = GroupOwner(connection: 7)
    let plain = controller.focusedPane

    try applet(plain).typeID = "other"

    let origin = try controller.paneArea.split(plain, .row, adding: FakeApplet(), for: owner)
    let ownedApplet = FakeApplet()
    ownedApplet.typeID = "other"
    let owned = try controller.paneArea.split(origin, .column, adding: ownedApplet, for: owner)

    controller.paneArea.focus(origin)

    let distances = controller.paneArea.tree.edgeDistances(from: origin)

    XCTAssertLessThan(try XCTUnwrap(distances[owned]), try XCTUnwrap(distances[plain]))

    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.walkTarget, plain)
    XCTAssertNil(entry(.otherClear)?.reason)
  }

  func testEveryPaneOwnedGivesTheOwnedReasonAndTheOwnerEndingUpdatesTheRowInPlace() throws {
    let owner = GroupOwner(connection: 7)
    let origin = controller.focusedPane
    let ownedApplet = FakeApplet()
    ownedApplet.typeID = "other"
    let owned = try controller.paneArea.split(origin, .row, adding: ownedApplet, for: owner)

    controller.showCommandPalette()
    type("clear")

    let before = palette.entries.map(\.id)
    let row = try XCTUnwrap(entry(.otherClear))

    XCTAssertFalse(row.isEnabled)
    XCTAssertEqual(row.reason, "Every Other pane in this window belongs to a controller")
    XCTAssertNil(row.walkTarget)

    controller.ownerEnded(owner)

    XCTAssertEqual(palette.entries.map(\.id), before, "the list moved")
    XCTAssertEqual(entry(.otherClear)?.walkTarget, owned)
    XCTAssertEqual(entry(.otherClear)?.isEnabled, true)
    XCTAssertNil(entry(.otherClear)?.reason)
  }

  /// Catches a row whose enabled state is read from the origin pane, or a run that uses another
  /// pane than the row checked. The walked pane's own check decides, in both directions.
  func testEnabledStateAndRunUseOneResolvedPane() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    try applet(target).canPerformText = false
    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.isEnabled, false)
    XCTAssertEqual(entry(.otherClear)?.walkTarget, target)
    XCTAssertNil(entry(.otherClear)?.reason)
    XCTAssertEqual(entry(.fakeClear)?.isEnabled, true, "the origin's own check decides its row")

    controller.hideCommandPalette(restoringFocus: true)
    try applet(target).canPerformText = true
    try applet(origin).canPerformText = false
    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.isEnabled, true)
    XCTAssertEqual(entry(.fakeClear)?.isEnabled, false)
  }

  /// Catches a walk that skips a pane hidden by a zoom. The plain behavior stands: the hidden pane
  /// is a candidate, and focusing it ends the zoom as every focus does.
  func testAPaneHiddenByAZoomIsStillTheTargetAndChoosingEndsTheZoom() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.paneArea.beginZoom(origin)
    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.walkTarget, target)

    try choose(.otherClear)

    XCTAssertNil(controller.paneArea.zoom)
    XCTAssertEqual(controller.focusedPane, target)
    XCTAssertEqual(try applet(target).textActions.count, 1)
  }

  /// Catches a refusal that hides the palette, or a message that does not name the command. The
  /// walked pane's check fails after the row was built, so the palette stays up and the row dims
  /// where it stands, with no pane focused and nothing run.
  func testARefusedForeignRowKeepsThePaletteAndDimsInPlace() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.showCommandPalette()
    type("clear")

    let before = palette.entries.map(\.id)
    let row = try XCTUnwrap(entry(.otherClear))
    let posted = fixture.center.history.count

    try applet(target).canPerformText = false
    palette.onChoose?(row)

    XCTAssertTrue(controller.isPaletteVisible)
    XCTAssertEqual(palette.entries.map(\.id), before)
    XCTAssertEqual(entry(.otherClear)?.isEnabled, false)
    XCTAssertEqual(controller.focusedPane, origin)
    XCTAssertEqual(try applet(target).textActions, [])
    XCTAssertEqual(fixture.center.history.count, posted + 1)
    XCTAssertEqual(
      lastMessage, "\u{201C}Clear Screen\u{201D} did not run, because it is not available now.")
  }

  /// Catches a walked row that shows no reason of its command's own.
  func testAForeignRowShowsItsCommandsReason() throws {
    let target = try open("other", from: controller.focusedPane)
    try applet(target).commandReason = AppletCommandUnavailable(
      reason: "Nothing to clear.", key: .consumed)

    controller.showCommandPalette()

    XCTAssertEqual(entry(.otherClear)?.isEnabled, false)
    XCTAssertEqual(entry(.otherClear)?.reason, "Nothing to clear.")
  }

  /// Catches a command that runs in a pane other than the one shown outlined. The target the row
  /// held closed, so the walk now names another pane. The row takes it in place, the message says
  /// so, and nothing runs until the user chooses again.
  func testAMismatchAtChooseMovesTheRowsPaneAndRunsNothing() throws {
    let origin = controller.focusedPane
    let near = try open("other", from: origin)
    let far = try open("other", from: near)
    controller.paneArea.focus(origin)

    controller.showCommandPalette()

    let stale = try XCTUnwrap(entry(.otherClear))
    XCTAssertEqual(stale.walkTarget, near)

    controller.closePane(near, appletEnded: true)
    palette.onChoose?(stale)

    XCTAssertTrue(controller.isPaletteVisible)
    XCTAssertEqual(entry(.otherClear)?.walkTarget, far)
    XCTAssertEqual(try applet(far).textActions, [])
    XCTAssertEqual(
      lastMessage,
      "\u{201C}Clear Screen\u{201D} now runs in Other 1 of 1. Choose it again to run it there.")

    try choose(.otherClear)

    XCTAssertFalse(controller.isPaletteVisible)
    XCTAssertEqual(try applet(far).textActions.count, 1)
  }

  // MARK: Origin gone

  /// Catches a foreign row that dims or a gone-pane message that names the walked pane. With the
  /// origin gone, the row stays enabled with no outline and no reason. Choosing it hides the
  /// palette and names the pane the palette opened from.
  func testWithTheOriginGoneAForeignRowStaysEnabledAndPostsTheNamedGoneMessage() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.showCommandPalette()
    controller.closePane(origin, appletEnded: true)
    controller.updateCommandPaletteInPlace()

    let row = try XCTUnwrap(entry(.otherClear))

    XCTAssertTrue(row.isEnabled)
    XCTAssertNil(row.walkTarget)
    XCTAssertNil(row.reason)

    palette.onChoose?(row)

    XCTAssertFalse(controller.isPaletteVisible)
    XCTAssertEqual(try applet(target).textActions, [])
    XCTAssertEqual(
      lastMessage,
      "\u{201C}Clear Screen\u{201D} did not run, because the pane the palette opened from, "
        + "Fake 1 of 1, has closed. Focus a pane and try again.")
  }

  /// Catches a closed origin that turns its own type's rows into penalized ones. Typing after the
  /// close still lists the origin type's row first, and the foreign row sorts after it.
  func testAfterTheOriginClosesTypingSortsForeignRowsLast() throws {
    let origin = controller.focusedPane
    try open("other", from: origin)

    controller.showCommandPalette()
    controller.closePane(origin, appletEnded: true)
    type("clear")

    let clears = palette.entries.map(\.id).filter {
      $0 == .command(.fakeClear) || $0 == .command(.otherClear)
    }

    XCTAssertEqual(clears, [.command(.fakeClear), .command(.otherClear)])
    XCTAssertEqual(entry(.otherClear)?.isEnabled, true)
  }

  // MARK: Outline

  /// Catches an outline that stays after the selection leaves the foreign row, that never shows,
  /// or that survives a way of hiding the palette. The pane frame's accessibility value says so.
  func testTheOutlineFollowsTheSelectionAndClearsOnEveryHide() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    func outlined() -> Bool {
      controller.paneArea.paneView(for: target)?.isPaletteTarget == true
    }

    func value() -> String? {
      controller.paneArea.paneView(for: target)?.accessibilityValue() as? String
    }

    let hides: [(String, () -> Void)] = [
      ("escape", { self.controller.hideCommandPalette(restoringFocus: true) }),
      ("click outside", { self.controller.hideCommandPalette(restoringFocus: false) }),
      (
        "placement change",
        { self.controller.paletteSettingsDidChange(to: .init(mode: .docked, edge: .bottom)) }
      ),
      (
        "sheet",
        {
          self.controller.windowWillBeginSheet(
            Notification(name: NSWindow.willBeginSheetNotification))
        }
      ),
    ]

    for (name, hide) in hides {
      controller.showCommandPalette()
      type("clear")

      XCTAssertFalse(outlined(), "\(name): the own row is selected first")

      press(#selector(NSResponder.moveDown(_:)))

      XCTAssertEqual(palette.selection, .command(.otherClear))
      XCTAssertTrue(outlined(), name)
      XCTAssertEqual(value(), "unfocused, palette target")

      press(#selector(NSResponder.moveUp(_:)))

      XCTAssertFalse(outlined(), "\(name): the selection left the foreign row")
      XCTAssertEqual(value(), "unfocused")

      press(#selector(NSResponder.moveDown(_:)))
      XCTAssertTrue(outlined())

      hide()

      XCTAssertFalse(outlined(), "\(name): the palette hid and the outline stayed")
      XCTAssertEqual(value(), "unfocused")
      XCTAssertFalse(controller.isPaletteVisible, name)

      controller.paneArea.focus(origin)
    }

    XCTAssertNil(controller.paletteOutlined)
  }

  /// Catches a selected row that dims in place and leaves its outline up, or an arrow key that
  /// runs a row it never showed. No row is selected after the dim, and Down onto a foreign row
  /// outlines its pane before any Return.
  func testADimmedSelectionLosesItsOutlineAndTheNextForeignRowShowsItsOutlineBeforeReturn() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.showCommandPalette()
    type("clear")

    XCTAssertEqual(palette.selection, .command(.fakeClear))

    try applet(origin).canPerformText = false
    controller.updateCommandPaletteInPlace()

    XCTAssertNil(palette.selection)
    XCTAssertFalse(controller.paneArea.paneView(for: target)?.isPaletteTarget == true)

    press(#selector(NSResponder.moveDown(_:)))

    XCTAssertEqual(palette.selection, .command(.otherClear))
    XCTAssertTrue(controller.paneArea.paneView(for: target)?.isPaletteTarget == true)
    XCTAssertEqual(try applet(target).textActions, [])
  }

  /// Catches an outline that stays on the pane a row used to name once the walk moves the row.
  func testTheOutlineMovesWithARowThatTakesANewPaneInPlace() throws {
    let origin = controller.focusedPane
    let near = try open("other", from: origin)
    let far = try open("other", from: near)
    controller.paneArea.focus(origin)

    controller.showCommandPalette()
    type("clear")
    press(#selector(NSResponder.moveDown(_:)))

    XCTAssertTrue(controller.paneArea.paneView(for: near)?.isPaletteTarget == true)

    controller.closePane(near, appletEnded: true)
    controller.updateCommandPaletteInPlace()

    XCTAssertEqual(entry(.otherClear)?.walkTarget, far)
    XCTAssertEqual(controller.paletteOutlined, far)
    XCTAssertTrue(controller.paneArea.paneView(for: far)?.isPaletteTarget == true)
  }

  // MARK: Pointer and click

  /// Catches a click that runs a row nobody selected. A click on an unselected row only selects it,
  /// a second click runs it, and a keyword hint still completes on one click.
  func testAClickRunsOnlyTheSelectedRowAndAKeywordCompletesOnOne() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.showCommandPalette()
    type("clear")

    let own = try XCTUnwrap(palette.entries.firstIndex { $0.id == .command(.fakeClear) })
    let foreign = try XCTUnwrap(palette.entries.firstIndex { $0.id == .command(.otherClear) })

    XCTAssertEqual(palette.selection, .command(.fakeClear))

    palette.click(row: foreign)

    XCTAssertTrue(controller.isPaletteVisible)
    XCTAssertEqual(palette.selection, .command(.otherClear))
    XCTAssertEqual(try applet(target).textActions, [])
    XCTAssertTrue(controller.paneArea.paneView(for: target)?.isPaletteTarget == true)

    palette.click(row: own)

    XCTAssertEqual(palette.selection, .command(.fakeClear))
    XCTAssertEqual(try applet(origin).textActions, [])

    palette.click(row: own)

    XCTAssertFalse(controller.isPaletteVisible)
    XCTAssertEqual(try applet(origin).textActions, ["clear"])
  }

  func testOneClickOnAKeywordHintCompletesItAndADimmedRowIsLeftAlone() throws {
    let origin = controller.focusedPane

    try open("other", from: origin)
    try applet(origin).canPerformText = false
    controller.showCommandPalette()
    type("ap")

    let hint = try XCTUnwrap(palette.entries.firstIndex { $0.kind == .filterKeyword })

    palette.click(row: hint)

    XCTAssertEqual(palette.query, "applet:")

    type("clear")

    let selected = palette.selection
    let dimmed = try XCTUnwrap(palette.entries.firstIndex { $0.id == .command(.fakeClear) })

    XCTAssertFalse(palette.entries[dimmed].isSelectable)

    palette.click(row: dimmed)

    XCTAssertEqual(palette.selection, selected)
    XCTAssertTrue(controller.isPaletteVisible)
  }

  /// Catches a pointer that selects through a repeat of its point, such as a re-sort under a resting
  /// pointer, or one that selects a dimmed row. Only a changed point selects.
  func testOnlyRealPointerMovementSelectsAndTypingClearsIt() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    controller.showCommandPalette()
    fixture.layout()
    type("clear")

    let foreign = try XCTUnwrap(palette.entries.firstIndex { $0.id == .command(.otherClear) })
    let rowHeight = CommandPaletteView.rowHeight
    let padding = CommandPaletteView.resultsPadding

    let point = palette.results.convert(
      NSPoint(x: 100, y: padding + rowHeight * (CGFloat(foreign) + 0.5)), to: nil)

    palette.pointerMoved(toWindowPoint: point)

    XCTAssertEqual(palette.selection, .command(.otherClear))
    XCTAssertTrue(controller.paneArea.paneView(for: target)?.isPaletteTarget == true)

    press(#selector(NSResponder.moveUp(_:)))
    XCTAssertEqual(palette.selection, .command(.fakeClear))

    palette.pointerMoved(toWindowPoint: point)

    XCTAssertEqual(palette.selection, .command(.fakeClear), "a repeat of the point selected")

    type("clear")

    XCTAssertEqual(palette.selection, .command(.fakeClear), "typing clears the hovered selection")
  }

  // MARK: VoiceOver

  /// Catches a selection move that VoiceOver never hears. Each arrow press announces the row's
  /// label, its kind, and the pane a foreign command runs in.
  func testTheSelectedRowIsAnnouncedWithItsTarget() throws {
    let origin = controller.focusedPane

    try open("other", from: origin)
    controller.showCommandPalette()
    type("clear")

    var heard: [String] = []
    palette.announce = { heard.append($0) }

    press(#selector(NSResponder.moveDown(_:)))

    XCTAssertEqual(heard, ["Clear Screen, Other command, runs in Other 1 of 1, enabled"])
  }

  /// Catches a typed query that moves the selection and says nothing. The user kept announcing every
  /// selection move. Typing "clear" moves the selection to Clear Screen, which is announced once. A
  /// further character that keeps the same first row announces nothing new.
  func testATypedQueryThatChangesTheSelectionAnnouncesIt() throws {
    try open("other", from: controller.focusedPane)
    controller.showCommandPalette()

    var heard: [String] = []
    palette.announce = { heard.append($0) }

    type("clear")

    XCTAssertEqual(palette.selection, .command(.fakeClear))
    XCTAssertEqual(heard, ["Clear Screen, Fake command, enabled"])

    type("clea")

    XCTAssertEqual(heard.count, 1, "the same first row announced again")
  }

  /// Catches a control-mark refresh that rebuilds the rows. A tab that exits retitles itself and
  /// then closes, and the mark refresh runs in between. If the refresh updated the rows, the closed
  /// tab's row would carry the retitle and no longer be the row the user was reading. Only the
  /// debounced update and a group's release or adoption update rows in place.
  func testAControlMarkRefreshLeavesTheRowsAlone() throws {
    let origin = controller.focusedPane

    try applet(origin).title = "yyq-title"
    controller.showCommandPalette()
    type("yyq")

    XCTAssertEqual(palette.entries.first?.title, "yyq-title")

    try applet(origin).title = "retitled"
    controller.refreshControlMarks()

    XCTAssertEqual(palette.entries.first?.title, "yyq-title")

    controller.updateCommandPaletteInPlace()

    XCTAssertEqual(palette.entries.first?.title, "retitled")
  }

  // MARK: Menus and keys

  /// Catches a walk in the run path. A key or menu item for a foreign command acts on the focused
  /// pane only, so it never reaches the other pane.
  func testAForeignCommandRunThroughTheContextActsOnTheFocusedPaneOnly() throws {
    let origin = controller.focusedPane
    let target = try open("other", from: origin)

    let outcome = controller.commands.attempt(.otherClear, in: controller.commandContext())

    XCTAssertEqual(outcome, .unavailable)
    XCTAssertEqual(try applet(target).textActions, [])
  }
}
