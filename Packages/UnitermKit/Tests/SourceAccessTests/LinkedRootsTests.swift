import Foundation
import XCTest

@testable import SourceAccess

/// The in-process scoped open of a folder the run is held to as it was approved. A viewer opens a
/// folder's members this way, after the folder may have changed.
final class LinkedRootsTests: XCTestCase {
  /// Catches a folder approved as a real one that is read through a link put in its place, and a
  /// folder approved through a link that is no longer followed.
  func testAFolderTheRunMayNotFollowIsNoRoot() throws {
    let pointer = try XCTUnwrap(realpath(NSTemporaryDirectory(), nil))
    let base = String(cString: pointer) + "/linked-roots-" + UUID().uuidString

    free(pointer)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: base) }

    for name in ["shown", "elsewhere"] {
      try FileManager.default.createDirectory(
        atPath: base + "/" + name, withIntermediateDirectories: true)
      try Data(name.utf8).write(to: URL(fileURLWithPath: base + "/" + name + "/a.txt"))
    }

    let shown = base + "/shown"
    let protected = ProtectedLocations(home: base + "/home")

    func held(_ links: Set<String>) throws -> ReadScope {
      try ReadScope(approved: [shown]).following([shown: FolderHold(links: links)])
    }

    func opens(following links: Set<String>) throws -> Bool {
      let scope = try held(links)

      if case .success = ScopedOpen.open(path: shown + "/a.txt", in: scope, protected: protected) {
        return true
      }

      return false
    }

    XCTAssertTrue(try opens(following: []))

    try FileManager.default.moveItem(atPath: shown, toPath: base + "/moved")
    try FileManager.default.createSymbolicLink(
      atPath: shown, withDestinationPath: base + "/elsewhere")

    XCTAssertFalse(try opens(following: []), "read through a link put in the folder's place")
    XCTAssertTrue(
      try opens(following: [shown]), "a folder approved through a link was not followed")

    // The link is there when the path is resolved, and the folder is back by the time its parts
    // are looked at.
    let swapping: RealPath.Reader = { path in
      let real = RealPath.system(path)

      if path == shown, unlink(shown) == 0 {
        _ = rename(base + "/moved", shown)
      }

      return real
    }

    let roots = ScopedOpen.roots(of: try held([]), leavingOut: protected, reading: swapping)

    XCTAssertEqual(roots.map(\.resolvedPath), [], "a root where a link swapped out had led")
  }
}
