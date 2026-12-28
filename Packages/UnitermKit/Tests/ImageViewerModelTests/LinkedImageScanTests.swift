import ImageTestSupport
import SourceAccess
import SourceTestSupport
import Synchronization
import XCTest

@testable import ImageViewerModel

/// The links of a listed folder, which are looked up apart from the listing.
final class LinkedImageScanTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = try ImageFixtures.makeFolder()

    try ImageFixtures.write(ImageFixtures.png(), named: "a.png", in: folder)
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("sub"), withIntermediateDirectories: false)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func link(_ name: String, to target: String) throws {
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent(name).path, withDestinationPath: target)
  }

  private func opened(_ access: FolderAccess) throws -> OpenedFolder {
    let identity = try XCTUnwrap(FileIdentity.at(path: folder.path))

    return OpenedFolder(SourceFolder(path: folder.path, identity: identity), access: access)
  }

  /// Catches a link listed by what it is named rather than by what it leads to: a folder or nothing
  /// listed as an image, or an image dated by its link.
  func testALinkIsListedByWhatItLeadsTo() async throws {
    let target = folder.appendingPathComponent("a.png").path

    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: target)
    try link("image.png", to: "a.png")
    try link("folder.png", to: "sub")
    try link("broken.png", to: "gone")

    var pace = ScanPace()

    // No wait for a link ends by itself.
    pace.sleep = { _ in try await Task.sleep(for: .seconds(3600)) }

    var images: [ListedImage] = []
    let result = try await opened(.testing()).scan(supporting: SupportedImageTypes(), pace: pace) {
      images.append(contentsOf: $0)
    }

    XCTAssertEqual(result, .success(0))
    XCTAssertEqual(images.map(\.name).sorted(), ["a.png", "image.png"])
    XCTAssertEqual(images.first { $0.name == "image.png" }?.modified, 1000)
  }

  /// Catches one link that never answers, as to a drive that is gone, holding back the whole
  /// listing. It is listed by its name, and its lookup is withdrawn.
  func testALinkThatDoesNotAnswerHoldsBackNoListing() async throws {
    try link("far.png", to: "a.png")

    let gate = LookupGate()
    var access = FolderAccess.testing()

    access.target = { _ in
      await gate.wait()

      return .unchecked
    }

    var pace = ScanPace()

    pace.sleep = { _ in }

    // Without a limit of its own the listing would wait here, and the lookup would not be withdrawn.
    let limit = Task {
      try await Task.sleep(for: .seconds(10))
      await gate.release()
    }

    defer { limit.cancel() }

    var images: [ListedImage] = []
    let result = try await opened(access).scan(supporting: SupportedImageTypes(), pace: pace) {
      images.append(contentsOf: $0)
    }
    let withdrawn = await reached(gate, withdrawn: true)

    XCTAssertEqual(result, .success(0))
    XCTAssertEqual(images.map(\.name).sorted(), ["a.png", "far.png"])
    XCTAssertTrue(withdrawn)
  }

  /// Catches what the listing already knows held back by one link that does not answer, so a small
  /// folder shows nothing until the wait for links has ended.
  func testWhatIsKnownIsDeliveredWhileALinkIsStillBeingLookedUp() async throws {
    try link("far.png", to: "a.png")

    let gate = LookupGate()
    var access = FolderAccess.testing()

    access.target = { _ in
      await gate.wait()

      return .file(FileIdentity(device: 1, inode: 1), modified: 0)
    }

    var pace = ScanPace()
    let hold = Duration.milliseconds(500)

    pace.sleep = { duration in
      if duration == hold { return }

      try await Task.sleep(for: .seconds(3600))
    }

    let limit = Task {
      try await Task.sleep(for: .seconds(10))
      await gate.release()
    }

    defer { limit.cancel() }

    var batches: [[String]] = []
    let result = try await opened(access).scan(supporting: SupportedImageTypes(), pace: pace) {
      batches.append($0.map(\.name))

      Task { await gate.release() }
    }

    XCTAssertEqual(result, .success(0))
    XCTAssertEqual(batches, [["a.png"], ["far.png"]])
  }

  /// Catches a lookup of a link's target made for a folder a program named.
  func testAScopedFolderLooksUpNoLink() async throws {
    try link("image.png", to: "a.png")

    let real = try XCTUnwrap(realpath(folder.path, nil).map { String(cString: $0) })
    let scope = try ReadScope(directories: [real])
    let looked = Mutex(0)
    var access = FolderAccess.testing()

    access.target = { _ in
      looked.withLock { $0 += 1 }

      return .other
    }

    let open = try ScopedOpen.open(path: real, in: scope).get()
    let scoped = try XCTUnwrap(OpenedFolder(scoped: open, path: real, access: access))
    let listed = await scoped.list(supporting: SupportedImageTypes(), sort: .name)

    XCTAssertEqual(try listed.get().map(\.name), ["a.png", "image.png"])
    XCTAssertEqual(looked.withLock { $0 }, 0)
  }
}
