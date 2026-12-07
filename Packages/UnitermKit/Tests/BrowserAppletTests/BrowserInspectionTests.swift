import AppKit
import AppletKit
import BrowserModel
import BrowserTestSupport
import XCTest

@testable import BrowserApplet

/// What the browser publishes for the Pane Inspector. The read is of stored values only.
@MainActor
final class BrowserInspectionTests: XCTestCase {
  private func restore(_ records: [BrowserDescription.Tab], selected: Int = 0) throws
    -> BrowserApplet
  {
    let description = AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: try JSONValue(encoding: BrowserDescription(tabs: records, selected: selected)))

    return try BrowserApplet(
      restoring: description, dataStore: .nonPersistent(), services: .testing())
  }

  private typealias Shown = [String: AppletInspectionField.Value]

  private func fields(_ applet: BrowserApplet, _ tab: AppletTabID) -> Shown {
    var found: [String: AppletInspectionField.Value] = [:]

    for section in applet.inspectionSections(of: tab) {
      for field in section.fields { found[field.id] = field.value }
    }

    return found
  }

  /// Catches a read that builds what it reads. A background tab restored lazily has no web view and
  /// began no load, and it still has both after the panel reads it. Its values show the stored
  /// state. The selected tab shows the page its stored address refused, as a record.
  func testReadingALazyBackgroundTabBuildsNothing() throws {
    let applet = try restore([
      .init(url: "file:///etc/hosts", title: "Refused"),
      .init(url: "https://synthetic.invalid/page", title: "Background"),
    ])
    let host = EventHost()
    applet.host = host
    defer { applet.close() }

    applet.start(origin: .restore)

    let background = applet.tabs[1]
    let selected = applet.tabs[0]

    XCTAssertFalse(background.isMaterialized)
    XCTAssertFalse(background.hasBegunLoading)

    let shown = fields(applet, background.id)

    XCTAssertFalse(background.isMaterialized, "the read built a web view")
    XCTAssertFalse(background.hasBegunLoading, "the read began a load")
    XCTAssertEqual(shown["load-state"], .text("idle"))
    XCTAssertEqual(shown["materialized"], .flag(false))
    XCTAssertEqual(shown["error-page"], AppletInspectionField.Value.none)
    XCTAssertEqual(shown["url"], AppletInspectionField.Value.none)
    XCTAssertEqual(shown["load-origin"], .text("restore"))

    let refused = fields(applet, selected.id)

    XCTAssertEqual(refused["load-state"], .text("loading"))
    XCTAssertEqual(refused["load-origin"], .text("restore"))

    guard case .json(.object(let page))? = refused["error-page"] else {
      return XCTFail("no error page: \(String(describing: refused["error-page"]))")
    }

    XCTAssertEqual(page["kind"], .string("refused-stored-address"))
    XCTAssertEqual(page["address"], .string("file:///etc/hosts"))
  }

  /// Catches a tab that publishes nothing of its page. A loaded tab names its current and committed
  /// addresses, and its warning is a flag. A grant that opened the tab shows by its own name.
  func testALoadedTabShowsItsAddressesAndGrants() async throws {
    let server = try await FixtureServer.start { _ in Pages.page("HELLO") }
    defer { server.stop() }

    let applet = try restore([.init(url: server.url("/start").absoluteString, title: "Start")])
    let harness = BrowserHarness(server: server, applet: applet, starting: false)
    defer { harness.stop() }

    applet.start(origin: .user)
    await harness.load("/loaded", expecting: "HELLO")

    let tab = applet.tab
    let url = server.url("/loaded").absoluteString

    applet.tabOwners[tab.id] = AppletCaller(grant: "owner-grant")
    applet.popupOwners[tab.id] = AppletCaller(grant: "opener-grant")

    let shown = fields(applet, tab.id)

    XCTAssertEqual(shown["url"], .text(url))
    XCTAssertEqual(shown["committed-url"], .text(url))
    XCTAssertEqual(shown["security-warning"], .flag(true), "a page over plain HTTP warns")
    XCTAssertEqual(shown["materialized"], .flag(true))
    XCTAssertEqual(shown["owner"], .text("owner-grant"))
    XCTAssertEqual(shown["popup-owner"], .text("opener-grant"))
    XCTAssertEqual(applet.inspectionSections(of: tab.id), applet.inspectionSections(of: tab.id))
  }

  /// Catches a lookup that traps for an ID the browser does not hold, and the pane level that
  /// invents data. The pane publishes nothing of its own.
  func testAnUnknownTabAnswersNothing() throws {
    let applet = try restore([.init(url: "https://synthetic.invalid/", title: "One")])
    defer { applet.close() }

    XCTAssertEqual(applet.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
    XCTAssertEqual(applet.inspectionSections(), [])
  }
}
