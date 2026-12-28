import Darwin
import Foundation
import ImageTestSupport
import LookupWire
import SourceTestSupport
import XCTest

@testable import ImageViewerModel

/// A load whose stored path could not be checked.
final class UncheckedSourceTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = try ImageFixtures.makeFolder()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  /// This Mac's disk, with one path that cannot be checked.
  private func sources(stalled: String) -> SourceResolver {
    let real = SourceLookups.testing()

    return SourceResolver(
      lookups: SourceLookups(
        look: { path, ask in
          path == stalled ? .unchecked("The drive did not answer.") : await real.look(path, ask)
        },
        follow: real.follow, make: real.make, watching: real.watching, folders: real.folders))
  }

  private func load(
    _ file: URL, bookmark: Data? = nil, source: SourceFile? = nil
  ) async -> Result<LoadedSource, SourceLoadFailure> {
    await SourceLoader.load(
      path: file.path, bookmark: bookmark, storedKind: .file,
      wanted: WantedImage(name: "c.png", modified: nil), sort: .name,
      types: SupportedImageTypes(), source: source, sources: sources(stalled: file.path))
  }

  /// Catches an image guessed from the old folder for a file that may well be where it was.
  func testNoSiblingStandsInForAFileThatCouldNotBeChecked() async throws {
    let stored = try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    try ImageFixtures.write(ImageFixtures.png(), named: "c.png", in: folder)

    guard case .failure(.unchecked) = await load(stored) else {
      return XCTFail("a file that could not be checked was stood in for")
    }
  }

  /// Catches a stored bookmark dropped for a file that was handed over open while its path could
  /// not be checked.
  func testAHandedFileKeepsTheBookmarkThatCouldNotBeChecked() async throws {
    let file = try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    let bookmark = try file.bookmarkData()
    let source = SourceFile(file) { _ in
      let descriptor = Darwin.open(file.path, O_RDONLY)
      var info = stat()

      try XCTSkipIf(fstat(descriptor, &info) != 0)

      let identity = FileIdentity(info)

      return CheckedFile(
        file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
    }

    let loaded = try await load(file, bookmark: bookmark, source: source).get()

    XCTAssertEqual(loaded.resolved.bookmark, bookmark)
  }

  /// Catches a URL built for a path that could not be checked in a way that looks at it again.
  func testAHandedFileThatCouldNotBeCheckedIsNotAskedWhatItsPathHolds() async throws {
    let file = try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    let source = SourceFile(file) { _ in
      let descriptor = Darwin.open(file.path, O_RDONLY)
      var info = stat()

      try XCTSkipIf(fstat(descriptor, &info) != 0)

      let identity = FileIdentity(info)

      try FileManager.default.removeItem(at: file)
      try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

      return CheckedFile(
        file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
    }

    let loaded = try await load(file, source: source).get()

    XCTAssertFalse(loaded.resolved.file.hasDirectoryPath)
  }
}
