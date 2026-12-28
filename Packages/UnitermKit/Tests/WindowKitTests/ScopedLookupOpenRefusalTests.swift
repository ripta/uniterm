import AppletKit
import Darwin
import Foundation
import LookupTestSupport
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

@testable import LookupPool
@testable import LookupServing
@testable import WindowKit

extension Result {
  fileprivate var success: Success? {
    if case .success(let value) = self { return value }

    return nil
  }
}

/// What the scoped open refuses, and how it says so, against a real disk through real lookup helpers.
extension ScopedLookupOpenTests {
  private func link(_ folders: Folders, _ name: String, to target: String) throws {
    try folders.link("scope/" + name, to: target)
  }

  /// Fails for any path under the home folder that a helper was asked about.
  private func assertNothingAskedInside(
    _ home: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    for path in asked.all {
      XCTAssertFalse(path.hasPrefix(home + "/"), "asked about \(path)", file: file, line: line)
    }
  }

  /// Catches a link target repaired into the name of another file. Link targets are not checked by
  /// the volume, so this one is real on a local disk.
  func testALinkWhoseTargetIsNotUTF8OpensNothing() async throws {
    let folders = try folders()
    try folders.write("scope/a\u{FFFD}", "another file")

    let target = [CChar](arrayLiteral: 0x61, -1, 0)
    XCTAssertEqual(symlink(target, folders.scope + "/odd"), 0)

    let found = openedText(await try opener(folders)(folders.scope + "/odd"))

    XCTAssertEqual(found, "unavailable")
  }

  /// Catches a walk that cannot open what the scope holds: the scope folder itself, spellings with
  /// "." and empty names, and links to a file, to a folder, chained, and absolute. A link that loops
  /// ends, and a name that is not there is missing.
  func testSpellingsAndLinksInsideTheScopeOpen() async throws {
    let folders = try folders()

    try link(folders, "to-file", to: "a.txt")
    try link(folders, "to-folder", to: "sub")
    try link(folders, "absolute", to: folders.scope + "/sub/b.txt")
    try link(folders, "chain", to: "to-file")
    try link(folders, "loop-a", to: "loop-b")
    try link(folders, "loop-b", to: "loop-a")
    try link(folders, "missing", to: "nothing-here")

    let open = try opener(folders)

    for (name, expected) in [
      ("./sub//b.txt", "beta"), ("to-file", "alpha"), ("to-folder/b.txt", "beta"),
      ("to-folder", "a folder"), ("absolute", "beta"), ("chain", "alpha"),
      ("loop-a", "tooManyLinks"), ("missing", "missing"), ("nothing", "missing"),
    ] {
      let found = openedText(await open(folders.scope + "/" + name))

      XCTAssertEqual(found, expected, name)
    }

    let whole = openedText(await open(folders.scope))

    XCTAssertEqual(whole, "a folder")
  }

  /// Catches an out-of-scope request that tells the caller what is there: a file that exists, one
  /// that does not, a pipe, a folder, one the system would refuse, and a protected place must all
  /// look the same. So must a path that is no path.
  func testEveryPathOutsideTheScopeReturnsTheSameError() async throws {
    let folders = try folders()

    try folders.folder("home/Documents")
    try folders.write("home/Documents/tax.txt", "tax")
    try folders.write("outside/locked.txt", "locked")
    XCTAssertEqual(chmod(folders.outside + "/locked.txt", 0), 0)
    XCTAssertEqual(mkfifo(folders.outside + "/pipe", 0o600), 0)

    let open = try opener(folders)

    for path in [
      folders.outside + "/secret.txt", folders.outside + "/missing.txt", folders.outside + "/pipe",
      folders.outside + "/locked.txt", folders.outside, "/etc/hosts", "/dev/null",
      "/does/not/exist",
      "/", folders.home + "/Documents/tax.txt", folders.home + "/Documents/missing",
      "relative/a.txt", "", folders.scope + "/a\0b",
    ] {
      let found = openedText(await open(path))

      XCTAssertEqual(found, "unavailable", path)
    }

    assertAsked(onlyUnder: [folders.scope], folders)
  }

