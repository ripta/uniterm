import AppKit
import AppletFixtures
import AppletKit
import ControllerPackage
import ControllerTestSupport
import ControllerTrust
import ExecDriver
import ExecTestSupport
import PaneModel
import ScriptTestSupport
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// A script driver package against the real verifier, the real policy and binding files, a real
/// script host, and the perl test driver, run by interpreters of every shape the user may bind.
///
/// These prove what the launch binds to a verified script, what the interpreter binding keeps
/// apart, and that a remembered approval holds across an interpreter that re-launches itself. They
/// cannot prove the prompt on screen. The UI tests drive that.
@MainActor
final class ExecScriptDriverTests: XCTestCase {
  private var runs: URL!
  private var folder: URL!
  private var host: ScriptHost!
  private var fixture: ExecPaneFixture!
  private let clipboard = MemoryClipboard()

  override func setUp() async throws {
    folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(
        "uniterm-scriptdriver-\(UUID().uuidString.prefix(8))", isDirectory: true)
    runs = folder.appendingPathComponent("runs", isDirectory: true)

    let sockets = folder.appendingPathComponent("s", isDirectory: true)

    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: true)

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: sockets),
      issueProducer: { _ in .noWindow },
      controllers: ControllerSettings(
        runsRoot: folder.appendingPathComponent("script-runs"),
        helper: BundleHelperIdentity(helperURL: folder.appendingPathComponent("none")),
        trustDirectory: folder.appendingPathComponent("trust")))

    fixture = try ExecPaneFixture()
    fixture.windows.driverRunsRoot = runs
    fixture.windows.wireControllers(to: host)
    fixture.windows.clipboard = clipboard
  }

  override func tearDown() async throws {
    fixture.cleanUp()
    host.stop()
    try? FileManager.default.removeItem(at: folder)

    host = nil
    fixture = nil
  }

  // MARK: Helpers

  private static let perl = "/usr/bin/perl"
  private let write = #"{"type":"clipboard-write","text":"synthetic"}"#

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what)", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private var bindings: InterpreterBindingStore {
    InterpreterBindingStore(directory: folder.appendingPathComponent("trust"))
  }

  private var info: URL { fixture.scratch.appendingPathComponent("info") }

  /// A script driver package whose script is the perl test driver. The descriptor names the
  /// command `perl`, and the interpreter's path is the user's.
  @discardableResult
  private func makePackage(
    command: String = "perl", suggested: String? = "/usr/bin/perl", flags: [String] = [],
    permissions: [String] = [#"{"kind": "clipboard-write"}"#], environment: [String] = [],
    files: [String: Data] = [:], id: String = "dev.uniterm.fixture.script",
    signedWith key: (any ControllerSigningKey)? = nil
  ) throws -> URL {
    var builder = ControllerPackageBuilder(
      files: ["driver.pl": try Data(contentsOf: URL(fileURLWithPath: ExecTestDriver.script))]
        .merging(files) { _, override in override })
    let quoted = { (text: String) in #""\#(text)""# }
    var entry = #", "command": \#(quoted(command))"#

    if let suggested { entry += #", "suggested-path": \#(quoted(suggested))"# }

    if !flags.isEmpty { entry += #", "flags": [\#(flags.map(quoted).joined(separator: ", "))]"# }

    builder.id = id
    builder.entryKind = "interpreter"
    builder.entry = "driver.pl"
    builder.entryFields = entry
    builder.permissions = permissions
    builder.extraFields = [#""role": "driver""#]

    if !environment.isEmpty {
      builder.extraFields.append(
        #""environment": [\#(environment.map(quoted).joined(separator: ", "))]"#)
    }

    return try builder.write(
      signedWith: key,
      to: fixture.scratch.appendingPathComponent("pkg-\(UUID().uuidString.prefix(8))"))
  }

  /// Runs the package's driver, which writes where it ran from and then sends `messages`.
  private func start(
    _ package: URL, messages: [String]? = nil, keys: [String] = []
  ) async throws -> (MainWindowController, NodeID) {
    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let arguments = Array(
      ExecTestDriver.arguments(
        "info-script", type: SlidesFixture.typeID, [info.path] + (messages ?? [write])
      ).dropFirst(2))
    let declaration = try ExecDeclaration(
      package: package.path, arguments: arguments, directory: nil, environmentKeys: keys)

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    return (controller, pane)
  }

  private func nextRequest() async throws -> ExecLaunchAuthority.Request {
    let authority = fixture.windows.launchAuthority

    await waitUntil("the launch reaches the panel") { !authority.requests.isEmpty }

    return try XCTUnwrap(authority.requests.first)
  }

  private func fields() -> [String: String] {
    let text = (try? String(contentsOf: info, encoding: .utf8)) ?? ""

    return Dictionary(
      text.split(separator: "\n").map { line in
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)

        return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
      }, uniquingKeysWith: { $1 })
  }

  private func ranFromTheCopy() -> Bool {
    let script = fields()["script"] ?? ""

    return script.hasSuffix("/driver.pl") && script.contains("/run.")
      && !script.contains("/pkg-")
  }

  private func isEnded(_ controller: MainWindowController, _ pane: NodeID) -> String? {
    if case .ended(let text)? = controller.execAttachments[pane]?.state { return text }

    return nil
  }

  private func runFolders() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []).sorted()
  }

  // MARK: The first launch and the binding

  /// Catches a script driver that runs without an interpreter the user chose, one that runs a path
  /// that is not plain and absolute, and one that does not run the verified copy. The first launch
  /// shows the suggestion and answers nothing until the user types a usable path. Every later
  /// launch shows the bound path and takes no other, so a bound path cannot be swapped through the
  /// authority. The script that runs is the snapshot's copy.
  func testTheFirstLaunchAsksForTheInterpreterAndEveryLaterOneShowsTheBoundPath() async throws {
    let package = try makePackage(flags: ["-w"])
    let authority = fixture.windows.launchAuthority

    _ = try await start(package)

    var request = try await nextRequest()
    var review = try XCTUnwrap(request.review?.interpreter)

    XCTAssertEqual(review.command, "perl")
    XCTAssertEqual(review.flags, ["-w"])
    XCTAssertEqual(review.suggested, Self.perl)
    XCTAssertNil(review.bound)
    XCTAssertTrue(review.keeps)

    authority.decide(request.id, .allowOnce)
    authority.decide(request.id, .allowOnce, interpreter: "perl")
    authority.decide(request.id, .allowOnce, interpreter: "/usr/../usr/bin/perl")

    XCTAssertEqual(authority.requests.count, 1, "an answer with no usable path was taken")

    authority.decide(request.id, .allowOnce, interpreter: Self.perl)

    await waitUntil("the driver says where it ran") { !fields().isEmpty }

    XCTAssertTrue(ranFromTheCopy(), "\(fields())")
    XCTAssertEqual(bindings.read().bindings.map(\.path), [Self.perl])
    XCTAssertEqual(
      bindings.read().bindings.first?.key,
      InterpreterBindingKey(
        packageID: "dev.uniterm.fixture.script", command: "perl", keyFingerprint: nil))

    try? FileManager.default.removeItem(at: info)
    _ = try await start(package)

    request = try await nextRequest()
    review = try XCTUnwrap(request.review?.interpreter)

    XCTAssertEqual(review.bound, Self.perl)

    let text = LaunchApprovalText.request(
      request.launch, pane: "Pane", review: try XCTUnwrap(request.review))

    XCTAssertTrue(text.contains("Runs: \(Self.perl) -w a verified copy of driver.pl"), text)
    XCTAssertTrue(text.contains("Interpreter: perl at \(Self.perl), your choice"), text)

    authority.decide(request.id, .allowOnce, interpreter: "/usr/bin/false")

    await waitUntil("the second run says where it ran") { !fields().isEmpty }

    XCTAssertTrue(ranFromTheCopy())
    XCTAssertEqual(bindings.read().bindings.map(\.path), [Self.perl], "the bound path changed")
  }

  /// Catches a binding that does not outlive a new version, an approval, or a revoke, which would
  /// ask the user for the same interpreter on every release.
  func testTheBindingSurvivesANewVersionAndARevokedApproval() async throws {
    let package = try makePackage()
    let authority = fixture.windows.launchAuthority

    _ = try await start(package)

    var request = try await nextRequest()

    authority.decide(request.id, .trustVersion, interpreter: Self.perl)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    let newer = try makePackage(files: ["data": Data("v2".utf8)])

    _ = try await start(newer)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.interpreter?.bound, Self.perl, "a new version asked again")
    XCTAssertEqual(request.review?.held, [], "a new version holds nothing of the old approval")

    authority.decide(request.id, .deny)

    let selector = try XCTUnwrap(
      host.controllerSettings?.trust?.read().policies.first?.selector)

    let failure = await host.forgetPolicy(selector)

    XCTAssertNil(failure)

    _ = try await start(package)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.interpreter?.bound, Self.perl, "a revoke took the binding")

    authority.decide(request.id, .deny)
  }

  /// Catches Trust This Identity on a script driver with no interpreter bound that saves the
  /// approval but not the pick, saves the pick under the wrong key, or asks again for either on a
  /// newer signed version. The first run binds the interpreter under the signing key and saves the
  /// identity approval. A newer version signed by the same key holds the powers and the path.
  func testTrustThisIdentityWithAnUnboundInterpreterKeepsBothForTheNextSignedVersion()
    async throws
  {
    let key = try ControllerFixtures.signingKey()
    let authority = fixture.windows.launchAuthority

    _ = try await start(try makePackage(signedWith: key))

    var request = try await nextRequest()

    XCTAssertNil(request.review?.interpreter?.bound)
    XCTAssertEqual(request.review?.offers, [.version, .identity])

    authority.decide(request.id, .trustIdentity, interpreter: Self.perl)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    let saved = bindings.read().bindings

    XCTAssertEqual(saved.map(\.path), [Self.perl])
    XCTAssertNotNil(saved.first?.key.keyFingerprint, "the pick is keyed to the signing key")

    let policies = host.controllerSettings?.trust?.read().policies ?? []

    XCTAssertEqual(policies.count, 1)

    guard case .driverIdentity(_, let signer)? = policies.first?.selector else {
      return XCTFail("the approval is not an identity approval: \(policies)")
    }

    XCTAssertEqual(saved.first?.key.keyFingerprint, signer, "the pick and the approval share a key")

    let newer = try makePackage(files: ["data": Data("v2".utf8)], signedWith: key)

    _ = try await start(newer)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.interpreter?.bound, Self.perl, "a new version asked again")
    XCTAssertEqual(request.review?.held.count, 1, "the identity approval holds the powers")
    XCTAssertEqual(request.review?.offers, [], "nothing is left to approve")

    authority.decide(request.id, .deny)
  }

  /// Catches a binding that answers for another package. Two packages that share an ID and differ
  /// in command or signing key each ask for their own, and a new version that changes its command
  /// asks again.
  func testPackagesThatDifferInCommandOrKeyEachAskForTheirOwnBinding() async throws {
    let authority = fixture.windows.launchAuthority

    _ = try await start(try makePackage())

    var request = try await nextRequest()

    authority.decide(request.id, .allowOnce, interpreter: Self.perl)

    await waitUntil("the first run starts") { !fields().isEmpty }

    let key = try ControllerFixtures.signingKey()

    for (what, package) in [
      ("another command", try makePackage(command: "ruby", suggested: nil)),
      ("another key", try makePackage(signedWith: key)),
      ("another ID", try makePackage(id: "dev.uniterm.fixture.other")),
    ] {
      _ = try await start(package)

      request = try await nextRequest()

      XCTAssertNil(request.review?.interpreter?.bound, "\(what) shared the binding")

      authority.decide(request.id, .deny)
    }

    XCTAssertEqual(bindings.read().bindings.count, 1, "a deny saved a binding")
  }

  /// Catches a pick that is written over a file this build cannot read, and one that is lost with
  /// no word. The prompt says the pick will not be kept, the file stays byte for byte, the run uses
  /// the pick, and the next launch asks again.
  func testAnUnreadableBindingStoreIsKeptAndAPickAppliesToOneRun() async throws {
    let text = #"{"format":9,"bindings":[{"why":"a newer build"}]}"#
    let file = folder.appendingPathComponent("trust/interpreters.json")

    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)

    let package = try makePackage()
    let authority = fixture.windows.launchAuthority

    _ = try await start(package)

    var request = try await nextRequest()
    let review = try XCTUnwrap(request.review)
    let prompt = LaunchApprovalText.request(request.launch, pane: "Pane", review: review)

    XCTAssertEqual(review.interpreter?.keeps, false)
    XCTAssertTrue(prompt.contains("applies to this run only and is not kept"), prompt)

    authority.decide(request.id, .allowOnce, interpreter: Self.perl)

    await waitUntil("the run uses the pick") { !fields().isEmpty }

    XCTAssertEqual(try Data(contentsOf: file), Data(text.utf8), "the file was written over")

    try? FileManager.default.removeItem(at: info)
    _ = try await start(package)

    request = try await nextRequest()

    XCTAssertNil(request.review?.interpreter?.bound, "a pick that was not kept was shown again")

    authority.decide(request.id, .deny)
  }

  // MARK: The interpreter's shape

  /// Each interpreter the user may bind, as the path to bind and the proof it was the one that ran.
  private func interpreters() throws -> [(name: String, path: String, launcher: Bool)] {
    let manager = FileManager.default
    let bin = fixture.scratch.appendingPathComponent("interpreters", isDirectory: true)
    let products = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }?.bundleURL
      .deletingLastPathComponent()
    let launcher = try XCTUnwrap(products?.appendingPathComponent("ExecInterpreterFixture"))

    try manager.createDirectory(at: bin, withIntermediateDirectories: true)

    let built = bin.appendingPathComponent("local-build/bin/perl-like")

    try manager.createDirectory(
      at: built.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.copyItem(at: launcher, to: built)

    let shim = bin.appendingPathComponent("shims/perl")

    try manager.createDirectory(
      at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexec /usr/bin/perl \"$@\"\n".utf8).write(to: shim)
    XCTAssertEqual(chmod(shim.path, 0o755), 0)

    return [
      ("the system interpreter", Self.perl, false),
      ("a re-executing launcher, as Homebrew's", launcher.path, true),
      ("a locally built interpreter", built.path, true),
      ("a pyenv-style shim", shim.path, false),
    ]
  }

  /// Catches an approval that does not survive the interpreter's own re-launch, which would break
  /// a Homebrew Python before its script's first line. Each interpreter runs the verified copy,
  /// Trust This Version saves the power, and a second run uses it with no row.
  func testEveryKindOfInterpreterRunsTheCopyAndKeepsARememberedApprovalAcrossItsReLaunch()
    async throws
  {
    let authority = fixture.windows.launchAuthority

    for (index, interpreter) in try interpreters().enumerated() {
      let package = try makePackage(id: "dev.uniterm.fixture.shape\(index)")

      clipboard.text = nil
      try? FileManager.default.removeItem(at: info)

      _ = try await start(package)

      var request = try await nextRequest()

      authority.decide(request.id, .trustVersion, interpreter: interpreter.path)

      await waitUntil("\(interpreter.name) writes") { clipboard.text == "synthetic" }

      XCTAssertTrue(ranFromTheCopy(), "\(interpreter.name): \(fields())")

      if interpreter.launcher {
        XCTAssertEqual(fields()["launcher"], interpreter.path, "\(interpreter.name) did not run")
      }

      clipboard.text = nil

      _ = try await start(package)

      request = try await nextRequest()

      XCTAssertEqual(request.review?.held.count, 1, interpreter.name)
      XCTAssertEqual(request.review?.interpreter?.bound, interpreter.path, interpreter.name)

      authority.decide(request.id, .allowOnce)

      await waitUntil("\(interpreter.name) writes with no row") { clipboard.text == "synthetic" }

      XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty, interpreter.name)
    }
  }

  /// Catches a bound interpreter that is gone or cannot run starting anyway, or failing with no
  /// word about where to change it.
  func testAnInterpreterThatIsNotThereIsReportedAndNothingRuns() async throws {
    let authority = fixture.windows.launchAuthority
    let (controller, pane) = try await start(try makePackage())
    let request = try await nextRequest()

    authority.decide(request.id, .allowOnce, interpreter: "/usr/bin/uniterm-no-such-interpreter")

    await waitUntil("the pane reports it") { isEnded(controller, pane) != nil }

    let text = try XCTUnwrap(isEnded(controller, pane))

    XCTAssertTrue(text.contains("/usr/bin/uniterm-no-such-interpreter"), text)
    XCTAssertTrue(text.contains("Controllers & Permissions"), text)
    XCTAssertTrue(fields().isEmpty)
    XCTAssertEqual(runFolders(), [], "the copy outlived a launch that never started")
  }

  // MARK: What changes, and what the user is told

  /// Catches a changed script that runs under the old approval, and a script swapped in the copy
  /// while the prompt waits that runs at all. A changed package asks again under Trust This
  /// Version, and the copy is re-read as a whole before the spawn.
  func testAChangedScriptAsksAgainAndASwappedCopyDoesNotRun() async throws {
    let authority = fixture.windows.launchAuthority
    let package = try makePackage()

    _ = try await start(package)

    var request = try await nextRequest()

    authority.decide(request.id, .trustVersion, interpreter: Self.perl)

    await waitUntil("the remembered write lands") { clipboard.text == "synthetic" }

    let edited = try makePackage(files: ["driver.pl": Data("# edited\n".utf8)])

    _ = try await start(edited)

    request = try await nextRequest()

    XCTAssertEqual(request.review?.held, [], "a changed script kept the approval")

    authority.decide(request.id, .deny)

    let (controller, pane) = try await start(try makePackage(files: ["extra": Data("x".utf8)]))

    request = try await nextRequest()

    let copy = try XCTUnwrap(controller.execAttachments[pane]?.pendingPackage?.package)
    let script = copy.snapshot.directory.appendingPathComponent("extra")

    XCTAssertEqual(chmod(copy.snapshot.directory.path, 0o700), 0)
    XCTAssertEqual(chmod(script.path, 0o600), 0)
    try Data("changed".utf8).write(to: script)

    try? FileManager.default.removeItem(at: info)
    authority.decide(request.id, .allowOnce)

    await waitUntil("the pane refuses it") { isEnded(controller, pane) != nil }

    XCTAssertTrue(try XCTUnwrap(isEnded(controller, pane)).contains("changed"))
    XCTAssertTrue(fields().isEmpty, "a swapped copy ran")
  }

  /// Catches review text that claims more than uniterm verified. It names what stays unverified.
  func testTheReviewNamesWhatStaysUnverified() async throws {
    _ = try await start(try makePackage(flags: ["-w"]))

    let request = try await nextRequest()
    let text = LaunchApprovalText.request(
      request.launch, pane: "Pane", review: try XCTUnwrap(request.review))

    XCTAssertTrue(text.contains("Verified: the package's files, and the command line"), text)
    XCTAssertTrue(text.contains("Not verified: the interpreter and its install"), text)
    XCTAssertTrue(text.contains("its startup files"), text)
    XCTAssertTrue(text.contains("the modules the script imports from outside the package"), text)
    XCTAssertTrue(text.contains("settings such as HOME"), text)
    XCTAssertTrue(text.contains("Arguments after the script:"), text)
    XCTAssertTrue(text.contains("Runs: the interpreter you choose below -w a verified"), text)
    XCTAssertFalse(text.contains("code signature"), text)

    fixture.windows.launchAuthority.decide(request.id, .deny)
  }

  // MARK: The environment

  /// Catches an environment key the package does not list reaching an interpreter uniterm has
  /// never seen. `LUA_INIT` runs code before a Lua script's first line, and the rule that refuses
  /// it is the package's list, not a list of interpreters.
  func testAnInterpreterHookKeyTheDescriptorDoesNotListIsRefused() async throws {
    fixture.values = ["LUA_INIT": "os.execute('x')"]

    let (controller, pane) = try await start(
      try makePackage(command: "lua", suggested: nil), keys: ["LUA_INIT"])

    await waitUntil("the pane refuses it") { isEnded(controller, pane) != nil }

    XCTAssertTrue(try XCTUnwrap(isEnded(controller, pane)).contains("LUA_INIT"))
    XCTAssertTrue(fixture.askedKeys.isEmpty)
    XCTAssertTrue(fixture.windows.launchAuthority.requests.isEmpty)
    XCTAssertEqual(runFolders(), [])
  }

  /// Catches a listed key that does not reach the interpreter with the value the user typed. The
  /// descriptor's list is the author's verified choice, so a listed `HOME` is the user's value.
  func testAListedKeyReachesTheInterpreterWithTheTypedValue() async throws {
    fixture.values = ["HOME": "/synthetic/home"]

    let (_, _) = try await start(try makePackage(environment: ["HOME"]), keys: ["HOME"])
    let request = try await nextRequest()

    XCTAssertEqual(request.launch.environment, ["HOME": "/synthetic/home"])

    fixture.windows.launchAuthority.decide(request.id, .allowOnce, interpreter: Self.perl)

    await waitUntil("the driver says what it saw") { !fields().isEmpty }

    XCTAssertEqual(fields()["home"], "/synthetic/home")
  }

  // MARK: Python

  private func python() throws -> String {
    let process = Process()
    let output = Pipe()

    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--find", "python3"]
    process.standardOutput = output
    process.standardError = Pipe()

    do {
      try process.run()
    } catch {
      throw XCTSkip("xcrun is not available, so there is no python3 to bind")
    }

    process.waitUntilExit()

    let found =
      String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    guard process.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: found) else {
      throw XCTSkip("no python3 is installed")
    }

    return found
  }

  private func runPython(_ binding: String, outside: Bool) async throws {
    let manager = FileManager.default
    let authority = fixture.windows.launchAuthority
    let report = fixture.scratch.appendingPathComponent("report")

    let main = """
      import json, os, sys

      import vendored

      try:
          import outside_mod
          outside = outside_mod.__file__
      except ImportError:
          outside = "none"

      with open(sys.argv[1], "w") as out:
          out.write("vendored=%s\\ninternal=%s\\noutside=%s\\nbytecode=%d\\n" % (
              vendored.__file__, vendored.internal(), outside, sys.flags.dont_write_bytecode))

      here = os.path.dirname(os.path.abspath(__file__))
      os.execv("/usr/bin/perl", ["perl", os.path.join(here, "driver.pl")] + sys.argv[2:])
      """

    let package = try makePackage(
      command: "python3", suggested: nil, flags: ["-B"],
      files: [
        "main.py": Data(main.utf8),
        "vendored/__init__.py": Data(
          "from . import _internal\n\ndef internal():\n    return _internal.VALUE\n".utf8),
        "vendored/_internal.py": Data("VALUE = 'packaged'\n".utf8),
      ])

    var descriptor = try String(
      contentsOf: package.appendingPathComponent("controller.json"), encoding: .utf8)

    descriptor = descriptor.replacingOccurrences(
      of: #""path": "driver.pl""#, with: #""path": "main.py""#)
    descriptor = descriptor.replacingOccurrences(
      of: #""role": "driver""#, with: #""role": "driver", "skip": ["__pycache__"]"#)
    try Data(descriptor.utf8).write(to: package.appendingPathComponent("controller.json"))

    let cache = package.appendingPathComponent("vendored/__pycache__", isDirectory: true)

    try manager.createDirectory(at: cache, withIntermediateDirectories: true)
    try Data("not code".utf8).write(to: cache.appendingPathComponent("x.cpython-39.pyc"))

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane
    let declaration = try ExecDeclaration(
      package: package.path,
      arguments: [report.path]
        + Array(
          ExecTestDriver.arguments("script", type: SlidesFixture.typeID, [write]).dropFirst(2)),
      directory: nil, environmentKeys: [])

    try controller.declareExecDriver(declaration, for: pane)
    await controller.runSettled(pane)

    await waitUntil("the launch reaches the panel or is refused") {
      !authority.requests.isEmpty || isEnded(controller, pane) != nil
    }

    XCTAssertNil(isEnded(controller, pane), "the package was refused")

    let request = try await nextRequest()

    authority.decide(request.id, .trustVersion, interpreter: binding)

    await waitUntil("the Python script writes its report and the driver runs") {
      clipboard.text == "synthetic"
    }

    let lines = try String(contentsOf: report, encoding: .utf8).split(separator: "\n")
    let values = Dictionary(
      uniqueKeysWithValues: lines.map { line -> (String, String) in
        let parts = line.split(separator: "=", maxSplits: 1)

        return (String(parts[0]), String(parts[1]))
      })

    XCTAssertTrue(try XCTUnwrap(values["vendored"]).contains("/run."), "\(values)")
    XCTAssertTrue(try XCTUnwrap(values["vendored"]).hasSuffix("/vendored/__init__.py"))
    XCTAssertEqual(values["internal"], "packaged")
    XCTAssertEqual(values["bytecode"], "1", "the descriptor's flag did not reach Python")

    if outside {
      XCTAssertNotEqual(values["outside"], "none")
      XCTAssertFalse(try XCTUnwrap(values["outside"]).contains("/run."))
    }

    XCTAssertTrue(
      LaunchApprovalText.request(
        request.launch, pane: "Pane", review: try XCTUnwrap(request.review)
      ).contains("modules the script imports from outside the package"))
    XCTAssertTrue(
      fixture.windows.permissionRequests.rows.isEmpty, "uniterm raised a question about imports")

    clipboard.text = nil
    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the first run ends") { controller.execAttachments[pane]?.isBusy == false }

    await controller.runSettled(pane)

    let again = try await nextRequest()

    XCTAssertEqual(again.review?.held.count, 1)
    authority.decide(again.id, .allowOnce)

    await waitUntil("the second run writes with no row") { clipboard.text == "synthetic" }

    XCTAssertTrue(fixture.windows.permissionRequests.rows.isEmpty)
  }

  /// Catches a vendored library that does not import from the snapshot, a skipped `__pycache__`
  /// that refuses the package, a flag the descriptor fixes that does not reach Python, and uniterm
  /// bundling or warning about an unpackaged import. The interpreter is a virtual environment's
  /// `bin/python3`, bound as it is, since its own place is how Python finds the environment.
  func testAPythonDriverInAVirtualEnvironmentImportsItsPackagedLibraryFromTheCopy() async throws {
    let python = try python()
    let venv = fixture.scratch.appendingPathComponent("venv")
    let process = Process()

    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = ["-m", "venv", "--without-pip", venv.path]
    process.standardOutput = Pipe()
    process.standardError = Pipe()

    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else { throw XCTSkip("python3 cannot make a venv here") }

    let site = try FileManager.default.subpathsOfDirectory(atPath: venv.path)
      .first { $0.hasSuffix("site-packages") }
    let packages = venv.appendingPathComponent(try XCTUnwrap(site))

    try Data("VALUE = 1\n".utf8).write(to: packages.appendingPathComponent("outside_mod.py"))

    try await runPython(venv.appendingPathComponent("bin/python3").path, outside: true)
  }

  /// The same package under a Homebrew Python when this machine has one. Its `python3` re-launches
  /// into the framework's own `Python.app`, so a remembered approval must hold across that.
  func testAPythonDriverUnderHomebrewKeepsItsApprovalAcrossTheFrameworkReLaunch() async throws {
    let brew = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }

    guard let brew else { throw XCTSkip("no Homebrew Python is installed") }

    try await runPython(brew, outside: false)
  }
}
