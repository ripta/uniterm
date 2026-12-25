import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import BrowserTestSupport
import PaneModel
import StatusKit
import XCTest

@testable import BrowserApplet
@testable import WindowKit

@MainActor
private final class NoReveal: FileRevealing {
  func reveal(_ url: URL) {}
}

/// A save's outcome that arrives after its window closed, through a real window set and a real
/// browser pane. The browser's own tests prove what a save says. These prove where it shows once
/// the window that started it is gone.
///
/// They cannot prove the alert on screen. The alert's presenter is replaced, and only a person
/// sees the system's alert.
@MainActor
final class LateSaveOutcomeTests: XCTestCase {
  private func makeFixture() -> WindowSetFixture {
    let fixture = WindowSetFixture()

    addTeardownBlock { @MainActor in fixture.cleanUp() }

    return fixture
  }

  private static var services: BrowserServices {
    BrowserServices(
      searchEngine: { .duckDuckGo }, hsts: HSTSStore(), downloadsDirectory: { nil },
      reveal: NoReveal(), capabilities: BrowserCapabilities.shipped,
      privateCapabilities: PrivateCapabilityReport(available: []), savePanel: { _, _, _ in nil })
  }

  /// A browser pane with one restored tab that holds a web address, beside the window's first
  /// pane. Its write waits for `release`, then fails, and it signals `started` once it begins.
  private func heldBrowser(
    in controller: MainWindowController, started: AsyncStream<Void>.Continuation,
    release: AsyncStream<Void>
  ) throws -> BrowserApplet {
    let description = AppletDescription(
      type: "browser", version: 1,
      payload: .object([
        "tabs": .array([.object(["url": .string("https://example.com/"), "title": .string("Ex")])]),
        "selected": .number(0),
      ]))
    let browser = try BrowserApplet(
      restoring: description, dataStore: .nonPersistent(), services: Self.services)
    let first = try XCTUnwrap(controller.paneIDs.first)

    _ = try controller.paneArea.split(first, .row, adding: browser)

    browser.tabSaving.write = { _, _, _ in
      started.yield()

      for await _ in release { break }

      return .failure(CocoaError(.fileWriteNoPermission))
    }

    return browser
  }

  private func choice() -> SavePanelChoice {
    SavePanelChoice(
      url: URL(fileURLWithPath: "/nonexistent/late.uniterm-tabs"),
      contentType: TabSetFormat.tabSet.contentType)
  }

  /// Catches a failed save that says nothing because its window closed during the write. The
  /// window's controller, its status center, and the pane's host all go with the window. The
  /// failure must still show, on the bar of the window that is left.
  func testAFailedSaveWhoseWindowClosedShowsOnTheBarOfTheWindowLeft() async throws {
    let fixture = makeFixture()
    let doomed = try fixture.windows.open()
    let survivor = try fixture.windows.open()
    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)
    let browser = try heldBrowser(in: doomed, started: startedSignal, release: release)
    let save = Task { await browser.writeTabs(to: choice()) }

    for await _ in started { break }

    doomed.window?.close()
    releaseSignal.yield()

    _ = await save.value

    let shown = survivor.statusCenter.history.filter {
      $0.text.contains("\u{201C}late.uniterm-tabs\u{201D} could not be saved")
    }

    XCTAssertEqual(shown.map(\.level), [.error], "the failure never reached the window left")
    XCTAssertEqual(shown.first?.source, .uniterm, "a closed window's pane named a pane here")
  }

  /// Catches a failed save held for a window that may never open, when its window was the last.
  /// With no window left, the failure shows in an alert at once, and nothing waits in the set.
  func testAFailedSaveWhoseWindowWasTheLastShowsInAnAlertAtOnce() async throws {
    let fixture = makeFixture()
    let only = try fixture.windows.open()
    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)
    let browser = try heldBrowser(in: only, started: startedSignal, release: release)
    var alerted: [AppletNotice] = []

    fixture.windows.presentOrphanedOutcome = { alerted.append($0) }

    let save = Task { await browser.writeTabs(to: choice()) }

    for await _ in started { break }

    only.window?.close()
    releaseSignal.yield()

    _ = await save.value

    XCTAssertEqual(alerted.map(\.level), [.error])
    XCTAssertTrue(
      alerted.first?.text.contains("\u{201C}late.uniterm-tabs\u{201D} could not be saved") ?? false,
      alerted.first?.text ?? "no alert")

    let next = try fixture.windows.open()

    XCTAssertTrue(next.statusCenter.history.isEmpty, "the failure also waited for a window")
  }
}