  /// Catches a link inside the scope leading out of it, to a file, a folder, a target that was never
  /// made, a device, or by another link. Nothing it leads to is looked at.
  func testEveryKindOfLinkOutOfTheScopeIsRefused() async throws {
    let folders = try folders()

    try link(folders, "file", to: folders.outside + "/secret.txt")
    try link(folders, "relative", to: "../outside/secret.txt")
    try link(folders, "folder", to: folders.outside)
    try link(folders, "dangling", to: folders.outside + "/never-made.txt")
    try link(folders, "device", to: "/dev/null")
    try link(folders, "chain", to: "file")
    try link(folders, "climb", to: "sub/../../outside")

    let open = try opener(folders)

    for name in [
      "file", "relative", "folder", "dangling", "device", "chain", "folder/secret.txt",
      "climb/secret.txt",
    ] {
      let found = openedText(await open(folders.scope + "/" + name))

      XCTAssertEqual(found, "unavailable", name)
    }

    assertAsked(onlyUnder: [folders.scope], folders)
  }

  /// Catches a pipe or a device that the open touches. A pipe in the scope comes back at once, and a
  /// device in a scope that holds it comes back unopened.
  func testAPipeAndADeviceAreNeverOpened() async throws {
    let folders = try folders()

    XCTAssertEqual(mkfifo(folders.scope + "/pipe", 0o600), 0)

    let pipe = openedText(await try opener(folders)(folders.scope + "/pipe"))
    let devices = try opener(folders, scope: ["/dev"])

    XCTAssertEqual(pipe, "unsupported")

    for device in ["/dev/null", "/dev/tty", "/dev/zero"] {
      let found = openedText(await devices(device))

      XCTAssertEqual(found, "unsupported", device)
    }
  }

  /// Runs an open over a helper that changes the disk right after its look at `path`.
  private func open(
    _ name: String, _ folders: Folders, afterTheLookAt path: String,
    change: @escaping @Sendable () -> Void
  ) async throws -> Result<OpenedPath, ScopedOpenError> {
    var operations = SystemLookups()
    let changed = LookCount()

    operations.status = { descriptor, looked, found, flags in
      let result = fstatat(descriptor, looked, found, flags)

      if String(cString: looked) == path, changed.value == 0 {
        changed.add()
        change()
      }

      return result
    }

    let pool = inProcessLookupPool(operations)

    addTeardownBlock { pool.endAll() }

    let result = await ScopedLookupOpen.open(
      path: folders.scope + "/" + name, in: try ReadScope(approved: [folders.scope]), over: pool,
      protected: ProtectedLocations(home: folders.home))

    XCTAssertEqual(changed.value, 1, "the disk was never changed")

    return result
  }

  /// Catches a file swapped for a pipe between the helper's look and its open. The open does not
  /// block, and what was opened is judged again.
  func testAPipeSwappedInAfterTheLookIsRefusedWithoutBlocking() async throws {
    let folders = try folders()
    let file = folders.scope + "/a.txt"

    let result = try await open("a.txt", folders, afterTheLookAt: file) {
      unlink(file)
      mkfifo(file, 0o600)
    }

    XCTAssertEqual(openedText(result), "unsupported")
  }

  /// Catches a folder renamed out of the scope while the walk is inside it: after the walk stepped
  /// through it, and after the helper's look at the file in it.
  func testARenameDuringTheWalkCannotWidenTheScope() async throws {
    let walking = try folders()
    let open = try opener(walking)

    asked.before(walking.scope + "/sub/b.txt") {
      XCTAssertEqual(rename(walking.scope + "/sub", walking.outside + "/moved"), 0)
    }

    let between = openedText(await open(walking.scope + "/sub/b.txt"))

    XCTAssertEqual(between, "missing")

    let looking = try folders()
    let file = looking.scope + "/sub/b.txt"

    let result = try await self.open("sub/b.txt", looking, afterTheLookAt: file) {
      rename(looking.scope + "/sub", looking.outside + "/moved")
    }

    XCTAssertEqual(openedText(result), "missing")
  }

  /// Catches a protected place reached by a spelling that only the volume's case folding equates with
  /// it. No helper may be asked about it, since looking it up finds the protected folder and can
  /// raise a privacy prompt.
  func testASpellingThatFoldsToAProtectedPlaceIsNeverLookedUp() async throws {
    let folders = try folders()

    try folders.folder("home/Documents")
    try folders.write("home/Documents/tax.txt", "tax")

    let open = try opener(folders, scope: [folders.home])

    for name in ["De\u{17F}ktop", "DOCUMENTS", "Des\u{212A}top", "documents"] {
      let found = openedText(await open(folders.home + "/" + name + "/tax.txt"))

      XCTAssertEqual(found, "unavailable", name)
    }

    assertNothingAskedInside(folders.home)
  }

