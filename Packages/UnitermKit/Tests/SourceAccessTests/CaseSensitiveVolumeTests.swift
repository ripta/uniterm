import Darwin
import Foundation
import XCTest

@testable import SourceAccess

/// The scoped open and the slide-image walk on a real case-sensitive APFS volume.
///
/// The class builds one small disk image in a temporary folder and attaches it there. The fixtures
/// hold twins that differ only in case, such as `grant` and `GRANT`, which only a case-sensitive
/// volume can hold. A walk that folded case would take a path in the twin as inside the scope. It
/// would then open the scope's own file in place of the twin's, or answer `missing` where a path
/// outside the scope must get `unavailable`. On the default case-insensitive volume the twin cannot
/// exist, so the other tests cannot catch this.
///
/// The comparison comes from `PathComparison.ofVolume`, as it does in the app, so these tests also
/// catch a volume whose rule is misread. A host where `hdiutil` cannot create or attach an image
/// skips them.
final class CaseSensitiveVolumeTests: XCTestCase {
  private struct Volume {
    let root: String

    func path(_ name: String) -> String { root + "/" + name }

    func write(_ name: String, _ text: String) throws {
      try Data(text.utf8).write(to: URL(fileURLWithPath: path(name)))
    }

    func folder(_ name: String) throws {
      try FileManager.default.createDirectory(
        atPath: path(name), withIntermediateDirectories: true)
    }

    func text(_ opened: OpenedPath) -> String? {
      guard case .file(let info) = opened.kind else { return nil }

      let data = RegularFile.read(
        descriptor: opened.fileDescriptor, path: "opened", size: info.size, limit: 1 << 20)

      return (try? data.get()).map { String(decoding: $0, as: UTF8.self) }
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

  /// Catches a scoped open that folds case on a case-sensitive volume. The request names a file in
  /// the scope folder's case twin. A folding walk would take the twin for the scope and open the
  /// scope's own `a.txt` in its place. Nothing in the twin may be looked up, and names that differ
  /// only in case inside the scope open their own files.
  func testTheScopedOpenNeverReachesACaseTwinOfTheScope() throws {
    let volume = try volume()

    try volume.folder("scope")
    try volume.folder("SCOPE")
    try volume.write("scope/a.txt", "inside")
    try volume.write("SCOPE/a.txt", "twin")
    try volume.write("scope/b.txt", "lower b")
    try volume.write("scope/B.txt", "upper b")

    let scope = try ReadScope(directories: [volume.path("scope")])
    let protected = ProtectedLocations(home: volume.path("home"))
    var looked: [String] = []

    func open(_ path: String, in scope: ReadScope = scope) -> Result<OpenedPath, ScopedOpenError> {
      ScopedOpen.open(path: path, in: scope, protected: protected) { looked.append($0) }
    }

    XCTAssertEqual(volume.text(try open(volume.path("scope/a.txt")).get()), "inside")
    XCTAssertEqual(volume.text(try open(volume.path("scope/b.txt")).get()), "lower b")
    XCTAssertEqual(volume.text(try open(volume.path("scope/B.txt")).get()), "upper b")
    XCTAssertEqual(open(volume.path("scope/A.txt")).failure, .missing)

    looked.removeAll()

    XCTAssertEqual(open(volume.path("SCOPE/a.txt")).failure, .unavailable)
    XCTAssertEqual(open(volume.path("scope/../SCOPE/a.txt")).failure, .unavailable)
    XCTAssertTrue(looked.isEmpty, "the walk looked at \(looked) outside the scope")

    let upperScope = try ReadScope(directories: [volume.path("SCOPE")])

    XCTAssertEqual(volume.text(try open(volume.path("SCOPE/a.txt"), in: upperScope).get()), "twin")

    looked.removeAll()

    XCTAssertEqual(open(volume.path("scope/a.txt"), in: upperScope).failure, .unavailable)
    XCTAssertTrue(looked.isEmpty, "a scope in the other case looked at \(looked)")
  }

  /// Catches a link inside the scope whose target is in the scope's case twin. A folding walk would
  /// take the absolute target as inside the scope and look it up there, answering `missing` for a
  /// path outside the scope.
  func testTheScopedOpenRefusesALinkIntoACaseTwin() throws {
    let volume = try volume()

    try volume.folder("scope")
    try volume.folder("SCOPE")
    try volume.write("SCOPE/secret.txt", "twin")
    try FileManager.default.createSymbolicLink(
      atPath: volume.path("scope/abs.txt"), withDestinationPath: volume.path("SCOPE/secret.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: volume.path("scope/rel.txt"), withDestinationPath: "../SCOPE/secret.txt")

    let scope = try ReadScope(directories: [volume.path("scope")])
    let protected = ProtectedLocations(home: volume.path("home"))

    for name in ["abs.txt", "rel.txt"] {
      XCTAssertEqual(
        ScopedOpen.open(path: volume.path("scope/" + name), in: scope, protected: protected)
          .failure, .unavailable, name)
    }
  }

  /// Catches a slide-image walk that folds case on a case-sensitive volume, with the comparison the
  /// app takes from the grant's volume. A base folder in the grant's case twin lies outside the
  /// grant. A link to an image in the twin is outside it too, where a folding walk would look the
  /// image up in the grant and answer `missing`. An image name opens only the file of that case.
  func testTheSlideWalkNeverReachesACaseTwinOfTheGrant() throws {
    let volume = try volume()

    try volume.folder("grant/deck")
    try volume.folder("GRANT/deck")
    try volume.write("grant/deck/a.png", "lower a")
    try volume.write("grant/deck/A.PNG", "upper a")
    try volume.write("grant/deck/only.png", "only")
    try volume.write("GRANT/deck/secret.png", "twin")
    try FileManager.default.createSymbolicLink(
      atPath: volume.path("grant/deck/abs.png"),
      withDestinationPath: volume.path("GRANT/deck/secret.png"))

    let grant = volume.path("grant")
    let comparison = PathComparison.ofVolume(at: grant)
    let protected = ProtectedLocations(home: volume.path("home"))
    var looked: [String] = []

    func open(_ name: String, relative: [String] = ["deck"]) -> Result<
      OpenedPath, ScopedOpenError
    > {
      ScopedOpen.open(
        relative: relative, name: name, underCanonical: grant, comparison: comparison,
        protected: protected, afterLookup: { looked.append($0) }, afterCheck: nil)
    }

    XCTAssertEqual(volume.text(try open("a.png").get()), "lower a")
    XCTAssertEqual(volume.text(try open("A.PNG").get()), "upper a")
    XCTAssertEqual(open("ONLY.png").failure, .missing)
    XCTAssertEqual(open("only.png", relative: ["DECK"]).failure, .missing)

    XCTAssertNil(
      comparison.relativePart(of: volume.path("GRANT/deck"), inside: grant),
      "a base folder in the grant's other case is inside the grant")
    XCTAssertEqual(comparison.relativePart(of: volume.path("grant/deck"), inside: grant), ["deck"])

    looked.removeAll()

    XCTAssertEqual(open("abs.png").failure, .unavailable)
    XCTAssertEqual(open("../../GRANT/deck/secret.png").failure, .unavailable)
    XCTAssertEqual(open("../GRANT/deck/secret.png", relative: []).failure, .unavailable)
    XCTAssertFalse(looked.contains("GRANT"), "the walk looked up the grant's case twin")
  }
}
