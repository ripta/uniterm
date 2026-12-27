import Foundation
import SourceTestSupport
import XCTest

@testable import SourceAccess

/// What the resolver concludes from each answer a lookup can give. The lookups are fakes, since no
/// local disk can be made to stop answering.
final class SourceLookupAnswerTests: XCTestCase {
  private final class Fake: @unchecked Sendable {
    private let lock = NSLock()
    var paths: [String: SourcePathLook] = [:]
    var led: SourceBookmarkLook = .nowhere
    var made: Data? = Data("new".utf8)
    private var followed = 0
    private var makes = 0

    var follows: Int { lock.withLock { followed } }
    var bookmarksMade: Int { lock.withLock { makes } }

    var resolver: SourceResolver {
      SourceResolver(
        lookups: SourceLookups(
          look: { path, _ in self.paths[path] ?? .refused(ENOENT) },
          follow: { _, _, _ in
            self.lock.withLock { self.followed += 1 }

            return self.led
          },
          make: { _, _ in
            self.lock.withLock { self.makes += 1 }

            return self.made
          },
          watching: SourceLookups.testing().watching, folders: .testing()))
    }
  }

  private let stored = Data("stored".utf8)
  private let file = SourcePathLook.there(FileIdentity(device: 1, inode: 2), at: "/a/f")
  private let other = SourcePathLook.there(FileIdentity(device: 1, inode: 3), at: "/a/g")
  private let unchecked = SourcePathLook.unchecked("The drive did not answer.")

  private func found(_ path: String, isInTrash: Bool = false) -> SourceBookmarkLook {
    .found(path, isStale: false, isInTrash: isInTrash)
  }

  private func failure(_ result: Result<ResolvedSource, SourceAccessError>) -> SourceAccessError? {
    guard case .failure(let error) = result else { return nil }

    return error
  }

  /// The bookmark a pane stores for `/a/f` once it has shown it.
  private func renewed(_ fake: Fake) async throws -> Data? {
    let resolved = try await fake.resolver.resolve(path: "/a/f", bookmark: stored).get()

    return await fake.resolver.renewedBookmark(of: resolved)
  }

  /// Catches a path that could not be checked, or one the system refuses, taken for a missing one,
  /// so that the bookmark leads to another file.
  func testOnlyAMissingPathLeadsToTheBookmark() async {
    let couldNot = SourceAccessError.unchecked(path: "/a/f", reason: "The drive did not answer.")
    let answers: [(SourcePathLook, SourceAccessError)] = [
      (unchecked, couldNot),
      (.refused(EACCES), .permissionDenied(path: "/a/f")),
      (.refused(ELOOP), .posix(ELOOP, path: "/a/f")),
    ]

    for (answer, expected) in answers {
      let fake = Fake()
      fake.paths = ["/a/f": answer, "/a/g": other]
      fake.led = found("/a/g")

      let result = await fake.resolver.resolve(path: "/a/f", bookmark: stored)

      XCTAssertEqual(failure(result), expected)
      XCTAssertEqual(fake.follows, 0, "\(answer)")
    }

    for code in [ENOENT, ENOTDIR] {
      let fake = Fake()
      fake.paths = ["/a/f": .refused(code), "/a/g": other]
      fake.led = found("/a/g")

      let result = await fake.resolver.resolve(path: "/a/f", bookmark: stored)

      XCTAssertEqual(try? result.get().movedFrom, "/a/g")
    }
  }

  /// Catches a stored bookmark that is replaced or dropped when nothing is known about what it
  /// names.
  func testABookmarkThatCouldNotBeCheckedIsKept() async throws {
    let notFollowed = Fake()
    notFollowed.paths = ["/a/f": file]
    notFollowed.led = .unchecked("The drive did not answer.")

    let first = try await renewed(notFollowed)

    let notLooked = Fake()
    notLooked.paths = ["/a/f": file, "/a/g": unchecked]
    notLooked.led = found("/a/g")

    let second = try await renewed(notLooked)

    XCTAssertEqual(first, stored)
    XCTAssertEqual(second, stored)
    XCTAssertEqual(notFollowed.bookmarksMade + notLooked.bookmarksMade, 0)
  }

  /// Catches a bookmark of another file that is kept when no new one can be made.
  func testABookmarkOfAnotherFileIsDroppedWhenNoNewOneCanBeMade() async throws {
    let fake = Fake()
    fake.paths = ["/a/f": file, "/a/g": other]
    fake.led = found("/a/g")
    fake.made = nil

    let kept = try await renewed(fake)

    XCTAssertNil(kept)
  }

  /// Catches a stored bookmark dropped when nothing says that it names another file.
  func testABookmarkNotKnownToNameAnotherFileStaysWhenNoNewOneCanBeMade() async throws {
    let leadsNowhere = Fake()
    leadsNowhere.paths = ["/a/f": file]
    leadsNowhere.led = .nowhere
    leadsNowhere.made = nil

    let refused = Fake()
    refused.paths = ["/a/f": file, "/a/g": .refused(EACCES)]
    refused.led = found("/a/g")
    refused.made = nil

    for fake in [leadsNowhere, refused] {
      let kept = try await renewed(fake)

      XCTAssertEqual(kept, stored)
    }
  }

