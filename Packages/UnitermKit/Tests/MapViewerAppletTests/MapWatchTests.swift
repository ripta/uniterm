import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import FileWatching
import FileWatchingTestSupport
import Foundation
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// What a map does about a watch that cannot be set up, one that is given up, and one that tells of
/// nothing. A written looking answers for the watch, while the file is read and written on disk.
@MainActor
final class MapWatchTests: XCTestCase {
  private var scratch: GeoScratch!
  private let looking = ScriptedFileLooking()

  override func setUpWithError() throws {
    scratch = try GeoScratch(self)
  }

  private func write(_ label: String) throws -> URL {
    try scratch.write("a.geojson", GeoFixtures.collection([GeoFixtures.point(label, 5, 5)]))
  }

  private func shown(_ file: URL) async -> MapViewerApplet {
    var lookups = SourceLookups.testing()
    lookups.watching = looking

    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(),
      sources: SourceResolver(lookups: lookups))

    addTeardownBlock { @MainActor in applet.close() }
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    return applet
  }

  private func addPin(to applet: MapViewerApplet) async {
    applet.addPin(at: GeoCoordinate(latitude: 7, longitude: 7))
    await applet.editing?.value
  }

  private func segments(_ applet: MapViewerApplet) -> [String] {
    applet.selected.segments.compactMap(\.text)
  }

  private func giveUpWatch(of file: URL, in applet: MapViewerApplet) async {
    looking.send(.lost(.givenUp("It kept stopping.")), from: file.path)
    await applet.selected.watcher?.settle()
  }

  /// Catches a map held back by a watch that cannot be set up, and one that does not say that such
  /// a file is not followed.
  func testAMapShowsWhenItsWatchCannotBeSetUp() async throws {
    let file = try write("A")
    looking.answerWatch(of: file.path, with: .refused(EACCES))

    let applet = await shown(file)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A"])
    XCTAssertTrue(segments(applet).contains("Not following changes"), "\(segments(applet))")
    XCTAssertTrue(applet.canReload)
  }

  /// Catches a watch given up without a word, a Reload that drops an unsaved pin, and one that does
  /// not watch again or notice what changed while nothing watched.
  func testAGivenUpWatchSaysSoAndReloadKeepsTheEditsAndFollowsAgain() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await addPin(to: applet)
    await giveUpWatch(of: file, in: applet)

    XCTAssertTrue(segments(applet).contains("Not following changes"), "\(segments(applet))")
    XCTAssertEqual(applet.content.explanationLines.contains("It kept stopping."), true)
    XCTAssertTrue(applet.canReload)

    _ = try write("B")
    applet.reload()
    await applet.selected.armedCheck?.value
    await applet.selected.checkingDisk?.value

    XCTAssertEqual(applet.filePinsShown.count, 2)
    XCTAssertTrue(segments(applet).contains("Changed on disk"), "\(segments(applet))")
    XCTAssertFalse(segments(applet).contains("Not following changes"))
    XCTAssertEqual(looking.watched(file.path), 2)
    XCTAssertEqual(looking.calls.last { $0.kind == .watch }?.ask.skipsRestartWait, true)
  }

  /// Gives the pane the keyboard, in a window that counts as the key one.
  private func giveKeyboard(to applet: MapViewerApplet) async {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    addTeardownBlock { @MainActor in window.close() }

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    applet.container.windowIsKey = { _ in true }
    applet.view.addSubview(field)
    window.contentView?.addSubview(applet.view)
    window.makeFirstResponder(field)
    await applet.container.pendingKeyboardCheck?.value
  }

  private func settleWatches(_ applet: MapViewerApplet) async {
    for tab in applet.tabs { await tab.watcher?.settle() }
  }

  private func end(_ file: URL, in applet: MapViewerApplet) async {
    looking.send(.lost(.ended), from: file.path)
    await settleWatches(applet)
  }

  /// Catches a hidden map that recovers by itself and holds its drive's helper, and a selection
  /// that does not bring its watch back.
  func testOnlyTheShownTabRecoversByItself() async throws {
    let first = try write("A")
    let second = try scratch.write(
      "b.geojson", GeoFixtures.collection([GeoFixtures.point("B", 1, 1)]))
    let applet = await shown(first)

    applet.addTab(opening: second, startDirectory: scratch.url.path, for: nil)

    let added = try XCTUnwrap(applet.tabs.last)

    await added.untilSettled()
    applet.select(applet.tabs[0])
    await settleWatches(applet)
    await giveKeyboard(to: applet)
    await end(second, in: applet)

    XCTAssertEqual(looking.watched(second.path), 1)

    await end(first, in: applet)

    XCTAssertEqual(looking.watched(first.path), 2)

    applet.select(added)
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(second.path), 2)
  }

  /// Catches a window that only comes back on screen and brings back a watch, with no user there
  /// and no pace.
  func testAWindowThatComesBackBringsBackNoEndedWatch() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await end(file, in: applet)
    applet.selected.leaveScreen()
    applet.selected.returnToScreen()
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(file.path), 1)
  }

  /// Catches a map with no edits whose watch was ended twice in a minute, and that offers the user
  /// nothing that brings it back.
  func testTheReloadCommandBringsBackAnEndedWatch() async throws {
    let file = try write("A")
    let applet = await shown(file)
    let reload = try XCTUnwrap(MapViewerApplet.commandSet.commands.first { $0.name == "reload" })

    await giveKeyboard(to: applet)

    XCTAssertFalse(reload.isAvailable(applet))

    await end(file, in: applet)
    await end(file, in: applet)

    XCTAssertEqual(looking.watched(file.path), 2)
    XCTAssertTrue(reload.isAvailable(applet))

    reload.run(applet)
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(file.path), 3)
    XCTAssertFalse(reload.isAvailable(applet))
  }

  /// Catches a check that could not be done and then forgets the change the watch told of, and one
  /// that leaves the user nothing to ask with.
  func testACheckOwedToAReportRunsAtTheNextOneOrAtReload() async throws {
    let file = try write("A")
    let applet = await shown(file)
    let reload = try XCTUnwrap(MapViewerApplet.commandSet.commands.first { $0.name == "reload" })

    XCTAssertFalse(reload.isAvailable(applet))

    for trigger in ["report", "reload"] {
      let label = trigger == "report" ? "B" : "C"

      applet.selected.readOnDisk = { _, _ in .unchecked(reason: "It did not answer.") }
      _ = try write(label)
      applet.selected.fileChangedOnDisk()
      await applet.selected.checkingDisk?.value

      XCTAssertTrue(applet.selected.owesCheck, trigger)
      XCTAssertNotEqual(applet.filePinsShown.map(\.label), [label], trigger)
      XCTAssertTrue(reload.isAvailable(applet), trigger)

      applet.selected.readOnDisk = { _, read in await read() }

      if trigger == "report" {
        applet.selected.fileChangedOnDisk()
      } else {
        reload.run(applet)
      }

      await applet.selected.checkingDisk?.value
      await applet.selected.untilSettled()

      XCTAssertEqual(applet.filePinsShown.map(\.label), [label], trigger)
      XCTAssertFalse(applet.selected.owesCheck, trigger)
      XCTAssertFalse(reload.isAvailable(applet), trigger)
    }
  }

  /// Catches a Revert that reads an ended watch's file and leaves it unwatched.
  func testRevertBringsBackAnEndedWatch() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await addPin(to: applet)
    await end(file, in: applet)

    applet.revert()
    await applet.opening?.value
    await settleWatches(applet)

    XCTAssertEqual(looking.watched(file.path), 2)
  }

  /// Catches a Save that asks for the file and leaves an ended watch of it as it was.
  func testSaveBringsBackAnEndedWatch() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await addPin(to: applet)
    await end(file, in: applet)

    let saved = await applet.save()
    await settleWatches(applet)

    XCTAssertTrue(saved)
    XCTAssertEqual(looking.watched(file.path), 2)
  }

  /// Catches a map with edits that goes on saying its file changed after Reload finds the file it
  /// was read from.
  func testReloadTakesBackChangedOnDiskWhenTheFileIsBack() async throws {
    let file = try write("A")
    let base = try Data(contentsOf: file)
    let applet = await shown(file)

    await addPin(to: applet)
    _ = try write("B")
    looking.send(.changed, from: file.path)
    await applet.selected.watcher?.settle()
    await applet.selected.checkingDisk?.value

    XCTAssertTrue(segments(applet).contains("Changed on disk"), "\(segments(applet))")

    await giveUpWatch(of: file, in: applet)
    try base.write(to: file)
    applet.reload()
    await applet.selected.armedCheck?.value
    await applet.selected.checkingDisk?.value

    XCTAssertFalse(segments(applet).contains("Changed on disk"), "\(segments(applet))")
    XCTAssertEqual(applet.filePinsShown.count, 2)
  }

  /// Catches the explanation and Reload drawn straight on the map, because the box behind them takes
  /// no size from them.
  func testTheExplanationAndReloadSitInsideTheirBox() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await giveUpWatch(of: file, in: applet)
    applet.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    applet.view.layoutSubtreeIfNeeded()

    func find(_ identifier: String, in view: NSView) -> NSView? {
      if view.accessibilityIdentifier() == identifier { return view }

      return view.subviews.lazy.compactMap { find(identifier, in: $0) }.first
    }

    for identifier in ["map-viewer-explanation", "map-viewer-reload"] {
      let inside = try XCTUnwrap(find(identifier, in: applet.view), identifier)
      let box = try XCTUnwrap(
        sequence(first: inside, next: \.superview).compactMap { $0 as? NSBox }.first, identifier)

      XCTAssertTrue(
        box.bounds.insetBy(dx: 4, dy: 4).contains(inside.convert(inside.bounds, to: box)),
        "\(identifier): \(inside.convert(inside.bounds, to: box)) in \(box.bounds)")
    }
  }

  /// Catches a save that trusts a watch to have told of every change, and writes over one that it
  /// did not notice.
  func testSaveAsksAboutAChangeThatNoWatchTold() async throws {
    let file = try write("A")
    let applet = await shown(file)

    await addPin(to: applet)
    _ = try write("B")

    var asked = 0
    applet.resolveConflict = { _, _ in
      asked += 1

      return .cancel
    }

    let saved = await applet.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(asked, 1)
  }

  /// Catches a tab nobody sees whose watch is asked ahead of the shown one's, and one that stays
  /// behind once it is selected.
  func testATabThatLoadsUnseenAsksBehindUntilItIsSelected() async throws {
    let first = try write("A")
    let second = try scratch.write(
      "b.geojson", GeoFixtures.collection([GeoFixtures.point("B", 1, 1)]))
    let pane = await shown(first)

    looking.hold(second.path)
    pane.addTab(opening: second, startDirectory: scratch.url.path, for: nil)

    let added = try XCTUnwrap(pane.tabs.last)

    pane.select(pane.tabs[0])

    func background() -> [Bool] {
      looking.calls.filter { $0.path == second.path && $0.kind == .watch }.map(\.ask.isBackground)
    }

    let asked = await eventually { background() == [true] }

    XCTAssertTrue(asked, "\(background())")

    pane.select(added)

    let askedAgain = await eventually { background() == [true, false] }

    XCTAssertTrue(askedAgain, "\(background())")

    looking.release(second.path)
    await added.untilSettled()

    XCTAssertEqual(added.filePinsShown.map(\.label), ["B"])
  }

  private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)

    while ContinuousClock.now < deadline, !condition() { await Task.yield() }

    return condition()
  }
}
