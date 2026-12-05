import ControllerPackage
import ControllerTestSupport
import Foundation
import SourceAccess
import XCTest

@testable import ControllerTrust

/// A verified driver package's remembered approvals: what names one, what it may hold, how it is
/// read back, and that it never covers a controller run or a script file.
final class DriverPolicyTests: XCTestCase {
  private var folder: URL!

  private static let id = "dev.uniterm.fixture.driver"
  private static let version = String(repeating: "ab", count: 32)
  private static let key = String(repeating: "cd", count: 32)

  override func setUpWithError() throws {
    folder = try ControllerFixtures.temporaryFolder().appendingPathComponent("controllers")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func driver(
    _ scopes: Set<ControllerPermission>,
    selector: ControllerSelector = .driverVersion(driverID: id, version: version)
  ) -> ControllerPolicy {
    ControllerPolicy(
      selector: selector, name: "Fixture", scopes: scopes, approved: "2026-12-05T10:00:00Z")
  }

  private func reads(_ directories: [String]) throws -> ControllerPermission {
    .pathRead(try ReadScope(approved: directories))
  }

  private func identity(
    _ artifact: ControllerArtifact, key: String? = key
  ) -> ControllerIdentity {
    ControllerIdentity(
      controllerID: Self.id, version: Self.version, keyFingerprint: key, artifact: artifact)
  }

  /// Catches a selector that covers a run of another kind. A driver approval, a controller
  /// approval, and a script file approval share an ID and a key and never match each other.
  func testASelectorMatchesOnlyRunsOfItsOwnKind() {
    let selectors: [(ControllerSelector, ControllerArtifact)] = [
      (.driverVersion(driverID: Self.id, version: Self.version), .driver),
      (.driverIdentity(driverID: Self.id, keyFingerprint: Self.key), .driver),
      (.version(controllerID: Self.id, version: Self.version), .package),
      (.identity(controllerID: Self.id, keyFingerprint: Self.key), .package),
      (.fileIdentity(fileID: Self.id, keyFingerprint: Self.key), .file),
    ]

    for (selector, own) in selectors {
      XCTAssertEqual(selector.artifact, own)

      for artifact in ControllerArtifact.allCases {
        XCTAssertEqual(
          selector.matches(identity(artifact)), artifact == own,
          "\(selector) against a \(artifact) run")
      }
    }

    XCTAssertFalse(
      ControllerSelector.driverIdentity(driverID: Self.id, keyFingerprint: Self.key)
        .matches(identity(.driver, key: String(repeating: "ee", count: 32))),
      "another key is another identity")
    XCTAssertFalse(
      ControllerSelector.driverVersion(driverID: Self.id, version: Self.version)
        .matches(
          ControllerIdentity(
            controllerID: Self.id, version: String(repeating: "ff", count: 32), keyFingerprint: nil,
            artifact: .driver)), "a changed package is another version")
  }

  /// Catches a driver approval that cannot be stored, or one that reads back as another kind. It
  /// holds every power a driver declares, the command declaration included, and writes its kind.
  func testADriverApprovalHoldsEveryDriverPowerAndRoundTrips() throws {
    let scopes: Set<ControllerPermission> = [
      .clipboardRead, .clipboardWrite, .browserNavigation, .paneCapture,
      ControllerPermission(.driverCommands), try reads(["/work/a", "/work/b"]),
    ]

    for selector: ControllerSelector in [
      .driverVersion(driverID: Self.id, version: Self.version),
      .driverIdentity(driverID: Self.id, keyFingerprint: Self.key),
    ] {
      let policies = [driver(scopes, selector: selector)]
      let bytes = ControllerPolicyFile.encode(policies)
      let text = String(decoding: bytes, as: UTF8.self)

      XCTAssertEqual(policies[0].scopes, scopes, "the policy keeps the command declaration")
      XCTAssertEqual(try ControllerPolicyFile.decode(bytes), policies)
      XCTAssertTrue(text.contains("\"artifact\": \"driver\""), text)
      XCTAssertTrue(text.contains("\"driver-commands\""), text)
    }
  }

  /// Catches a controller entry that holds a driver's command declaration, or a driver entry that
  /// holds a controller's power. Each is an entry this build cannot read, kept as written.
  func testEachKindOfEntryRefusesThePowersOfTheOther() throws {
    let good = String(
      decoding: ControllerPolicyFile.encode([driver([.clipboardRead])]), as: UTF8.self)
    let controller = String(
      decoding: ControllerPolicyFile.encode([
        ControllerPolicy(
          selector: .version(controllerID: Self.id, version: Self.version), name: "Fixture",
          scopes: [.clipboardRead], approved: "2026-12-05T10:00:00Z")
      ]), as: UTF8.self)

    let driverWithPaneControl = good.replacingOccurrences(
      of: "\"kind\": \"clipboard-read\"", with: "\"kind\": \"pane-control\"")
    let controllerWithCommands = controller.replacingOccurrences(
      of: "\"kind\": \"clipboard-read\"", with: "\"kind\": \"driver-commands\"")
    let driverWithFolder = good.replacingOccurrences(
      of: "\"kind\": \"clipboard-read\"",
      with: "\"kind\": \"input-folder\", \"folder\": \"/a\", \"recorded\": []")

    for text in [driverWithPaneControl, controllerWithCommands, driverWithFolder] {
      let document = try ControllerPolicyFile.read(Data(text.utf8))

      XCTAssertEqual(document.policies, [], text)
      XCTAssertEqual(document.kept.count, 1, text)
    }
  }

  /// Catches an approval of more folders than one descriptor declares that moves the whole file
  /// aside. Starting folders add up over runs, so a driver approval holds more than 32.
  func testAnApprovalOfMoreThan32FoldersReadsBackAndTheFileStaysPut() throws {
    let directories = (0..<(ReadScope.maxDirectories + 8)).map { "/work/\($0)" }
    let policy = driver([try reads(directories)])
    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [policy] }

    let state = store.read()

    XCTAssertEqual(state.policies, [policy])
    XCTAssertEqual(state.unreadable, 0)
    XCTAssertTrue(state.writable)
    XCTAssertNil(state.notice)
    XCTAssertEqual(store.keptAsideFiles, [], "the file was not moved aside")
  }

