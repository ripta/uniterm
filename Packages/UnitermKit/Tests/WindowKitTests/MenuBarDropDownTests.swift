import AppKit
import AppletKit
import ScriptHost
import XCTest

@testable import WindowKit

/// The structure of a status item's drop-down: uniterm's lines, the script's part between them,
/// and what choosing an item does. They prove the items and their order on a real `NSMenu`. They
/// cannot prove how the menu looks open on a real menu bar, which the UI tests capture.
@MainActor
final class MenuBarDropDownTests: XCTestCase {
  private let parts = ControllerNameParts(
    name: "Watcher", kind: "declared file", id: "watcher.janet", pid: 7)
  private var label: String { parts.full }
  private var bar: StatusItemMenuBar!
  private var chosen: [(UInt64, String, String?)] = []
  private var revoked: [UInt64] = []

  override func setUp() async throws {
    chosen = []
    revoked = []

    bar = StatusItemMenuBar(
      observe: { _ in
        StatusItemMenuBar.Observation(
          itemVisible: true, windowFrame: nil, windowShowing: false, screens: [], barShowing: false)
      },
      schedule: { _, _ in {} })
    bar.onChoose = { [unowned self] in chosen.append(($0, $1, $2)) }
    bar.onRevoke = { [unowned self] in revoked.append($0) }
  }

  override func tearDown() async throws {
    bar.remove(icon: 1)
    bar.remove(icon: 2)
  }

  private let hammer = MenuBarIconState(symbol: "hammer", tint: nil)

  private func show(_ id: UInt64 = 1, state: MenuBarIconState? = nil) {
    bar.show(icon: id, state: state ?? hammer, label: parts)
  }

  private func menu(_ id: UInt64 = 1) throws -> NSMenu {
    try XCTUnwrap(bar.menu(of: id))
  }

  private func titles(_ id: UInt64 = 1) throws -> [String] {
    try menu(id).items.map { $0.isSeparatorItem ? "-" : $0.title }
  }

  private let layout: [MenuBarRow] = [
    .status("Last run: 2 minutes ago"),
    .separator,
    .action(command: "rerun", title: "Rerun"),
    .heading("Watch Mode"),
    .choices(
      command: "mode", selected: "save",
      entries: [
        MenuBarEntry(title: "On Save", symbol: "bolt", value: "save"),
        MenuBarEntry(title: "On Commit", symbol: nil, value: "commit"),
      ]),
    .list(command: "open-build", entries: [MenuBarEntry(title: "#41 passed", value: "41")]),
    .title("Build Watcher", value: "Failing"),
  ]

  private func perform(_ item: NSMenuItem, in menu: NSMenu) throws {
    menu.performActionForItem(at: menu.index(of: item))
  }

  // MARK: uniterm's lines

  /// Catches a drop-down that shows the script's lines before the script has set any. Before the
  /// first layout the drop-down holds uniterm's header and its Revoke line, with one separator
  /// between, and both carry uniterm's app icon.
  func testBeforeAnyLayoutTheDropDownHoldsOnlyUnitermsLines() throws {
    show()

    let menu = try menu()

    XCTAssertEqual(try titles(), [label, "-", "Revoke \(label)"])
    XCTAssertNotNil(menu.items[0].image)
    XCTAssertNotNil(menu.items[2].image)
    XCTAssertEqual(menu.items[2].subtitle, PaneControlMark.connectionRevocationReach)
    XCTAssertFalse(menu.items[0].isEnabled)
  }

  /// Catches the script's text reaching uniterm's lines, or an element that styles them. Whatever
  /// the layout holds, item 0 is the header and the last item is Revoke, they are the same item
  /// instances across ten layouts, and no script item has a subtitle or a non-symbol image.
  func testUnitermsLinesKeepTheirPlaceAcrossLayoutsAndScriptItemsCarryNoSubtitle() throws {
    show()

    let menu = try menu()
    let header = menu.items[0]
    let revoke = menu.items[menu.items.count - 1]

    for count in 0..<10 {
      bar.setMenu(
        icon: 1,
        rows: [.status("tick \(count)")] + (count.isMultiple(of: 2) ? layout : []))

      XCTAssertTrue(menu.items.first === header)
      XCTAssertTrue(menu.items.last === revoke)
    }

    bar.setMenu(icon: 1, rows: layout)

    for item in menu.items where item !== header && item !== revoke {
      XCTAssertEqual(item.subtitle ?? "", "", "\(item.title) carries a subtitle")
    }

    XCTAssertEqual(menu.items.filter { $0.image != nil && !$0.image!.isTemplate }.count, 2)
  }

  // MARK: The script's part

