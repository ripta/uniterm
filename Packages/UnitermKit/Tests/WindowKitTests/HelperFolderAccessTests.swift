import Darwin
import Foundation
import ImageViewerModel
import LookupPool
import LookupTestSupport
import SourceAccess
import XCTest

@testable import WindowKit

/// The folder access a viewer has, over real lookup helpers. Each test says what a helper answers
/// for a folder that was renamed, removed, or replaced, which a stand-in could get wrong.
final class HelperFolderAccessTests: XCTestCase {
  private var base = ""
  private var path: String { base + "/pics" }

  override func setUp() async throws {
    base = try scratchFolder(self)

    try makeFolder(path)
    try write("a.png", "alpha")
  }

  private func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  private func write(_ name: String, _ text: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path + "/" + name))
  }

  private func rename() throws {
    try FileManager.default.moveItem(atPath: path, toPath: base + "/away")
  }

  private func access() -> FolderAccess {
    HelperFolderAccess.over(liveLookupPool())
  }

  private func folder(_ access: FolderAccess) async throws -> SourceFolder {
    let opening = try await access.open(path, SourceAsk()).get()

    XCTAssertTrue(opening.isFolder)
    XCTAssertNil(opening.file, "a folder's descriptor was kept")

    return SourceFolder(path: path, identity: opening.identity)
  }

  private func listing(_ access: FolderAccess, _ folder: SourceFolder) async -> (
    [String], FolderFailure?
  ) {
    var names: [String] = []
    var failure: FolderFailure?

    for await read in access.list(folder, true, SourceAsk()) {
      switch read {
      case .entries(let entries):
        names += entries.map { String(decoding: $0.name, as: UTF8.self) }

      case .finished: break
      case .failed(let found): failure = found
      }
    }

    return (names, failure)
  }

  private func member(_ result: Result<PathOpening, FolderFailure>) -> String {
    switch result {
    case .success(let opening): return opening.file == nil ? "no file" : "a file"
    case .failure(.replaced): return "replaced"
    case .failure(.access(.missing)): return "missing"
    case .failure(.access(let error)): return "\(error)"
    }
  }

  /// Catches a file, or a folder, or a name that is not there, answered as something else.
  func testAPathOpensAsWhatItIs() async throws {
    let access = access()
    let opened = try await access.open(path + "/a.png", SourceAsk()).get()

    XCTAssertFalse(opened.isFolder)
    XCTAssertNotNil(opened.file)
    XCTAssertEqual(opened.size, 5)

    let missing = await access.open(path + "/gone.png", SourceAsk())

    guard case .failure(.missing) = missing else { return XCTFail("\(missing)") }
  }

  /// Catches a member of a folder that is gone read as a file that vanished from it.
  func testAMemberOfARenamedRemovedOrReplacedFolderSaysSo() async throws {
    let access = access()
    let listed = try await folder(access)

    var found = member(await access.openMember(listed, "a.png", SourceAsk()))
    XCTAssertEqual(found, "a file")

    found = member(await access.openMember(listed, "gone.png", SourceAsk()))
    XCTAssertEqual(found, "missing")

    try rename()

    found = member(await access.openMember(listed, "a.png", SourceAsk()))
    XCTAssertEqual(found, "replaced", "renamed")

    try makeFolder(path)
    try write("a.png", "other")

    found = member(await access.openMember(listed, "a.png", SourceAsk()))
    XCTAssertEqual(found, "replaced", "another folder at the path")

    try FileManager.default.removeItem(atPath: path)

    found = member(await access.openMember(listed, "a.png", SourceAsk()))
    XCTAssertEqual(found, "replaced", "removed")
  }

  /// Catches a listing that reads another folder, or a removed one, as the listed one.
  func testAListingOfARenamedOrReplacedFolderSaysSo() async throws {
    let access = access()
    let listed = try await folder(access)

    var (names, failure) = await listing(access, listed)
    XCTAssertEqual(names, ["a.png"])
    XCTAssertNil(failure)

    try rename()

    (names, failure) = await listing(access, listed)
    XCTAssertEqual(names, [])
    XCTAssertEqual(failure, .replaced, "renamed")

    try makeFolder(path)

    (names, failure) = await listing(access, listed)
    XCTAssertEqual(failure, .replaced, "another folder at the path")
  }

  /// Catches a program's folder that is renamed or removed read as each of its images vanishing in
  /// turn, whether the scope is the folder itself or one above it.
  func testAProgramsFolderThatIsGoneIsNotAVanishedImage() async throws {
    for scope in ["pics", ""] {
      try? FileManager.default.removeItem(atPath: base + "/away")

      if !FileManager.default.fileExists(atPath: path) {
        try makeFolder(path)
      }

      try write("a.png", "alpha")

      let access = access()
      let read = try ReadScope(approved: [scope.isEmpty ? base : path])
      let opened = try await access.scoped(
        path, read, ProtectedLocations(home: base + "/home"), nil, SourceAsk()
      ).get()
      let folder = try XCTUnwrap(OpenedFolder(scoped: opened, path: path, access: access))

      var found = await folder.openFile(named: "a.png")
      XCTAssertNoThrow(try found.get())

      found = await folder.openFile(named: "gone.png")

      guard case .failure(.access(.missing)) = found else { return XCTFail("\(found)") }

      try rename()

      found = await folder.openFile(named: "a.png")

      guard case .failure(.replaced) = found else { return XCTFail("\(scope): \(found)") }
    }
  }

  /// Catches a member name with a slash before a combining mark sent to a helper as one name.
  func testAMemberNameWithAHiddenSlashIsMissing() async throws {
    try makeFolder(path + "/sub")
    try write("sub/\u{301}c.png", "beta")

    let access = access()
    let listed = try await folder(access)
    let found = member(await access.openMember(listed, "sub/\u{301}c.png", SourceAsk()))

    XCTAssertEqual(found, "missing")
  }
}
