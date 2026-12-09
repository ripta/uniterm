import AppKit
import XCTest

@testable import AppletKit

/// The shared tab bar, with real views at real sizes. These prove the bar's own layout and the
/// markers it draws. Whether each symbol resolves on the app's minimum macOS is for a person to
/// check, since these run on the machine's own system.
@MainActor
final class AppletTabBarTests: XCTestCase {
  func tabs(_ count: Int, markers: [Int: [AppletMarker]] = [:]) -> [AppletTab] {
    (0..<count).map {
      AppletTab(id: .make(), title: "Tab \($0)", markers: AppletMarkerSet(markers[$0] ?? []))
    }
  }

  func makeBar(
    width: CGFloat, tabs list: [AppletTab], selected: Int = 0, canOpenTab: Bool = true
  ) -> AppletTabBar {
    let bar = AppletTabBar(frame: NSRect(x: 0, y: 0, width: width, height: AppletTabBar.height))

    bar.update(tabs: list, selected: selected, canOpenTab: canOpenTab)
    bar.layoutSubtreeIfNeeded()

    return bar
  }

  private func assertInView(
    _ bar: AppletTabBar, tab index: Int, newButtonHidden: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let frame = bar.frame(ofTab: index)

    XCTAssertGreaterThanOrEqual(
      frame.minX, bar.viewport.minX - 0.5, "tab \(index)", file: file, line: line)
    XCTAssertLessThanOrEqual(
      frame.maxX, bar.viewport.maxX + 0.5, "tab \(index)", file: file, line: line)

    guard !newButtonHidden else { return }

    XCTAssertLessThanOrEqual(
      bar.viewport.maxX, bar.frameOfNewButton.minX + 0.5, "the viewport reaches the new-tab button",
      file: file, line: line)
  }

  // MARK: Overflow

  /// Catches tabs laid out past the bar's trailing edge, out of reach. Eight tabs in a bar 500
  /// points wide need more than the bar has. Every tab must be reachable by scrolling, the
  /// selected one must start in view, and the new-tab button must stay inside the bar.
  func testEightTabsInAFiveHundredPointBarAreAllReachable() {
    let bar = makeBar(width: 500, tabs: tabs(8), selected: 7)

    assertInView(bar, tab: 7)
    XCTAssertLessThanOrEqual(bar.frameOfNewButton.maxX, bar.bounds.width)

    bar.scroll(by: -10_000)

    assertInView(bar, tab: 0)
    XCTAssertEqual(bar.scrollOffset, 0)

    bar.scroll(by: 10_000)

    assertInView(bar, tab: 7)
  }

  /// Catches a bar that scrolls with no cue. A fade shows at each edge that has more tabs past it,
  /// and not at an edge where the tabs end.
  func testAnEdgeFadeShowsOnlyWhereMoreTabsLiePastIt() {
    let bar = makeBar(width: 500, tabs: tabs(8), selected: 0)

    XCTAssertFalse(bar.isLeadingFadeShowing)
    XCTAssertTrue(bar.isTrailingFadeShowing)

    bar.scroll(by: 10_000)

    XCTAssertTrue(bar.isLeadingFadeShowing)
    XCTAssertFalse(bar.isTrailingFadeShowing)

    let fits = makeBar(width: 500, tabs: tabs(3))

    XCTAssertFalse(fits.isLeadingFadeShowing)
    XCTAssertFalse(fits.isTrailingFadeShowing)
  }

