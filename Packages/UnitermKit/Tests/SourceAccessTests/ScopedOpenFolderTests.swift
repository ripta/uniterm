import Darwin
import Foundation
import XCTest

@testable import SourceAccess

/// The open that starts at a canonical folder and walks a base folder's relative part. A slide's
/// images use it, so each test names a way an image could leave the granted folder.
final class ScopedOpenFolderTests: XCTestCase {
  private struct Rig {
    let scratch: Scratch
    let protected: ProtectedLocations

    var base: String { Self.canonical(scratch.url.path) }
    var folder: String { base + "/grant" }
    var outside: String { base + "/outside" }
    var home: String { base + "/home" }

    /// A grant's folder is canonical, and the scratch folder's own spelling is not on every host.
    static func canonical(_ path: String) -> String {
      guard let pointer = realpath(path, nil) else { return path }

      defer { free(pointer) }

      return String(cString: pointer)
    }

    func open(
      _ name: String, relative: [String] = [], folder: String? = nil,
      comparison: PathComparison = .exact, afterLookup: ((String) -> Void)? = nil,
      afterCheck: (() -> Void)? = nil
    ) -> Result<OpenedPath, ScopedOpenError> {
      ScopedOpen.open(
        relative: relative, name: name, underCanonical: folder ?? self.folder,
        comparison: comparison, protected: protected, afterLookup: afterLookup,
        afterCheck: afterCheck)
    }

    func text(_ opened: OpenedPath) -> String? {
      guard case .file(let info) = opened.kind else { return nil }

      let data = RegularFile.read(
        descriptor: opened.fileDescriptor, path: "opened", size: info.size, limit: 1 << 20)

      return (try? data.get()).map { String(decoding: $0, as: UTF8.self) }
    }

    func link(_ at: String, to target: String) throws {
      try FileManager.default.createSymbolicLink(atPath: at, withDestinationPath: target)
    }
  }