  /// Catches a protected place covered by a scope that only contains it. A scope that names it opens
  /// it, and a link into it is refused like its path.
  func testAProtectedPlaceIsOpenedOnlyWhenTheScopeNamesIt() async throws {
    let folders = try folders()

    for name in ["home/Documents", "home/notes"] { try folders.folder(name) }

    try folders.write("home/Documents/tax.txt", "tax")
    try folders.write("home/notes/n.txt", "note")
    try folders.link("home/notes/docs", to: "../Documents")

    let wide = try opener(folders, scope: [folders.home])
    let tax = folders.home + "/Documents/tax.txt"

    let notes = openedText(await wide(folders.home + "/notes/n.txt"))
    let direct = openedText(await wide(tax))
    let throughLink = openedText(await wide(folders.home + "/notes/docs/tax.txt"))

    XCTAssertEqual([notes, direct, throughLink], ["note", "unavailable", "unavailable"])
    XCTAssertFalse(asked.all.contains { $0.hasPrefix(folders.home + "/Documents") }, "\(asked.all)")

    let named = try opener(folders, scope: [folders.home, folders.home + "/Documents"])
    let allowed = openedText(await named(tax))

    XCTAssertEqual(allowed, "tax")
  }

  /// Catches a scope compared as bytes. The volume decides case, and APFS ignores normalization, so a
  /// file reached with another case or another normalization of its folder's name opens exactly when
  /// the volume says the names are equal.
  func testCaseAndNormalizationFollowTheVolume() async throws {
    let folders = try folders()

    try folders.folder("scope/caf\u{E9}")
    try folders.write("scope/caf\u{E9}/m.txt", "menu")

    let folded = PathComparison.ofVolume(at: folders.scope)
    let open = try opener(folders)
    let decomposed = folders.scope + "/cafe\u{301}/m.txt"
    let shouting = folders.scope + "/CAF\u{C9}/m.txt"

    let normalized = await open(decomposed).success != nil
    let shouted = await open(shouting).success != nil

    XCTAssertEqual(normalized, access(decomposed, F_OK) == 0, "normalization follows the volume")
    XCTAssertEqual(
      shouted, !folded.isCaseSensitive && access(shouting, F_OK) == 0, "case follows the volume")

    let upper = try opener(folders, scope: [folders.base + "/SCOPE"])
    let viaUpper = await upper(folders.scope + "/a.txt").success != nil

    XCTAssertEqual(
      viaUpper, !folded.isCaseSensitive,
      "a scope written in another case covers the folder only where case is ignored")
  }

  /// Catches an opened folder that stays valid after it leaves the scope, or after the grant narrows.
  /// The real path is read again each time it is asked.
  func testAnOpenedPathIsCheckedAgainstTheScopeNow() async throws {
    let folders = try folders()
    let scope = try ReadScope(approved: [folders.scope])
    let opened = try await opener(folders)(folders.scope + "/sub").get()

    XCTAssertTrue(opened.isWithin(scope))
    XCTAssertFalse(opened.isWithin(nil))
    XCTAssertFalse(opened.isWithin(try ReadScope(approved: [folders.outside])))

    XCTAssertEqual(rename(folders.scope + "/sub", folders.outside + "/moved"), 0)

    XCTAssertFalse(opened.isWithin(scope))
  }

  /// Catches a member of a listed folder that skips the check. A member that links out is refused, one
  /// that links inside opens, a name that is not one member is refused, and a folder that took the
  /// listed one's place gives nothing.
  func testAMemberOfAListedFolderIsOpenedThroughTheSameCheck() async throws {
    let folders = try folders()

    try link(folders, "escape.txt", to: folders.outside + "/secret.txt")
    try link(folders, "inside.txt", to: "a.txt")

    let scope = try ReadScope(approved: [folders.scope])
    let protected = ProtectedLocations(home: folders.home)
    let pool = liveLookupPool()
    let listed = try XCTUnwrap(FileIdentity.at(path: folders.scope))

    func member(_ name: String) async -> String {
      openedText(
        await ScopedLookupOpen.open(
          path: folders.scope + "/" + name, in: scope, over: pool, protected: protected,
          waiting: ScopedLookupOpen.Waiting(asker: .pane, folder: listed)))
    }

    for (name, expected) in [
      ("a.txt", "alpha"), ("inside.txt", "alpha"), ("escape.txt", "unavailable"),
      ("..", "unavailable"), ("../outside", "unavailable"),
    ] {
      let found = await member(name)

      XCTAssertEqual(found, expected, name)
    }

    XCTAssertEqual(rename(folders.scope, folders.base + "/away"), 0)
    XCTAssertEqual(mkdir(folders.scope, 0o700), 0)
    try folders.write("scope/a.txt", "another")

    let replaced = await member("a.txt")

    XCTAssertEqual(replaced, "otherFolder")
  }

