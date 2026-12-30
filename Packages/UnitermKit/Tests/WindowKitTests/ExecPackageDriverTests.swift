import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ControllerTestSupport
import ExecDriver
import ExecTestSupport
import LayoutKit
import PaneModel
import ScriptHost
import ScriptTestSupport
import SourceAccess
import XCTest

@testable import WindowKit

extension ExecPaneFixture {
  var nativeEntry: Data {
    get throws {
      let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
      let products = bundle?.bundleURL.deletingLastPathComponent() ?? URL(fileURLWithPath: ".")

      return try Data(contentsOf: products.appendingPathComponent("ExecNativeFixture"))
    }
  }

  /// A driver package whose entry starts the program its declaration names after it.
  @discardableResult
  func makePackage(
    permissions: [String] = [],
    extra: [String] = [#""role": "driver""#],
    entry: Data? = nil, files: [String: Data] = [:],
    signedWith key: (any ControllerSigningKey)? = nil
  ) throws -> URL {
    var builder = ControllerPackageBuilder(
      files: ["bin/entry": try entry ?? nativeEntry].merging(files) { first, _ in first })

    builder.entryKind = "native"
    builder.entry = "bin/entry"
    builder.permissions = permissions
    builder.extraFields = extra

    let folder = try builder.write(
      signedWith: key, to: scratch.appendingPathComponent("pkg-\(UUID().uuidString.prefix(8))"))

    XCTAssertEqual(chmod(folder.appendingPathComponent("bin/entry").path, 0o755), 0)

    return folder
  }
}

/// A pane's exec driver that names a verified package, with the real verifier, a real native entry
/// that starts the perl test driver, and the real launch authority and Pending Requests store.
///
/// These prove the launch the window builds from a package: what is verified before the prompt, the
/// one combined prompt, what the run is bound to, and what a driver is refused with no prompt. They
/// cannot prove the prompt on screen or the pane strip as drawn. The UI tests drive those.
@MainActor
final class ExecPackageDriverTests: XCTestCase {
  private var runs: URL!

  override func setUp() async throws {
    runs = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-driverruns-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)

    let folder = runs!

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()

