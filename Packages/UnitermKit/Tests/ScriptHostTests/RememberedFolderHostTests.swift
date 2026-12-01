import ControllerPackage
import ControllerTrust
import Foundation
import SourceAccess
import XCTest

@testable import ScriptHost

/// The decisions a remembered input folder adds to admission and to saving trust, without a
/// process or a socket.
final class RememberedFolderHostTests: XCTestCase {
  private let list = ProtectedLocations(home: "/Users/pat")

  private func policy(
    _ scopes: Set<ControllerPermission>, external: Set<ControllerPermission> = []
  ) -> ControllerPolicy {
    ControllerPolicy(
      selector: .fileVersion(version: String(repeating: "ab", count: 32)), name: "Presenter",
      scopes: scopes, approved: "2026-12-01T10:00:00Z", externalScopes: external)
  }

  /// Catches an admission that checks a denial before a covering approval for a run on an input
  /// folder, or one that lets a policy removed during admission admit the run. A removed policy
  /// covers nothing, so the run meets the denial first and a review after. A run with no folder
  /// keeps today's order, a denial before coverage.
  func testTheStartupChecksRunInOrder() {
    func decide(folder: Bool, covered: Bool, removed: Bool, denied: Bool)
      -> ScriptHost
      .StartupDecision
    {
      ScriptHost.startupDecision(
        hasFolder: folder, isCovered: covered, policyRemoved: removed, isDenied: denied)
    }

    XCTAssertEqual(
      decide(folder: true, covered: true, removed: false, denied: true), .admitRemembered)
    XCTAssertEqual(
      decide(folder: true, covered: true, removed: false, denied: false), .admitRemembered)
    XCTAssertEqual(decide(folder: true, covered: true, removed: true, denied: true), .refuseDenied)
    XCTAssertEqual(decide(folder: true, covered: true, removed: true, denied: false), .review)
    XCTAssertEqual(
      decide(folder: true, covered: false, removed: false, denied: true), .refuseDenied)
    XCTAssertEqual(decide(folder: true, covered: false, removed: false, denied: false), .review)

    XCTAssertEqual(
      decide(folder: false, covered: true, removed: false, denied: true), .refuseDenied)
    XCTAssertEqual(
      decide(folder: false, covered: true, removed: false, denied: false), .admitRemembered)
    XCTAssertEqual(decide(folder: false, covered: true, removed: true, denied: false), .review)
    XCTAssertEqual(decide(folder: false, covered: false, removed: false, denied: false), .review)
  }

  /// Catches a policy that grows without bound, and a cap counted before a covering folder
  /// replaces what it covers. A remember that would pass the cap is refused with the policy's
  /// name, and one that replaces folders to stay within it is not.
  func testTheCapIsCountedAfterAReplacement() throws {
    let full = Set(
      (0..<InputFolder.maxRemembered).map {
        ControllerPermission.inputFolder("/synthetic/talks/f\($0)", recorded: [])
      })
    let held = policy(full)
    let another = policy([.inputFolder("/synthetic/other", recorded: [])])
    let covering = policy([.inputFolder("/synthetic/talks", recorded: [])])

    let past = ScriptHost.trusting(another, replacing: [], in: [held], protected: list)

    XCTAssertThrowsError(try ScriptHost.checkFolderCap(of: another, before: [held], after: past)) {
      error in
      guard case .refused(let text)? = error as? ControllerTrustStoreError else {
        return XCTFail("\(error)")
      }

      XCTAssertTrue(text.contains("\"Presenter\""), text)
      XCTAssertTrue(text.contains("Allow Once"), text)
    }

    let replaced = ScriptHost.trusting(covering, replacing: [], in: [held], protected: list)

    XCTAssertNoThrow(try ScriptHost.checkFolderCap(of: covering, before: [held], after: replaced))
    XCTAssertEqual(replaced.first?.inputFolders.map(\.folder), ["/synthetic/talks"])
  }

  /// Catches a remember refused because the policy already holds more folders than the cap, as it
  /// can through folders this build keeps unchanged. A remember that adds no folder is saved, and
  /// one that adds a folder is still refused.
  func testARememberThatAddsNoFolderIsNeverRefusedForTheCap() throws {
    let over = Set(
      (0...InputFolder.maxRemembered + 8).map {
        ControllerPermission.inputFolder("/synthetic/talks/f\($0)", recorded: ["future-thing"])
      })
    let held = policy(over)
    let power = policy([.clipboardRead])
    let again = policy([.inputFolder("/synthetic/talks/f1", recorded: ["future-thing"])])
    let added = policy([.inputFolder("/synthetic/other", recorded: [])])

    for (request, refused) in [(power, false), (again, false), (added, true)] {
      let result = ScriptHost.trusting(request, replacing: [], in: [held], protected: list)
      let check = { try ScriptHost.checkFolderCap(of: request, before: [held], after: result) }

      if refused {
        XCTAssertThrowsError(try check())
      } else {
        XCTAssertNoThrow(try check())
      }
    }
  }

  /// Catches a fold that writes a policy its own reader refuses, which would end the user's
  /// remembered approvals for that file. A tab trust of a folder and then an outside-a-tab trust of
  /// a folder inside it must decode from the policy's own encoding, in either order.
  func testEveryFoldedPolicyDecodesFromItsOwnEncoding() throws {
    let tab = policy([.paneControl, .inputFolder("/synthetic/talks", recorded: ["documents"])])
    let outside = policy(
      [.inputFolder("/synthetic/talks/a", recorded: [])],
      external: [.inputFolder("/synthetic/talks/a", recorded: [])])

    for order in [[tab, outside], [outside, tab]] {
      var stored: [ControllerPolicy] = []

      for added in order {
        stored = ScriptHost.trusting(added, replacing: [], in: stored, protected: list)
      }

      let document = try ControllerPolicyFile.read(Data(ControllerPolicyFile.encode(stored)))

      XCTAssertEqual(document.kept, [])
      XCTAssertEqual(document.policies, stored)
      XCTAssertEqual(stored.first?.externalScopes.count, 1)
    }
  }
}