  /// Catches a link that stands on a folder's path only while the folder is asked about. The run was
  /// shown no link, so nothing where it led may be read.
  func testALinkSwappedOutWhileAFolderIsLookedAtIsNoRoot() async throws {
    let folders = try folders()

    try folders.folder("elsewhere")
    try folders.write("elsewhere/a.txt", "elsewhere")
    XCTAssertEqual(rename(folders.scope, folders.base + "/moved"), 0)
    XCTAssertEqual(symlink(folders.base + "/elsewhere", folders.scope), 0)

    let restored = LookCount()
    let pool = liveLookupPool(sent: { message in
      // The first look at the parts comes after the whole path was followed.
      guard case .info = message, restored.value == 0 else { return }

      restored.add()
      unlink(folders.scope)
      rename(folders.base + "/moved", folders.scope)
    })
    let scope = try ReadScope(approved: [folders.scope]).following([
      folders.scope: FolderHold(links: [])
    ])

    let result = await ScopedLookupOpen.open(
      path: folders.scope + "/a.txt", in: scope, over: pool,
      protected: ProtectedLocations(home: folders.home))

    XCTAssertEqual(restored.value, 1)
    XCTAssertNil(result.success, openedText(result))
  }

  /// Catches a scope's folder whose real path is not UTF-8 repaired into another folder's. It grants
  /// nothing, and nothing under it is asked about.
  func testAScopeFolderWhoseRealPathIsNotUTF8GrantsNothing() async throws {
    let folders = try folders()
    let odd = folders.base + "/odd"
    let helper = FakeLookups(
      list: { _, _, _ in 0 },
      open: { path in
        var opened = FakeOpened.folder(path)

        if path == odd {
          opened.realPath = nil
          opened.realPathBytes = Data(path.utf8) + Data([0xFF])
        }

        return .success(opened)
      })
    let pool = LookupPool.fake(helper)

    addTeardownBlock { pool.endAll() }

    let found = openedText(
      await ScopedLookupOpen.open(
        path: odd + "/a.txt", in: try ReadScope(approved: [odd]), over: pool,
        protected: ProtectedLocations(home: folders.home)))

    XCTAssertEqual(found, "unavailable")
  }

  /// Catches one folder whose real path is not UTF-8 taking the grant of the other folders of the
  /// scope with it.
  func testAScopeFolderWhoseRealPathIsNotUTF8LeavesTheOthersGranted() async throws {
    let folders = try folders()
    let odd = folders.base + "/odd"
    let file = folders.scope + "/a.txt"
    let helper = FakeLookups(
      list: { _, _, _ in 0 },
      open: { path in
        if path == file { return FakeOpened.file(path) }

        var opened = FakeOpened.folder(path)

        if path == odd {
          opened.realPath = nil
          opened.realPathBytes = Data(path.utf8) + Data([0xFF])
        }

        return .success(opened)
      })
    let pool = LookupPool.fake(helper)

    addTeardownBlock { pool.endAll() }

    let scope = try ReadScope(approved: [odd, folders.scope])
    let protected = ProtectedLocations(home: folders.home)

    let granted = openedText(
      await ScopedLookupOpen.open(path: file, in: scope, over: pool, protected: protected))
    let refused = openedText(
      await ScopedLookupOpen.open(
        path: odd + "/a.txt", in: scope, over: pool, protected: protected))

    XCTAssertEqual([granted, refused], ["alpha", "unavailable"])
  }

  // MARK: Case-sensitive volumes