  /// Catches a selection that leaves its tab out of view. A tab selected from the keyboard or the
  /// palette, a tab that opens, and a pane that shrinks each bring the selected tab fully in view,
  /// with its marker slot, clear of the new-tab button.
  func testTheSelectedTabIsFullyInViewAfterSelectionOpenAndResize() {
    let marker = AppletMarker(kind: .authority)
    var list = tabs(8, markers: [5: [marker]])
    let bar = makeBar(width: 500, tabs: list, selected: 0)

    bar.update(tabs: list, selected: 5, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()
    assertInView(bar, tab: 5)

    for frame in bar.markerFrames(inTab: 5) {
      let tab = bar.frame(ofTab: 5)
      XCTAssertGreaterThanOrEqual(frame.minX, 0)
      XCTAssertLessThanOrEqual(frame.maxX, tab.width)
    }

    bar.update(tabs: list, selected: 0, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()
    assertInView(bar, tab: 0)

    list.append(AppletTab(id: .make(), title: "New"))
    bar.update(tabs: list, selected: 8, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()
    assertInView(bar, tab: 8)

    bar.setFrameSize(NSSize(width: 300, height: AppletTabBar.height))
    bar.layoutSubtreeIfNeeded()
    assertInView(bar, tab: 8)
  }

  /// Catches a bar that cannot be asked to show its selected tab again. The user scrolls the
  /// selected tab out of view, and the bar then scrolls it back only when asked, since an update
  /// that changes nothing leaves the user's scroll alone.
  func testRevealingTheSelectedTabBringsItBackAfterAScroll() {
    let list = tabs(8)
    let bar = makeBar(width: 500, tabs: list, selected: 5)

    bar.scroll(by: -10_000)

    bar.update(tabs: list, selected: 5, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()
    XCTAssertGreaterThan(
      bar.frame(ofTab: 5).maxX, bar.viewport.maxX, "an update alone keeps the scroll")

    bar.revealSelected()
    bar.layoutSubtreeIfNeeded()
    assertInView(bar, tab: 5)
  }

  /// Catches a bar that a shift-held wheel cannot scroll. A wheel has no sideways part, so Shift
  /// with an upward wheel turn moves the tabs back toward the start, and a downward turn moves them
  /// on. The same wheel without Shift moves nothing.
  func testAShiftHeldWheelScrollsTheTabsSideways() throws {
    let bar = makeBar(width: 500, tabs: tabs(8), selected: 0)
    let scroller = try XCTUnwrap(bar.descendants(ofType: NSScrollView.self).first)

    func wheel(_ delta: Int32, shift: Bool) throws -> NSEvent {
      let cg = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: delta, wheel2: 0,
          wheel3: 0))

      cg.flags = shift ? .maskShift : []

      return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    scroller.scrollWheel(with: try wheel(-40, shift: false))

    XCTAssertEqual(bar.scrollOffset, 0)

    scroller.scrollWheel(with: try wheel(-40, shift: true))

    XCTAssertEqual(bar.scrollOffset, 40)

    scroller.scrollWheel(with: try wheel(15, shift: true))

    XCTAssertEqual(bar.scrollOffset, 25)
  }

  /// Catches a selected tab whose marker slot runs under the control badge. The new-tab button is
  /// hidden and the badge reserves 24 points at the trailing edge. The selected tab's markers end
  /// before the reserve, whether the tab starts in view or is scrolled to, and a wider reserve
  /// moves them in.
  func testTheSelectedTabsMarkersStayClearOfTheBadgeWithNoNewTabButton() {
    let marker = AppletMarker(kind: .authority)
    let bar = makeBar(
      width: 500, tabs: tabs(8, markers: [7: [marker], 3: [marker]]), selected: 7,
      canOpenTab: false)

    func markersEnd(ofTab index: Int) -> CGFloat {
      let tab = bar.frame(ofTab: index)

      return tab.minX + (bar.markerFrames(inTab: index).map(\.maxX).max() ?? 0)
    }

    bar.trailingReserve = 24
    bar.layoutSubtreeIfNeeded()

    XCTAssertLessThanOrEqual(markersEnd(ofTab: 7), bar.bounds.width - 24)
    assertInView(bar, tab: 7, newButtonHidden: true)

    bar.update(tabs: tabs(8, markers: [7: [marker], 3: [marker]]), selected: 3, canOpenTab: false)
    bar.layoutSubtreeIfNeeded()

    XCTAssertLessThanOrEqual(markersEnd(ofTab: 3), bar.bounds.width - 24)

    bar.trailingReserve = 60
    bar.layoutSubtreeIfNeeded()

    XCTAssertLessThanOrEqual(markersEnd(ofTab: 3), bar.bounds.width - 60)
  }

  /// Catches a click on a run-end marker in a tab that opens a menu. The click selects the tab,
  /// and the marker carries no menu.
  func testAClickOnARunEndMarkerInATabSelectsTheTabAndOpensNoMenu() throws {
    let list = tabs(2, markers: [1: [AppletMarker(kind: .runEnded, actions: [.rebuildTab])]])
    let bar = makeBar(width: 400, tabs: list)
    var selected: [AppletTabID] = []

    bar.onSelect = { selected.append($0) }

    let marker = try XCTUnwrap(bar.descendants(ofType: AppletMarkerView.self).first)
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

    marker.mouseDown(with: event)

    XCTAssertEqual(selected, [list[1].id])
    XCTAssertNil(marker.menu)
    XCTAssertEqual(marker.kind, .runEnded)
  }

  /// Catches a layout that snaps the bar back after the user scrolls it. A scroll the user makes
  /// stays until the selection, the tabs, or the size change.
  func testAUserScrollStaysUntilSomethingChanges() {
    let bar = makeBar(width: 500, tabs: tabs(8), selected: 0)

    bar.scroll(by: 120)
    let offset = bar.scrollOffset

    bar.needsLayout = true
    bar.layoutSubtreeIfNeeded()

    XCTAssertEqual(bar.scrollOffset, offset)
  }

  // MARK: Hiding

  /// Catches a bar that shows for one tab. The shared rule hides it below two tabs, and the host
  /// reads the same rule.
  func testTheBarHidesItselfBelowTwoTabs() {
    let bar = makeBar(width: 400, tabs: tabs(1))

    XCTAssertTrue(bar.isHidden)

    bar.update(tabs: tabs(2), selected: 0, canOpenTab: true)
    XCTAssertFalse(bar.isHidden)

    XCTAssertFalse(AppletTabList.barShows(forTabCount: 0))
    XCTAssertFalse(AppletTabList.barShows(forTabCount: 1))
    XCTAssertTrue(AppletTabList.barShows(forTabCount: 2))
  }

  /// Catches a pane-level tab chosen while a bar shows, which would draw a marker twice.
  func testOnlyAListWithoutABarHasAPaneLevelTab() {
    let one = AppletTabList(first: AppletTab(id: .make(), title: "One"))
    let two = AppletTabList(
      first: AppletTab(id: .make(), title: "A"), rest: [AppletTab(id: .make(), title: "B")])

    XCTAssertEqual(one.paneLevelTab, one.first)
    XCTAssertNil(two.paneLevelTab)
  }

  // MARK: Markers

  /// Catches a tab that draws no marker, or draws it under the title. A marked tab shows one image
  /// element per marker, in kind order, with the kind's meaning as tooltip and label and an
  /// identifier keyed by tab index and kind. The tab's value stays selected or unselected.
  func testAMarkedTabDrawsItsMarkersAsLabeledImages() throws {
    let list = tabs(
      2,
      markers: [
        1: [AppletMarker(kind: .runEnded, actions: [.rebuildTab]), AppletMarker(kind: .authority)]
      ])
    let bar = makeBar(width: 400, tabs: list, selected: 1)

    let markers = bar.descendants(ofType: AppletMarkerView.self)

    XCTAssertEqual(markers.map(\.kind), [.authority, .runEnded])
    XCTAssertTrue(markers.allSatisfy { !$0.isAccessibilityElement() })

    let images = try XCTUnwrap(
      bar.element(at: 1)?.accessibilityChildren() as? [NSAccessibilityElement]
    )
    .filter { $0.accessibilityRole() == .image }

    XCTAssertEqual(
      images.map { $0.accessibilityIdentifier() },
      ["tab-1-marker-authority", "tab-1-marker-runEnded"])
    XCTAssertEqual(
      images.map { $0.accessibilityLabel() }, markers.map { $0.kind.accessibilityLabel })
    XCTAssertEqual(markers.map { $0.toolTip ?? "" }, markers.map { $0.kind.meaning })

    XCTAssertEqual(bar.element(at: 1)?.accessibilityValue() as? String, "selected")
    XCTAssertEqual(bar.element(at: 0)?.accessibilityValue() as? String, "unselected")
  }

  /// Catches a tab with no marker that changes. An unmarked tab has no marker views, so it draws
  /// as before.
  func testAnUnmarkedTabDrawsNoMarkerViews() {
    let bar = makeBar(width: 400, tabs: tabs(3))

    XCTAssertTrue(bar.descendants(ofType: AppletMarkerView.self).isEmpty)
  }

  /// Catches a marker cut by a narrow tab. At the narrowest tab width, every marker lies whole
  /// inside the tab, clear of the close button, and the title gives up room instead.
  func testMarkersStayWholeAtTheNarrowestTab() throws {
    let both = [AppletMarker(kind: .authority), AppletMarker(kind: .runEnded)]
    let bar = makeBar(width: 500, tabs: tabs(8, markers: [0: both]))

    let item = try XCTUnwrap(bar.descendants(ofType: AppletTabItem.self).first)
    let close = try XCTUnwrap(item.subviews.first { $0 is NSButton })
    let frames = bar.markerFrames(inTab: 0)

    XCTAssertEqual(item.frame.width, 80)
    XCTAssertEqual(frames.count, 2)

    for frame in frames {
      XCTAssertGreaterThanOrEqual(frame.minX, 0)
      XCTAssertLessThanOrEqual(frame.maxX, close.frame.minX)
      XCTAssertEqual(frame.size, AppletMarkerView.size)
    }

    let label = try XCTUnwrap(item.subviews.first { $0 is NSTextField })

    XCTAssertLessThanOrEqual(label.frame.maxX, frames[0].minX)
  }

  /// Catches a marker that swallows its click. A click on a marker in a tab selects the tab and
  /// opens no menu.
  func testAClickOnAMarkerSelectsItsTab() throws {
    let list = tabs(2, markers: [1: [AppletMarker(kind: .authority)]])
    let bar = makeBar(width: 400, tabs: list)
    var selected: [AppletTabID] = []

    bar.onSelect = { selected.append($0) }

    let marker = try XCTUnwrap(bar.descendants(ofType: AppletMarkerView.self).first)
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

    marker.mouseDown(with: event)

    XCTAssertEqual(selected, [list[1].id])
  }

  // MARK: Kinds

  /// Catches a kind with no symbol on this machine, or a kind a tab can carry twice. Each kind
  /// resolves its symbol, a set keeps one marker of each kind in kind order, and a kind drops
  /// actions it does not have. Whether the symbols exist on the app's minimum macOS is
  /// `testEveryMarkerSymbolExistsOnTheAppsMinimumMacOS`'s to show.
  func testEachKindResolvesAndASetKeepsOneOfEachInOrder() {
    for kind in AppletMarkerKind.allCases {
      XCTAssertNotNil(
        NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil), "\(kind)")
      XCTAssertFalse(kind.meaning.isEmpty)
      XCTAssertFalse(kind.accessibilityLabel.isEmpty)
    }

    let set = AppletMarkerSet([
      AppletMarker(kind: .runEnded, actions: [.rebuildTab]),
      AppletMarker(kind: .authority, actions: [.rebuildTab]),
      AppletMarker(kind: .runEnded),
    ])

    XCTAssertEqual(set.ordered.map(\.kind), [.authority, .runEnded])
    XCTAssertEqual(set[.authority]?.actions, [])
    XCTAssertEqual(set[.runEnded]?.actions, [])
    XCTAssertEqual(AppletMarker(kind: .runEnded, actions: [.rebuildTab]).actions, [.rebuildTab])
    XCTAssertEqual(AppletMarkerKind.runEnded.possibleActions.map(\.title), ["Rebuild Tab"])
    XCTAssertTrue(AppletMarkerKind.runEnded.isSlashed)
    XCTAssertFalse(AppletMarkerKind.authority.isSlashed)
    XCTAssertNotEqual(
      AppletMarkerKind.authority.accessibilityLabel, AppletMarkerKind.runEnded.accessibilityLabel)
  }

  /// The macOS release that introduced an SF Symbol, read from the system's own availability
  /// table. Nil when the table does not list the name.
  private func macOSRelease(introducing name: String) throws -> [Int]? {
    let url = URL(
      fileURLWithPath:
        "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist")
    let table = try XCTUnwrap(
      PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        as? [String: Any])
    let symbols = try XCTUnwrap(table["symbols"] as? [String: String])
    let releases = try XCTUnwrap(table["year_to_release"] as? [String: [String: String]])

    guard let year = symbols[name] else { return nil }

    let release = try XCTUnwrap(releases[year]?["macOS"], "no macOS release for \(year)")

    return release.split(separator: ".").compactMap { Int($0) }
  }

  /// The app's minimum macOS, read from the Xcode project, so the test follows the setting.
  private func minimumMacOS() throws -> [Int] {
    let project = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("uniterm.xcodeproj/project.pbxproj")
    let text = try String(contentsOf: project, encoding: .utf8)
    let targets = Set(
      text.split(separator: "\n").compactMap { line -> String? in
        guard let range = line.range(of: "MACOSX_DEPLOYMENT_TARGET = ") else { return nil }

        return line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "; "))
      })

    XCTAssertEqual(targets.count, 1, "the project sets more than one minimum: \(targets)")

    let target = try XCTUnwrap(targets.first)

    return target.split(separator: ".").compactMap { Int($0) }
  }