  /// Catches a remembered starting folder that covers a protected location only because it holds
  /// the home folder, and a scope that does not cover a sibling folder or a different driver kind.
  func testAScopeHoldingHomeDoesNotCoverAProtectedLocation() throws {
    let home = NSHomeDirectory()
    let policy = driver([try reads([home])])

    XCTAssertEqual(policy.uncovered([try reads([home + "/work/project"])]), [])

    for protected in ["Documents", "Documents/x", "Desktop"] {
      let asked = try reads([home + "/" + protected])

      XCTAssertEqual(policy.uncovered([asked]), [asked], "\(protected) asks")
    }

    let both = driver([try reads([home, home + "/Documents"])])

    XCTAssertEqual(both.uncovered([try reads([home + "/Documents/x"])]), [])
  }

  /// Catches a controller entry and a driver entry of one ID that collapse into one, which would
  /// let editing one role's powers touch the other's. They read back as two entries.
  func testAControllerAndADriverEntryOfOneIDAreTwoEntries() throws {
    let controller = ControllerPolicy(
      selector: .version(controllerID: Self.id, version: Self.version), name: "Fixture",
      scopes: [.paneControl], approved: "2026-12-05T10:00:00Z")
    let remembered = driver([.clipboardRead])
    let both = try ControllerPolicyFile.decode(
      ControllerPolicyFile.encode([controller, remembered]))

    XCTAssertEqual(Set(both), [controller, remembered])
    XCTAssertEqual(Set(both.map(\.selector.artifact)), [.package, .driver])
  }
}
