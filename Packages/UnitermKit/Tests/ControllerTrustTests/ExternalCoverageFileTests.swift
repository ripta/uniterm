import ControllerPackage
import Foundation
import XCTest

@testable import ControllerTrust

/// The scopes of an approval that also cover a run started outside a tab, and how the policy file
/// spells them. An approval made on a tab run's sheet is written exactly as before, so a build that
/// does not know the member still reads it. One made on an external run's sheet carries the member,
/// which that older build keeps byte for byte and grants nothing from.
final class ExternalCoverageFileTests: XCTestCase {
  private static let digest = String(repeating: "ab", count: 32)

  private static func policy(
    scopes: Set<ControllerPermission> = [.paneControl, .clipboardRead],
    external: Set<ControllerPermission> = []
  ) -> ControllerPolicy {
    ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.external", version: digest),
      name: "Fixture", scopes: scopes, approved: "2026-11-11T10:00:00Z",
      externalScopes: external)
  }

  /// Catches a coverage that is lost in a save, widened on the way back, or that grows an approval
  /// made on a tab run's sheet. The external scopes read back as written, and a policy with none
  /// has none.
  func testExternalScopesRoundTripAndAreNeverAddedToATabApproval() throws {
    let covering = Self.policy(external: [.paneControl])
    let back = try ControllerPolicyFile.decode(ControllerPolicyFile.encode([covering]))

    XCTAssertEqual(back, [covering])
    XCTAssertEqual(back.first?.externalScopes, [.paneControl])
    XCTAssertTrue(back.first?.coversExternal == true)
    XCTAssertEqual(back.first?.uncoveredExternal([.paneControl, .clipboardRead]), [.clipboardRead])
    XCTAssertEqual(back.first?.uncovered([.paneControl, .clipboardRead]), [])

    let tabOnly = Self.policy()

    XCTAssertFalse(tabOnly.coversExternal)
    XCTAssertEqual(tabOnly.uncoveredExternal([.paneControl]), [.paneControl])
  }

  /// Catches an entry with no external coverage that is written with the new member, which would
  /// make a build that does not know it keep the entry unread and lose the user's tab trust. The
  /// bytes are the format an earlier build wrote, and an entry with coverage differs by one
  /// member only.
  func testAnEntryWithNoCoverageIsWrittenWithoutTheMember() throws {
    let plain = String(decoding: ControllerPolicyFile.encode([Self.policy()]), as: UTF8.self)
    let covering = String(
      decoding: ControllerPolicyFile.encode([Self.policy(external: [.paneControl])]),
      as: UTF8.self)

    let golden = """
      {
        "format": 3,
        "policies": [
          {
            "approved": "2026-11-11T10:00:00Z",
            "artifact": "package",
            "name": "Fixture",
            "scopes": [
              {
                "edition": 0,
                "kind": "pane-control"
              },
              {
                "edition": 0,
                "kind": "clipboard-read"
              }
            ],
            "selector": {
              "controller": "dev.uniterm.fixture.external",
              "kind": "version",
              "version": "\(Self.digest)"
            }
          }
        ]
      }

      """

    XCTAssertEqual(plain, golden)
    XCTAssertFalse(plain.contains("\"external\": ["))
    XCTAssertTrue(covering.contains("\"external\": ["))

    let member = """
            "external": [
              {
                "edition": 0,
                "kind": "pane-control"
              }
            ],

      """

    XCTAssertEqual(covering.replacingOccurrences(of: member, with: ""), golden)
  }

  /// Catches an external scope that the approval's own scopes do not hold, which would let a run
  /// outside a tab use a power no sheet approved. The entry is one this build cannot read, so it is
  /// kept and grants nothing. A scope listed twice is refused the same way.
  func testAnExternalScopeOutsideTheScopesMakesTheEntryUnreadable() throws {
    func entry(external: String) -> Data {
      Data(
        """
        {"format": 3, "policies": [{"approved": "2026-11-11T10:00:00Z", "artifact": "package", \
        "external": \(external), "name": "Fixture", \
        "scopes": [{"edition": 0, "kind": "pane-control"}], \
        "selector": {"controller": "dev.uniterm.fixture.external", "kind": "version", \
        "version": "\(Self.digest)"}}]}
        """.utf8)
    }

    let held = try ControllerPolicyFile.read(
      entry(external: #"[{"edition": 0, "kind": "pane-control"}]"#))

    XCTAssertEqual(held.policies.first?.externalScopes, [.paneControl])

    for bad in [
      #"[{"edition": 0, "kind": "clipboard-read"}]"#,
      #"[{"edition": 0, "kind": "pane-control"}, {"edition": 0, "kind": "pane-control"}]"#,
      #""yes""#,
    ] {
      let document = try ControllerPolicyFile.read(entry(external: bad))

      XCTAssertEqual(document.policies, [], bad)
      XCTAssertEqual(document.kept.count, 1, bad)
    }
  }

  /// Catches a save that rewrites an entry a build cannot read. Such a build sees the member it
  /// does not know as an unknown field, keeps the entry, and writes it back byte for byte. This
  /// build's reader does the same for any entry with an unknown member, which stands in for it.
  func testAnEntryAnOlderBuildCannotReadSurvivesASaveByteForByte() throws {
    let text = """
      {"approved": "2026-11-11T10:00:00Z", "artifact": "package", "extern": [{"edition": 0, \
      "kind": "pane-control"}], "name": "Fixture", "scopes": [{"edition": 0, \
      "kind": "pane-control"}], "selector": {"controller": "dev.uniterm.fixture.external", \
      "kind": "version", "version": "\(Self.digest)"}}
      """
    let file = Data("{\"format\": 3, \"policies\": [\(text)]}\n".utf8)
    let document = try ControllerPolicyFile.read(file)

    XCTAssertEqual(document.kept.map { String(decoding: $0.bytes, as: UTF8.self) }, [text])

    let written = ControllerPolicyFile.encode(
      document.policies + [Self.policy()], kept: document.kept, members: document.members)

    XCTAssertTrue(String(decoding: written, as: UTF8.self).contains(text))
  }
}