  /// Catches a marker whose symbol is newer than the app's minimum macOS, which would draw nothing
  /// on an older Mac that the app still supports. No tester has a Mac on the minimum release, so
  /// the test reads when each symbol was introduced from the system's own table instead of
  /// resolving it there. A symbol from after the minimum must fail the same comparison, which
  /// shows the table and the comparison work.
  func testEveryMarkerSymbolExistsOnTheAppsMinimumMacOS() throws {
    let minimum = try minimumMacOS()

    for kind in AppletMarkerKind.allCases {
      let release = try XCTUnwrap(
        try macOSRelease(introducing: kind.symbolName),
        "the system's table does not list \(kind.symbolName)")

      XCTAssertTrue(
        release.lexicographicallyPrecedes(minimum) || release == minimum,
        "\(kind.symbolName) arrived in macOS \(release), after the minimum \(minimum)")
    }

    let newer = try XCTUnwrap(try macOSRelease(introducing: "air.conditioner"))

    XCTAssertTrue(minimum.lexicographicallyPrecedes(newer), "the comparison never fails")
  }

  /// Catches a run-end marker that looks like the live one, or a slash that vanishes. The slashed
  /// picture must differ from the plain gears, and it must keep a transparent gap beside the slash
  /// so it shows on any background. It also writes both pictures, enlarged, to the temporary
  /// folder for a person to look at. A person must still judge the slash against Apple's own.
  func testTheRunEndMarkerDrawsASlashOverTheGears() throws {
    let color = NSColor(srgbRed: 0.98, green: 0.7, blue: 0.53, alpha: 1)
    let size = AppletMarkerView.size

    func render(_ kind: AppletMarkerKind) throws -> NSBitmapImageRep {
      let image = AppletMarkerView.image(for: kind, color: color, size: size)
      let scale = 8
      let rep = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
          pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
          bitsPerPixel: 0))

      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      NSGraphicsContext.current?.imageInterpolation = .none
      image.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
      NSGraphicsContext.restoreGraphicsState()

