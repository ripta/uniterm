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
