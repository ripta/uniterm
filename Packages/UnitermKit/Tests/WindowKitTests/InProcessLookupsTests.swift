import Darwin
import SourceAccess
import SourceTestSupport
import XCTest

/// Catches a test double that keeps its helper's socket after its open. The package's tests share one
/// process, which would hold each socket until a later test found no descriptor left.
final class InProcessLookupsTests: XCTestCase {
  func testAnOpenOverTheDoublesLeavesNoHelperSocketOpen() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-doubles-\(UUID().uuidString)")
    let file = folder.appendingPathComponent("a.txt")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("a".utf8).write(to: file)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let scope = try ReadScope(approved: [folder.path])
    let protected = ProtectedLocations(home: folder.path + "/home")
    let before = openSockets()

    for _ in 0..<20 {
      _ = await FolderAccess.testing().scoped(file.path, scope, protected, nil, SourceAsk())
      _ = scopedOpen(file.path, in: scope)
    }

    // A helper's threads close their ends once its pool has ended it.
    let deadline = ContinuousClock.now + .seconds(20)

    while openSockets() > before + 4, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertLessThanOrEqual(openSockets(), before + 4)
  }

  private func openSockets() -> Int {
    (0..<getdtablesize()).count { descriptor in
      var status = stat()

      return fstat(descriptor, &status) == 0 && status.st_mode & S_IFMT == S_IFSOCK
    }
  }
}