  private func rig() throws -> Rig {
    let scratch = try Scratch(self)

    for name in ["grant/deck/img", "outside", "home/Documents"] {
      try FileManager.default.createDirectory(
        at: scratch.url.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    try scratch.write("grant/top.png", "top")
    try scratch.write("grant/deck/img/a.png", "alpha")
    try scratch.write("outside/secret.png", "secret")
    try scratch.write("home/Documents/shot.png", "shot")

    return Rig(
      scratch: scratch,
      protected: ProtectedLocations(home: Rig.canonical(scratch.url.path) + "/home"))
  }

  /// Catches a walk that does not start in the folder and descend the base folder's names, or one
  /// that refuses a `..` that stays inside the folder.
  func testAFileUnderTheBaseFolderOpens() throws {
    let rig = try rig()

    XCTAssertEqual(rig.text(try rig.open("img/a.png", relative: ["deck"]).get()), "alpha")
    XCTAssertEqual(rig.text(try rig.open("a.png", relative: ["deck", "img"]).get()), "alpha")
    XCTAssertEqual(rig.text(try rig.open("../top.png", relative: ["deck"]).get()), "top")
  }

  /// Catches a `..` that climbs out of the granted folder. The volume rule of a user's own
  /// document lets it, so the walk must judge each one against the folder.
  func testADotDotOutOfTheFolderIsRefusedBeforeAnythingIsLookedUp() throws {
    let rig = try rig()
    var looked: [String] = []

    for name in ["../../outside/secret.png", "../../../outside/secret.png", "../../../etc/hosts"] {
      let result = rig.open(name, relative: ["deck"]) { looked.append($0) }

      XCTAssertEqual(result.failure, .unavailable, name)
    }

    XCTAssertFalse(looked.contains("outside"), "a name outside the folder was looked up")
    XCTAssertFalse(looked.contains("etc"))
  }

  /// Catches an absolute link that restarts the walk at `/`, and a relative link that climbs out.
  func testLinksLeavingTheFolderAreRefused() throws {
    let rig = try rig()

    try rig.link(rig.folder + "/deck/abs.png", to: rig.outside + "/secret.png")
    try rig.link(rig.folder + "/deck/rel.png", to: "../../outside/secret.png")
    try rig.link(rig.folder + "/deck/dir", to: rig.outside)
    try rig.link(rig.folder + "/deck/inside.png", to: rig.folder + "/top.png")

    XCTAssertEqual(rig.open("abs.png", relative: ["deck"]).failure, .unavailable)
    XCTAssertEqual(rig.open("rel.png", relative: ["deck"]).failure, .unavailable)
    XCTAssertEqual(rig.open("dir/secret.png", relative: ["deck"]).failure, .unavailable)
    XCTAssertEqual(rig.text(try rig.open("inside.png", relative: ["deck"]).get()), "top")
  }

  /// Catches a base folder that is a link out of the granted folder. The walk starts at the
  /// canonical folder and names the link as a step, so it never enters the target.
  func testABaseFolderThatIsALinkOutOfTheFolderServesNothing() throws {
    let rig = try rig()

    try rig.link(rig.folder + "/escape", to: rig.outside)

    XCTAssertEqual(rig.open("secret.png", relative: ["escape"]).failure, .unavailable)
  }

  /// Catches a folder under a protected place that the walk looks into. The grant here is the
  /// home, so `Documents` lies inside it and is left out unless named. Nothing in it is looked up,
  /// whether or not the file exists.
  func testAProtectedPlaceUnderTheFolderServesNothingAndIsNeverLookedUp() throws {
    let rig = try rig()
    let grant = rig.home
    var looked: [String] = []

    let present = rig.open("shot.png", relative: ["Documents"], folder: grant) { looked.append($0) }
    let absent = rig.open("nope.png", relative: ["Documents"], folder: grant) { looked.append($0) }
    let spelled = rig.open("documents/shot.png", folder: grant) { looked.append($0) }

    XCTAssertEqual(present.failure, .unavailable)
    XCTAssertEqual(absent.failure, .unavailable)
    XCTAssertEqual(spelled.failure, .unavailable)
    XCTAssertTrue(looked.isEmpty, "a protected name was looked up: \(looked)")
  }

  /// Catches a grant folder swapped for a link after the grant was made. The folder is no longer
  /// its own real path, so the open refuses and follows nothing.
  func testAFolderReplacedByALinkIsRefused() throws {
    let rig = try rig()

    try FileManager.default.removeItem(atPath: rig.folder)
    try rig.link(rig.folder, to: rig.outside)

    XCTAssertEqual(rig.open("secret.png").failure, .unavailable)
    XCTAssertEqual(rig.open("../outside/secret.png").failure, .unavailable)
  }

  /// Catches a grant folder swapped for a link after the real-path check and before the open. The
  /// open must not follow it, so nothing outside the folder is looked up.
  func testALinkSwappedInBetweenTheCheckAndTheOpenIsNotFollowed() throws {
    let rig = try rig()
    var looked: [String] = []

    let result = rig.open(
      "secret.png", afterLookup: { looked.append($0) },
      afterCheck: {
        try? FileManager.default.removeItem(atPath: rig.folder)
        try? rig.link(rig.folder, to: rig.outside)
      })

    XCTAssertEqual(result.failure, .unavailable)
    XCTAssertTrue(looked.isEmpty, "the walk looked at \(looked) through the swapped link")
  }

  /// Catches a name that the walk would take as something else: an absolute path, an empty name,
  /// and a base folder that carries a separator or a `..`.
  func testMalformedNamesAreRefused() throws {
    let rig = try rig()

    XCTAssertEqual(rig.open("/etc/hosts").failure, .unavailable)
    XCTAssertEqual(rig.open("").failure, .unavailable)
    XCTAssertEqual(rig.open("a.png", relative: [".."]).failure, .unavailable)
    XCTAssertEqual(rig.open("a.png", relative: ["deck/img"]).failure, .unavailable)
    XCTAssertEqual(rig.open("a.png", folder: "relative/folder").failure, .unavailable)
  }

  /// Catches a missing file that reads as a refusal. Inside the folder it is `missing`.
  func testAMissingFileInsideTheFolderIsMissing() throws {
    let rig = try rig()

    XCTAssertEqual(rig.open("nope.png", relative: ["deck"]).failure, .missing)
    XCTAssertEqual(rig.open("a.png", relative: ["nodeck"]).failure, .missing)
  }

  /// Catches the base folder's spelling being used to start the walk. The caller's spelling folds
  /// to the folder on a case-insensitive volume, and the walk still starts at the canonical one.
  func testTheRelativePartKeepsTheCallersSpellingAndTheFolderIsCanonical() {
    let insensitive = PathComparison(isCaseSensitive: false)

    XCTAssertEqual(
      insensitive.relativePart(of: "/G/sub/deck", inside: "/g"), ["sub", "deck"])
    XCTAssertNil(PathComparison(isCaseSensitive: true).relativePart(of: "/G/sub", inside: "/g"))
    XCTAssertEqual(PathComparison.exact.relativePart(of: "/g", inside: "/g"), [])
    XCTAssertNil(PathComparison.exact.relativePart(of: "/gx/a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/../a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/./a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g//a", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "/g/a\u{1}b", inside: "/g"))
    XCTAssertNil(PathComparison.exact.relativePart(of: "relative", inside: "/g"))
  }
}
