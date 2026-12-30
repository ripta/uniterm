import AppKit
import AppletKit
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import WindowKit

/// Stands in for an applet that shows a user's file, so a read scope can hide it.
@MainActor
private final class SourcedApplet: FakeApplet, UserFileSourcing {
  var userFileSource: String?
  var realPaths: [String] = []

  func userFileSource(of tab: AppletTabID) -> String? { userFileSource }

  func userFileRealPaths(of tab: AppletTabID) -> [String] { realPaths }
}

/// Stands in for a browser, whose tabs belong to the grants that opened them.
@MainActor
private final class OwningApplet: FakeApplet, CallerOwning {
  func adoptFirstTab(for caller: AppletCaller) {}

  func grantDidEnd(_ caller: AppletCaller) {}

  func tabOwner(of tab: AppletTabID) -> AppletCaller? { tabOwners[tab] }
}

/// Counts what the window asks about controllers.
@MainActor
private final class CountingAuthority: ControllerAuthority {
  var calls = 0

  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> {
    calls += 1
    return []
  }

  func controllers(actingIn window: UInt64) -> Set<UInt64> {
    calls += 1
    return []
  }

  func revokeControllers(_ ids: Set<UInt64>) {}

  func controllerName(_ id: UInt64) -> String? {
    calls += 1
    return nil
  }

  func controllerAdoptionFacts(_ id: UInt64) -> ControllerAdoptionFacts? {
    calls += 1
    return nil
  }

  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? { nil }
}

/// Pins what `list-panes` tells a program, and what it reads from an applet to do so. The records
/// are the wire a script sees, so a field added or dropped here is a change to what an approved
/// controller may read.
@MainActor
final class ListPanesSnapshotTests: XCTestCase {
  private func makeFixture() -> ScriptingFixture {
    let fixture = ScriptingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func list(
    _ fixture: ScriptingFixture, window: UInt64, access: ReadAccess = .none
  ) throws -> [[String: ScriptValue]] {
    let listed = try fixture.scripting.listPanes(
      window: fixture.windowIdentity(window), caller: fixture.caller, access: access)

    guard case .array(let panes) = listed else {
      XCTFail("expected an array, got \(listed)")
      return []
    }

    return panes.compactMap {
      guard case .record(let fields) = $0 else { return nil }

      return fields
    }
  }

  private func tabs(of pane: [String: ScriptValue]) -> [[String: ScriptValue]] {
    guard case .array(let tabs)? = pane["tabs"] else { return [] }

    return tabs.compactMap {
      guard case .record(let fields) = $0 else { return nil }

      return fields
    }
  }

  private let paneKeys: Set<String> = [
    "window-id", "pane-id", "applet", "control", "owner", "title", "focused", "tabs",
    "held-directory",
  ]

  private let tabKeys: Set<String> = [
    "window-id", "pane-id", "tab-id", "title", "owner", "selected",
  ]

  /// Catches a field added to or dropped from a pane or tab record. A pane that is shown has the
  /// directory its applet reports. One that is not shown has none, and its titles are empty.
  func testPaneAndTabRecordsHoldExactlyTheDocumentedKeys() async throws {
    let fixture = makeFixture()

    fixture.make = {
      let applet = SourcedApplet()
      applet.title = "Shown"
      applet.currentDirectory = "/synthetic/here"
      applet.tabCount = 2
      return applet
    }

    let (_, binding) = try fixture.openWindow()
    let hidden = try await fixture.openOwned(beside: binding)

    let hiddenApplet = try XCTUnwrap(fixture.made.last as? SourcedApplet)
    hiddenApplet.userFileSource = "/synthetic/outside/file.txt"

    let panes = try list(fixture, window: binding.window)

    XCTAssertEqual(panes.count, 2)

    let shown = try XCTUnwrap(panes.first { fixture.pane(of: $0["pane-id"]) != hidden })
    let unseen = try XCTUnwrap(panes.first { fixture.pane(of: $0["pane-id"]) == hidden })

    XCTAssertEqual(Set(shown.keys), paneKeys)
    XCTAssertEqual(Set(unseen.keys), paneKeys.subtracting(["held-directory"]))
    XCTAssertEqual(unseen["title"], .string(""))

    for tab in tabs(of: shown) + tabs(of: unseen) {
      XCTAssertEqual(Set(tab.keys), tabKeys)
    }

    XCTAssertEqual(tabs(of: shown).count, 2)
    XCTAssertEqual(tabs(of: unseen).map { $0["title"] }, [.string(""), .string("")])
  }

  /// Catches a listing judged by the pane's path alone, which names a pane whose file the applet
  /// read through a link from outside the caller's scope.
  func testAPaneThatReadAFileOutsideTheScopeIsListedWithoutItsText() async throws {
    let fixture = makeFixture()

    fixture.make = {
      let applet = SourcedApplet()
      applet.title = "Shown"
      applet.userFileSource = "/synthetic/inside/file.txt"

      return applet
    }

    let (_, binding) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.last as? SourcedApplet)
    let access = ReadAccess(scope: try ReadScope(directories: ["/synthetic/inside"]))

    let before = try XCTUnwrap(list(fixture, window: binding.window, access: access).first)

    applet.realPaths = ["/synthetic/inside/file.txt", "/synthetic/outside/file.txt"]

    let after = try XCTUnwrap(list(fixture, window: binding.window, access: access).first)

    XCTAssertEqual(before["title"], .string("Shown"))
    XCTAssertEqual(after["title"], .string(""))
  }

