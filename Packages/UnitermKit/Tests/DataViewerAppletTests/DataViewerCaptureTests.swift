import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import DataViewerApplet

/// The data viewer's screenshot. The table is plain AppKit, so the capture draws the view tree.
/// These read pixels, so a capture that holds a blank table fails.
@MainActor
final class DataViewerCaptureTests: XCTestCase {
  private func opened(_ csv: String, scratch: Scratch, name: String = "sales.csv") async throws
    -> DataViewerApplet
  {
    let applet = DataViewerApplet(
      startDirectory: scratch.url.path, budget: makeBudget(),
      directories: DirectoryResolver.testing(), sources: .testing())
    let file = try scratch.write(name, csv)

    applet.view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
    try applet.replaceSource(with: file, startDirectory: scratch.url.path)

    let done = await eventually { applet.session.phase == .loaded }
    XCTAssertTrue(done)

    applet.view.layoutSubtreeIfNeeded()

    return applet
  }

  private func darkPixels(_ pixels: CapturePixels) -> Int {
    var count = 0

    for y in stride(from: 0, to: pixels.height, by: 2) {
      for x in stride(from: 0, to: pixels.width, by: 2) {
        let value = pixels.pixel(x, y)

        if value[0] < 110, value[1] < 110, value[2] < 110 { count += 1 }
      }
    }

    return count
  }

  /// Catches a tab capture that holds the filter row, or one that is blank. The tab's content is
  /// the table alone, so it is shorter than the pane, which adds the file row and the filter. Both
  /// hold the cells' dark text.
  func testATabIsTheTableAndAPaneAddsTheFilterRow() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened(
      "region,amount\neast,3\nwest,5\nnorth,2\nsouth,8\n", scratch: scratch)

