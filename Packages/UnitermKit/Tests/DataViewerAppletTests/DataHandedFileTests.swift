import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

@testable import DataViewerApplet

/// The file a table's tab was handed, once another file takes the tab.
@MainActor
final class DataHandedFileTests: XCTestCase {
  /// Catches a tab that holds on to the file of the load another one replaced, and with it one of
  /// the few places for files that are held open.
  func testAFileThatCommitsBesideAnUnreadOneGivesItsPlaceBack() async throws {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-handed-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

    let first = directory.appendingPathComponent("first.csv")
    let second = directory.appendingPathComponent("second.csv")
    try Data("n\n1\n".utf8).write(to: first)
    try Data("n\n2\n".utf8).write(to: second)

    let files = CheckedFileBudget()

    // The first file's second look answers only after the second file has taken the tab.
    let (entered, entering) = AsyncStream.makeStream(of: Void.self)
    let (answers, answer) = AsyncStream.makeStream(of: Void.self)
    let (returned, returning) = AsyncStream.makeStream(of: Void.self)
    // The source is kept by the applet alone, so what it holds goes when the applet lets it go.
    let applet = try DataViewerApplet.opening(
      SourceFile(first, budget: files) { _ in
        entering.yield()

        for await _ in answers { break }

        defer { returning.yield() }

        return try Self.checked(first)
      }, startDirectory: directory.path, directories: DirectoryResolver.testing(),
      sources: .testing())
    applet.host = RecordingHost()
    addTeardownBlock { @MainActor in applet.close() }

    for await _ in entered { break }

    try await applet.replaceSource(withSent: second, startDirectory: directory.path).value

    XCTAssertNil(applet.selected.source)

    answer.yield()
    for await _ in returned { break }

    // The look keeps its file just after it returns, off the main thread. Nothing says when.
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertEqual(files.held, 0)
  }

  private nonisolated static func checked(_ url: URL) throws -> CheckedFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)
    var info = stat()
    try XCTSkipIf(fstat(descriptor, &info) != 0)

    let identity = FileIdentity(info)

    return CheckedFile(
      file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
  }
}
