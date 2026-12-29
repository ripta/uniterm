import AppKit
import AppletKit
import AppletTestSupport
import DocumentTestSupport
import SourceAccess
import XCTest

@testable import TextViewerApplet

/// A tab follows its path, so a program that may write in its read scope can have the tab read a
/// file outside it, by leaving a link at the path. These drive the real reload, capture, and wait.
@MainActor
final class LinkedAwayReadScopeTests: XCTestCase {
  private static let secret = "secret secret secret"

  private struct Rig {
    let remote: RemoteRig
    let scratch: Scratch
    let note: URL
    let program: CaptureCaller

    var applet: TextViewerApplet { remote.applet }

    /// What a program's capture of the tab is refused with, or nil when it is given the image.
    @MainActor
    func captureRefusal(_ target: CaptureTarget = .pane) -> CaptureReason? {
      captureNow(applet, CaptureRequest(target: target, caller: program, scale: 1))?.errorValue?
        .reason
    }

    /// The count a program's find is told, or nil when it is told none.
    @MainActor
    func count(of word: String) async throws -> JSONValue? {
      let box = remote.send("find", .object(["query": .string(word)]))
      let handle = try await remote.requireHandle(box)

      return await remote.waited(handle)?["count"]
    }
  }

  private func shows(_ text: String, in applet: TextViewerApplet) -> Bool {
    applet.content.textView.string.contains(text)
  }

  private func rig() async throws -> Rig {
    let scratch = try Scratch(self)

    for folder in ["scope", "outside"] {
      try FileManager.default.createDirectory(
        at: scratch.url.appendingPathComponent(folder), withIntermediateDirectories: false)
    }

    let note = try scratch.write("scope/notes.rtf", try DocumentFixtures.rtf(body: "plain note"))

    _ = try scratch.write("outside/secret.rtf", try DocumentFixtures.rtf(body: Self.secret))

    let applet = Harness.applet(startDirectory: scratch.url.path)
    let remote = RemoteRig(applet: applet)
    let scope = try ReadScope(directories: [note.deletingLastPathComponent().path])

    remote.access = ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
    addTeardownBlock { @MainActor in applet.close() }

    try applet.replaceSource(with: note, startDirectory: note.deletingLastPathComponent().path)

    let settled = await Harness.settled(applet)
    XCTAssertTrue(settled)

    return Rig(
      remote: remote, scratch: scratch, note: note,
      program: CaptureCaller(identity: AppletCaller(grant: "connection 1"), access: remote.access))
  }

  private func replaceWithLink(_ note: URL, to target: String) throws {
    try FileManager.default.removeItem(at: note)
    try FileManager.default.createSymbolicLink(atPath: note.path, withDestinationPath: target)
  }

  private func reload(_ rig: Rig) async throws {
    let handle = try await rig.remote.requireHandle(rig.remote.send("reload"))
    let state = await rig.remote.state(handle)

    XCTAssertEqual(state, "loaded")
  }

  /// Catches a program told of a file outside its scope that the tab read through a link at its
  /// path. Once a file in the scope is back at the path, what the tab was already asked about the
  /// outside file stays untold, and another file opened in the tab is told again.
  func testATabThatReadThroughALinkOutOfTheScopeTellsAProgramNothing() async throws {
    let rig = try await rig()

    XCTAssertNil(rig.captureRefusal())
    let before = try await rig.count(of: "plain")
    XCTAssertEqual(before, .number(1))

    try replaceWithLink(rig.note, to: "../outside/secret.rtf")
    try await reload(rig)

    XCTAssertTrue(shows(Self.secret, in: rig.applet))
    XCTAssertEqual(rig.captureRefusal(.pane), .outsideReadScope)
    XCTAssertEqual(rig.captureRefusal(.tab), .outsideReadScope)

    let box = rig.remote.send("find", .object(["query": .string("secret")]))
    let handle = try await rig.remote.requireHandle(box)
    let told = await rig.remote.waited(handle)

    XCTAssertNil(told?["count"], "\(String(describing: told))")

    try FileManager.default.removeItem(at: rig.note)
    try DocumentFixtures.rtf(body: "plain again").write(to: rig.note)
    try await reload(rig)

    let later = await rig.remote.waited(handle)

    XCTAssertNil(later?["count"], "the result of the outside file was told later")

    let other = try rig.scratch.write(
      "scope/other.rtf", try DocumentFixtures.rtf(body: "plain other"))

    try rig.applet.replaceSource(with: other, startDirectory: rig.scratch.url.path)

    let settled = await Harness.settled(rig.applet)
    XCTAssertTrue(settled)
    XCTAssertNil(rig.captureRefusal())
  }

  /// Catches a result made over a file outside the scope that is told once text sent by a program
  /// stands in the tab, which the program may otherwise see.
  func testAResultOfAFileOutsideTheScopeStaysUntoldOnceInlineTextReplacesIt() async throws {
    let rig = try await rig()
    let outside = rig.scratch.url.appendingPathComponent("outside/secret.rtf")

    try rig.applet.replaceSource(with: outside, startDirectory: rig.scratch.url.path)

    let settled = await Harness.settled(rig.applet)
    XCTAssertTrue(settled)

    let box = rig.remote.send("find", .object(["query": .string("secret")]))
    let handle = try await rig.remote.requireHandle(box)
    let first = await rig.remote.waited(handle)

    XCTAssertNil(first?["count"], "\(String(describing: first))")

    await rig.remote.show("# mine\n")

    let later = await rig.remote.waited(handle)

    XCTAssertNil(later?["count"], "\(String(describing: later))")
  }

  /// Catches an open file the system names no path for being left out of the record, which would
  /// judge the tab by its path alone. No file can be made to have none, so a closed descriptor
  /// stands for one.
  func testAFileTheSystemNamesNoPathForTellsAProgramNothing() async throws {
    let rig = try await rig()

    XCTAssertNil(rig.captureRefusal())

    rig.applet.selected.readTrail.note(descriptor: -1, for: [rig.note.path])

    XCTAssertEqual(rig.captureRefusal(), .outsideReadScope)

    let found = try await rig.count(of: "plain")
    XCTAssertNil(found)
  }

  /// Catches the user's own Reload, which reads the same way, leaving the program its view.
  func testTheUsersReloadThroughALinkOutOfTheScopeIsUntoldToo() async throws {
    let rig = try await rig()

    try replaceWithLink(rig.note, to: "../outside/secret.rtf")
    rig.applet.reload()

    let read = await Harness.eventually {
      self.shows(Self.secret, in: rig.applet)
    }

    XCTAssertTrue(read)
    XCTAssertEqual(rig.captureRefusal(), .outsideReadScope)
  }
}
