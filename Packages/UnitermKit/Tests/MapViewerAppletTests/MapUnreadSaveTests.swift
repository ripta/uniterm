import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import GeoData
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Save over a file that is there and that the map has never read. The file refuses a read through
/// its access list, which leaves a replacement of it able to succeed.
@MainActor
final class MapUnreadSaveTests: XCTestCase {
  /// A pane whose first tab failed to read its file, in a folder that can be written, and
  /// holds one pin added since.
  @MainActor
  private final class Rig {
    let applet: MapViewerApplet
    let host = RecordingHost()
    let scratch: GeoScratch
    let file: URL
    let original: Data

    /// How many times Save asked about the file, and what the next question is answered.
    var questions = 0
    var answer = SaveConflictChoice.cancel

    init(_ test: XCTestCase) async throws {
      scratch = try GeoScratch(test)
      file = try scratch.write(
        "secret.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
      original = try Data(contentsOf: file)
      try Self.chmod(["+a", "everyone deny read", file.path])

      applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      applet.host = host
      applet.resolveConflict = { [weak self] _, _ in
        self?.questions += 1

        return self?.answer ?? .cancel
      }
      applet.start(origin: .user)
      applet.selected.replace(with: .init(file), startDirectory: scratch.url.path)
      await applet.opening?.value

      applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 3))
      await applet.editing?.value
    }

    /// Closes the tab, discarding its pin, and reopens it. The map it rebuilds has no bytes it was
    /// read from.
    func reopen() async throws {
      let first = applet.selected.id
      applet.addTab(
        behind: .init(scratch.url.appendingPathComponent("none.geojson")),
        startDirectory: scratch.url.path)
      host.unsavedAnswer = .discard

      let closed = await applet.closeTabs(ids: [first])
      XCTAssertEqual(closed, .closed)

      let stamp = try XCTUnwrap(applet.closedTabStamps.first)
      _ = applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
      await applet.opening?.value
      await applet.editing?.value

      XCTAssertEqual(applet.selected.record.path, file.path)
      XCTAssertTrue(applet.isDirty)
    }

    /// The file's bytes, read once it can be read again.
    func bytes() throws -> Data {
      try Self.chmod(["-N", file.path])

      return try Data(contentsOf: file)
    }

    private static func chmod(_ arguments: [String]) throws {
      let task = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: arguments)
      task.waitUntilExit()
      XCTAssertEqual(task.terminationStatus, 0)
    }
  }

  /// Catches a Save that offers to overwrite a folder that has the map's name, or one that deletes
  /// it, both for a map read from the file that was there and for one that never read a file.
  func testAFolderAtTheMapsNameIsSaidAndLeftAlone() async throws {
    for wasRead in [true, false] {
      let scratch = try GeoScratch(self)
      let url = scratch.url.appendingPathComponent("trip.geojson")
      let inside = url.appendingPathComponent("inside")

      func makeFolder() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data("kept".utf8).write(to: inside)
      }

      if wasRead {
        _ = try scratch.write(
          "trip.geojson", GeoFixtures.collection([GeoFixtures.point("A", 1, 1)]))
      } else {
        try makeFolder()
      }

      let host = RecordingHost()
      let applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      addTeardownBlock { @MainActor in applet.close() }
      var questions = 0
      applet.host = host
      applet.resolveConflict = { _, _ in
        questions += 1
        return .overwrite
      }
      applet.resolveRemoved = applet.resolveConflict
      applet.start(origin: .user)
      applet.selected.replace(with: .init(url), startDirectory: scratch.url.path)
      await applet.opening?.value
      applet.addPin(at: GeoCoordinate(latitude: 3, longitude: 3))
      await applet.editing?.value

      if wasRead {
        try FileManager.default.removeItem(at: url)
        try makeFolder()
      }

      let saved = await applet.save()

      XCTAssertFalse(saved, "read \(wasRead)")
      XCTAssertEqual(questions, 0, "read \(wasRead)")
      XCTAssertEqual(try? Data(contentsOf: inside), Data("kept".utf8), "read \(wasRead)")
      XCTAssertTrue(applet.isDirty, "read \(wasRead)")
      XCTAssertTrue(
        host.posts.contains { $0.level == .error && $0.text.contains("A folder with that name") },
        "read \(wasRead): \(host.posts)")

      let other = scratch.url.appendingPathComponent("other.geojson")
      applet.chooseSaveLocation = { _, _ in other }

      let savedAs = await applet.saveAs()

      XCTAssertTrue(savedAs, "read \(wasRead)")
      XCTAssertFalse(applet.isDirty, "read \(wasRead)")
      XCTAssertEqual(try? Data(contentsOf: other), applet.document, "read \(wasRead)")
    }
  }

  private func rig() async throws -> Rig {
    let rig = try await Rig(self)
    addTeardownBlock { @MainActor in rig.applet.close() }

    return rig
  }

  /// Catches a Save that replaces a file the user has never seen, without a question, and a
  /// Cancel that loses the pins.
  func testSaveAsksBeforeItReplacesAFileTheMapNeverRead() async throws {
    let rig = try await rig()
    let pins = rig.applet.document

    let saved = await rig.applet.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(rig.questions, 1)
    XCTAssertEqual(rig.applet.document, pins)
    XCTAssertTrue(rig.applet.isDirty)
    XCTAssertEqual(try rig.bytes(), rig.original)
  }

  /// Catches an Overwrite that does not go through, or that is asked for more than once.
  func testOverwriteSavesAFileTheMapNeverRead() async throws {
    let rig = try await rig()
    rig.answer = .overwrite

    let saved = await rig.applet.save()

    XCTAssertTrue(saved)
    XCTAssertEqual(rig.questions, 1)
    XCTAssertFalse(rig.applet.isDirty)
    XCTAssertEqual(try rig.bytes(), rig.applet.document)
  }

  /// The same for the save of a close or a quit.
  func testASaveForACloseAsksBeforeItReplacesAFileTheMapNeverRead() async throws {
    let rig = try await rig()

    let saved = await rig.applet.saveForClose(rig.applet.selected)

    XCTAssertFalse(saved)
    XCTAssertEqual(rig.questions, 1)
    XCTAssertEqual(try rig.bytes(), rig.original)
  }

  /// The same for pins a closed tab carried back to a file that still cannot be read, whose map
  /// has no bytes it was read from.
  func testSaveAsksForAReopenedMapWhoseFileStillCannotBeRead() async throws {
    let rig = try await rig()
    try await rig.reopen()

    let saved = await rig.applet.save()

    XCTAssertFalse(saved)
    XCTAssertEqual(rig.questions, 1)
    XCTAssertEqual(try rig.bytes(), rig.original)
  }
}