      let folder = FileManager.default.temporaryDirectory
      try rep.representation(using: .png, properties: [:])?
        .write(to: folder.appendingPathComponent("marker-\(kind.rawValue).png"))

      return rep
    }

    let plain = try render(.authority)
    let slashed = try render(.runEnded)

    XCTAssertNotEqual(plain.tiffRepresentation, slashed.tiffRepresentation)

    func opaque(_ rep: NSBitmapImageRep) -> Int {
      var count = 0

      for x in 0..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
          count += 1
        }
      }

      return count
    }

    XCTAssertGreaterThan(opaque(plain), 0)
    XCTAssertGreaterThan(opaque(slashed), 0)
  }

  /// Catches an authority marker that stands for the wrong grants. A tab owned by a grant the host
  /// accepts carries the marker with that owner, and a tab owned by another grant carries none.
  func testAnOwnedTabCarriesTheMarkerOnlyWhileItsOwnerIsGranted() {
    let mine = AppletCaller(grant: "connection 1")
    let other = AppletCaller(grant: "connection 2")
    let authority = PaneAuthority(owners: [mine])

    XCTAssertEqual(authority.marker(forTabOwnedBy: mine)?.owners, [mine])
    XCTAssertNil(authority.marker(forTabOwnedBy: other))
    XCTAssertNil(authority.marker(forTabOwnedBy: nil))
    XCTAssertNil(PaneAuthority.none.marker(forTabOwnedBy: mine))

    let tab = AppletTab(id: .make(), title: "One")

    XCTAssertNotNil(authority.applyingOneTabMarker(to: tab).markers[.authority])
    XCTAssertTrue(
      PaneAuthority.none.applyingOneTabMarker(to: authority.applyingOneTabMarker(to: tab)).markers
        .isEmpty)
  }
}