  /// Catches the rendered elements drifting from the mock. A title sits directly under the header
  /// even though the layout wrote it last, a status is disabled, a heading is a section header,
  /// and the group's checkmark follows the selection, with a template symbol where one was given.
  func testEachElementDrawsAsItsNativeKind() throws {
    show()
    bar.setMenu(icon: 1, rows: layout)

    let menu = try menu()

    XCTAssertEqual(
      try titles(),
      [
        label, "-", "Build Watcher", "Last run: 2 minutes ago", "-", "Rerun", "Watch Mode",
        "On Save", "On Commit", "#41 passed", "-", "Revoke \(label)",
      ])
    XCTAssertNotNil(menu.items[2].view, "the title row is a view with its value on the right")
    XCTAssertFalse(menu.items[3].isEnabled)
    XCTAssertTrue(menu.items[6].isSectionHeader)
    XCTAssertTrue(menu.items[5].isEnabled)
    XCTAssertEqual(menu.items[7].state, .on)
    XCTAssertEqual(menu.items[8].state, .off)
    XCTAssertEqual(menu.items[9].state, .off)
    XCTAssertEqual(menu.items[7].image?.isTemplate, true)
    XCTAssertNil(menu.items[8].image)
  }

  /// Catches a checkmark for a selection that matches no entry.
  func testASelectionThatMatchesNoEntryShowsNoCheckmark() throws {
    show()
    bar.setMenu(
      icon: 1,
      rows: [
        .choices(
          command: "mode", selected: "nope",
          entries: [MenuBarEntry(title: "A", value: "a"), MenuBarEntry(title: "B", value: "b")])
      ])

    XCTAssertEqual(try menu().items.map(\.state), Array(repeating: .off, count: 6))
  }

  /// Catches a choice that moves the checkmark or fails to record. Choosing an unselected entry
  /// reports its command and its value and moves nothing. Only the next layout moves the check.
  func testChoosingAnEntryRecordsItAndMovesNoCheckmark() throws {
    show()
    bar.setMenu(icon: 1, rows: layout)

    let menu = try menu()
    let commit = menu.items[8]

    try perform(commit, in: menu)

    XCTAssertEqual(chosen.map(\.1), ["mode"])
    XCTAssertEqual(chosen.map(\.2), ["commit"])
    XCTAssertEqual(menu.items[7].state, .on)
    XCTAssertEqual(menu.items[8].state, .off)

    bar.setMenu(
      icon: 1,
      rows: [
        .choices(
          command: "mode", selected: "commit",
          entries: [
            MenuBarEntry(title: "On Save", value: "save"),
            MenuBarEntry(title: "On Commit", value: "commit"),
          ])
      ])

    XCTAssertEqual(menu.items[2].state, .off)
    XCTAssertEqual(menu.items[3].state, .on)
  }

  /// Catches an action that records a value, and a list entry that loses its.
  func testAnActionHasNoValueAndAListEntryCarriesItsOwn() throws {
    show()
    bar.setMenu(icon: 1, rows: layout)

    let menu = try menu()

    try perform(menu.items[5], in: menu)
    try perform(menu.items[9], in: menu)

    XCTAssertEqual(chosen.map(\.1), ["rerun", "open-build"])
    XCTAssertEqual(chosen.map { $0.2 ?? "nil" }, ["nil", "41"])
  }

  /// Catches text drawn as the script wrote it. Bidirectional controls and line breaks are
  /// neutralized, and a long title is cut to the palette's width.
  func testEveryShownStringIsNeutralizedAndBounded() throws {
    show()
    bar.setMenu(
      icon: 1,
      rows: [
        .status("evil\u{202E}txt\nsecond"),
        .heading(String(repeating: "h", count: 300)),
        .action(command: "rerun", title: String(repeating: "t", count: 300)),
      ])

    let menu = try menu()

    XCTAssertEqual(menu.items[2].title, "eviltxt second")
    XCTAssertEqual(menu.items[3].title.unicodeScalars.count, PaletteText.maximumLength)
    XCTAssertEqual(menu.items[4].title.unicodeScalars.count, PaletteText.maximumLength)
  }

  /// Catches a choice of an item the layout has since replaced, or of an icon that is gone. A stale
  /// item records nothing.
  func testAStaleItemRecordsNothingAfterItsLayoutOrIconIsGone() throws {
    show()
    bar.setMenu(icon: 1, rows: [.action(command: "rerun", title: "Rerun")])

    let menu = try menu()
    let old = menu.items[2]

    bar.setMenu(icon: 1, rows: [.action(command: "rerun", title: "Rerun again")])

    NSApp.sendAction(old.action!, to: old.target, from: old)

    XCTAssertEqual(chosen.count, 0, "an item the layout replaced still records")

    bar.remove(icon: 1)

    let item = menu.items[2]

    NSApp.sendAction(item.action!, to: item.target, from: item)

    XCTAssertEqual(chosen.count, 0, "an icon that is gone still records")
  }

