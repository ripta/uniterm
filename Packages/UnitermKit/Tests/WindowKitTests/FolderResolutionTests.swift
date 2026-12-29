import Darwin
import Foundation
import LookupPool
import LookupTestSupport
import LookupWire
import SourceAccess
import XCTest

@testable import WindowKit

/// Saved approvals hold the paths that `realpath` gave. The helpers must give the same ones, or an
/// approval stops matching its folder, or matches one it did not cover.
final class FolderResolutionTests: XCTestCase {
  private func system(_ path: String) -> String? {
    RealPath.of(path).value
  }

  private func helper(_ path: String, over pool: LookupPool) async -> String? {
    await LookupFolderResolver.resolve(path, over: pool).realPath
  }

  /// Catches a real path that is not valid UTF-8 being repaired into another one, which would then
  /// be remembered or compared. The file system here makes no such name, so the answer is written.
  func testARealPathThatIsNotUTF8IsSaidToBeSo() throws {
    let asked = try XCTUnwrap(LookupPath("/synthetic"))
    let odd = try XCTUnwrap(LookupPath(bytes: Data([0x2F, 0x66, 0xFF])))
    let info = LookupInfo(
      kind: .folder, linkTarget: nil, size: 0, device: 1, inode: 1, modifiedSeconds: 0,
      modifiedNanoseconds: 0, contentType: nil)

    for (real, reached) in [(odd, asked), (nil, odd)] {
      let opened = LookupOpened(info: info, realPath: real, file: nil)
      let found = LookupFolderResolver.resolution(of: .yes(.opened(opened, at: reached)))

      XCTAssertEqual(found, .notUTF8)
    }
  }

  private func assertSame(
    _ paths: [String], over pool: LookupPool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    var differing: [String] = []

    for path in paths {
      let expected = system(path)
      let found = await helper(path, over: pool)

      if expected == nil || found.map({ Array($0.utf8) }) != expected.map({ Array($0.utf8) }) {
        differing.append(
          "\(path.debugDescription): realpath \(expected.debugDescription), helper "
            + found.debugDescription)
      }
    }

    XCTAssertEqual(differing, [], file: file, line: line)
  }

  /// Catches a helper that names a folder otherwise than `realpath` does, through the links macOS
  /// keeps, a link of the user's, another letter case, another Unicode form, and a linked home.
  func testTheHelperNamesAFolderAsRealpathDoes() async throws {
    let base = try scratchFolder(self)
    let manager = FileManager.default
    let composed = "caf\u{E9}"
    let decomposed = "cafe\u{301}"
    let other = "r\u{E9}sum\u{E9}".decomposedStringWithCanonicalMapping

    for name in ["Scope/Sub", "home/Documents", composed, other, "shut", "unlisted"] {
      try manager.createDirectory(atPath: base + "/" + name, withIntermediateDirectories: true)
    }

    for (link, target) in [
      ("link", base + "/Scope"), ("relative", "Scope/Sub"), ("cased", base + "/sCOPE/sUB"),
      ("climbing", "Scope/../Scope/Sub"), ("linked-home", base + "/home"),
      ("to-composed", base + "/" + decomposed),
    ] {
      try manager.createSymbolicLink(atPath: base + "/" + link, withDestinationPath: target)
    }

    XCTAssertEqual(chmod(base + "/shut", 0o000), 0)
    XCTAssertEqual(chmod(base + "/unlisted", 0o100), 0)
    addTeardownBlock {
      _ = chmod(base + "/shut", 0o700)
      _ = chmod(base + "/unlisted", 0o700)
    }

    let temporary = "/tmp/uniterm-real-\(UUID().uuidString)"
    try manager.createDirectory(atPath: temporary + "/Inner", withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: temporary) }

    let pool = liveLookupPool()
    let data = "/System/Volumes/Data"
    let resolvedBase = try XCTUnwrap(system(base))