  /// Catches a URL built for a path without its kind being said, which makes the system look at
  /// the path again, on whatever drive holds it.
  func testAResolvedFileIsNotAskedWhetherItIsAFolder() async throws {
    let folder = FileManager.default.temporaryDirectory.path
    let fake = Fake()
    fake.paths = [folder: .there(FileIdentity(device: 1, inode: 2), at: folder)]

    let there = try await fake.resolver.resolve(path: folder, bookmark: nil).get()

    let moved = Fake()
    moved.paths = [folder: .there(FileIdentity(device: 1, inode: 2), at: folder)]
    moved.led = found(folder)

    let followed = try await moved.resolver.resolve(path: "/a/f", bookmark: stored).get()

    XCTAssertFalse(there.file.hasDirectoryPath)
    XCTAssertFalse(followed.file.hasDirectoryPath)
  }

  /// Catches a file that is there held back by its bookmark, which may name a drive that does not
  /// answer.
  func testAPathThatIsThereIsNotHeldByItsBookmark() async throws {
    let fake = Fake()
    fake.paths = ["/a/f": file]

    let resolved = try await fake.resolver.resolve(path: "/a/f", bookmark: stored).get()

    XCTAssertEqual(fake.follows, 0)
    XCTAssertEqual(resolved.bookmark, stored)
  }

  /// Catches a stored bookmark replaced or dropped when the file can no longer be checked by the
  /// time it is renewed.
  func testARenewalThatCannotCheckThePathKeepsTheStoredBookmark() async throws {
    let fake = Fake()
    fake.paths = ["/a/f": file]

    let shown = try await fake.resolver.resolve(path: "/a/f", bookmark: stored).get()

    fake.paths = ["/a/f": unchecked]

    let renewed = await fake.resolver.renewedBookmark(of: shown)

    XCTAssertEqual(renewed, stored)
    XCTAssertEqual(fake.bookmarksMade, 0)
  }

  /// Catches a missing file whose bookmark could not be checked, reported as missing.
  func testABookmarkThatCouldNotBeFollowedIsNotAMissingFile() async {
    let fake = Fake()
    fake.led = .unchecked("The drive did not answer.")

    let result = await fake.resolver.resolve(path: "/a/f", bookmark: stored)

    XCTAssertEqual(
      failure(result), .unchecked(path: "/a/f", reason: "The drive did not answer."))
  }

  /// Catches a file in the Trash looked at, or taken for a moved one, and the Trash folder of the
  /// stored path judged from a folder that could not be checked.
  func testAFileInATrashIsNotFollowedThere() async throws {
    let moved = Fake()
    moved.paths = ["/a": .there(FileIdentity(device: 1, inode: 1), at: "/a")]
    moved.led = found("/u/.Trash/f", isInTrash: true)

    let trashed = await moved.resolver.resolve(
      path: "/a/f", bookmark: stored, followsIntoTrash: false)

    XCTAssertEqual(failure(trashed), .trashed(path: "/a/f"))

    let unknown = Fake()
    unknown.paths = ["/a": unchecked]
    unknown.led = found("/u/.Trash/f", isInTrash: true)

    let nothing = await unknown.resolver.resolve(
      path: "/a/f", bookmark: stored, followsIntoTrash: false)

    XCTAssertEqual(
      failure(nothing), .unchecked(path: "/a/f", reason: "The drive did not answer."))

    let within = Fake()
    within.paths = [
      "/link": .there(FileIdentity(device: 1, inode: 1), at: "/u/.Trash"),
      "/u/.Trash/g": other,
    ]
    within.led = found("/u/.Trash/g", isInTrash: true)

    let renamed = try await within.resolver.resolve(
      path: "/link/f", bookmark: stored, followsIntoTrash: false
    ).get()

    XCTAssertEqual(renamed.movedFrom, "/u/.Trash/g")
  }

  /// Catches saved data of no size, or too large for the helper, sent to it.
  func testAnUnusableBookmarkCountsAsNone() async {
    for bookmark in [Data(), Data(count: 64 * 1024 + 1)] {
      let fake = Fake()
      fake.led = found("/a/g")
      fake.paths = ["/a/g": other]

      let result = await fake.resolver.resolve(path: "/a/f", bookmark: bookmark)

      XCTAssertEqual(failure(result), .missing(path: "/a/f"))
      XCTAssertEqual(fake.follows, 0)
    }
  }

  /// Catches a reload that follows a moved file, or that loses the stored bookmark by leaving it
  /// out.
  func testALoadThatDoesNotFollowKeepsToThePath() async throws {
    let gone = Fake()
    gone.led = found("/a/g")
    gone.paths = ["/a/g": other]

    let missing = await gone.resolver.resolve(
      path: "/a/f", bookmark: stored, followsBookmark: false)

    XCTAssertEqual(failure(missing), .missing(path: "/a/f"))

    let there = Fake()
    there.paths = ["/a/f": file]
    there.led = .unchecked("The drive did not answer.")

    let resolved = try await there.resolver.resolve(
      path: "/a/f", bookmark: stored, followsBookmark: false
    ).get()

    XCTAssertEqual(resolved.bookmark, stored)
  }
}