  /// Catches untrusted text that reaches a script as typed. A pane title, a tab title, and a
  /// directory each lose bidirectional overrides and control characters, and stop at 256 bytes.
  func testUntrustedTextIsCleanedAndBounded() async throws {
    let fixture = makeFixture()
    let long = String(repeating: "x", count: 300)
    let dirty = "a\u{202E}b\nc" + long
    let expected = "ab c" + String(repeating: "x", count: 249) + "\u{2026}"

    fixture.make = {
      let applet = FakeApplet()
      applet.title = dirty
      // A folder with a control character is never inside a read scope, so this one has none.
      applet.currentDirectory = "/synthetic/a\u{202E}bc" + long
      applet.tabTitles = [dirty]
      return applet
    }

    // A pane's folder and titles are told only inside the read scope.
    let access = ReadAccess(scope: try ReadScope(directories: ["/synthetic"]))
    let (_, binding) = try fixture.openWindow()
    let pane = try XCTUnwrap(list(fixture, window: binding.window, access: access).first)

    XCTAssertEqual(pane["title"], .string(expected))
    XCTAssertEqual(
      pane["held-directory"],
      .string("/synthetic/abc" + String(repeating: "x", count: 239) + "\u{2026}"))
    XCTAssertEqual(tabs(of: pane).first?["title"], .string(expected))
  }

  /// Catches a listing that reads an applet more than it reports. A pane the caller may not address
  /// is not read at all. A pane outside the read scope is listed without a directory read. No pane
  /// reads a description, a status segment, unsaved work, closed tabs, or a controller.
  func testListingReadsNothingItDoesNotReport() async throws {
    let fixture = makeFixture()
    let authority = CountingAuthority()

    fixture.windows.controllerAuthority = authority
    fixture.make = { SourcedApplet() }

    let (controller, binding) = try fixture.openWindow()
    let owned = try await fixture.openOwned(beside: binding)

    _ = try XCTUnwrap(controller.openPane(.dataViewer, axis: .row))

    let applets = fixture.made.compactMap { $0 as? SourcedApplet }

    XCTAssertEqual(applets.count, 3)

    for applet in applets { applet.currentDirectory = "/synthetic/here" }

    func reset() {
      for applet in applets {
        applet.directoryReads = 0
        applet.describeCalls = 0
        applet.segmentsReads = 0
        applet.unsavedWorkReads = 0
        applet.closedTabStampsReads = 0
      }

      authority.calls = 0
    }

    reset()

    let panes = try list(fixture, window: binding.window)

    XCTAssertEqual(panes.count, 2, "the user's pane is not the caller's to list")

    let listed = Set(panes.compactMap { fixture.pane(of: $0["pane-id"]) })

    for pane in controller.paneIDs {
      let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? SourcedApplet)
      let isListed = listed.contains(pane)

      XCTAssertEqual(applet.directoryReads, isListed ? 1 : 0, "pane \(pane)")
      XCTAssertEqual(applet.describeCalls, 0)
      XCTAssertEqual(applet.segmentsReads, 0)
      XCTAssertEqual(applet.unsavedWorkReads, 0)
      XCTAssertEqual(applet.closedTabStampsReads, 0)
    }

    XCTAssertEqual(authority.calls, 0)

    let hidden = try XCTUnwrap(controller.paneArea.applet(for: owned) as? SourcedApplet)
    hidden.userFileSource = "/synthetic/outside/file.txt"

    reset()
    _ = try list(fixture, window: binding.window)