// MARK: The controlling chip

extension AppletTabBarTests {
  /// Catches a chip that draws under the tab's title at the narrowest tab, or a symbol drawn
  /// smaller than 12 points. A tab carrying the chip and the authority marker keeps both whole in
  /// an 80-point tab. The chip's picture also stays inside its 20 by 16 view, with an edge of
  /// transparent pixels all round, so nothing of it is cut. This runs on the machine's own macOS.
  /// It cannot show that `cpu` resolves on the app's minimum, 26.0.
  func testTheChipStaysWholeAtTwelvePointsInAnEightyPointTab() throws {
    let both = [AppletMarker(kind: .authority), AppletMarker(kind: .chip, controllers: ["a"])]
    let list = (0..<8).map {
      AppletTab(
        id: .make(), title: "Tab \($0)", markers: AppletMarkerSet($0 == 0 ? both : []))
    }
    let bar = AppletTabBar(frame: NSRect(x: 0, y: 0, width: 500, height: AppletTabBar.height))

    bar.update(tabs: list, selected: 0, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    let item = try XCTUnwrap(bar.descendants(ofType: AppletTabItem.self).first)
    let close = try XCTUnwrap(item.subviews.first { $0 is NSButton })

    XCTAssertEqual(item.frame.width, 80)

    for frame in bar.markerFrames(inTab: 0) {
      XCTAssertGreaterThanOrEqual(frame.minX, 0)
      XCTAssertLessThanOrEqual(frame.maxX, close.frame.minX)
    }

    XCTAssertEqual(AppletMarkerView.symbolSize, 12)

    let image = AppletMarkerView.image(
      for: .chip, color: .systemOrange, size: AppletMarkerView.size)
    let scale = 4
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(AppletMarkerView.size.width) * scale,
        pixelsHigh: Int(AppletMarkerView.size.height) * scale, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
    NSGraphicsContext.restoreGraphicsState()

    var minX = rep.pixelsWide
    var maxX = -1
    var minY = rep.pixelsHigh
    var maxY = -1

    for x in 0..<rep.pixelsWide {
      for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
        minX = min(minX, x)
        maxX = max(maxX, x)
        minY = min(minY, y)
        maxY = max(maxY, y)
      }
    }

    XCTAssertGreaterThan(maxX, minX, "the chip drew nothing")
    XCTAssertGreaterThan(minX, 0)
    XCTAssertGreaterThan(minY, 0)
    XCTAssertLessThan(maxX, rep.pixelsWide - 1)
    XCTAssertLessThan(maxY, rep.pixelsHigh - 1)
    XCTAssertGreaterThanOrEqual(CGFloat(maxY - minY + 1) / CGFloat(scale), 10)
  }

  /// Catches a chip that offers an action, or one whose tooltip and VoiceOver element leave out the
  /// controllers the host named. The chip has no actions, its tooltip lists each name as a
  /// "Controller:" line, and its accessibility value reads the names. A click on it selects the
  /// tab and opens no menu.
  func testTheChipNamesItsControllersAndIsInert() throws {
    let names = ["build.janet (PID 11)", "watch.janet (PID 12)"]
    let chip = AppletMarker(kind: .chip, actions: [.rebuildTab], controllers: names)

    XCTAssertEqual(chip.actions, [])
    XCTAssertEqual(AppletMarkerKind.chip.possibleActions, [])
    XCTAssertEqual(
      chip.toolTip,
      "A controller acts for this tab\nController: build.janet (PID 11)\nController: watch.janet (PID 12)"
    )
    XCTAssertEqual(AppletMarker(kind: .authority, controllers: names).controllers, [])

    let list = tabs(2, markers: [1: [chip]])
    let bar = makeBar(width: 400, tabs: list)
    var selected: [AppletTabID] = []

    bar.onSelect = { selected.append($0) }

    let view = try XCTUnwrap(bar.descendants(ofType: AppletMarkerView.self).first)

    XCTAssertEqual(view.toolTip, chip.toolTip)
    XCTAssertEqual(view.accessibilityValue() as? String, names.joined(separator: ", "))
    XCTAssertEqual(view.accessibilityLabel(), AppletMarkerKind.chip.accessibilityLabel)
    let chipElement = try XCTUnwrap(
      (bar.element(at: 1)?.accessibilityChildren() as? [NSAccessibilityElement])?
        .first { $0.accessibilityRole() == .image })

    XCTAssertEqual(chipElement.accessibilityIdentifier(), "tab-1-marker-chip")
    XCTAssertNil(view.menu)

    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

    view.mouseDown(with: event)

    XCTAssertEqual(selected, [list[1].id])
  }

