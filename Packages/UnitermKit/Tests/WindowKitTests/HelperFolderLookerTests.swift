import Darwin
import DirectoryTestSupport
import HelperHost
import LookupPool
import LookupTestSupport
import LookupWire
import XCTest

@testable import WindowKit

/// Folder checks through a real pool in front of a fake helper.
final class HelperFolderLookerTests: XCTestCase {
  private func resolver(over pool: LookupPool) -> DirectoryResolver {
    DirectoryResolver(look: HelperFolderLooker.look(over: pool), home: "/synthetic/home")
  }

  /// Catches a helper's answer read as another: a file taken for a folder, a missing path taken for
  /// an unchecked one, and a failed read taken for a missing path, which would send a shell home.
  func testEachAnswerOfTheHelperIsReadAsItIs() async {
    let helper = FakeLookups(
      list: { _, _, _ in 0 },
      info: { path, _ in
        switch path {
        case "/folder": .success(FakeLookups.folder(path))
        case "/file": .success(FakeLookups.found(path, .regularFile))
        case "/gone": .failure(.posix(ENOENT))
        default: .failure(.posix(EIO))
        }
      })
    let resolver = resolver(over: .fake(helper))

    let folder = await resolver.check("/folder")
    XCTAssertEqual(folder, .folder(ResolvedDirectory.testing("/folder")))

    let file = await resolver.check("/file")
    XCTAssertEqual(file, .notFolder)

    let gone = await resolver.check("/gone")
    XCTAssertEqual(gone, .notFolder)

    guard case .unchecked(let reason) = await resolver.check("/broken") else {
      return XCTFail("a read that failed was taken for an answer")
    }

    XCTAssertEqual(reason, LookupUnchecked.failed(EIO).message)
    XCTAssertFalse(reason.contains("/broken"))
  }

  /// Catches a helper that cannot start read as a missing folder, or a reason that does not say
  /// what to do about it.
  func testWithNoHelperTheReasonNamesARelaunch() async {
    let root = MountedVolume(
      mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
      identifier: 1, isLocal: true)
    let resolver = resolver(over: LookupPool(starter: RefusingStarter(), mounts: { [root] }))

    let found = await resolver.check("/folder", as: .terminal)

    XCTAssertEqual(found, .unchecked(LookupUnchecked.cannotStart.message))
    XCTAssertTrue(LookupUnchecked.cannotStart.message.contains("Relaunch uniterm"))
  }

  /// Catches a terminal's check that waits behind other lookups stuck on the same drive.
  func testATerminalsCheckStartsWhileOtherChecksFillTheDrive() async {
    let release = DispatchSemaphore(value: 0)
    addTeardownBlock { for _ in 0..<16 { release.signal() } }

    let filled = expectation(description: "the other checks fill their places")
    filled.expectedFulfillmentCount = 6
    filled.assertForOverFulfill = false

    let helper = FakeLookups(
      list: { _, _, _ in 0 },
      info: { path, _ in
        if path.hasPrefix("/stuck") {
          filled.fulfill()
          _ = release.wait(timeout: .now() + 30)
        }

        return .success(FakeLookups.folder(path))
      })

    var limits = LookupPoolLimits()
    limits.keptForTerminals = 2

    // No stuck helper is ended within the test, so no place is freed that way.
    limits.stuckAfter = .seconds(3600)

    let root = MountedVolume(
      mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
      identifier: 1, isLocal: true)
    let pool = LookupPool(starter: helper, mounts: { [root] }, limits: limits)
    let resolver = resolver(over: pool)

    let stuck = (0..<limits.callsPerDrive).map { number in
      Task.immediate { await resolver.check("/stuck\(number)") }
    }

    // All but the two places kept for terminals are taken before the terminal asks.
    await fulfillment(of: [filled], timeout: 10)

    let answered = expectation(description: "the terminal's check answered")
    let live = Task {
      let found = await resolver.check("/live", as: .terminal)

      if found == .folder(ResolvedDirectory.testing("/live")) { answered.fulfill() }
    }

    await fulfillment(of: [answered], timeout: 10)

    live.cancel()

    for task in stuck { task.cancel() }
  }
}

/// A starter whose helper never starts.
private struct RefusingStarter: LookupHelperStarting {
  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    throw POSIXError(.ENOENT)
  }
}