    fixture.windows.driverRunsRoot = runs
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
    detail: () -> String = { "" }, _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what). \(detail())", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func declaration(
    _ package: String, _ mode: String, type: String = SlidesFixture.typeID,
    _ rest: [String] = [], directory: String? = nil, keys: [String] = []
  ) throws -> ExecDeclaration {
    try ExecDeclaration(
      package: package, arguments: ExecTestDriver.arguments(mode, type: type, rest),
      directory: directory, environmentKeys: keys)
  }

  private func start(
    _ fixture: ExecPaneFixture, _ declaration: ExecDeclaration
  ) async throws -> (MainWindowController, NodeID) {
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    return (controller, pane)
  }

  private func approve(_ fixture: ExecPaneFixture) async throws {
    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)
  }

  private func runFolders() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []).sorted()
  }

  /// The path with every link resolved, as the kernel reports it. The temporary folder sits behind
  /// a link, and `resolvingSymlinksInPath` strips the `/private` that `realpath` keeps.
  private func real(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }

    defer { free(resolved) }

    return String(cString: resolved)
  }

  private func read(_ file: URL) -> String {
    (try? String(contentsOf: file, encoding: .utf8)) ?? ""
  }

  private func isEnded(_ controller: MainWindowController, _ pane: NodeID) -> Bool {
    if case .ended? = controller.execAttachments[pane]?.state { return true }

    return false
  }

  private func endedText(_ controller: MainWindowController, _ pane: NodeID) -> String {
    if case .ended(let text)? = controller.execAttachments[pane]?.state { return text }

    return ""
  }

  /// Catches a package launch that runs before the one prompt, a prompt that names the pane's
  /// declaration instead of what was verified, a run from the package's own folder, and an
  /// Allow in This Pane that skips the next prompt. The entry runs from the private copy, the
  /// prompt offers Allow Once and Deny only, and no grant remains after the run.
  func testAVerifiedPackageRunsFromItsCopyAfterOnePromptThatOffersOnceAndDeny() async throws {
    let fixture = try makeFixture()
    let data = fixture.scratch.appendingPathComponent("data").path
    let package = try fixture.makePackage(
      permissions: [
        #"{"kind": "clipboard-write"}"#, #"{"kind": "path-read", "directories": ["\#(data)"]}"#,
      ], extra: [#""role": "driver""#, #""environment": ["SYNTHETIC_TOKEN"]"#])
    let output = fixture.scratch.appendingPathComponent("env")
    let authority = fixture.windows.launchAuthority

    fixture.values = ["SYNTHETIC_TOKEN": "fresh"]

    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "env", [output.path], keys: ["SYNTHETIC_TOKEN"]))

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    let request = try XCTUnwrap(authority.requests.first)
    let review = try XCTUnwrap(request.review, "a package launch carries no review")

    XCTAssertEqual(authority.requests.count, 1)
    XCTAssertEqual(review.id, "dev.uniterm.fixture.built")
    XCTAssertEqual(review.name, "Built Fixture")
    XCTAssertEqual(review.entry, "bin/entry")
    XCTAssertEqual(review.source, real(package.path))
    XCTAssertEqual(review.powers.count, 2)
    XCTAssertTrue(review.powers.contains("Replace the clipboard"), "\(review.powers)")
    XCTAssertTrue(review.powers.contains { $0.contains(data) }, "\(review.powers)")
    XCTAssertNil(review.keyFingerprint)
    XCTAssertEqual(request.launch.environment, ["SYNTHETIC_TOKEN": "fresh"])
    XCTAssertNil(controller.execAttachments[pane]?.channel, "the driver started before approval")
    XCTAssertEqual(runFolders().count, 1, "the verified copy is made before the prompt")

    let text = LaunchApprovalText.request(request.launch, pane: "Pane", review: review)

    XCTAssertTrue(text.contains("Built Fixture"), text)
    XCTAssertTrue(text.contains("dev.uniterm.fixture.built"), text)
    XCTAssertTrue(text.contains("Unsigned"), text)
    XCTAssertTrue(text.contains("SYNTHETIC_TOKEN=fresh"), text)
    XCTAssertTrue(text.contains("Replace the clipboard"), text)
    XCTAssertTrue(text.contains(data), text)
    XCTAssertTrue(text.contains("Not verified: the system libraries"), text)

    authority.decide(request.id, .allowInPane)

    XCTAssertEqual(authority.requests.count, 1, "Allow in This Pane answered a package launch")
    XCTAssertTrue(authority.grants.isEmpty)

    authority.decide(request.id, .allowOnce)

    await waitUntil("the driver writes its environment") { read(output).contains("cwd=") }

    let entry = try XCTUnwrap(
      read(output).split(separator: "\n").first { $0.hasPrefix("UNITERM_TEST_ENTRY=") }
    ).dropFirst("UNITERM_TEST_ENTRY=".count)
    let copy = try XCTUnwrap(controller.execAttachments[pane]?.packageRun?.package.entryPath)

    XCTAssertEqual(String(entry), copy)
    XCTAssertTrue(copy.hasPrefix(runs.path) || copy.hasPrefix("/private" + runs.path), copy)
    XCTAssertFalse(String(entry).hasPrefix(package.path), "the entry ran from the package's folder")
    XCTAssertTrue(read(output).contains("SYNTHETIC_TOKEN=fresh"))
    XCTAssertTrue(authority.grants.isEmpty)
  }

  /// Catches a package that is checked after the prompt, and a prompt that shows when it should
  /// not. A Deny runs nothing and leaves no copy. A refused package asks nothing and leaves none.
  func testADeniedLaunchLeavesNoCopyAndTheRunCanBeAskedAgain() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let authority = fixture.windows.launchAuthority
    let (controller, pane) = try await start(fixture, try declaration(package.path, "exit", ["0"]))

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .deny)

    XCTAssertNil(controller.execAttachments[pane]?.channel)
    XCTAssertEqual(runFolders(), [], "a denied launch left its copy")

    await controller.runSettled(pane)

    await waitUntil("the launch asks again") { !authority.requests.isEmpty }
  }

  /// Catches a launch that ends with no transport, such as an applet whose outlet closed before
  /// the approval, and leaves its verified copy behind. The copy is gone once the pane says the
  /// run ended. It cannot prove the removal when the process does spawn. Other tests do.
  func testALaunchThatEndsWithoutATransportLeavesNoCopy() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let authority = fixture.windows.launchAuthority
    let (controller, pane) = try await start(fixture, try declaration(package.path, "exit", ["0"]))

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    XCTAssertEqual(runFolders().count, 1, "the verified copy is made before the prompt")

    let applet = try XCTUnwrap(controller.paneArea.applet(for: pane) as? any AppletCommandHandling)

    applet.events.close()
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the pane reports the run ended") { isEnded(controller, pane) }

    XCTAssertEqual(runFolders(), [], "a launch that spawned nothing left its copy")
  }

  /// Catches a moved package that runs a stale copy or fails without saying where uniterm looked.
  /// The pane says the package was refused and names the absolute path. Nothing asked, nothing ran.
  func testAMovedPackageFailsNamingTheAbsolutePath() async throws {
    let fixture = try makeFixture()
    let missing = fixture.scratch.appendingPathComponent("moved-away").path
    let (controller, pane) = try await start(fixture, try declaration(missing, "exit", ["0"]))

    await waitUntil("the pane reports the failure") { isEnded(controller, pane) }

    XCTAssertTrue(endedText(controller, pane).contains(missing), endedText(controller, pane))
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a controller package that a pane runs, and the control order of the refusal. The text
  /// names the package kind and says what to do instead.
  func testAPaneRefusesAControllerPackageByName() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(extra: [])
    let (controller, pane) = try await start(fixture, try declaration(package.path, "exit", ["0"]))

    await waitUntil("the pane reports the failure") { isEnded(controller, pane) }

    XCTAssertTrue(
      endedText(controller, pane).contains("is a controller"), endedText(controller, pane))
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches an entry that is not a clean signed native program running anyway. A script has no
  /// signature to admit, and a program whose bytes no longer match its signature is not the one
  /// that was signed. Each is refused with the reason before the prompt, and leaves no copy.
  func testAnEntryThatIsNotACleanSignedProgramIsRefusedBeforeThePrompt() async throws {
    let fixture = try makeFixture()
    var damaged = try fixture.nativeEntry

    damaged[damaged.count / 3] ^= 0xFF

    for (name, entry, reason) in [
      ("a script", Data("#!/bin/sh\nexit 0\n".utf8), "Mach-O"),
      ("a program with a broken signature", damaged, "code signature"),
    ] {
      let package = try fixture.makePackage(entry: entry)
      let (controller, pane) = try await start(
        fixture, try declaration(package.path, "exit", ["0"]))

      await waitUntil("\(name) is refused") { isEnded(controller, pane) }

      XCTAssertTrue(endedText(controller, pane).contains(package.path), "\(name)")
      XCTAssertTrue(endedText(controller, pane).contains(reason), endedText(controller, pane))
      XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty, name)
      XCTAssertEqual(runFolders(), [], name)
    }
  }

  /// Catches a signed package read as unsigned, a signature that fails and is read as unsigned, and
  /// a file that no longer matches its digest. The signed package shows its key. A broken
  /// signature and a changed file are refused with the package's path, before the prompt.
  func testASignedPackageShowsItsKeyAndABrokenSignatureOrDigestIsRefused() async throws {
    let fixture = try makeFixture()
    let key = try ControllerFixtures.signingKey()
    let authority = fixture.windows.launchAuthority

    let signed = try fixture.makePackage(signedWith: key)
    _ = try await start(fixture, try declaration(signed.path, "exit", ["0"]))

    await waitUntil("the signed launch asks") { !authority.requests.isEmpty }

    let review = try XCTUnwrap(authority.requests.first?.review)

    XCTAssertEqual(review.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)
    XCTAssertTrue(
      LaunchApprovalText.request(
        try XCTUnwrap(authority.requests.first?.launch), pane: "Pane", review: review
      ).contains("Signed by the key \(ControllerFixtures.Hello.keyFingerprint)"))

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .deny)

    let broken = try fixture.makePackage(signedWith: key)
    var signature = try Data(contentsOf: broken.appendingPathComponent("controller.sig"))

    signature[signature.count / 2] ^= 0x01
    try signature.write(to: broken.appendingPathComponent("controller.sig"))

    let changed = try fixture.makePackage(signedWith: key)
    let entry = changed.appendingPathComponent("bin/entry")

    try (try Data(contentsOf: entry) + Data([0])).write(to: entry)

    for package in [broken, changed] {
      let (controller, pane) = try await start(
        fixture, try declaration(package.path, "exit", ["0"]))

      await waitUntil("\(package.lastPathComponent) is refused") { isEnded(controller, pane) }

      XCTAssertTrue(endedText(controller, pane).contains(package.path), endedText(controller, pane))
      XCTAssertTrue(authority.requests.isEmpty)
      XCTAssertEqual(runFolders(), [])
    }
  }

  /// Catches a package whose entry is swapped while the user decides, and still runs. The copy's
  /// entry changes after the prompt appears. Allow Once then refuses the launch, removes the copy,
  /// and shows the reason in the pane.
  func testAnEntrySwappedWhileThePromptWaitsIsNotRun() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let (controller, pane) = try await start(fixture, try declaration(package.path, "exit", ["0"]))
    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    let entry = try XCTUnwrap(controller.execAttachments[pane]?.pendingPackage?.package.entryPath)
    var bytes = try Data(contentsOf: URL(fileURLWithPath: entry))

    bytes[bytes.count / 3] ^= 0xFF

    XCTAssertEqual(chmod(entry, 0o700), 0)
    try bytes.write(to: URL(fileURLWithPath: entry))

    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowOnce)

    await waitUntil("the launch is refused") { isEnded(controller, pane) }

    XCTAssertTrue(
      endedText(controller, pane).contains("entry changed"), endedText(controller, pane))
    XCTAssertNil(controller.execAttachments[pane]?.channel)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a declaration that supplies an environment key the package does not list, which would
  /// give a driver a value its author never said it reads. The pane names the key and nothing runs.
  func testAnEnvironmentKeyThePackageDoesNotListIsRefusedBeforeAnythingRuns() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()

    fixture.values = ["EXTRA": "x"]

    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "exit", ["0"], keys: ["EXTRA"]))

    await waitUntil("the pane reports the failure") { isEnded(controller, pane) }

    XCTAssertTrue(endedText(controller, pane).contains("EXTRA"), endedText(controller, pane))
    XCTAssertTrue(fixture.askedKeys.isEmpty, "the sheet asked for a key nobody lists")
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a copy removed while its run is alive, and one that outlives the run. The folder
  /// stays until the transport ends, and it is gone after. Replacing the package's own files
  /// changes neither the copy nor what runs.
  func testTheCopyLastsUntilTheTransportEndsAndIsNotChangedByTheSource() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let output = fixture.scratch.appendingPathComponent("env")
    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "env", [output.path]))

    try await approve(fixture)
    await waitUntil("the driver writes its environment") { read(output).contains("cwd=") }

    let copy = URL(
      fileURLWithPath: try XCTUnwrap(
        controller.execAttachments[pane]?.packageRun?.package.entryPath))
    let before = try Data(contentsOf: copy)

    try Data("replaced".utf8).write(to: package.appendingPathComponent("bin/entry"))
    try Data("{}".utf8).write(to: package.appendingPathComponent("controller.json"))

    XCTAssertEqual(try Data(contentsOf: copy), before, "the copy followed the source")
    XCTAssertEqual(runFolders().count, 1)
    XCTAssertNotNil(controller.execAttachments[pane]?.channel)

    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the copy is removed") { runFolders().isEmpty }
  }

  /// Catches a copy that carries a skipped folder, and a skipped folder that stops a package from
  /// verifying. The package's dependency folder holds a link and a pipe. Neither is read, copied,
  /// or refused, and the copy holds the listed files only.
  func testASkippedFolderIsNotCopiedIntoTheRun() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""skip": ["node_modules"]"#])
    let junk = package.appendingPathComponent("node_modules/dep", isDirectory: true)

    try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: junk.appendingPathComponent("index.js"))
    try FileManager.default.createSymbolicLink(
      at: junk.appendingPathComponent("escape"), withDestinationURL: URL(fileURLWithPath: "/etc"))
    XCTAssertEqual(mkfifo(junk.appendingPathComponent("pipe").path, 0o600), 0)

    let (controller, pane) = try await start(fixture, try declaration(package.path, "silent"))

    try await approve(fixture)
    await waitUntil("the driver runs") { controller.execAttachments[pane]?.channel?.pid != nil }

    let copy = URL(
      fileURLWithPath: try XCTUnwrap(
        controller.execAttachments[pane]?.packageRun?.package.entryPath)
    ).deletingLastPathComponent().deletingLastPathComponent()

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: copy.appendingPathComponent("node_modules").path))
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: copy.appendingPathComponent("bin/entry").path))

    controller.execAttachments[pane]?.channel?.close()
  }

  /// Catches a copy removed when the driver exits and not when the transport ends. The driver
  /// starts a child in a session of its own that holds the driver's output open, and exits. The
  /// copy stays while the child holds the output, and goes once the child lets go.
  func testTheCopyLastsUntilTheDriversOutputEndsNotUntilItsProcessExits() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let release = fixture.scratch.appendingPathComponent("release")
    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "escaped-child", [release.path]))

    try await approve(fixture)
    await waitUntil("the driver is running") {
      controller.execAttachments[pane]?.channel?.pid != nil
    }

    let pid = try XCTUnwrap(controller.execAttachments[pane]?.channel?.pid)

    await waitUntil("the driver's process is gone") { kill(pid, 0) != 0 }

    try await Task.sleep(for: .milliseconds(500))

    XCTAssertEqual(runFolders().count, 1, "the copy went with the process, not with the transport")

    XCTAssertTrue(FileManager.default.createFile(atPath: release.path, contents: nil))

    await waitUntil("the copy goes once the output ends") { runFolders().isEmpty }
  }

  /// Catches a driver run that keeps the previous run's copy, and a second launch that reuses a
  /// verification from before the package changed. Each Run verifies the package again.
  func testEachRunVerifiesThePackageAgain() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let (controller, pane) = try await start(fixture, try declaration(package.path, "exit", ["0"]))

    try await approve(fixture)
    await waitUntil("the first run ends and its copy goes") {
      isEnded(controller, pane) && runFolders().isEmpty
    }

    try FileManager.default.removeItem(at: package)
    await controller.runSettled(pane)

    await waitUntil("the second run is refused") {
      isEnded(controller, pane) && endedText(controller, pane).contains(package.path)
    }

    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
  }

  /// Catches the pane strip naming the copy's folder or the entry's file name. The strip and the
  /// driver's name in the panel carry the package's own name and ID.
  func testThePaneShowsThePackageIdentity() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "silent", type: SlidesFixture.typeID))

    try await approve(fixture)
    await waitUntil("the driver runs") { controller.execAttachments[pane]?.channel?.pid != nil }

    let text = try XCTUnwrap(controller.execStatus(of: pane)?.text)

    XCTAssertTrue(text.contains("Built Fixture (dev.uniterm.fixture.built)"), text)
    XCTAssertFalse(text.contains("entry"), text)
    XCTAssertTrue(
      MainWindowController.driverName(of: try XCTUnwrap(controller.execAttachments[pane]))
        .hasPrefix("Built Fixture (dev.uniterm.fixture.built) (driver"))

    controller.execAttachments[pane]?.channel?.close()
  }

  /// Catches a verified driver that is asked about a power it never declared, and a declared one
  /// that is not asked. The package declares only the clipboard write. A clipboard read, a command
  /// declaration, and a read of paths are refused with no row. The write reaches the panel.
  func testAnUndeclaredPowerIsRefusedWithNoPromptAndADeclaredOneAsks() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(permissions: [#"{"kind": "clipboard-write"}"#])
    let requests = [
      #"{"type":"clipboard-read"}"#,
      #"{"type":"declare-commands","commands":[{"name":"step","title":"Step"}]}"#,
      #"{"type":"request-read","directories":["/tmp"]}"#,
      #"{"type":"clipboard-write","text":"synthetic"}"#,
    ]
    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "script", requests))

    try await approve(fixture)

    let permissions = fixture.windows.permissionRequests

    func refusalLines() -> [String] {
      controller.statusCenter.history.map(\.text).filter {
        $0.hasPrefix("error message:") && $0.contains("did not declare")
      }
    }

    await waitUntil("the declared write asks") { !permissions.rows.isEmpty }

    // The driver's report of each refusal reaches the status log through its stderr, after the
    // row appears. The row does not signal that the three reports arrived.
    await waitUntil("the driver reports the three refusals") { refusalLines().count >= 3 }

    let log = controller.statusCenter.history.map(\.text)

    XCTAssertEqual(permissions.rows.count, 1, "an undeclared power reached the panel: \(log)")
    XCTAssertTrue(
      try XCTUnwrap(permissions.rows.first).detail.lowercased().contains("clipboard"),
      "\(permissions.rows)")

    XCTAssertEqual(refusalLines().count, 3, "\(log)")

    permissions.decide(try XCTUnwrap(permissions.rows.first?.id), .deny)

    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    for power in [
      ControllerPermission.browserNavigation, .browserRead, .paneCapture, .clipboardRead,
    ] {
      XCTAssertNotNil(attachment.undeclaredRefusal(of: power), power.displayText)
    }

    XCTAssertNil(attachment.undeclaredRefusal(of: .clipboardWrite))
  }

  /// Catches a verified driver whose layout seeds a browser page, or whose command needs browser
  /// navigation, being asked about a power its package never declared. Each is refused with no
  /// row, the layout publishes nothing, and the command never runs. A package that declares the
  /// power is asked.
  func testABrowserPowerTheDriversPackageDidNotDeclareIsRefusedWithNoPrompt() async throws {
    let seeded =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"browser","control":"remote-controlled","url":"https://example.com/"}]}"#
    let powered =
      #"{"split":"row","children":[{"pane-id":"@own"},"#
      + #"{"open":"fixture-powered","control":"remote-controlled"}]}"#
    let go = #"{"leaf":1,"applet":"fixture-powered","schema":[0,0],"name":"go","arguments":{}}"#

    for (name, layout, commands) in [("layout", seeded, []), ("command", powered, [go])] {
      let fixture = try makeFixture()
      let package = try fixture.makePackage()
      let controller = try fixture.openWindow()
      let pane = controller.focusedPane

      controller.enableRemoteControl(pane)
      try controller.declareExecDriver(
        try declaration(package.path, "layout", [layout] + commands), for: pane)
      await controller.runSettled(pane)
      try await approve(fixture)

      await waitUntil("\(name) is refused") {
        controller.statusCenter.history.contains { $0.text.contains("did not declare") }
      }

      XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty, name)
      XCTAssertEqual(controller.execAttachments[pane]?.browserGrants, [], name)

      if name == "layout" {
        XCTAssertEqual(controller.paneIDs.count, 1, "a refused layout published a pane")
      } else {
        let member = try XCTUnwrap(controller.paneIDs.last)
        let applet = try XCTUnwrap(controller.paneArea.applet(for: member) as? PoweredFixture)

        XCTAssertEqual(applet.performed, 0, "an undeclared command ran")
      }
    }

    let fixture = try makeFixture()
    let package = try fixture.makePackage(permissions: [#"{"kind": "browser-navigation"}"#])
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)
    try controller.declareExecDriver(
      try declaration(package.path, "layout", [seeded]), for: pane)
    await controller.runSettled(pane)
    try await approve(fixture)

    await waitUntil("the declared power asks") {
      !fixture.windows.permissionRequests.rows.isEmpty
    }

    XCTAssertEqual(fixture.windows.permissionRequests.rows.count, 1)

    fixture.windows.permissionRequests.decide(
      try XCTUnwrap(fixture.windows.permissionRequests.rows.first?.id), .deny)
  }

  /// Catches a declared clipboard read that is refused. The undeclared read's refusal is in the
  /// test of undeclared powers. A read the package declared reaches the panel.
  func testADeclaredClipboardReadAsks() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(permissions: [#"{"kind": "clipboard-read"}"#])
    _ = try await start(
      fixture, try declaration(package.path, "script", [#"{"type":"clipboard-read"}"#]))

    try await approve(fixture)

    let permissions = fixture.windows.permissionRequests

    await waitUntil("the declared read asks") { !permissions.rows.isEmpty }

    XCTAssertEqual(permissions.rows.count, 1)

    permissions.decide(try XCTUnwrap(permissions.rows.first?.id), .deny)
  }

  /// Catches a start folder that is read twice and resolves to two places, a scope that is wider
  /// than the folder, and a read outside the declared scope that prompts. The folder resolves once
  /// through its link. The launch's directory, the review's folder, and the driver's own working
  /// directory are that one path. A read inside the folder asks, including one named through the
  /// folder's unresolved spelling. A read outside it, through a link that leads out, or by a
  /// relative path that does, is refused with no prompt.
  func testTheStartFolderResolvesOnceAndIsTheWorkingDirectoryAndTheScope() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let real = fixture.scratch.appendingPathComponent("real", isDirectory: true)
    let link = fixture.scratch.appendingPathComponent("link")

    try FileManager.default.createDirectory(
      at: real.appendingPathComponent("trip"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    try FileManager.default.createSymbolicLink(
      at: real.appendingPathComponent("escape"), withDestinationURL: URL(fileURLWithPath: "/usr"))

    let resolved = self.real(real.path)
    let authority = fixture.windows.launchAuthority

    fixture.nextApplet = { PathsFixture() }

    let (controller, _) = try await start(
      fixture,
      try declaration(
        package.path, "declare", type: PathsFixture.typeID,
        [
          #"request:{"type":"request-read","directories":["/usr"]}"#,
          #"request:{"type":"request-read","directories":["./escape"]}"#,
          #"request:{"type":"request-read","directories":["\#(real.path)/escape/bin"]}"#,
          #"request:{"type":"request-read","directories":["\#(real.path)/trip"]}"#,
        ], directory: link.path))

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertEqual(request.review?.startFolder, link.path)
    XCTAssertEqual(request.launch.directory, resolved)

    let prompt = LaunchApprovalText.request(request.launch, pane: "Pane", review: request.review)

    XCTAssertTrue(prompt.contains("Read scope: \(link.path)"), prompt)
    XCTAssertTrue(prompt.contains("  which leads to \(resolved)"), prompt)

    authority.decide(request.id, .allowOnce)

    let permissions = fixture.windows.permissionRequests

    await waitUntil("the read inside the folder asks") { !permissions.rows.isEmpty }

    let log = controller.statusCenter.history.map(\.text)

    XCTAssertEqual(permissions.rows.count, 1, "\(log)")
    XCTAssertEqual(
      log.filter { $0.hasPrefix("error message:") && $0.contains("did not declare") }.count, 3,
      "a request outside the folder, through a link, or by relative path reached the panel: \(log)")
    XCTAssertTrue(
      try XCTUnwrap(permissions.rows.first).detail.contains(real.path + "/trip"),
      "the request named through /var did not reach the panel as written: \(permissions.rows)")

    permissions.decide(try XCTUnwrap(permissions.rows.first?.id), .deny)
  }

  /// Catches a `..` hidden before a marked name standing in the start folder as it was written,
  /// which is what the prompt shows and an approval names. The folder is named by where it leads.
  func testAStartFolderWithAHiddenDotDotIsNamedByWhereItLeads() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let base = real(fixture.scratch.path)

    for name in ["sub", "\u{301}trip"] {
      try FileManager.default.createDirectory(
        atPath: base + "/" + name, withIntermediateDirectories: true)
    }

    let written = base + "/sub/../\u{301}trip"

    XCTAssertNil(PathComparison.plainComponents(of: written))

    _ = try await start(fixture, try declaration(package.path, "exit", ["0"], directory: written))

    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertEqual(
      request.review.flatMap(\.startFolder).map { Data($0.utf8) },
      Data((base + "/\u{301}trip").utf8))

    authority.decide(request.id, .deny)
  }

  /// Catches the written start folder and the scope's rule disagreeing on a marked name, which
  /// drops the driver's whole declared read scope. A `.` before the name goes from both.
  func testTheReadScopeSurvivesAStartFolderWithAMarkedName() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let base = real(fixture.scratch.path)
    let folder = base + "/\u{301}trip"

    try FileManager.default.createDirectory(
      atPath: folder + "/inner", withIntermediateDirectories: true)

    let authority = fixture.windows.launchAuthority

    fixture.nextApplet = { PathsFixture() }

    _ = try await start(
      fixture,
      try declaration(
        package.path, "declare", type: PathsFixture.typeID,
        [#"request:{"type":"request-read","directories":["\#(folder)/inner"]}"#],
        directory: base + "/./\u{301}trip"))

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertEqual(
      request.review.flatMap(\.startFolder).map { Data($0.utf8) }, Data(folder.utf8))

    authority.decide(request.id, .allowOnce)

    let permissions = fixture.windows.permissionRequests

    await waitUntil("the read inside the folder asks") { !permissions.rows.isEmpty }

    permissions.decide(try XCTUnwrap(permissions.rows.first?.id), .deny)
  }

  /// Catches a start folder whose real path is not valid UTF-8 being reported as not there.
  func testAStartFolderWhoseRealPathIsNotUTF8IsRefusedForThatReason() {
    let outcome = MainWindowController.launchFolder(
      "/synthetic/folder", found: .notUTF8, isReadScope: true)

    guard case .failure(let failure) = outcome else { return XCTFail("the folder was taken") }

    XCTAssertTrue(failure.text.contains("not valid UTF-8"), failure.text)
  }

  /// Catches a driver that starts in a folder other than the one the review showed. The driver's
  /// own working directory is the resolved path of the declaration's directory.
  func testTheDriverStartsInTheFolderTheReviewShowed() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let real = fixture.scratch.appendingPathComponent("real", isDirectory: true)
    let link = fixture.scratch.appendingPathComponent("link")
    let output = fixture.scratch.appendingPathComponent("env")

    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

    let resolved = self.real(real.path)

    _ = try await start(
      fixture, try declaration(package.path, "env", [output.path], directory: link.path))

    try await approve(fixture)
    await waitUntil("the driver writes its environment") { read(output).contains("cwd=") }

    XCTAssertTrue(read(output).hasPrefix("cwd=\(resolved)\n"), read(output))
  }

  /// Catches a start folder that is missing or is a file, which the package would read as its scope.
  func testAMissingStartFolderIsRefusedBeforeThePrompt() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let missing = fixture.scratch.appendingPathComponent("nowhere").path
    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "exit", ["0"], directory: missing))

    await waitUntil("the pane reports the failure") { isEnded(controller, pane) }

    XCTAssertTrue(endedText(controller, pane).contains(missing), endedText(controller, pane))
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a bare executable that the package work changed. It keeps its review-free request,
  /// offers Allow in This Pane, and keeps the pane's grant.
  func testABareExecutableLaunchesAsBefore() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(fixture.declaration("exit", ["0"]), for: pane)
    await controller.runSettled(pane)

    let request = try XCTUnwrap(authority.requests.first)

    XCTAssertNil(request.review)

    authority.decide(request.id, .allowInPane)

    XCTAssertEqual(authority.grants.count, 1)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a restored layout that verifies, asks, or runs a package before the user chooses Run,
  /// and a layout that loses the package. The restored pane is idle and holds the package path.
  func testARestoredPackagePaneRunsNothingUntilRun() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage()
    let first = try fixture.openWindow()

    try first.declareExecDriver(
      try declaration(package.path, "exit", ["0"]), for: first.focusedPane)

    let saved = try XCTUnwrap(first.savedWindow())
    let text = String(
      decoding: try LayoutCodec.encode(SavedLayout(windows: [saved])), as: UTF8.self)

    XCTAssertTrue(text.contains(#""package""#), text)

    let restored = fixture.windows.open(
      restoring: RestoredWindow(saved: try LayoutCodec.decode(Data(text.utf8)).windows[0]))

    fixture.prepare(restored)

    let pane = restored.focusedPane

    XCTAssertEqual(restored.execAttachments[pane]?.declaration.package, package.path)
    XCTAssertEqual(restored.execStatus(of: pane)?.action, "Run")
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertNil(restored.execAttachments[pane]?.channel)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a package started in a folder that could not be checked, whose written path would
  /// then stand in the read scope the user approves.
  func testAStartFolderThatCannotBeCheckedEndsTheLaunchBeforeItIsAskedAbout() async throws {
    let fixture = try makeFixture()
    let package = try fixture.makePackage(
      extra: [#""role": "driver""#, #""read-start-folder": true"#])
    let folders = SwitchedFolders()
    let directory = fixture.scratch.path

    fixture.windows.folderResolver = folders.resolving
    fixture.windows.linkResolver = fixture.windows.folderResolver
    folders.lose(directory)

    let (controller, pane) = try await start(
      fixture, try declaration(package.path, "exit", ["0"], directory: directory))
    let attachment = try XCTUnwrap(controller.execAttachments[pane])

    await waitUntil("the launch ends") {
      if case .ended = attachment.state { return true }

      return false
    }

    guard case .ended(let message) = attachment.state else { return XCTFail("\(attachment.state)") }

    XCTAssertEqual(
      message,
      MainWindowController.uncheckedLaunchFolder(directory, reason: SwitchedFolders.reason))
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertNil(attachment.pendingPackage)
    XCTAssertEqual(runFolders(), [], "the verified copy stayed")
  }

  /// Catches a declared folder that could not be checked and still allows a request by its written
  /// path, and a refusal that calls such a request undeclared.
  func testADeclaredFolderThatCannotBeCheckedAllowsNoRequest() async throws {
    let folders = SwitchedFolders()
    let base = real(runs.path)
    let gate = DriverReadGate(id: "dev.example.gate", declared: [base + "/kept", base + "/lost"])

    for name in ["kept", "lost", "other"] {
      try FileManager.default.createDirectory(
        at: runs.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    folders.lose(base + "/lost")

    func refusal(of folder: String) async throws -> AppletCommandError? {
      let scope = try ReadScope(approved: [folder])
      let found = await ResolvedFolders.of(scope.directories, using: folders.resolving)

      return await gate.refusal(of: scope, found: found, using: folders.resolving)
    }

    let kept = try await refusal(of: base + "/kept")
    let lost = try await refusal(of: base + "/lost/inner")
    let other = try await refusal(of: base + "/other")

    XCTAssertNil(kept)
    XCTAssertEqual(lost?.message, MainWindowController.readNotChecked.message)
    XCTAssertEqual(other?.message, MainWindowController.readNotChecked.message)

    folders.find(base + "/lost")

    let found = try await refusal(of: base + "/other")

    XCTAssertEqual(found?.code, .refused)
  }
}
