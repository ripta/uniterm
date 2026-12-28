import Darwin
import Foundation
import HelperHost
import XCTest

@testable import TextViewerApplet

/// A decode whose helper does not go when it is told to, as one stuck in the kernel does not.
@MainActor
final class DocumentHelperExitTests: XCTestCase {
  private func job(_ body: String, reaping: HelperReaping) throws -> (
    DocumentHelperJob, OpenedDocumentFile
  ) {
    let scratch = try Scratch(self)
    let script = try scratch.write("helper", Data("#!/bin/sh\n\(body)\n".utf8))

    chmod(script.path, 0o755)

    var settings = Harness.settings(location: HelperLocation(url: script))

    settings.reaping = reaping

    let file = try scratch.write("a.rtf", Data("{\\rtf1 a}".utf8))

    return (
      DocumentHelperJob(settings: settings), try OpenedDocumentFile.open(path: file.path).get()
    )
  }

  private func reapAtEnd(_ pid: pid_t) {
    addTeardownBlock {
      var status: Int32 = 0

      waitpid(pid, &status, 0)
    }
  }

  /// Catches a cancel that waits for a helper to exit, which may be never.
  func testACancelReturnsThoughTheHelperNeverExits() async throws {
    let (job, file) = try job("exec /bin/sleep 30", reaping: HelperReaping(reap: { _ in nil }))
    let finished = Task { @MainActor in await job.run(kind: .rtf, file: file) }

    while job.processID == nil { await Task.yield() }

    reapAtEnd(try XCTUnwrap(job.processID))
    job.cancel()

    let result = await finished.value

    XCTAssertEqual(result.failure, .cancelled)
  }

  /// Catches a helper that is gone but not reaped leaving the decode to wait for good.
  func testAHelperWhoseExitIsSlowEndsTheDecode() async throws {
    let child = HeldChild()
    let (job, file) = try job("exit 0", reaping: child.reaping)

    addTeardownBlock { child.reap() }

    let result = await job.run(kind: .rtf, file: file)

    XCTAssertEqual(result.failure, .helper(.crashed("The document reader stopped.")))
  }
}

/// A child whose reap is held back, remembered so the test can reap it. A child left unreaped would
/// fail a later test that counts the process's children.
private final class HeldChild: @unchecked Sendable {
  private let lock = NSLock()
  private var pid: pid_t?

  var reaping: HelperReaping {
    HelperReaping(
      reap: { pid in
        self.lock.withLock { self.pid = pid }

        return nil
      }, exitDelay: .milliseconds(1))
  }

  func reap() {
    guard let pid = lock.withLock({ self.pid }) else { return }

    var status: Int32 = 0

    waitpid(pid, &status, 0)
  }
}

extension Result {
  fileprivate var failure: Failure? {
    if case .failure(let failure) = self { return failure }

    return nil
  }
}
