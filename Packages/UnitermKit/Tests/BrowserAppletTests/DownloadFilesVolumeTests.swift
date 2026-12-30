import CoreServices
import Darwin
import Foundation
import XCTest

@testable import BrowserApplet

/// A finished download on a real ExFAT volume, which has no rename that fails when the name is
/// taken. A Downloads folder that links to an external drive is such a folder.
///
/// The class builds one small disk image in a temporary folder and attaches it there. A host where
/// `hdiutil` cannot create or attach an image skips the tests, as the other volume tests do. The
/// tests drive plain files and no web view.
final class DownloadFilesVolumeTests: XCTestCase {
  private static let hdiutil = "/usr/bin/hdiutil"

  private enum Attachment {
    case mounted(root: URL, scratch: URL)
    case refused(String)
  }

  nonisolated(unsafe) private static var attachment: Attachment?

  private static func run(_ arguments: [String]) throws -> (status: Int32, stderr: String) {
    let process = Process()
    let errors = Pipe()

    process.executableURL = URL(fileURLWithPath: hdiutil)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors

    try process.run()

    let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

    process.waitUntilExit()

    return (process.terminationStatus, text)
  }

  private static func attach() -> Attachment {
    guard FileManager.default.isExecutableFile(atPath: hdiutil) else {
      return .refused("\(hdiutil) is not on this host, so no ExFAT volume can be made")
    }

    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-exfat-\(UUID().uuidString)", isDirectory: true)
    let image = scratch.appendingPathComponent("exfat.dmg").path
    let mount = scratch.appendingPathComponent("mnt", isDirectory: true)

    do {
      try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)

      let created = try run(["create", "-size", "16m", "-fs", "ExFAT", "-volname", "UEX", image])

      guard created.status == 0 else {
        try? FileManager.default.removeItem(at: scratch)

        return .refused("hdiutil create failed with \(created.status): \(created.stderr)")
      }

      let attached = try run(["attach", "-nobrowse", "-mountpoint", mount.path, image])

      guard attached.status == 0 else {
        try? FileManager.default.removeItem(at: scratch)

        return .refused("hdiutil attach failed with \(attached.status): \(attached.stderr)")
      }
    } catch {
      try? FileManager.default.removeItem(at: scratch)

      return .refused("hdiutil could not run: \(error)")
    }

    return .mounted(root: mount, scratch: scratch)
  }

  override class func tearDown() {
    if case .mounted(let root, let scratch) = attachment {
      // A leaked mount outlives the run, so a busy volume is forced off.
      if (try? run(["detach", root.path]))?.status != 0 {
        _ = try? run(["detach", "-force", root.path])
      }

      try? FileManager.default.removeItem(at: scratch)
    }

    attachment = nil
  }

  /// A fresh folder on the class's ExFAT volume, attached on first use.
  private func volumeFolder() throws -> URL {
    if Self.attachment == nil { Self.attachment = Self.attach() }

    switch Self.attachment {
    case .mounted(let root, _):
      let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

      return folder

    case .refused(let reason):
      throw XCTSkip(reason)

    case nil:
      throw XCTSkip("the volume was never attached")
    }
  }

  private func temporary(_ text: String, in folder: URL) throws -> URL {
    let url = DownloadFiles.temporaryURL(in: folder)

    try Data(text.utf8).write(to: url)

    return url
  }

  /// The names in `folder` that are files of their own. ExFAT keeps a file's extended attributes
  /// in a second file whose name starts with `._`.
  private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { !$0.hasPrefix("._") }.sorted()
  }

  private func isTagged(_ name: String, stem: String, ext: String) -> Bool {
    name.range(
      of:
        "^\(NSRegularExpression.escapedPattern(for: stem)) [0-9A-F]{6}\(NSRegularExpression.escapedPattern(for: ext))$",
      options: .regularExpression) != nil
  }

  /// Catches a download that arrives whole and is then removed, because the volume refuses the
  /// rename that fails on a taken name. The file is kept with its bytes and its mark, under its
  /// name with a random part, and the temporary file is gone.
  func testAFinishedFileIsKeptWhereNoNameCanBeTakenExclusively() throws {
    let folder = try volumeFolder()
    let temp = try temporary("body", in: folder)

    let final = try DownloadFiles.finish(
      temporary: temp, name: "report.txt", in: folder,
      origin: URL(string: "https://example.com/page"), source: URL(string: "https://example.com/a"))

    XCTAssertTrue(
      isTagged(final.lastPathComponent, stem: "report", ext: ".txt"), final.lastPathComponent)
    XCTAssertEqual(try names(in: folder), [final.lastPathComponent])
    XCTAssertEqual(try String(contentsOf: final, encoding: .utf8), "body")

    let mark = try XCTUnwrap(
      try final.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)

    XCTAssertEqual(
      mark[kLSQuarantineTypeKey as String] as? String, kLSQuarantineTypeWebDownload as String)
  }

  /// Catches a second download of one name that replaces the first there, where no rename can
  /// refuse a taken name. Each keeps a name and its own bytes.
  func testTwoDownloadsOfOneNameBothStayThere() throws {
    let folder = try volumeFolder()

    let first = try DownloadFiles.finish(
      temporary: try temporary("one", in: folder), name: "report.txt", in: folder, origin: nil,
      source: nil)
    let second = try DownloadFiles.finish(
      temporary: try temporary("two", in: folder), name: "report.txt", in: folder, origin: nil,
      source: nil)

    XCTAssertNotEqual(first, second)
    XCTAssertEqual(try names(in: folder).count, 2)
    XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one")
    XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "two")
  }
}