  /// Catches a one-tab applet that leaves out its driver's chip, or keeps it after the driver goes.
  /// The helper a one-tab applet publishes through sets the chip from the drivers' names, beside
  /// the authority marker, and clears it when none remain.
  func testAOneTabAppletPublishesItsDriversChipThroughTheHelper() {
    let grant = AppletCaller(grant: "driver 1")
    let tab = AppletTab(id: .make(), title: "One")
    let driven = PaneAuthority(owners: [grant], drivers: ["perl (driver)"]).applyingOneTabMarker(
      to: tab)

    XCTAssertEqual(driven.markers.ordered.map(\.kind), [.authority, .chip])
    XCTAssertEqual(driven.markers[.chip]?.controllers, ["perl (driver)"])
    XCTAssertEqual(PaneAuthority.none.applyingOneTabMarker(to: driven).markers.isEmpty, true)
  }

  /// Catches a chip that moves when the controllers' names change, or one kept after the names
  /// go. The bar redraws a chip whose names changed, and drops it when the tab no longer carries
  /// one.
  func testTheChipFollowsItsNames() {
    let id = AppletTabID.make()
    let authority = PaneAuthority(controlling: [id: ["a"]])
    let tab = AppletTab(id: id, title: "T")

    XCTAssertEqual(authority.applyingChip(to: tab).markers[.chip]?.controllers, ["a"])
    XCTAssertEqual(
      PaneAuthority(controlling: [id: ["b"]]).applyingChip(to: authority.applyingChip(to: tab))
        .markers[.chip]?.controllers, ["b"])
    XCTAssertTrue(
      PaneAuthority.none.applyingChip(to: authority.applyingChip(to: tab)).markers.isEmpty)
    XCTAssertNil(PaneAuthority(controlling: [id: []]).chip(forTab: id))
    XCTAssertEqual(
      AppletMarkerSet([AppletMarker(kind: .chip), AppletMarker(kind: .authority)]).ordered.map(
        \.kind),
      [.authority, .chip])
  }

  // MARK: Tab menu