  private func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  private func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  /// Catches a scoped open that folds case on a case-sensitive volume. A folding walk would take the
  /// scope's case twin for the scope and open the scope's own file in its place. Nothing in the twin
  /// may be looked at, and names that differ only in case inside the scope open their own files.
  func testTheScopedOpenNeverReachesACaseTwinOfTheScope() async throws {
    let folders = try folders()
    let volume = try attachCaseSensitiveVolume(under: folders)

    try makeFolder(volume + "/scope")
    try makeFolder(volume + "/SCOPE")
    try write("inside", to: volume + "/scope/a.txt")
    try write("twin", to: volume + "/SCOPE/a.txt")
    try write("lower b", to: volume + "/scope/b.txt")
    try write("upper b", to: volume + "/scope/B.txt")

    let open = try opener(folders, scope: [volume + "/scope"])

    for (name, expected) in [
      ("scope/a.txt", "inside"), ("scope/b.txt", "lower b"), ("scope/B.txt", "upper b"),
      ("scope/A.txt", "missing"), ("SCOPE/a.txt", "unavailable"),
      ("scope/../SCOPE/a.txt", "unavailable"),
    ] {
      let found = openedText(await open(volume + "/" + name))

      XCTAssertEqual(found, expected, name)
    }

    XCTAssertFalse(asked.all.contains { $0.hasPrefix(volume + "/SCOPE") }, "\(asked.all)")

    let upper = try opener(folders, scope: [volume + "/SCOPE"])
    let twin = openedText(await upper(volume + "/SCOPE/a.txt"))
    let lower = openedText(await upper(volume + "/scope/a.txt"))

    XCTAssertEqual([twin, lower], ["twin", "unavailable"])
  }

  /// Catches a link inside the scope whose target is in the scope's case twin. A folding walk would
  /// look the target up there.
  func testALinkIntoACaseTwinOfTheScopeIsRefused() async throws {
    let folders = try folders()
    let volume = try attachCaseSensitiveVolume(under: folders)

    try makeFolder(volume + "/scope")
    try makeFolder(volume + "/SCOPE")
    try write("twin", to: volume + "/SCOPE/secret.txt")
    XCTAssertEqual(symlink(volume + "/SCOPE/secret.txt", volume + "/scope/abs.txt"), 0)
    XCTAssertEqual(symlink("../SCOPE/secret.txt", volume + "/scope/rel.txt"), 0)

    let open = try opener(folders, scope: [volume + "/scope"])

    for name in ["abs.txt", "rel.txt"] {
      let found = openedText(await open(volume + "/scope/" + name))

      XCTAssertEqual(found, "unavailable", name)
    }

    XCTAssertFalse(asked.all.contains { $0.hasPrefix(volume + "/SCOPE") }, "\(asked.all)")
  }

  /// Catches the lookup of a slide's images folding case on a case-sensitive volume, with the
  /// comparison the app takes from the grant's volume. An image name opens only the file of that
  /// case, and nothing in the grant's case twin is looked at.
  func testTheSlideLookupNeverReachesACaseTwinOfTheGrant() async throws {
    let folders = try folders()
    let volume = try attachCaseSensitiveVolume(under: folders)
    let grant = volume + "/grant"

    try makeFolder(grant + "/deck")
    try makeFolder(volume + "/GRANT/deck")
    try write("lower a", to: grant + "/deck/a.png")
    try write("upper a", to: grant + "/deck/A.PNG")
    try write("only", to: grant + "/deck/only.png")
    try write("twin", to: volume + "/GRANT/deck/secret.png")
    XCTAssertEqual(symlink(volume + "/GRANT/deck/secret.png", grant + "/deck/abs.png"), 0)

    let lookup = WindowScripting.imageFolderLookup(
      over: liveLookupPool(sent: { [asked] in asked.add($0) }))
    let comparison = PathComparison.ofVolume(at: grant)
    let protected = ProtectedLocations(home: folders.home)

    func found(_ name: String, relative: [String] = ["deck"]) async -> String {
      let read = ImageFolderRead(
        folder: grant, relative: relative, name: name, comparison: comparison,
        protected: protected, limit: 1 << 20)

      return await lookup(read).map { openedText(.success($0)) } ?? "nothing"
    }

    for (name, expected) in [
      ("a.png", "lower a"), ("A.PNG", "upper a"), ("ONLY.png", "nothing"), ("abs.png", "nothing"),
      ("../../GRANT/deck/secret.png", "nothing"),
    ] {
      let read = await found(name)

      XCTAssertEqual(read, expected, name)
    }

    let shouted = await found("only.png", relative: ["DECK"])
    let climbed = await found("../GRANT/deck/secret.png", relative: [])

    XCTAssertEqual([shouted, climbed], ["nothing", "nothing"])
    XCTAssertFalse(asked.all.contains { $0.hasPrefix(volume + "/GRANT") }, "\(asked.all)")

    // A walk that folded case would take the twin's link target for the grant, and look there.
    XCTAssertFalse(asked.all.contains(grant + "/deck/secret.png"), "\(asked.all)")
  }
}
