import Darwin
import Foundation
import XCTest

@testable import SourceAccess

/// `PathComparison.ofVolume` on a real case-sensitive APFS volume, which every scope check takes its
/// case rule from.
///
/// The class builds one small disk image in a temporary folder and attaches it there. A host where
/// `hdiutil` cannot create or attach an image skips the tests.
final class CaseSensitiveVolumeTests: XCTestCase {
  private struct Volume {
    let root: String

    func path(_ name: String) -> String { root + "/" + name }

    func write(_ name: String, _ text: String) throws {
      try Data(text.utf8).write(to: URL(fileURLWithPath: path(name)))
    }
  }

  private static let hdiutil = "/usr/bin/hdiutil"

  /// What attaching the class's image gave: the mount's real path and the scratch folder holding
  /// it, or the reason the host refused. Attaching takes seconds, so the class attaches once and
  /// each test works in a folder of its own on the volume.
  private enum Attachment {
    case mounted(root: String, scratch: URL)
    case refused(String)
  }

  nonisolated(unsafe) private static var attachment: Attachment?

  /// A fresh folder on the class's case-sensitive volume, attached on first use. A failure to
  /// create or attach the image skips the test, since the host decides whether a test may attach
  /// one.
  private func volume() throws -> Volume {
    if Self.attachment == nil { Self.attachment = Self.attach() }

    switch Self.attachment {
    case .mounted(let root, _):
      let folder = root + "/" + UUID().uuidString

      try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)

      return Volume(root: folder)

    case .refused(let reason):
      throw XCTSkip(reason)

    case nil:
      throw XCTSkip("the volume was never attached")
    }
  }

  private static func attach() -> Attachment {
    guard FileManager.default.isExecutableFile(atPath: hdiutil) else {
      return .refused("\(hdiutil) is not on this host, so no case-sensitive volume can be made")
    }

    let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-case-\(UUID().uuidString)", isDirectory: true)
    let image = scratch.appendingPathComponent("uhc.dmg").path
    let mount = scratch.appendingPathComponent("mnt").path

    do {
      try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)

      let created = try run([
        "create", "-size", "8m", "-fs", "Case-sensitive APFS", "-volname", "uhc", image,
      ])

      guard created.status == 0 else {
        try? FileManager.default.removeItem(at: scratch)

        return .refused("hdiutil create failed with \(created.status): \(created.stderr)")
      }

      let attached = try run(["attach", "-nobrowse", "-mountpoint", mount, image])

      guard attached.status == 0 else {
        try? FileManager.default.removeItem(at: scratch)

        return .refused("hdiutil attach failed with \(attached.status): \(attached.stderr)")
      }
    } catch {
      try? FileManager.default.removeItem(at: scratch)

      return .refused("hdiutil could not run: \(error)")
    }

    guard let pointer = realpath(mount, nil) else {
      detach(mount)
      try? FileManager.default.removeItem(at: scratch)

      return .refused("the attached volume at \(mount) has no real path")
    }

    defer { free(pointer) }

    return .mounted(root: String(cString: pointer), scratch: scratch)
  }

  /// A leaked mount outlives the run, so a busy volume is forced off.
  private static func detach(_ mount: String) {
    if (try? run(["detach", mount]))?.status != 0 {
      _ = try? run(["detach", "-force", mount])
    }
  }

  override class func tearDown() {
    if case .mounted(let root, let scratch) = attachment {
      detach(root)
      try? FileManager.default.removeItem(at: scratch)
    }

    attachment = nil
    super.tearDown()
  }

  private static func run(_ arguments: [String]) throws -> (status: Int32, stderr: String) {
    let process = Process()
    let errors = Pipe()
    let output = Pipe()

    process.executableURL = URL(fileURLWithPath: hdiutil)
    process.arguments = arguments
    process.standardError = errors
    process.standardOutput = output

    try process.run()

    // Both pipes drain before the wait, so a full pipe cannot stall hdiutil.
    _ = output.fileHandleForReading.readDataToEndOfFile()
    let message = errors.fileHandleForReading.readDataToEndOfFile()

    process.waitUntilExit()

    return (
      process.terminationStatus,
      String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    )
  }

  /// Catches a volume that is not case-sensitive, which would make the other tests prove nothing,
  /// and an `ofVolume` that misreads it. The volume's rule is proven by the disk alone: two names
  /// that differ only in case are two files.
  func testTheVolumeIsCaseSensitiveAndOfVolumeSaysSo() throws {
    let volume = try volume()

    try volume.write("probe", "lower")

    let twin = Darwin.open(volume.path("PROBE"), O_WRONLY | O_CREAT | O_EXCL, 0o600)

    XCTAssertGreaterThanOrEqual(twin, 0, "PROBE is the same file as probe on this volume")

    if twin >= 0 { Darwin.close(twin) }

    XCTAssertEqual(
      try String(contentsOfFile: volume.path("probe"), encoding: .utf8), "lower",
      "creating PROBE changed probe")
    XCTAssertTrue(PathComparison.ofVolume(at: volume.root).isCaseSensitive)
  }
}
