import AppletKit
import Darwin
import Foundation
import LookupTestSupport
import LookupWire
import SourceAccess
import XCTest

@testable import WindowKit

/// The lookup of a slide's images in a run's input folder, over real lookup helpers. Each test names a
/// way an image could leave the granted folder.
final class ImageFolderLookupTests: XCTestCase {
  private let asked = AskedPaths()
  private var base = ""

  private var grant: String { base + "/grant" }
  private var outside: String { base + "/outside" }
  private var home: String { base + "/home" }

  override func setUp() async throws {
    base = try scratchFolder(self)

    for name in ["grant/deck/img", "outside", "home/Documents"] {
      try FileManager.default.createDirectory(
        atPath: base + "/" + name, withIntermediateDirectories: true)
    }

    try write("grant/top.png", "top")
    try write("grant/deck/img/a.png", "alpha")
    try write("outside/secret.png", "secret")
    try write("home/Documents/shot.png", "shot")
  }

  private func write(_ name: String, _ text: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: base + "/" + name))
  }

  private func link(_ path: String, to target: String) throws {
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
  }

  private func lookup() -> ImageFolderLookup {
    WindowScripting.imageFolderLookup(over: liveLookupPool(sent: { [asked] in asked.add($0) }))
  }

  /// The file's text, or "nothing" for every refusal, which is all the applet learns.
  private func found(
    _ name: String, relative: [String] = [], folder: String? = nil, over lookup: ImageFolderLookup
  ) async -> String {
    let read = ImageFolderRead(
      folder: folder ?? grant, relative: relative, name: name, comparison: .exact,
      protected: ProtectedLocations(home: home), limit: 1 << 20)

    return await lookup(read).map { openedText(.success($0)) } ?? "nothing"
  }

  private func assertNothingAsked(
    under place: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    for path in asked.all {
      XCTAssertFalse(
        path == place || path.hasPrefix(place + "/"), "asked about \(path)", file: file, line: line)
    }
  }

  /// Catches a lookup that does not descend the base folder's names, or that refuses a ".." that stays
  /// inside the folder.
  func testAFileUnderTheBaseFolderOpens() async throws {
    let lookup = lookup()

    let nested = await found("img/a.png", relative: ["deck"], over: lookup)
    let deeper = await found("a.png", relative: ["deck", "img"], over: lookup)
    let climbed = await found("../top.png", relative: ["deck"], over: lookup)

    XCTAssertEqual([nested, deeper, climbed], ["alpha", "alpha", "top"])
  }

  /// Catches a ".." that climbs out of the granted folder.
  func testADotDotOutOfTheFolderIsRefusedBeforeAnythingIsLookedUp() async throws {
    let lookup = lookup()

    for name in ["../../outside/secret.png", "../../../outside/secret.png", "../../../etc/hosts"] {
      let read = await found(name, relative: ["deck"], over: lookup)

      XCTAssertEqual(read, "nothing", name)
    }

    assertNothingAsked(under: outside)
    assertNothingAsked(under: "/etc")
  }

  /// Catches a link that leaves the folder, by an absolute target, a relative one, a folder link, or a
  /// base folder that is one.
  func testLinksLeavingTheFolderAreRefused() async throws {
    try link(grant + "/deck/abs.png", to: outside + "/secret.png")
    try link(grant + "/deck/rel.png", to: "../../outside/secret.png")
    try link(grant + "/deck/dir", to: outside)
    try link(grant + "/deck/inside.png", to: grant + "/top.png")
    try link(grant + "/escape", to: outside)

    let lookup = lookup()

    for (name, relative) in [
      ("abs.png", ["deck"]), ("rel.png", ["deck"]), ("dir/secret.png", ["deck"]),
      ("secret.png", ["escape"]),
    ] {
      let read = await found(name, relative: relative, over: lookup)

      XCTAssertEqual(read, "nothing", name)
    }

    let inside = await found("inside.png", relative: ["deck"], over: lookup)

    XCTAssertEqual(inside, "top")
    assertNothingAsked(under: outside)
  }

  /// Catches a folder under a protected place that the lookup looks into, whether or not the file
  /// exists.
  func testAProtectedPlaceUnderTheFolderServesNothingAndIsNeverLookedUp() async throws {
    let lookup = lookup()

    for (name, relative) in [
      ("shot.png", ["Documents"]), ("nope.png", ["Documents"]), ("documents/shot.png", []),
    ] {
      let read = await found(name, relative: relative, folder: home, over: lookup)

      XCTAssertEqual(read, "nothing", name)
    }

    assertNothingAsked(under: home + "/Documents")
    assertNothingAsked(under: home + "/documents")
  }

  /// Catches a grant folder swapped for a link after the grant was made.
  func testAFolderReplacedByALinkIsRefused() async throws {
    try FileManager.default.removeItem(atPath: grant)
    try link(grant, to: outside)

    let lookup = lookup()
    let direct = await found("secret.png", over: lookup)
    let climbed = await found("../outside/secret.png", over: lookup)

    XCTAssertEqual([direct, climbed], ["nothing", "nothing"])

    // Judging the grant asks where it leads now. Nothing inside that place is looked at.
    XCTAssertFalse(asked.all.contains { $0.hasPrefix(outside + "/") }, "\(asked.all)")
  }

  /// Catches a grant folder swapped for a link after it was judged and before the file is opened.
  func testALinkSwappedInBetweenTheCheckAndTheOpenIsNotFollowed() async throws {
    let swapped = LookCount()

    asked.before(grant + "/secret.png") { [grant, outside] in
      swapped.add()
      try? FileManager.default.removeItem(atPath: grant)
      try? FileManager.default.createSymbolicLink(atPath: grant, withDestinationPath: outside)
    }

    let read = await found("secret.png", over: lookup())

    XCTAssertEqual(swapped.value, 1)
    XCTAssertEqual(read, "nothing")
    assertNothingAsked(under: outside)
  }

  /// Catches a name that the lookup would take as something else: an absolute path, an empty name, a
  /// base folder that carries a separator or a "..", and a grant that is no absolute path.
  func testMalformedNamesAreRefused() async throws {
    let lookup = lookup()

    let reads = [
      await found(grant + "/top.png", over: lookup),
      await found("", over: lookup),
      await found("top.png", relative: [".."], over: lookup),
      await found("a.png", relative: ["deck/img"], over: lookup),
      await found("top.png", folder: "relative/folder", over: lookup),
    ]

    XCTAssertEqual(reads, Array(repeating: "nothing", count: 5))
    XCTAssertEqual(asked.all, [])
  }

  /// Catches a missing file that reads as a refusal. Inside the folder it is `missing`, and a name
  /// that leaves the folder is not.
  func testAMissingFileInsideTheFolderIsMissingAndNotRefused() async throws {
    try link(grant + "/deck/out.png", to: outside + "/missing.png")

    let pool = liveLookupPool()

    for (name, relative, expected) in [
      ("nope.png", ["deck"], "missing"), ("a.png", ["nodeck"], "missing"),
      ("out.png", ["deck"], "unavailable"), ("../../outside/nope.png", ["deck"], "unavailable"),
    ] {
      let read = ImageFolderRead(
        folder: grant, relative: relative, name: name, comparison: .exact,
        protected: ProtectedLocations(home: home), limit: 1 << 20)
      let result = openedText(await HelperImageFolderLookup.open(read, over: pool))

      XCTAssertEqual(result, expected, name)
    }
  }

  /// Catches a missing file served as some other one.
  func testAMissingFileInsideTheFolderIsNothing() async throws {
    let lookup = lookup()

    let name = await found("nope.png", relative: ["deck"], over: lookup)
    let folder = await found("a.png", relative: ["nodeck"], over: lookup)

    XCTAssertEqual([name, folder], ["nothing", "nothing"])
    XCTAssertTrue(asked.all.contains(grant + "/deck/nope.png"), "\(asked.all)")
  }

  /// Catches a slash byte that a combining mark hides, in a name that should be one folder's or
  /// relative. The same names given one at a time open.
  func testANameWithAHiddenSlashIsJudgedAsOneWithASlash() async throws {
    try FileManager.default.createDirectory(
      atPath: grant + "/deck/\u{301}img", withIntermediateDirectories: true)
    try write("grant/deck/\u{301}img/a.png", "marked")
    try write("grant/\u{301}top.png", "top")

    let lookup = lookup()
    let element = await found("a.png", relative: ["deck/\u{301}img"], over: lookup)
    let absolute = await found("/\u{301}top.png", over: lookup)

    XCTAssertEqual([element, absolute], ["nothing", "nothing"])
    XCTAssertEqual(asked.all, [])

    let apart = await found("a.png", relative: ["deck", "\u{301}img"], over: lookup)
    let named = await found("\u{301}img/a.png", relative: ["deck"], over: lookup)

    XCTAssertEqual([apart, named], ["marked", "marked"])
  }
}
