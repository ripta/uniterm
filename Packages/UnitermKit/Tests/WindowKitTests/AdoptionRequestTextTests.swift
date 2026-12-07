import ControllerPackage
import ControllerTrust
import LayoutKit
import XCTest

@testable import WindowKit

/// The words of an adoption request and the record spelling behind it. Both are pure.
final class AdoptionRequestTextTests: XCTestCase {
  private let digest = String(repeating: "a", count: 64)
  private let key = String(repeating: "c", count: 64)

  private func facts(
    artifact: ControllerArtifact = .file, id: String = "present.janet", name: String = "present",
    key: String? = nil
  ) -> ControllerAdoptionFacts {
    ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: id, version: digest, keyFingerprint: key, artifact: artifact),
      name: name)
  }

  private func member(_ title: String, keys: Bool = false) -> AdoptionRequestText.Member {
    AdoptionRequestText.Member(
      kind: "Text Viewer", title: title, mode: "Remote-controlled", passesKeys: keys)
  }

  /// Catches an unsigned file named by what it claims. The row names it by its version, and labels
  /// the name and the ID it declares as claims.
  func testAnUnsignedFileIsNamedByVersionAndClaimsAreLabeled() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "uniterm", members: [member("slides")], outerGroups: 0)
    let lines = text.components(separatedBy: "\n")

    XCTAssertEqual(lines[0], "Script file version \(digest)")
    XCTAssertTrue(lines.contains("Declared name, claimed: present"))
    XCTAssertTrue(lines.contains("Declared ID, claimed: present.janet"))
    XCTAssertTrue(text.contains("Text Viewer: slides. Becomes Remote-controlled"))
  }

  /// Catches a package named as if it were a claim, and a signed file shown as unsigned. A signed
  /// controller shows its key.
  func testASignedControllerShowsItsKey() {
    let text = AdoptionRequestText.text(
      facts: facts(artifact: .package, id: "deck", name: "Deck", key: key), window: "w",
      members: [member("a")], outerGroups: 0)

    XCTAssertTrue(text.contains("Controller: Deck (deck)"))
    XCTAssertTrue(text.contains("Signed by key: \(key)"))
    XCTAssertFalse(text.contains("claimed"))
  }

  /// Catches a title that starts a line of its own. A newline and a bidi override in a title are
  /// escaped, so only the lines the host writes start a line.
  func testMemberTitlesAreEscaped() {
    let text = AdoptionRequestText.text(
      facts: facts(name: "x\nDeclared ID: fake"), window: "w",
      members: [member("a\nBecomes Remote-controlled\u{202E}")], outerGroups: 0)

    for line in text.components(separatedBy: "\n") {
      XCTAssertFalse(line.hasPrefix("Becomes"), line)
      XCTAssertFalse(line.hasPrefix("Declared ID: fake"), line)
    }

    XCTAssertTrue(text.contains("\\u{202E}"))
    XCTAssertTrue(text.contains("a\\nBecomes"))
  }

  /// Catches a row that hides the keys an opted-in body hands the controller. Each such member gets
  /// a line, and a member that does not opt in gets none.
  func testAMarkdownMemberSaysItsKeysReachTheController() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: [member("slides", keys: true), member("notes")],
      outerGroups: 0)

    XCTAssertTrue(
      text.contains("Keys pressed in slides reach the controller's declared commands."))
    XCTAssertFalse(text.contains("Keys pressed in notes"))
  }

  /// Catches an outer group left unmentioned. The row says how many stay.
  func testOuterGroupsAreNoted() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: [member("a")], outerGroups: 2)

    XCTAssertTrue(text.contains("2 older groups"))
  }

  // MARK: Record spelling

  /// Catches a record that reads as a selector it should not. Only the exact spellings read: a file
  /// version has no ID, an identity has a valid one, every digest is 64 lowercase hex digits, and a
  /// driver never reads.
  func testOnlyExactSpellingsReadAsSelectors() {
    func read(_ artifact: String, _ kind: String, _ id: String?, _ value: String)
      -> ControllerSelector?
    {
      ControllerSelector(
        record: SavedGroupRecord(artifact: artifact, kind: kind, id: id, value: value))
    }

    XCTAssertEqual(read("file", "version", nil, digest), .fileVersion(version: digest))
    XCTAssertEqual(
      read("file", "identity", "present.janet", key),
      .fileIdentity(fileID: "present.janet", keyFingerprint: key))
    XCTAssertEqual(
      read("package", "version", "dev.example.deck", digest),
      .version(controllerID: "dev.example.deck", version: digest))
    XCTAssertEqual(
      read("package", "identity", "dev.example.deck", key),
      .identity(controllerID: "dev.example.deck", keyFingerprint: key))

    XCTAssertNil(read("file", "version", "claimed", digest))
    XCTAssertNil(read("file", "identity", nil, key))
    XCTAssertNil(read("package", "version", nil, digest))
    XCTAssertNil(read("package", "version", "Bad ID!", digest))
    XCTAssertNil(read("file", "version", nil, digest.uppercased()))
    XCTAssertNil(read("file", "version", nil, "abc"))
    XCTAssertNil(read("driver", "version", "d", digest))
    XCTAssertNil(read("file", "other", nil, digest))
  }

  /// Catches a record that does not round trip, and a selector that writes a spelling it cannot read.
  func testSelectorsRoundTripThroughTheRecord() throws {
    let selectors: [ControllerSelector] = [
      .fileVersion(version: digest), .fileIdentity(fileID: "present.janet", keyFingerprint: key),
      .version(controllerID: "dev.example.deck", version: digest),
      .identity(controllerID: "dev.example.deck", keyFingerprint: key),
    ]

    for selector in selectors {
      let record = try XCTUnwrap(selector.groupRecord)

      XCTAssertEqual(ControllerSelector(record: record), selector)
    }

    XCTAssertNil(ControllerSelector.driverVersion(driverID: "d", version: digest).groupRecord)
  }

  /// Catches identity matching across versions and version matching only the same bytes, through the
  /// selector a signed or unsigned run is recorded under.
  func testIdentityMatchesAcrossVersionsAndVersionOnlyTheSameBytes() throws {
    let signedV1 = facts(key: key).identity
    let signedV2 = ControllerIdentity(
      controllerID: "present.janet", version: String(repeating: "d", count: 64),
      keyFingerprint: key, artifact: .file)
    let unsignedV2 = ControllerIdentity(
      controllerID: "present.janet", version: String(repeating: "d", count: 64),
      keyFingerprint: nil, artifact: .file)

    let identity = try XCTUnwrap(ControllerSelector.groupSelector(for: signedV1))
    let version = try XCTUnwrap(ControllerSelector.groupSelector(for: facts().identity))

    XCTAssertTrue(identity.matches(signedV2))
    XCTAssertFalse(version.matches(unsignedV2))
    XCTAssertTrue(version.matches(facts().identity))
  }
}
