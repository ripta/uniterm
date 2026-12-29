import Darwin
import Foundation
import HelperHost
import ProcessTestSupport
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

  /// Catches a cancel that waits for a helper to exit, which may be never.
  func testACancelReturnsThoughTheHelperNeverExits() async throws {
    let held = HeldReaping()

    addTeardownBlock { held.release() }

    let (job, file) = try job("exec /bin/sleep 30", reaping: held.reaping())
    let finished = Task { @MainActor in await job.run(kind: .rtf, file: file) }

    while job.processID == nil { await Task.yield() }

    job.cancel()

    let result = await finished.value

    XCTAssertEqual(result.failure, .cancelled)
  }

  /// Catches a helper that is gone but not reaped leaving the decode to wait for good.
  func testAHelperWhoseExitIsSlowEndsTheDecode() async throws {
    let held = HeldReaping()

    addTeardownBlock { held.release() }

    let (job, file) = try job("exit 0", reaping: held.reaping(exitDelay: .milliseconds(1)))

    let result = await job.run(kind: .rtf, file: file)

    XCTAssertEqual(result.failure, .helper(.crashed("The document reader stopped.")))
  }
}

extension Result {
  fileprivate var failure: Failure? {
    if case .failure(let failure) = self { return failure }

    return nil
  }
}