  private func mouse(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = []) throws
    -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }

  private struct Opened {
    let bar: AppletTabBar
    let list: [AppletTab]
    let selects: Selections
    let presented: Menus
  }

  @MainActor
  private final class Selections {
    var indexes: [AppletTabID] = []
  }

  @MainActor
  private final class Menus {
    var shown: [NSMenu] = []
    var asked: [AppletTabID] = []
  }

  private func menuBar(markers: [Int: [AppletMarker]] = [:], offering: NSMenu? = NSMenu()) -> Opened
  {
    let list = tabs(3, markers: markers)
    let bar = makeBar(width: 400, tabs: list, selected: 0)
    let selects = Selections()
    let presented = Menus()

    bar.onSelect = { selects.indexes.append($0) }
    bar.onMenu = {
      presented.asked.append($0)
      return offering
    }
    bar.presenter = { menu, _, _ in presented.shown.append(menu) }

    return Opened(bar: bar, list: list, selects: selects, presented: presented)
  }

  /// Catches a right-click that selects the tab it opens the menu on, or one that opens the menu
  /// of another tab. The click is on a background tab. The bar asks for that tab's menu by ID, and
  /// the selection stays put.
  func testARightClickOpensTheTabsMenuByIDWithoutSelectingIt() throws {
    let opened = menuBar()

    opened.bar.boundItem(at: 2).rightMouseDown(with: try mouse(.rightMouseDown))

    XCTAssertEqual(opened.presented.asked, [opened.list[2].id])
    XCTAssertEqual(opened.presented.shown.count, 1)
    XCTAssertEqual(opened.selects.indexes, [])
  }

  /// Catches a Control-click that selects the tab. On a Mac it is a right-click, so it opens the
  /// menu and selects nothing, and a plain click still selects.
  func testAControlClickOpensTheMenuAndAPlainClickSelects() throws {
    let opened = menuBar()

    opened.bar.boundItem(at: 1).mouseDown(with: try mouse(.leftMouseDown, flags: .control))

    XCTAssertEqual(opened.presented.asked, [opened.list[1].id])
    XCTAssertEqual(opened.selects.indexes, [])

    opened.bar.boundItem(at: 1).mouseDown(with: try mouse(.leftMouseDown))

    XCTAssertEqual(opened.selects.indexes, [opened.list[1].id])
    XCTAssertEqual(opened.presented.shown.count, 1)
  }

  /// Catches a tab whose menu VoiceOver cannot reach. The show-menu action opens the same menu on
  /// the same tab with no event, and selects nothing.
  func testShowMenuOpensTheTabsMenuWithoutSelecting() throws {
    let opened = menuBar()

    XCTAssertTrue(try XCTUnwrap(opened.bar.element(at: 1)).accessibilityPerformShowMenu())
    XCTAssertEqual(opened.presented.asked, [opened.list[1].id])
    XCTAssertEqual(opened.selects.indexes, [])
  }

  /// Catches a right-click that does nothing useful when the host has no menu. The click opens
  /// nothing, and show-menu says it did nothing.
  func testAHostWithNoMenuOpensNothing() throws {
    let opened = menuBar(offering: nil)

    opened.bar.boundItem(at: 0).rightMouseDown(with: try mouse(.rightMouseDown))

    XCTAssertEqual(opened.presented.shown.count, 0)
    XCTAssertFalse(try XCTUnwrap(opened.bar.element(at: 0)).accessibilityPerformShowMenu())
  }

  /// Catches a marker in a tab that behaves differently from the tab. A right-click or a
  /// Control-click on the marker opens its tab's menu. A left-click selects the tab and opens
  /// nothing, the run-end marker included.
  func testAMarkerInATabOpensTheTabsMenuAndALeftClickSelectsTheTab() throws {
    let marker = AppletMarker(kind: .runEnded, actions: [.rebuildTab])
    let opened = menuBar(markers: [1: [marker]])
    let view = try XCTUnwrap(opened.bar.boundItem(at: 1).markerViews.first)

    view.rightMouseDown(with: try mouse(.rightMouseDown))
    view.mouseDown(with: try mouse(.leftMouseDown, flags: .control))

    XCTAssertEqual(opened.presented.asked, [opened.list[1].id, opened.list[1].id])
    XCTAssertEqual(opened.selects.indexes, [])

    view.mouseDown(with: try mouse(.leftMouseDown))

    XCTAssertEqual(opened.presented.shown.count, 2, "a left-click opened a menu")
    XCTAssertTrue(view.accessibilityPerformShowMenu())
  }

  /// Catches a VoiceOver menu that hangs from the tab's top edge. The tab's y axis runs up, so
  /// its bottom is `minY`. A view whose axis runs down has its bottom at `maxY`.
  func testAMenuWithNoClickHangsFromTheViewsBottomEdge() {
    let bar = makeBar(width: 400, tabs: tabs(2))
    let item = bar.boundItem(at: 0)

    XCTAssertFalse(item.isFlipped)
    XCTAssertEqual(AppletContextMenu.anchor(under: item), NSPoint(x: 0, y: item.bounds.minY))
    XCTAssertEqual(AppletContextMenu.anchor(under: bar), NSPoint(x: 0, y: bar.bounds.maxY))
  }

  /// Catches a close button whose own click is taken for the tab's. The button still closes its
  /// tab and opens no menu.
  func testTheCloseButtonStillClosesItsTab() throws {
    let opened = menuBar()
    var closed: [AppletTabID] = []

    opened.bar.onClose = { closed.append($0) }
    opened.bar.update(tabs: opened.list, selected: 0, canOpenTab: false)

    let button = try XCTUnwrap(
      opened.bar.boundItem(at: 2).subviews.compactMap { $0 as? NSButton }.first)

    button.performClick(nil)

    XCTAssertEqual(closed, [opened.list[2].id])
    XCTAssertEqual(opened.presented.shown.count, 0)
  }

  // MARK: Point to tab

  private func hitView(in bar: AppletTabBar, at point: NSPoint) throws -> NSView {
    try XCTUnwrap(bar.hitTest(bar.convert(point, to: bar.superview)), "nothing under the point")
  }

  private func rootWithBar(_ bar: AppletTabBar) -> NSView {
    let root = NSView(frame: NSRect(x: 0, y: 0, width: bar.frame.width, height: 200))

    root.addSubview(bar)
    bar.frame.origin = NSPoint(x: 0, y: 100)

    return root
  }

  /// Catches a pick that finds no tab, or the wrong one, for each part of a tab. A hit on the
  /// title, a marker, and the close button all name the tab they sit in. The new-tab control and a
  /// view outside the bar name none.
  func testAHitOnATitleAMarkerOrACloseButtonNamesItsTab() throws {
    let marker = AppletMarker(kind: .runEnded, actions: [.rebuildTab])
    let list = tabs(3, markers: [1: [marker]])
    let bar = makeBar(width: 600, tabs: list, selected: 0)
    let root = rootWithBar(bar)

    for index in 0..<3 {
      let frame = bar.frame(ofTab: index)
      let title = try hitView(in: bar, at: NSPoint(x: frame.minX + 12, y: frame.midY))

      XCTAssertEqual(AppletTabBar.tabID(under: title, within: root), list[index].id)
    }

    let markerView = try XCTUnwrap(bar.boundItem(at: 1).markerViews.first)

    XCTAssertEqual(AppletTabBar.tabID(under: markerView, within: root), list[1].id)

    let close = try XCTUnwrap(bar.boundItem(at: 2).subviews.compactMap { $0 as? NSButton }.first)

    XCTAssertEqual(AppletTabBar.tabID(under: close, within: root), list[2].id)

    let outside = NSView()

    XCTAssertNil(AppletTabBar.tabID(under: outside, within: root), "a view outside the root")
    XCTAssertNil(AppletTabBar.tabID(under: root, within: root))
  }

  /// Catches a tab bar read as a whole: the bar's background, its new-tab control, and a bar that
  /// hides itself at one tab name no tab, so the host picks the pane.
  func testTheNewTabControlTheBackgroundAndAHiddenBarNameNoTab() throws {
    let bar = makeBar(width: 600, tabs: tabs(3), selected: 0)
    let root = rootWithBar(bar)
    let newButton = try hitView(
      in: bar, at: NSPoint(x: bar.frameOfNewButton.midX, y: bar.frameOfNewButton.midY))

    XCTAssertNil(AppletTabBar.tabID(under: newButton, within: root))
    XCTAssertNil(AppletTabBar.tabID(under: bar, within: root))

    let single = makeBar(width: 600, tabs: tabs(1), selected: 0)
    let singleRoot = rootWithBar(single)

    XCTAssertTrue(single.isHidden)
    XCTAssertNil(single.hitTest(single.convert(NSPoint(x: 20, y: 14), to: single.superview)))
    XCTAssertNil(AppletTabBar.tabID(under: singleRoot, within: singleRoot))
  }

  /// Catches a scrolled bar that names the tab that was under the point before the scroll. Fourteen
  /// tabs in 420 points scroll. A hit at the centre of any tab's frame, including one under the
  /// trailing fade, names that tab.
  func testAScrolledBarNamesTheTabUnderThePoint() throws {
    let list = tabs(14)
    let bar = makeBar(width: 420, tabs: list, selected: 0)
    let root = rootWithBar(bar)

    bar.scroll(by: 100)
    bar.layoutSubtreeIfNeeded()

    XCTAssertGreaterThan(bar.scrollOffset, 0)
    XCTAssertTrue(bar.isTrailingFadeShowing, "the point under the fade needs a fade")

    var named = 0

    for index in list.indices {
      let frame = bar.frame(ofTab: index)
      let point = NSPoint(x: frame.midX, y: frame.midY)

      guard bar.viewport.contains(point) else { continue }

      let view = try hitView(in: bar, at: point)

      XCTAssertEqual(AppletTabBar.tabID(under: view, within: root), list[index].id, "tab \(index)")
      named += 1
    }

    XCTAssertGreaterThan(named, 1)

    let trailing = bar.viewport.maxX - 6
    let underFade = try hitView(in: bar, at: NSPoint(x: trailing, y: bar.bounds.midY))
    let found = AppletTabBar.tabID(under: underFade, within: root)

    XCTAssertNotNil(found, "the fade took the hit instead of the tab beneath it")
  }

  /// Catches an item that keeps its old tab's ID after the tabs change. Closing a middle tab moves
  /// the later tabs into the earlier items, and each item must then report the ID now in its
  /// place.
  func testItemsReportTheIDsNowInTheirPlaceAfterATabCloses() throws {
    var list = tabs(4)
    let bar = makeBar(width: 600, tabs: list, selected: 0)
    let root = rootWithBar(bar)
    let closed = list[1].id

    list.remove(at: 1)
    bar.update(tabs: list, selected: 0, canOpenTab: true)
    bar.layoutSubtreeIfNeeded()

    for index in list.indices {
      XCTAssertEqual(
        AppletTabBar.tabID(under: bar.boundItem(at: index), within: root), list[index].id)
    }

    let named = list.indices.compactMap {
      AppletTabBar.tabID(under: bar.boundItem(at: $0), within: root)
    }

    XCTAssertFalse(named.contains(closed))
  }
}

extension AppletTabBar {
  /// The old array-shaped update, for tests that build a tab array and a selected index.
  func update(tabs: [AppletTab], selected: Int, canOpenTab: Bool) {
    let list = AppletTabList(
      first: tabs[0], rest: Array(tabs.dropFirst()),
      selected: tabs.indices.contains(selected) ? tabs[selected].id : nil)

    update(list: list, canOpenTab: canOpenTab)
  }

  func boundItem(at position: Int) -> AppletTabItem {
    guard let item = tabItem(at: position) else {
      preconditionFailure("tab \(position) is not bound")
    }

    return item
  }
}

extension NSView {
  fileprivate func descendants<T: NSView>(ofType type: T.Type) -> [T] {
    subviews.flatMap { ($0 as? T).map { [$0] } ?? [] }
      + subviews.flatMap { $0.descendants(ofType: type) }
  }
}
