import SourceAccess
import XCTest

@testable import ControllerPackage

/// Whether a remembered input folder covers a later run's folder. The list is built for a synthetic
/// home, so no test depends on the real one.
final class InputFolderCoverageTests: XCTestCase {
  private let list = ProtectedLocations(home: "/Users/pat")

  /// A volume formatted case-insensitive, the default.
  private let folding = PathComparison(isCaseSensitive: false)

  private func scope(
    _ folder: String, recorded: [String]? = nil, comparison: PathComparison = .exact
  ) -> InputFolderScope {
    recorded.map { InputFolderScope(folder: folder, recorded: $0, comparison: comparison) }
      ?? InputFolderScope(folder: folder, protected: list, comparison: comparison)
  }

  /// Whether `approved` covers `wanted`. The rule is the wanted folder's own volume, which a test
  /// injects, and is exact when none is given.
  private func covers(
    _ approved: String, _ wanted: String, recorded: [String]? = nil,
    comparison: PathComparison = .exact
  ) -> Bool {
    InputFolder.isCovered(
      scope(wanted, comparison: comparison), by: scope(approved, recorded: recorded),
      protected: list)
  }

  /// Catches a remembered folder that covers a sibling that shares its prefix, a parent, or a
  /// different folder. The same folder and any folder inside it are covered.
  func testTheSameFolderAndOnesInsideAreCoveredAndOthersAsk() {
    XCTAssertTrue(covers("/Users/pat/talks", "/Users/pat/talks"))
    XCTAssertTrue(covers("/Users/pat/talks", "/Users/pat/talks/2026/demo"))
    XCTAssertFalse(covers("/Users/pat/talks", "/Users/pat/talks-old"))
    XCTAssertFalse(covers("/Users/pat/talks", "/Users/pat"))
    XCTAssertFalse(covers("/Users/pat/talks", "/Users/pat/other"))
    XCTAssertTrue(covers("/", "/Users/pat/talks"))
  }

  /// Catches a remembered home that covers a deck under Documents. A folder in a protected place
  /// asks, and a remembered Documents covers its own folders, since it names the place.
  func testARememberedHomeDoesNotCoverADeckUnderDocuments() {
    XCTAssertTrue(covers("/Users/pat", "/Users/pat/talks"))
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/Documents/talks"))
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/Documents"))
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/Desktop/x"))
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/Pictures/Library.photoslibrary/a"))
    XCTAssertTrue(covers("/Users/pat/Documents", "/Users/pat/Documents/talks"))
    XCTAssertTrue(covers("/Users/pat/Documents/talks", "/Users/pat/Documents/talks/a"))
  }

  /// Catches a comparison that is exact where the volume is not. On a case-insensitive volume,
  /// case, normalization, and the long s and Kelvin sign fold, so a variant of the same path is
  /// covered and a different name is not.
  func testFolderCoverageHoldsAgainstCaseVariantsOnACaseInsensitiveVolume() {
    func covered(_ approved: String, _ wanted: String) -> Bool {
      covers(approved, wanted, comparison: folding)
    }

    XCTAssertTrue(covered("/Users/pat/Talks", "/users/pat/talks/deck"))
    XCTAssertTrue(covered("/Users/pat/Caf\u{E9}", "/users/PAT/cafe\u{301}/deck"))
    XCTAssertTrue(covered("/Users/pat/\u{17F}talks", "/users/pat/STALKS"))
    XCTAssertTrue(covered("/Users/pat/\u{212A}eep", "/Users/pat/keep"))
    XCTAssertFalse(covered("/Users/pat", "/users/PAT/DOCUMENTS/talks"))
    XCTAssertFalse(covered("/Users/pat/Talks", "/users/pat/talks2"))
  }

