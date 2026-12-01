import ControllerPackage
import ControllerTestSupport
import Foundation
import SourceAccess
import XCTest

@testable import ControllerTrust

/// Remembered input folders in the one policy file: how they are written and read, what a build
/// that does not know a recorded name does with them, and how a new folder folds into a policy.
final class RememberedFolderPolicyTests: XCTestCase {
  private var folder: URL!
  private let list = ProtectedLocations(home: "/Users/pat")

  override func setUpWithError() throws {
    folder = try ControllerFixtures.temporaryFolder().appendingPathComponent("controllers")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private static let version = String(repeating: "cd", count: 32)

  private func policy(
    _ scopes: Set<ControllerPermission>, external: Set<ControllerPermission> = [],
    artifact: ControllerSelector? = nil
  ) -> ControllerPolicy {
    ControllerPolicy(
      selector: artifact ?? .fileVersion(version: Self.version), name: "Presenter",
      scopes: scopes, approved: "2026-12-01T10:00:00Z", externalScopes: external)
  }

  private func talks(_ path: String, recorded: [String]? = nil) -> ControllerPermission {
    recorded.map { .inputFolder(path, recorded: $0) } ?? .inputFolder(path, protected: list)
  }

  /// Catches a folder that does not survive the file: its path, its recorded names, and the policy's
  /// other powers must read back as written, and an outside-a-tab folder must too.
  func testAFolderPolicyRoundTripsThroughTheFile() throws {
    let held = policy(
      [.paneControl, talks("/Users/pat/talks"), talks("/Users/pat/work", recorded: [])],
      external: [talks("/Users/pat/talks/a")])
    let bytes = ControllerPolicyFile.encode([held])
    let document = try ControllerPolicyFile.read(Data(bytes))

    XCTAssertEqual(document.policies, [held])
    XCTAssertEqual(document.policies[0].externalScopes, held.externalScopes)
    XCTAssertEqual(document.kept, [])
    XCTAssertEqual(ControllerPolicyFile.encode(document.policies), bytes)
  }

  /// Catches a folder policy that is its own file or its own artifact kind. It is one entry in the
  /// one store, naming its artifact, and a package policy that holds a folder is unreadable.
  func testAFolderPolicyIsOneEntryNamingAFileAndAPackageCannotHoldOne() throws {
    let file = policy([.paneControl, talks("/Users/pat/talks")])
    let text = String(decoding: ControllerPolicyFile.encode([file]), as: UTF8.self)

    XCTAssertTrue(text.contains("\"artifact\": \"file\""), text)
    XCTAssertEqual(text.components(separatedBy: "\"selector\"").count, 2)

    let package = policy(
      [.paneControl, talks("/Users/pat/talks")],
      artifact: .version(controllerID: "dev.uniterm.fixture.folder", version: Self.version))
    let document = try ControllerPolicyFile.read(Data(ControllerPolicyFile.encode([package])))

    XCTAssertEqual(document.policies, [])
    XCTAssertEqual(document.kept.count, 1)
  }

  /// Catches a reader that accepts a folder or a record it should refuse. The whole entry is then
  /// unread and kept. Names are checked for form only, so an unknown but well-formed name reads.
  func testTheReaderChecksTheFolderAndTheFormOfEachName() throws {
    let good = String(
      decoding: ControllerPolicyFile.encode([policy([talks("/Users/pat/talks", recorded: ["a"])])]),
      as: UTF8.self)

    XCTAssertEqual(try ControllerPolicyFile.read(Data(good.utf8)).policies.count, 1)

    let bad = [
      ("\"folder\": \"/Users/pat/talks\"", "\"folder\": \"talks\""),
      ("\"folder\": \"/Users/pat/talks\"", "\"folder\": \"/Users/pat/../talks\""),
      ("\"recorded\": [", "\"recorded\": [\"A\", "),
      ("\"recorded\": [", "\"recorded\": [\"a\", "),
      ("\"recorded\": [", "\"recorded\": [\"" + String(repeating: "a", count: 33) + "\", "),
      (
        "\"recorded\": [",
        "\"recorded\": [" + (0..<64).map { "\"n\($0)\"" }.joined(separator: ", ") + ", "
      ),
      ("\"recorded\":", "\"recordedd\":"),
    ]

    for (from, to) in bad {
      let text = good.replacingOccurrences(of: from, with: to)
      let document = try ControllerPolicyFile.read(Data(text.utf8))

      XCTAssertEqual(document.policies, [], to)
      XCTAssertEqual(document.kept.count, 1, to)
    }
  }

  /// Catches a build that drops or reshapes a folder it cannot read. An older build, which does not
  /// know the kind, keeps the whole entry byte for byte through a rewrite, still reads the file's
  /// other approvals and is still offered a remember.
  func testABuildWithoutTheKindKeepsTheEntryAndItsOtherApprovals() throws {
    let kept = policy([.paneControl, talks("/Users/pat/talks")])
    let other = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "ee", count: 32)), name: "Other",
      scopes: [.clipboardRead], approved: "2026-12-01T10:00:00Z")

    try ControllerTrustStore(directory: folder).update { _ in [kept, other] }

    var table = ControllerPermissionEditions.current.kinds.reduce(into: [String: Int]()) {
      $0[$1] = ControllerPermissionEditions.current.edition(of: $1)
    }

    table["input-folder"] = nil

    let older = ControllerTrustStore(
      directory: folder, editions: ControllerPermissionEditions(table))
    let state = older.read()

    XCTAssertEqual(state.policies, [other])
    XCTAssertEqual(state.unreadable, 1)
    XCTAssertTrue(state.writable, "the older build was not offered a remember")

    let added = ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "ff", count: 32)), name: "Added",
      scopes: [.paneControl], approved: "2026-12-01T10:00:00Z")

    try older.update { $0 + [added] }

    let current = ControllerTrustStore(directory: folder).read()

    XCTAssertEqual(Set(current.policies), [kept, other, added])
  }

  /// Catches a rewrite that drops a recorded name the build does not know, or drops the folder. The
  /// folder stays in its policy, the names stay as they were, and the policy's other powers read.
  func testAnUnknownRecordedNameSurvivesARewrite() throws {
    let future = talks("/Users/pat/talks", recorded: ["documents", "future-thing"])
    let held = policy([.paneControl, future])
    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [held] }

    let state = store.read()

    XCTAssertEqual(state.policies, [held])
    XCTAssertEqual(state.unreadable, 0, "an unknown name made the policy unreadable")

    try store.update { $0 }

    XCTAssertEqual(store.read().policies, [held])
    XCTAssertTrue(
      String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
        .contains("\"future-thing\""))
    XCTAssertEqual(
      held.uncovered([talks("/Users/pat/talks/a")], protected: list),
      [
        talks("/Users/pat/talks/a")
      ])
    XCTAssertEqual(held.uncovered([.paneControl], protected: list), [])
  }

  /// Catches a folder that does not replace the folders it covers, one that is added beside a folder
  /// that already covers it, and a replacement that drops a folder whose record this build does not
  /// know.
  func testAFolderThatCoversOthersReplacesThem() {
    let small = talks("/Users/pat/talks/a")
    let other = talks("/Users/pat/slides")
    let future = talks("/Users/pat/talks/b", recorded: ["future-thing"])
    let wide = talks("/Users/pat/talks")

    let widened = PermissionContainment.merged(
      [.paneControl, small, other, future], with: [wide], protected: list)

    XCTAssertEqual(widened, [.paneControl, other, future, wide])

    let narrower = PermissionContainment.merged(widened, with: [small], protected: list)

    XCTAssertEqual(narrower, widened, "a covered folder was added beside the one covering it")
  }

  /// Catches an outside-a-tab folder that a rewrite drops or the reader refuses. A tab trust of a
  /// folder and then an outside-a-tab trust of a folder inside it leave the second within the
  /// first by its names, so the policy that the writer made reads back whole. The same holds when
  /// the list gained a place or the record names one this build does not know.
  func testAnOutsideATabFolderWithinATabFolderReadsBackWhole() throws {
    let tab = talks("/Users/pat/talks", recorded: ["documents", "future-thing"])
    let outside = talks("/Users/pat/talks/a")
    let first = policy([tab])
    let second = policy([outside], external: [outside])

    let folded = ControllerPolicy(
      selector: first.selector, name: "Presenter",
      scopes: PermissionContainment.merged(first.scopes, with: second.scopes, protected: list),
      approved: "2026-12-01T10:00:00Z",
      externalScopes: PermissionContainment.merged(
        first.externalScopes, with: second.externalScopes, protected: list))

    XCTAssertEqual(folded.externalScopes, [outside])
    XCTAssertEqual(folded.scopes, [tab, outside])

    let document = try ControllerPolicyFile.read(Data(ControllerPolicyFile.encode([folded])))

    XCTAssertEqual(document.policies, [folded])
    XCTAssertEqual(document.kept, [])

    let stray = policy([tab], external: [talks("/Users/pat/elsewhere")])

    XCTAssertEqual(stray.externalScopes, [], "an outside-a-tab folder outside every scope stayed")
  }
}
