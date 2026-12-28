import ControllerPackage
import ControllerTrust
import Foundation
import SourceAccess
import XCTest

@testable import ScriptHost

/// The live driver policy against reads that finish late and against changes another process made.
@MainActor
final class DriverTrustLookupTests: XCTestCase {
  private var directory: URL!
  private var store: ControllerTrustStore!

  private let identity = DriverTrust.identity(
    id: "dev.uniterm.fixture.lookup", version: String(repeating: "ab", count: 32),
    keyFingerprint: nil)

  private let power = ControllerPermission.clipboardWrite

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-lookup-\(UUID().uuidString.prefix(8))", isDirectory: true)
    store = ControllerTrustStore(directory: directory)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  /// A lookup of a power that names no folder, so it asks about none.
  private func look(_ trust: DriverTrust) async -> DriverTrustLookup {
    await trust.lookUp(
      declared: [power], for: identity, found: [:], trace: { _ in .gone },
      resolve: { _ in .gone })
  }

  private var approval: ControllerPolicy {
    ControllerPolicy(
      selector: .driverVersion(driverID: identity.controllerID, version: identity.version),
      name: "Lookup", scopes: [power], approved: "2026-12-05T10:00:00Z",
      versionOf: identity.controllerID)
  }

  /// Catches a lookup that adopts the disk state it read before a revoke and so grants the revoked
  /// approval again. The reader stalls after it read the approval. The revoke adopts the empty
  /// list. The lookup then finishes, and the approval must stay gone.
  func testALookupThatReadBeforeARevokeDoesNotGrantTheApprovalAgain() async throws {
    let approval = self.approval
    try store.update { $0 + [approval] }

    let read = expectation(description: "the lookup read the approval")
    let gate = DispatchSemaphore(value: 0)
    let trust = DriverTrust(
      store: store,
      reader: { store in
        let state = store.readSequenced()

        read.fulfill()
        gate.wait()

        return state
      })

    let lookup = Task { await self.look(trust) }

    await fulfillment(of: [read], timeout: 20)

    let revoke = try store.update { _ in [] }

    trust.adopt(revoke.after, sequence: revoke.sequence)
    gate.signal()

    let result = await lookup.value

    XCTAssertEqual(trust.held(among: [power], for: identity), [])
    XCTAssertEqual(result.held, [], "the lookup reports the live policy, not the one it read")
    XCTAssertEqual(result.uncovered, [power])
  }

  /// Catches a lookup that undoes a fresh approval the same way. The stale read held nothing, and
  /// the approval written meanwhile must stay.
  func testALookupThatReadBeforeARememberKeepsTheNewApproval() async throws {
    let read = expectation(description: "the lookup read an empty store")
    let gate = DispatchSemaphore(value: 0)
    let trust = DriverTrust(
      store: store,
      reader: { store in
        let state = store.readSequenced()

        read.fulfill()
        gate.wait()

        return state
      })

    let lookup = Task { await self.look(trust) }

    await fulfillment(of: [read], timeout: 20)

    let approval = self.approval

    let remember = try store.update { $0 + [approval] }

    trust.adopt(remember.after, sequence: remember.sequence)
    gate.signal()

    _ = await lookup.value

    XCTAssertEqual(trust.held(among: [power], for: identity), [power])
  }

  /// Catches two writes of this process that adopt out of order. The remember's store write lands
  /// first and the revoke's second, but the revoke adopts first. The remember's older snapshot must
  /// not bring the revoked approval back.
  func testAnEarlierWriteThatAdoptsAfterALaterOneChangesNothing() throws {
    let trust = DriverTrust(store: store)
    let approval = self.approval
    let remember = try store.update { $0 + [approval] }
    let revoke = try store.update { _ in [] }

    XCTAssertGreaterThan(revoke.sequence, remember.sequence)

    trust.adopt(revoke.after, sequence: revoke.sequence)
    trust.adopt(remember.after, sequence: remember.sequence)

    XCTAssertEqual(trust.held(among: [power], for: identity), [])
  }

  /// Catches a removal another process made that live runs never hear of. A lookup that adopts a
  /// state without an approval it held tells the observers, and one that loses nothing does not.
  func testALookupThatLosesAnApprovalTellsTheObservers() async throws {
    let approval = self.approval
    try store.update { $0 + [approval] }

    let trust = DriverTrust(store: store)
    var told = 0
    let token = trust.changes.add { told += 1 }

    _ = await look(trust)

    XCTAssertEqual(told, 0, "a first read that only gains an approval is no loss")

    _ = await look(trust)

    XCTAssertEqual(told, 0, "an unchanged read is no loss")
    XCTAssertEqual(trust.held(among: [power], for: identity), [power])

    try store.update { _ in [] }

    let result = await look(trust)

    XCTAssertEqual(told, 1)
    XCTAssertEqual(result.held, [])
    XCTAssertEqual(trust.held(among: [power], for: identity), [])

    withExtendedLifetime(token) {}
  }
}