    let tab = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let pane = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(pane.image.width, 840)
    XCTAssertEqual(pane.image.height, 600)
    XCTAssertEqual(tab.image.width, 840)
    XCTAssertLessThan(tab.image.height, pane.image.height, "the filter row is chrome")
    XCTAssertGreaterThan(darkPixels(CapturePixels(tab.image)), 30, "the table has text")
    XCTAssertGreaterThan(
      darkPixels(CapturePixels(pane.image)), darkPixels(CapturePixels(tab.image)))
  }

  /// Catches a capture that keeps the first file's frame. After another file replaces the table,
  /// the next capture differs from the first, and a hidden or minimized pane is refused and never
  /// handed the old image.
  func testACaptureAfterTheContentChangesIsCurrent() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened("amount\n1\n2\n3\n4\n5\n6\n", scratch: scratch, name: "a.csv")

    let before = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()
    let second = try scratch.write("b.csv", "amount\n9\n")

    try applet.replaceSource(with: second, startDirectory: scratch.url.path)

    let switched = await eventually { applet.session.phase == .loaded && applet.title == "b.csv" }
    XCTAssertTrue(switched)

    applet.view.layoutSubtreeIfNeeded()

    let after = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .tab, scale: 2))).get()

    XCTAssertGreaterThan(
      CapturePixels(before.image).differences(from: CapturePixels(after.image)), 100)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, state: .hidden, scale: 2))?.errorValue?
        .reason, .paneHidden)
    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, state: .minimized, scale: 2))?.errorValue?
        .reason, .windowMinimized)
  }

  /// Catches an empty pane that returns nothing. Its message captures through the same route.
  func testAnEmptyPaneCapturesItsMessage() throws {
    let applet = DataViewerApplet(
      startDirectory: nil, budget: makeBudget(), directories: DirectoryResolver.testing(),
      sources: .testing())
    applet.view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
    applet.view.layoutSubtreeIfNeeded()

    for target in [CaptureTarget.tab, .pane] {
      XCTAssertNotNil(try captureNow(applet, CaptureRequest(target: target, scale: 2))?.get())
    }
  }

  /// Catches a capture that shows a title the program's read scope withholds, and one that refuses
  /// the whole pane for it. Tabs in two folders and a caller that reads one: the pane capture
  /// succeeds, the other folder's title is drawn blank and the readable one is not, and a tab
  /// capture that names the other folder's tab is refused.
  func testACaptureBlanksTheTitleOfATabOutsideTheCallersScope() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened("region,amount\neast,3\n", scratch: scratch, name: "in.csv")
    let elsewhere = try Scratch(self)
    let other = elsewhere.url
    let outside = try elsewhere.write("out.csv", "region,amount\nwest,5\n")

    let outsideID = applet.addTab(opening: outside, startDirectory: other.path, for: nil)
    let insideID = applet.publishedTabs.first.id

    let done = await eventually { applet.tabs.allSatisfy { $0.session.phase == .loaded } }
    XCTAssertTrue(done)

    applet.select(applet.tabs[0])
    applet.view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
    applet.view.layoutSubtreeIfNeeded()

    let grant = AppletCaller(grant: "connection 1")
    let held = try ReadScope(directories: [scratch.url.path])

    func caller(_ scope: ReadScope) -> CaptureCaller {
      CaptureCaller(
        identity: grant,
        access: ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories()))
    }

    let narrow = CaptureRequest(target: .pane, caller: caller(held), scale: 2)
    let wide = CaptureRequest(
      target: .pane, caller: caller(try ReadScope(directories: [scratch.url.path, other.path])),
      scale: 2)

    XCTAssertEqual(applet.titlesToBlank(for: narrow), [outsideID])
    XCTAssertFalse(applet.titlesToBlank(for: narrow).contains(insideID))
    XCTAssertTrue(applet.titlesToBlank(for: wide).isEmpty)

    let blanked = try XCTUnwrap(captureNow(applet, narrow)).get()
    let whole = try XCTUnwrap(captureNow(applet, wide)).get()
    let users = try XCTUnwrap(captureNow(applet, CaptureRequest(target: .pane, scale: 2))).get()

    XCTAssertEqual(
      CapturePixels(whole.image).differences(from: CapturePixels(users.image)), 0,
      "a scope that holds every file changed the image")
    XCTAssertGreaterThan(
      CapturePixels(blanked.image).differences(from: CapturePixels(users.image)), 0,
      "the withheld title was drawn")

    applet.select(applet.tabs[1])

    let tabRequest = CaptureRequest(target: .tab, caller: caller(held), tab: outsideID, scale: 2)

    XCTAssertEqual(captureNow(applet, tabRequest)?.errorValue?.reason, .outsideReadScope)
  }

  /// Catches a program that captures the user's table with no scope that holds its file. The
  /// viewer's replies withhold the file from such a caller, so its cells are withheld with a named
  /// reason. A scope that holds the file gets the image, and the user's own command is never
  /// refused.
  func testAProgramWithoutReadAccessToTheFileIsRefusedByName() async throws {
    let scratch = try Scratch(self)
    let applet = try await opened("region,amount\neast,3\n", scratch: scratch)
    let grant = AppletCaller(grant: "connection 1")
    let held = try ReadScope(directories: [scratch.url.path])
    let elsewhere = try ReadScope(directories: [NSTemporaryDirectory() + "uniterm-elsewhere"])

    for (scope, readable) in [(held, true), (elsewhere, false), (nil as ReadScope?, false)] {
      let access = ReadAccess(
        scope: scope, resolvedDirectories: scope?.resolvedDirectories() ?? [:])
      let caller = CaptureCaller(identity: grant, access: access)

      for target in [CaptureTarget.tab, .pane] {
        let result = captureNow(applet, CaptureRequest(target: target, caller: caller, scale: 2))

        XCTAssertEqual(result?.errorValue?.reason, readable ? nil : .outsideReadScope)
      }
    }

    XCTAssertNil(captureNow(applet, CaptureRequest(target: .tab, scale: 2))?.errorValue)
  }
}