  /// Catches a Revoke line that does nothing, or one that names another icon.
  func testTheRevokeLineReportsItsOwnIcon() throws {
    show(1)
    show(2)

    let menu = try menu(2)

    try perform(menu.items[menu.items.count - 1], in: menu)

    XCTAssertEqual(revoked, [2])
  }

  // MARK: The controller's name

  /// Catches a header and a Revoke line that carry a long name whole, which made the drop-down
  /// about three times as wide as a system one. The drawn text is bounded, and the full name is
  /// kept as the tooltip and the accessibility label of both lines, and of the icon.
  func testALongNameIsBoundedWhereItIsDrawnAndWholeInTheTooltipAndAccessibilityLabel() throws {
    let long = ControllerNameParts(
      name: String(repeating: "n", count: 200), kind: "declared file",
      id: "uniterm-ui-" + String(repeating: "0123456789", count: 8) + "-render.janet", pid: 31)

    bar.show(icon: 1, state: hammer, label: long)

    let menu = try menu()
    let header = menu.items[0]
    let revoke = menu.items[menu.items.count - 1]

    XCTAssertLessThan(header.title.unicodeScalars.count, 130)
    XCTAssertTrue(header.title.hasSuffix(" (PID 31)"), header.title)
    XCTAssertTrue(header.title.contains(", declared file "), header.title)
    XCTAssertEqual(revoke.title, "Revoke " + header.title)
    XCTAssertEqual(header.toolTip, long.full)
    XCTAssertEqual(header.accessibilityLabel(), long.full)
    XCTAssertEqual(revoke.toolTip, "Revoke " + long.full)
    XCTAssertEqual(revoke.accessibilityLabel(), "Revoke " + long.full)
    XCTAssertEqual(bar.statusItem(of: 1)?.button?.accessibilityLabel(), long.full)
  }

  /// Catches an ordinary name that the bound cuts. The header names the controller by kind and
  /// verified ID, whole.
  func testAnOrdinaryNameIsDrawnWhole() throws {
    show()

    XCTAssertEqual(try menu().items[0].title, "Watcher, declared file watcher.janet (PID 7)")
  }

  // MARK: Stopped

  /// Catches a stopped controller whose drop-down still offers the script's rows, or whose line
  /// misses the app icon or names `fg` with no terminal. The script's whole part steps aside, the
  /// header and Revoke stay, and the line says how to resume only where a terminal exists.
  func testAStoppedControllersDropDownShowsTheLineAndNamesFgOnlyWithATerminal() throws {
    show()
    bar.setMenu(icon: 1, rows: layout)
    bar.setStopped(icon: 1, stopped: true, hasTerminal: true)

    var items = try menu().items

    XCTAssertEqual(items.count, 5)
    XCTAssertEqual(items[0].title, label)
    XCTAssertEqual(items[2].title, SuspensionWording.stoppedByShellUnnamed)
    XCTAssertFalse(items[2].title.contains("Watcher"), "the header above already names it")
    XCTAssertNotNil(items[2].image)
    XCTAssertFalse(items[2].isEnabled)
    XCTAssertEqual(items[4].title, "Revoke \(label)")

    bar.setStopped(icon: 1, stopped: true, hasTerminal: false)

    items = try menu().items

    XCTAssertEqual(items[2].title, SuspensionWording.stoppedNoTerminalUnnamed)
    XCTAssertFalse(items[2].title.contains("fg"), items[2].title)

    bar.setStopped(icon: 1, stopped: false, hasTerminal: false)

    XCTAssertEqual(try titles().count, 12, "the script's part came back")
  }

  /// Catches a dim that a later symbol or tint undoes, and a tinted icon that stays at full
  /// strength. The button dims, says stopped to the accessibility value and the tooltip, and keeps
  /// the dim when the icon is shown again with a new state.
  func testTheDimSurvivesANewSymbolAndTintAndIsSpokenToAccessibility() throws {
    show(state: MenuBarIconState(symbol: "hammer", tint: .red))
    bar.setStopped(icon: 1, stopped: true, hasTerminal: true)

    let button = try XCTUnwrap(bar.statusItem(of: 1)?.button)

    XCTAssertEqual(button.alphaValue, StatusItemMenuBar.stoppedAlpha)
    XCTAssertEqual(button.accessibilityValue() as? String, "tinted red, stopped")
    XCTAssertEqual(button.toolTip, "\(label), stopped")

    show(state: MenuBarIconState(symbol: "hammer.fill", tint: .green))

    XCTAssertEqual(button.alphaValue, StatusItemMenuBar.stoppedAlpha)
    XCTAssertEqual(button.accessibilityValue() as? String, "tinted green, stopped")

    bar.setStopped(icon: 1, stopped: false, hasTerminal: true)

    XCTAssertEqual(button.alphaValue, 1)
    XCTAssertEqual(button.accessibilityValue() as? String, "tinted green")
  }
}
