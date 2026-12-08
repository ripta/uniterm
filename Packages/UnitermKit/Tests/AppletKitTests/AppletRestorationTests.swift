import AppKit
import XCTest

@testable import AppletKit

@MainActor
private final class StubApplet: Applet {
  let typeID = "stub"
  let view = NSView()
  let title: String
  let segments: [AppletSegment] = []
  let publishedTabs = AppletTabList(first: AppletTab(id: .make(), title: "Stub"))
  let isRunningSomething = false
  weak var host: (any AppletHost)?

  init(title: String) { self.title = title }

  func start(origin: StartOrigin) {}
  func close() {}
  func focus() {}
  func describe() -> AppletDescription {
    AppletDescription(type: "stub", version: 1, payload: .null)
  }
}

private struct Refused: Error, Equatable {}

private final class Threads: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [Bool] = []

  func add(_ onMain: Bool) {
    lock.lock()
    seen.append(onMain)
    lock.unlock()
  }

  var values: [Bool] {
    lock.lock()
    defer { lock.unlock() }

    return seen
  }
}

/// The paired registration. A step is synchronous, nonisolated, and `Sendable`, so an `async` or
/// main-actor step does not compile. That is the contract, and no test can compile-fail, so these
/// tests cover what the types leave open: where the step runs, and what a failure becomes.
@MainActor
final class AppletRestorationTests: XCTestCase {
  override func setUp() async throws {
    MainThreadDecodeProbe.reset()
  }

  private let sample = AppletDescription(type: "stub", version: 1, payload: .string("T"))

  private func stub(
    step: @escaping @Sendable (AppletDescription) throws -> String = {
      if case .string(let title) = $0.payload { return title }
      return ""
    }
  ) -> AppletRestoration {
    AppletRestoration(typeID: "stub", step: step, build: { StubApplet(title: $0) })
  }

  /// Catches a build that ignores the step's value, and a step that runs only at build.
  func testTheBuildReceivesTheValueTheStepMade() throws {
    let prepared = AppletRestorers([stub()]).prepare(sample)

    XCTAssertEqual(try prepared.build().title, "T")
    XCTAssertEqual(prepared.description, sample)
  }

  /// Catches a step that hops to the main thread. A step run from a background thread must stay
  /// there, and the probe must see no decode on the main thread.
  func testAStepRunsOnTheThreadThatPreparesIt() async throws {
    let threads = Threads()
    let restorers = AppletRestorers([
      stub(step: { _ in
        threads.add(Thread.isMainThread)
        return "T"
      })
    ])

    let prepared = await Task.detached { [sample] in restorers.prepare(sample) }.value

    XCTAssertEqual(threads.values, [false])
    XCTAssertEqual(MainThreadDecodeProbe.count, 0)
    XCTAssertEqual(try prepared.build().title, "T")
  }

  /// Catches a step failure that escapes `prepare` or is lost. The failure reaches the build as
  /// itself, so the host can keep the description's bytes.
  func testAStepThatThrowsFailsTheBuildWithTheSameError() {
    let prepared = AppletRestorers([stub(step: { _ in throw Refused() })]).prepare(sample)

    XCTAssertThrowsError(try prepared.build()) { XCTAssertEqual($0 as? Refused, Refused()) }
  }

  /// Catches a type with no registration that crashes or builds something. It fails as unsupported.
  func testAnUnregisteredTypeFailsAsUnsupported() {
    let other = AppletDescription(type: "other", version: 1, payload: .null)
    let prepared = AppletRestorers([stub()]).prepare(other)

    XCTAssertThrowsError(try prepared.build()) {
      guard case .unsupported? = $0 as? AppletRestoreError else {
        return XCTFail("expected unsupported: \($0)")
      }
    }
  }

  /// Catches `adding` that drops the earlier registrations.
  func testAddingKeepsTheEarlierRegistrations() throws {
    let more = AppletRestoration(
      typeID: "second", step: { _ in 0 }, build: { _ in StubApplet(title: "second") })

    let restorers = AppletRestorers([stub()]).adding(more)

    XCTAssertEqual(
      try restorers.prepare(AppletDescription(type: "second", version: 1, payload: .null)).build()
        .title, "second")
    XCTAssertEqual(try restorers.prepare(sample).build().title, "T")
  }
}
