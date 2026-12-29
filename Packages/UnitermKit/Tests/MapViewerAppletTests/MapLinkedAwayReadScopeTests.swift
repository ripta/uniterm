import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// A map tab follows its path, so a program that may write in its read scope can have the tab read a
/// file outside it, by leaving a link at the path. This drives the real reload, capture, and pin
/// listing.
@MainActor
final class MapLinkedAwayReadScopeTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []
  private var hosts: [RecordingHost] = []

  private func collection(_ name: String) -> String {
    GeoFixtures.collection([GeoFixtures.point(name, -122.03, 37.33)])
  }

  /// The error code of the program's `pins` command, or nil when it answers with a listing.
  private func pinsRefusal(of applet: MapViewerApplet, access: ReadAccess)
    -> AppletCommandError.Code?
  {
    var result: Result<JSONValue, AppletCommandError>?
    let dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "pins", arguments: .object([:])),
      to: applet, authority: { nil }, reads: CommandReads(access: { access }),
      caller: { CommandCaller(identity: AppletCaller(grant: "connection 1")) },
      tab: applet.publishedTabs.selected, reply: { result = $0 })

    while !turns.isEmpty {
      let bodies = turns
      turns = []

      for body in bodies { body() }
    }

    XCTAssertNotNil(result, "the call never answered")

    if case .failure(let error)? = result { return error.code }

    return nil
  }

  private func shows(_ name: String, in applet: MapViewerApplet) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(20)

    while ContinuousClock.now < deadline {
      if applet.filePinsShown.map(\.label) == [name] { return true }

      try? await Task.sleep(for: .milliseconds(10))
    }

    return false
  }

  /// Catches a program told of a file outside its scope that the tab read through a link at its
  /// path, and one told again while the tab may still hold what it read there.
  func testATabThatReadThroughALinkOutOfTheScopeTellsAProgramNothing() async throws {
    let scratch = try GeoScratch(self)
    let scopeFolder = scratch.url.appendingPathComponent("scope", isDirectory: true)

    for folder in ["scope", "outside"] {
      try FileManager.default.createDirectory(
        at: scratch.url.appendingPathComponent(folder), withIntermediateDirectories: false)
    }

    let file = try scratch.write("scope/places.geojson", collection("inside"))

    try scratch.write("outside/secret.geojson", collection("hidden"))

    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    hosts.append(host)
    applet.host = host
    addTeardownBlock { @MainActor in applet.close() }

    applet.replaceSource(with: file, startDirectory: scopeFolder.path)
    await applet.opening?.value

    let scope = try ReadScope(directories: [scopeFolder.path])
    let access = ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
    let program = CaptureCaller(identity: AppletCaller(grant: "connection 1"), access: access)
    let tab = applet.publishedTabs.selected

    XCTAssertNil(pinsRefusal(of: applet, access: access))
    XCTAssertTrue(applet.mayShow(access, tab: tab))

    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(
      atPath: file.path, withDestinationPath: "../outside/secret.geojson")
    applet.fileChangedOnDisk()

    let read = await shows("hidden", in: applet)
    XCTAssertTrue(read)

    XCTAssertEqual(
      captureNow(applet, CaptureRequest(target: .tab, caller: program, scale: 1))?.errorValue?
        .reason,
      .outsideReadScope)
    XCTAssertEqual(pinsRefusal(of: applet, access: access), ControlDispatcher.unreadable.code)
    XCTAssertFalse(applet.mayShow(access, tab: tab))
  }
}
