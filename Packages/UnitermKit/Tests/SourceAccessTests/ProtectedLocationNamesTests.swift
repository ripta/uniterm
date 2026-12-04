import XCTest

@testable import SourceAccess

/// The stable names of the protected-location list. A remembered input folder records them, so a
/// name must never stand for more than the extent it had when it was written.
final class ProtectedLocationNamesTests: XCTestCase {
  /// Every name ever issued, with the extent it stands for. An entry whose extent changes, wider
  /// or narrower, takes a new name, and the old one moves to `retired`. A retired name is never
  /// reused. The home folder is written as `~`. The Photos library has no path, so it reads "no
  /// path".
  private static let issued: [String: String] = [
    "documents": "~/Documents",
    "desktop": "~/Desktop",
    "downloads": "~/Downloads",
    "icloud-drive": "~/Library/Mobile Documents",
    "containers": "~/Library/Containers",
    "group-containers": "~/Library/Group Containers",
    "volumes": "/Volumes",
    "network": "/Network",
    "net": "/net",
    "home-automount": "/home",
    "photos-library": "no path",
  ]

  private static let retired: Set<String> = []

  /// Catches an entry whose extent changed under its name, a new entry with no name in the
  /// registry, two entries that share a name, and a retired name that came back. Each of these
  /// makes a stored folder's record say something other than what its sheet showed.
  func testEveryNameIsPinnedToItsExtent() {
    let home = "/Users/pat"
    let list = ProtectedLocations(home: home)

    XCTAssertEqual(Set(list.entries.map(\.name)).count, list.entries.count, "a name is shared")

    var current: [String: String] = [:]

    for entry in list.entries {
      current[entry.name] =
        entry.path.map { $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 }
        ?? "no path"
    }

    XCTAssertEqual(current.keys.sorted(), Self.issued.keys.sorted())

    for (name, extent) in Self.issued {
      XCTAssertEqual(current[name], extent, "\(name) changed its extent")
    }

    XCTAssertTrue(Set(current.keys).isDisjoint(with: Self.retired), "a retired name came back")
    XCTAssertTrue(Self.issued.keys.allSatisfy(InputNameForm.isPlain), "a name breaks the form")
  }

  /// Catches a name list that misses a place a folder leaves out, counts one it lies in or names,
  /// or compares names exactly where the fold applies. The Photos library can sit anywhere below
  /// a folder, so any folder records it.
  func testAFolderRecordsThePlacesStrictlyInsideIt() {
    let list = ProtectedLocations(home: "/Users/pat")

    XCTAssertEqual(
      list.names(strictlyInside: ["Users", "pat"]),
      [
        "containers", "desktop", "documents", "downloads", "group-containers", "icloud-drive",
        "photos-library",
      ])
    XCTAssertEqual(
      list.names(strictlyInside: ["users", "PAT"]), list.names(strictlyInside: ["Users", "pat"]))
    XCTAssertEqual(list.names(strictlyInside: ["Users", "pat", "Documents"]), ["photos-library"])
    XCTAssertEqual(list.names(strictlyInside: ["Users", "pat", "talks"]), ["photos-library"])
    XCTAssertEqual(
      list.names(strictlyInside: []),
      [
        "containers", "desktop", "documents", "downloads", "group-containers", "home-automount",
        "icloud-drive", "net", "network", "photos-library", "volumes",
      ])
    XCTAssertEqual(
      list.names(strictlyInside: ["Users", "pat", "Library"]),
      ["containers", "group-containers", "icloud-drive", "photos-library"])
  }

  func testTheKnownNamesAreTheListsOwn() {
    XCTAssertEqual(
      ProtectedLocations(home: "/Users/pat").knownNames, Set(Self.issued.keys))
  }
}

private enum InputNameForm {
  static func isPlain(_ name: String) -> Bool {
    !name.isEmpty
      && name.utf8.allSatisfy {
        ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D
      }
  }
}
