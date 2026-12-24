import AppKit
import XCTest

@testable import FileExplorerApplet

/// The path bar's buttons and what it does with too little room. These cannot show how it looks.
/// `FileExplorerUITests` keeps screenshots of it.
@MainActor
final class PathBarTests: XCTestCase {
  private func bar(_ path: String, width: CGFloat, canGoBack: Bool = false) -> PathBarView {
    let bar = PathBarView()
    bar.frame = NSRect(x: 0, y: 0, width: width, height: PathBarView.height)
    bar.show(FolderPath.standing(at: path, realPath: nil)?.crumbs ?? [], canGoBack: canGoBack)
    bar.layoutSubtreeIfNeeded()

    return bar
  }

  /// Catches folders cut from the wrong end, and the menu button given no room.
  func testTheFoldersNearestTheRootCollapseFirst() {
    func collapsed(_ available: CGFloat) -> Int {
      PathBarView.collapsed(
        widths: [10, 20, 30], current: 40, more: 5, separator: 1, available: available)
    }

    XCTAssertEqual(collapsed(103), 0)
    XCTAssertEqual(collapsed(102), 1)
    XCTAssertEqual(collapsed(98), 1)
    XCTAssertEqual(collapsed(97), 2)
    XCTAssertEqual(collapsed(77), 2)
    XCTAssertEqual(collapsed(76), 3)
    XCTAssertEqual(collapsed(0), 3)
    XCTAssertEqual(
      PathBarView.collapsed(widths: [], current: 40, more: 5, separator: 1, available: 0), 0)
  }

  /// Catches a narrow bar that loses the current folder or the folders it hides, one that draws
  /// past its edge, and a button that takes the keyboard or is too small to press.
  func testANarrowBarKeepsTheCurrentFolderAndListsTheRest() throws {
    let path = "/synthetic-one/synthetic-two/synthetic-three/current"
    let wide = bar(path, width: 900)

    XCTAssertTrue(wide.more.isHidden)
    XCTAssertEqual(wide.enclosing.map(\.isHidden), [false, false, false, false])
    XCTAssertEqual(wide.current.stringValue, "current")
    XCTAssertEqual(wide.current.toolTip, path)

    let narrow = bar(path, width: 260)

    XCTAssertFalse(narrow.more.isHidden)
    XCTAssertEqual(narrow.enclosing.map(\.isHidden), [true, true, true, false])
    XCTAssertLessThanOrEqual(narrow.current.frame.maxX, 260)
    XCTAssertGreaterThan(narrow.current.frame.width, 40)

    var went: [String] = []
    narrow.onGo = { went.append($0) }
    let menu = narrow.moreMenu()

    XCTAssertEqual(menu.items.map(\.title), ["/", "synthetic-one", "synthetic-two"])
    menu.performActionForItem(at: 2)
    narrow.enclosing[3].performClick(nil)
    XCTAssertEqual(
      went, ["/synthetic-one/synthetic-two", "/synthetic-one/synthetic-two/synthetic-three"])

    for button in wide.enclosing + [narrow.more, narrow.back] {
      XCTAssertTrue(button.refusesFirstResponder)
      XCTAssertGreaterThanOrEqual(button.frame.width, 24)
      XCTAssertGreaterThanOrEqual(button.frame.height, 24)
    }

    let tiny = bar("/a/very-long-current-folder-name-that-cannot-fit", width: 120)

    XCTAssertLessThanOrEqual(tiny.current.frame.maxX, 120)
    XCTAssertEqual(tiny.current.lineBreakMode, .byTruncatingMiddle)
  }

  /// Catches the current folder cut short while the bar has room for all of it. A label's frame is
  /// wider than the width it reports for itself.
  func testTheCurrentFolderIsWholeWhenTheBarHasRoom() throws {
    for name in ["locked", "uniterm-explorer-C28C792D", "alpha-reports-for-the-year"] {
      let current = bar("/a/" + name, width: 900).current
      let cell = try XCTUnwrap(current.cell)

      XCTAssertEqual(cell.expansionFrame(withFrame: current.bounds, in: current), .zero, name)
    }
  }

  /// Catches VoiceOver walking the path out of order, such as the current folder before the
  /// folders that hold it.
  func testTheBarIsReadFromTheRootToTheCurrentFolder() throws {
    let bar = bar("/a/b/c", width: 900)
    bar.show(FolderPath.standing(at: "/a/b/d", realPath: nil)?.crumbs ?? [], canGoBack: true)
    bar.layoutSubtreeIfNeeded()

    let children = try XCTUnwrap(bar.accessibilityChildren())
    let read = children.compactMap { child -> String? in
      let view = (child as? NSView) ?? (child as? NSCell)?.controlView

      if let button = view as? NSButton {
        if button === bar.back { return "back" }

        return button.isHidden ? nil : button.title
      }

      return (view as? NSTextField)?.stringValue
    }

    XCTAssertEqual(read, ["back", "/", "a", "b", "d"], "\(children)")
  }

  /// Catches the host's control badge drawn over the path, whose right end is the pane's top
  /// corner while one tab is open.
  func testThePathKeepsClearOfTheHostsBadge() async {
    let folder = "/synthetic/" + String(repeating: "long-folder-name-", count: 4)
    let applet = FileExplorerApplet(
      start: .resolved(.testing(folder)), directories: .testing(),
      realPaths: FolderRealPaths(resolve: { $0 }), lister: .testing())
    defer { applet.close() }

    // A pane's frame sets the applet's view by its frame, as here.
    let frame = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    applet.view.frame = frame.bounds
    frame.addSubview(applet.view)

    applet.hostBadgeReachDidChange(80)
    frame.layoutSubtreeIfNeeded()
    applet.explorer.pathBar.layoutSubtreeIfNeeded()

    let current = applet.explorer.pathBar.current
    XCTAssertEqual(applet.view.bounds.width, 300)
    XCTAssertFalse(current.stringValue.isEmpty)
    XCTAssertLessThanOrEqual(current.convert(current.bounds, to: applet.view).maxX, 220)
  }

  /// Catches a Back button enabled with nowhere to go, or one VoiceOver cannot name.
  func testBackIsNamedAndDisabledWithNoHistory() {
    XCTAssertFalse(bar("/a", width: 300).back.isEnabled)
    XCTAssertTrue(bar("/a", width: 300, canGoBack: true).back.isEnabled)
    XCTAssertEqual(bar("/a", width: 300).back.accessibilityLabel(), "Back")
    XCTAssertEqual(bar("/a", width: 300).more.accessibilityLabel(), "More folders")
  }
}