  /// Catches a case-sensitive volume, or one that cannot be asked, whose remembered `/x/Talks`
  /// covers the different folder `/x/talks`. The rule is the volume's own, and exact when unknown,
  /// so a variant can only ask again. Normalization still compares equal, as on APFS.
  func testACaseSensitiveRuleDoesNotCoverACaseVariant() {
    XCTAssertFalse(covers("/Users/pat/Talks", "/users/pat/talks/deck"))
    XCTAssertFalse(covers("/Users/pat/Talks", "/Users/pat/talks"))
    XCTAssertFalse(covers("/Users/pat/\u{212A}eep", "/Users/pat/keep"))
    XCTAssertTrue(covers("/Users/pat/Talks", "/Users/pat/Talks/deck"))
    XCTAssertTrue(covers("/Users/pat/Caf\u{E9}", "/Users/pat/Cafe\u{301}"))
    XCTAssertFalse(
      covers("/Users/pat", "/Users/pat/documents/talks"), "a protected place folds anyway")
  }

  /// Catches a denial key that folds a case-sensitive volume's two folders into one, or keeps a
  /// case-insensitive volume's two spellings apart.
  func testTheDenialKeyFollowsTheVolumeRule() {
    XCTAssertEqual(
      InputFolder.comparisonKey("/a/Talks", using: folding),
      InputFolder.comparisonKey("/A/talks", using: folding))
    XCTAssertNotEqual(InputFolder.comparisonKey("/a/Talks"), InputFolder.comparisonKey("/a/talks"))
    XCTAssertEqual(
      InputFolder.comparisonKey("/a/Caf\u{E9}"), InputFolder.comparisonKey("/a/Cafe\u{301}"))
  }

  /// Catches an approval that keeps covering after the list changed under it. A folder that
  /// recorded a name this build does not know, or one the list dropped, asks again. A place the
  /// list gained since is left out at once, and a place that now encloses the folder changes
  /// nothing.
  func testARecordedNameThatIsUnknownOrDroppedMakesTheFolderAskAgain() {
    XCTAssertTrue(covers("/Users/pat", "/Users/pat/talks", recorded: ["documents"]))
    XCTAssertFalse(
      covers("/Users/pat", "/Users/pat/talks", recorded: ["documents", "future-thing"]))
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/talks", recorded: ["retired-name"]))

    XCTAssertTrue(covers("/Users/pat", "/Users/pat/talks", recorded: []))
    XCTAssertFalse(
      covers("/Users/pat", "/Users/pat/Downloads/talks", recorded: []),
      "a location the record never named was not left out")

    XCTAssertTrue(
      covers("/Users/pat/Documents/talks", "/Users/pat/Documents/talks/a", recorded: []),
      "a location that encloses the folder took its coverage away")
  }

  /// Catches a name the reader would keep that has the wrong form, and a count the reader would not
  /// bound.
  func testRecordedNamesHaveAForm() {
    for name in ["documents", "a", "x-1", String(repeating: "a", count: 32)] {
      XCTAssertTrue(InputFolder.isPlainName(name), name)
    }

    for name in ["", "Documents", "a b", "a_b", "é", String(repeating: "a", count: 33), "a\n"] {
      XCTAssertFalse(InputFolder.isPlainName(name), name)
    }
  }

  /// Catches a folder permission whose sort order or equality ignores what it recorded, which
  /// would make two reviews of one folder under different records one.
  func testTwoRecordsOfOneFolderAreTwoPermissions() {
    let first = ControllerPermission.inputFolder("/a", recorded: ["x"])
    let second = ControllerPermission.inputFolder("/a", recorded: ["y"])

    XCTAssertNotEqual(first, second)
    XCTAssertEqual([second, first].sorted(), [first, second])
  }

  /// Catches a name that starts with a combining mark taking a folder out of the protected place
  /// that holds it, or out of the folder that holds it.
  func testAMarkedFolderIsInsideTheFoldersThatHoldIt() {
    XCTAssertFalse(covers("/Users/pat", "/Users/pat/Documents/\u{301}a"))
    XCTAssertTrue(covers("/Users/pat/Documents", "/Users/pat/Documents/\u{301}a"))
    XCTAssertTrue(covers("/Users/pat/talks", "/Users/pat/talks/\u{301}d"))
  }
}