    await assertSame(
      [
        "/", "/tmp", "/var", "/etc", "/private/tmp", temporary, temporary + "/inner",
        temporary.uppercased().replacingOccurrences(of: "/TMP/", with: "/tmp/"),
        base, base + "/Scope/Sub", base + "/scope/sub", base + "/SCOPE", base + "/link/Sub",
        base + "/LINK/sub", base + "/relative", base + "/cased", base + "/climbing",
        base + "/linked-home", base + "/linked-home/Documents", base + "/linked-home/documents",
        base + "/" + composed, base + "/" + decomposed, base + "/to-composed",
        base + "/" + other, base + "/" + other.precomposedStringWithCanonicalMapping,
        base + "/CAF\u{C9}", base + "/shut", base + "/unlisted",
        "/Users", "/users", "/Applications", "/System/Library", "/private/var/folders",
      ], over: pool)

    // Two spellings differ from realpath's. An approval saved in realpath's spelling then asks
    // again, and neither new spelling names any other folder.
    //
    // The data volume's folders are named as the system names them. realpath keeps the long
    // spelling, which the protected places do not list.
    let throughData = await helper(data + resolvedBase, over: pool)
    XCTAssertEqual(throughData, resolvedBase)

    // A folder that may not be searched has no name of its own to give, so it is named as asked.
    let shut = await helper(base + "/SHUT", over: pool)
    XCTAssertEqual(shut, resolvedBase + "/SHUT")
    XCTAssertEqual(system(base + "/SHUT"), resolvedBase + "/shut")
  }

  /// Catches a part of a path that is a link going unnoticed or being taken for another one, a link
  /// inside a link's target being counted as a part of the written path, a link that leads nowhere
  /// being taken for a folder that is just not there, and a missing folder with no link of its own
  /// being taken for one. The same is read from the disk in this process.
  func testEachPartOfAPathThatIsALinkIsSaidToBeOne() async throws {
    let scratch = try scratchFolder(self)
    let base = try XCTUnwrap(system(scratch))
    let manager = FileManager.default

    for name in ["a/b/c", "shut/inner"] {
      try manager.createDirectory(atPath: base + "/" + name, withIntermediateDirectories: true)
    }

    for (link, target) in [
      ("first", base + "/a"), ("a/b/last", base + "/a/b/c"), ("chain", base + "/first/b"),
      ("dangling", base + "/away"), ("to-shut", base + "/shut/inner"),
    ] {
      try manager.createSymbolicLink(atPath: base + "/" + link, withDestinationPath: target)
    }

    XCTAssertEqual(chmod(base + "/shut", 0o000), 0)
    addTeardownBlock { _ = chmod(base + "/shut", 0o700) }

    let pool = liveLookupPool()

    /// Each link part of a path with its target, both below the scratch folder, and what is at the
    /// end of the path.
    let cases: [(String, [(String, String?)], String)] = [
      ("/a/b/c", [], "real"),
      ("/first/b/c", [("/first", "/a")], "real"),
      ("/a/b/last", [("/a/b/last", "/a/b/c")], "real"),
      ("/first/b/last", [("/first", "/a"), ("/first/b/last", "/a/b/c")], "real"),
      ("/chain/c", [("/chain", "/a/b")], "real"),
      ("/dangling", [("/dangling", nil)], "missing"),
      ("/dangling/below", [("/dangling", nil)], "missing"),
      ("/first/b/nothing", [("/first", "/a")], "missing"),
      ("/to-shut", [("/to-shut", nil)], "missing"),
      ("/nothing", [], "missing"),
      ("/nothing/below", [], "missing"),
    ]

    for (path, links, end) in cases {
      let expected = links.map { LinkPart(path: base + $0.0, target: $0.1.map { base + $0 }) }
      let helper = await LookupFolderResolver.resolve(base + path, over: pool, tracing: true)

      for found in [helper, FolderResolution.onDisk(base + path)] {
        XCTAssertEqual(found.links, expected, "\(path): \(found)")

        switch found {
        case .real: XCTAssertEqual(end, "real", path)
        case .missing: XCTAssertEqual(end, "missing", path)
        case .gone: XCTAssertEqual(end, "gone", path)
        case .notUTF8, .unchecked, .unfollowed: XCTFail("\(path): \(found)")
        }
      }
    }

    let system = await LookupFolderResolver.resolve("/tmp", over: pool, tracing: true)

    XCTAssertEqual(system.links, [LinkPart(path: "/tmp", target: "/private/tmp")])
  }

  /// Catches a drive that stops answering behind a link losing the fact that the link was seen, so
  /// an approval of that link could not admit a run. A link that cannot itself be seen says nothing.
  func testALinkThatCannotBeFollowedSaysWhichPartsWereSeen() async throws {
    func pool(seeing sees: Bool) -> LookupPool {
      let helper = FakeLookups(
        list: { _, _, _ in 0 },
        info: { path, _ in
          if path == "/w/link" {
            return sees
              ? .success(FakeLookups.found(path, .link)) : .failure(.posix(ETIMEDOUT))
          }

          return .success(FakeLookups.folder(path))
        },
        open: { path in
          path.hasPrefix("/w/link") ? .failure(.posix(ETIMEDOUT)) : .success(.folder(path))
        })
      let pool = LookupPool(
        starter: helper,
        mounts: {
          [
            MountedVolume(
              mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
              identifier: 1, isLocal: true)
          ]
        }, limits: LookupPoolLimits(), schedule: LookupPool.systemSchedule)

      addTeardownBlock { pool.endAll() }

      return pool
    }

    for path in ["/w/link", "/w/link/below"] {
      let found = await LookupFolderResolver.resolve(path, over: pool(seeing: true), tracing: true)

      guard case .unfollowed(_, let links) = found else {
        XCTFail("\(path): \(found)")
        continue
      }

      XCTAssertEqual(links, [LinkPart(path: "/w/link", target: nil)], path)

      let unseen = await LookupFolderResolver.resolve(
        path, over: pool(seeing: false), tracing: true)

      guard case .unchecked = unseen else {
        XCTFail("\(path): \(unseen)")
        continue
      }
    }
  }

  /// Catches a lookup that judges no link looking at each part of the path anyway.
  func testALookupThatJudgesNoLinkOnlyOpensTheFolder() async throws {
    let looks = LookCount()
    let helper = FakeLookups(
      list: { _, _, _ in 0 },
      info: { path, _ in
        looks.add()

        return .success(FakeLookups.folder(path))
      })
    let pool = LookupPool(
      starter: helper,
      mounts: {
        [
          MountedVolume(
            mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
            identifier: 1, isLocal: true)
        ]
      }, limits: LookupPoolLimits(), schedule: LookupPool.systemSchedule)

    addTeardownBlock { pool.endAll() }

    let found = await LookupFolderResolver.resolving(over: pool)("/a/b/c")

    XCTAssertEqual(found.realPath, "/a/b/c")
    XCTAssertEqual(looks.value, 0)
  }

  /// Catches the same on a volume that tells case apart, where two spellings are two folders.
  func testTheHelperNamesAFolderAsRealpathDoesOnAVolumeThatTellsCaseApart() async throws {
    let base = try scratchFolder(self)
    let volume = try attachCaseSensitiveVolume(under: base)
    let manager = FileManager.default

    for name in ["grant/inner", "GRANT", "caf\u{E9}"] {
      try manager.createDirectory(atPath: volume + "/" + name, withIntermediateDirectories: true)
    }

    try manager.createSymbolicLink(
      atPath: base + "/across", withDestinationPath: volume + "/GRANT")

    let pool = liveLookupPool()

    await assertSame(
      [
        volume, volume + "/grant", volume + "/GRANT", volume + "/grant/inner",
        volume + "/cafe\u{301}", base + "/across", base + "/MNT/grant",
      ], over: pool)

    let missing = await helper(volume + "/Grant", over: pool)
    XCTAssertNil(missing)
    XCTAssertNil(system(volume + "/Grant"))
  }

  private func attachCaseSensitiveVolume(under base: String) throws -> String {
    let image = base + "/case.dmg"
    let mount = base + "/mnt"

    try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)

    func hdiutil(_ arguments: [String]) -> Bool {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice

      guard (try? process.run()) != nil else { return false }

      process.waitUntilExit()

      return process.terminationStatus == 0
    }

    guard
      hdiutil(["create", "-size", "8m", "-fs", "Case-sensitive APFS", "-volname", "ufr", image]),
      hdiutil(["attach", "-nobrowse", "-mountpoint", mount, image])
    else { throw XCTSkip("this host cannot make and attach a disk image") }

    // Added after the pool's own teardown is, so the helpers are gone before the volume is.
    addTeardownBlock { _ = hdiutil(["detach", "-force", mount]) }

    return mount
  }
}