    XCTAssertEqual(hidden.directoryReads, 0, "a pane outside the scope had its directory read")
    XCTAssertEqual(hidden.describeCalls, 0)
    XCTAssertEqual(authority.calls, 0)
  }

  /// Catches a listing that reads what an applet publishes for the inspector. The sections are the
  /// panel's alone, so listing a pane asks for none of them, at pane level or for a tab.
  func testListingReadsNoInspectionSection() async throws {
    let fixture = makeFixture()
    let (controller, binding) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    applet.tabCount = 2
    applet.paneSectionCalls = 0
    applet.tabSectionCalls = []

    let panes = try list(fixture, window: binding.window)

    XCTAssertFalse(panes.isEmpty)
    XCTAssertEqual(applet.paneSectionCalls, 0)
    XCTAssertEqual(applet.tabSectionCalls, [])
    XCTAssertEqual(controller.paneIDs.count, 1)
  }

  /// Catches a marker that reaches a script. Markers are the panel's alone, so a pane that carries
  /// each kind lists exactly as one that carries none, and no record names a kind, a grant, or a
  /// chip's controller.
  func testListingIsTheSameWhateverMarkersThePaneCarries() async throws {
    let fixture = makeFixture()
    let (_, binding) = try fixture.openWindow()
    let applet = try XCTUnwrap(fixture.made.first)

    let plain = try list(fixture, window: binding.window)

    applet.extraMarkers = [
      AppletMarker(kind: .runEnded, actions: [.rebuildTab]),
      AppletMarker(kind: .chip, controllers: ["distinctive-chip-name"]),
      AppletMarker(kind: .authority, owners: [AppletCaller(grant: "distinctive-grant")]),
    ]

    let marked = try list(fixture, window: binding.window)

    XCTAssertEqual(marked, plain)

    for pane in marked {
      for tab in tabs(of: pane) { XCTAssertEqual(Set(tab.keys), tabKeys) }
    }

    let text = "\(marked)"

    for word in ["distinctive-chip-name", "distinctive-grant", "runEnded", "rebuildTab"] {
      XCTAssertFalse(text.contains(word), "the listing named \(word)")
    }
  }

  /// Catches a listing that issues an identity for a pane or tab it does not report. The draws are
  /// counted, and each identity takes two. A pane the caller may not address gets no identity, so
  /// the draws in the whole fixture equal two per distinct window, pane, and tab identity in the
  /// reply, and every tab one resolves. What the reply names is the whole of what was issued.
  func testListingIssuesIdentitiesOnlyForWhatItReports() async throws {
    var draws = 0
    let fixture = makeFixture()

    fixture.windows.placeIdentities = PlaceIdentities(draw: {
      draws += 1
      return UInt64(draws)
    })
    fixture.make = {
      let applet = FakeApplet()
      applet.tabCount = 2
      return applet
    }

    let (controller, binding) = try fixture.openWindow()
    let owned = try await fixture.openOwned(beside: binding)
    let userPane = try XCTUnwrap(controller.openPane(.dataViewer, axis: .row))

    let window = fixture.windowIdentity(binding.window)
    let panes = try list(fixture, window: binding.window)

    XCTAssertEqual(panes.count, 2)
    XCTAssertFalse(panes.contains { fixture.pane(of: $0["pane-id"]) == userPane })
    XCTAssertTrue(panes.contains { fixture.pane(of: $0["pane-id"]) == owned })

    var named: Set<String> = [window]

    for pane in panes {
      guard case .string(let id)? = pane["pane-id"] else { return XCTFail("no pane-id") }

      named.insert(id)

      for tab in tabs(of: pane) {
        guard case .string(let id)? = tab["tab-id"] else { return XCTFail("no tab-id") }

        XCTAssertNotNil(fixture.tab(of: tab["tab-id"]))
        named.insert(id)
      }
    }

    XCTAssertGreaterThan(named.count, panes.count, "the tabs were listed")
    XCTAssertEqual(draws, 2 * named.count, "an identity was issued for an unreported place")

    let again = draws

    _ = try list(fixture, window: binding.window)

    XCTAssertEqual(draws, again, "a second listing issued nothing new")
  }

  /// Catches an owner word that is wrong for a pane or a tab. A pane the caller opened is `me`, and
  /// a tab another grant opened is `other`. A tab with no owner takes its pane's.
  func testOwnerWordsForPanesAndTabs() async throws {
    let fixture = makeFixture()
    let (_, binding) = try fixture.openWindow()

    fixture.make = { OwningApplet() }

    let owned = try await fixture.openOwned(beside: binding)
    let applet = try XCTUnwrap(fixture.made.last as? OwningApplet)

    applet.tabCount = 3
    applet.tabOwners = [
      applet.tabID(0): AppletCaller(grant: "connection \(fixture.caller.connection)"),
      applet.tabID(1): AppletCaller(grant: "connection 9"),
    ]

    let panes = try list(fixture, window: binding.window)
    let pane = try XCTUnwrap(panes.first { fixture.pane(of: $0["pane-id"]) == owned })

    XCTAssertEqual(pane["owner"], .string("me"))
    XCTAssertEqual(
      tabs(of: pane).map { $0["owner"] }, [.string("me"), .string("other"), .string("me")])

    let user = try XCTUnwrap(panes.first { fixture.pane(of: $0["pane-id"]) != owned })

    XCTAssertEqual(user["owner"], .string("user"))
    XCTAssertEqual(tabs(of: user).map { $0["owner"] }, [.string("user")])
  }
}
