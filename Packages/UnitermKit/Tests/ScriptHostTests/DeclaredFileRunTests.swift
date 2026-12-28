import ControllerPackage
import ControllerTestSupport
import ControllerTrust
import CryptoKit
import Darwin
import Foundation
import PaneModel
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import SourceAccess
import StatusKit
import XCTest
import os

@testable import ScriptHost

/// Declared script files end to end: the real command, the real Janet reader and loader, and the
/// app's own admission, against a host whose window layer is a fake.
///
/// As in the controller tests, the bundle's command is a signed copy of the SwiftPM helper.
@MainActor
final class DeclaredFileRunTests: XCTestCase {
  private var directory: URL!
  private var runs: URL!
  private var work: URL!
  private var trust: URL!
  private var host: ScriptHost!
  private let center = StatusCenter()
  private let folders = SwitchedFolders()

  private var seenReviews: [ControllerReview] = []
  private var seenRuns: [ControllerRun] = []
  private var reviewWatch: ChangeObservers.Token?

  /// The undeclared scripts here run in unsafe mode, and each review is answered to ask on each
  /// use. The strict mode and the unsafe review have their own tests.
  private var settings: TestScriptSettings!
  private var undeclaredWatch: ChangeObservers.Token?

  /// How the tests answer each startup review. A test that answers itself sets it to nil.
  private var reviewAnswer: ControllerReviewChoice? = .allowForSession

  /// What the host's page indexer does in a PDF test. A test sets it, and the host calls it with the
  /// descriptor the command passed.
  private var indexer: ScriptHost.PageIndexer?

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    work = try ControllerFixtures.temporaryFolder()
    runs = work.appendingPathComponent("runs")
    trust = work.appendingPathComponent("trust")
    settings = TestScriptSettings(mode: .unsafe)

    try startHost()
  }

  override func tearDown() async throws {
    host.stop()
    settings.remove()
    try? FileManager.default.removeItem(at: directory)
    ControllerSnapshot.removeStale(in: runs)
    try? FileManager.default.removeItem(at: work)
  }

  private func startHost(helper: (any ControllerHelperIdentity)? = nil) throws {
    host = try ScriptFixtures.makeFileHost(
      directory: directory, work: work, helper: helper, settings: settings.store,
      center: center,
      pageIndexer: { [weak self] descriptor in
        guard let indexer = self?.indexer else {
          return .failure(.init(text: "no indexer in this test"))
        }

        return await indexer(descriptor)
      })
    host.folderResolver = folders.resolving
    host.linkResolver = host.folderResolver
    undeclaredWatch = host.answerUndeclaredReviews(with: .askEachUse)
    reviewWatch = host.changes.add { [weak self] in
      guard let self else { return }

      // A review changes while its lookups land, so each is counted once by its identity.
      for review in host.controllerReviews
      where !seenReviews.contains(where: { $0.id == review.id }) {
        seenReviews.append(review)

        if let answer = reviewAnswer {
          Task { @MainActor in await self.host.decideReview(review.id, answer) }
        }
      }
    }
    host.onControllersChanged = { [weak self] in
      guard let self else { return }

      for run in host.allControllerRuns() where !seenRuns.contains(run) {
        seenRuns.append(run)
      }
    }
  }

  // MARK: Helpers

  private var runFolders: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
  }

  private func source(_ text: String, named name: String = "tidy") throws -> URL {
    let file = work.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).janet")

    try Data(text.utf8).write(to: file)

    return file
  }

  /// A file whose first form declares `permissions` under `header`, followed by `body`.
  private func declared(
    _ body: String, header: String = #"{:name "Tidy"}"#,
    permissions: [String] = ["{:kind :pane-control}"], named name: String = "tidy"
  ) throws -> URL {
    try source(
      "(declare-permissions \(header)\n  \(permissions.joined(separator: "\n  ")))\n\n\(body)\n",
      named: name)
  }

  private func environment(adding extra: [String: String] = [:]) -> [String: String] {
    var inherited = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }

    inherited["UNITERM_SOCKET"] = nil

    return inherited.merging(extra) { _, new in new }
  }

  private func start(
    _ file: URL, allow: [String] = [], arguments: [String] = [], input: Pipe? = nil
  ) throws -> (process: HelperHandle, output: LineCollector, errors: LineCollector) {
    let output = Pipe()
    let errors = Pipe()

    let process = try HelperHandle.spawn(
      executable: try HardenedHelper.url(),
      arguments: ["run", "--socket", host.instanceAddress] + allow.flatMap { ["--allow", $0] }
        + [file.path] + arguments,
      environment: environment(),
      standardInput: input.map { .file($0.fileHandleForReading) } ?? .null,
      standardOutput: .file(output.fileHandleForWriting),
      standardError: .file(errors.fileHandleForWriting),
      deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)])

    let collected = LineCollector(output.fileHandleForReading, retaining: output)
    let failures = LineCollector(errors.fileHandleForReading, retaining: errors)

    try? output.fileHandleForWriting.close()
    try? errors.fileHandleForWriting.close()

    return (process, collected, failures)
  }

  private func run(
    _ file: URL, allow: [String] = [], arguments: [String] = [],
    environment extra: [String: String] = [:]
  ) async throws -> HelperRun {
    try await ScriptFixtures.finish(
      try HelperHandle.spawn(
        executable: try HardenedHelper.url(),
        arguments: ["run", "--socket", host.instanceAddress] + allow.flatMap { ["--allow", $0] }
          + [file.path] + arguments,
        environment: environment(adding: extra), directory: work,
        deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)]))
  }

  // MARK: Review

  /// Catches a declared file that runs before the user has seen its powers. The review lists the
  /// declared powers and the declared name, the file has printed nothing while it waits, and once
  /// the user answers, the file runs.
  func testAValidDeclarationShowsAReviewListingItsPowersBeforeAnyCodeRuns() async throws {
    reviewAnswer = nil

    let file = try declared(
      #"(print "ran")"#,
      permissions: [
        "{:kind :pane-control}", "{:kind :clipboard-read}",
      ])
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertEqual(review.name, "Tidy")
    XCTAssertEqual(review.identity.artifact, .file)
    XCTAssertEqual(review.requested, [.paneControl, .clipboardRead])
    XCTAssertEqual(started.output.text, "", "the file ran before the review was answered")
    XCTAssertTrue(started.process.isRunning)
    XCTAssertTrue(runFolders.isEmpty, "a declared file wrote a copy while it waited")

    let failure = await host.decideReview(review.id, .allowOnce)

    XCTAssertNil(failure)
    expect(await waitUntil { !started.process.isRunning }, "the file never ran")
    XCTAssertEqual(try started.process.exitStatus(), .exited(0), started.errors.text)
    XCTAssertEqual(started.output.text, "ran\n")
    XCTAssertTrue(runFolders.isEmpty, "a declared file wrote a copy")
  }

  /// Catches a review that titles a file by something other than its declared name, and an
  /// unnamed file that is not shown by its file name.
  func testAnUnnamedFileIsShownByItsFileName() async throws {
    reviewAnswer = nil

    let file = try source(
      "(declare-permissions {:kind :pane-control})\n(print :ran)\n", named: "plain-name")
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertEqual(review.name, file.lastPathComponent)
    XCTAssertEqual(review.identity.controllerID, file.lastPathComponent)

    await host.decideReview(review.id, .deny)
    expect(await waitUntil { !started.process.isRunning }, "the denied file kept running")
    XCTAssertNotEqual(try started.process.exitStatus(), .exited(0))
    XCTAssertTrue(started.errors.text.contains("You denied this"), started.errors.text)
    XCTAssertEqual(started.output.text, "")
  }

  /// Catches a declared file started outside uniterm that chrome names by its declared name alone.
  /// The name proves nothing, so a file that calls itself "Wi-Fi" would read as Apple's. Chrome
  /// names it by its kind and ID, as it names the same file started in a uniterm tab, and keeps
  /// "external". Removing the test's session root leaves the run with no tab to bind to, as a run
  /// started from Terminal.app has.
  func testADeclaredFileStartedOutsideUnitermIsNamedByItsKindAndID() async throws {
    TestSessionRoot.remove(from: host)

    let file = try declared(
      "(print \"started\")\n(flush)\n(os/sleep 30)\n",
      header: #"{:id "dev.example.watcher" :name "Wi-Fi"}"#)
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")

    let run = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertEqual(
      host.controllerName(run.connection),
      "Wi-Fi, external declared file dev.example.watcher (PID \(run.pid))")
  }

  /// Catches a file name that reaches the review as it stands. A name can hold a newline or a
  /// direction override, and the review prints its title and ID, so neither may carry one.
  func testAHostileFileNameIsCleanedBeforeItIsShown() async throws {
    reviewAnswer = nil

    let file = work.appendingPathComponent("evil\u{202E}\nVersion: forged.janet")

    try Data("(declare-permissions {:kind :pane-control})\n(print :ran)\n".utf8)
      .write(to: file)

    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertEqual(review.name, "script file")
    XCTAssertEqual(review.identity.controllerID, "script file")
    XCTAssertFalse(review.identity.controllerID.contains("\n"))

    await host.decideReview(review.id, .deny)
  }

  /// Catches a long file name cut with nothing to show it. A cut name keeps its start and its
  /// extension and shows an ellipsis between, and fits a descriptor name's limit. A short name is
  /// left alone.
  func testALongFileNameKeepsItsExtensionAndShowsTheCut() {
    let long = "uniterm-ui-AD52E6A1-4F3B-42C9-B6D5-7C1E0A9F2B33-declared-file.janet"
    let title = ScriptHost.fileTitle(long)

    XCTAssertLessThanOrEqual(title.utf8.count, ControllerDescriptor.maxNameBytes)
    XCTAssertTrue(title.hasPrefix("uniterm-ui-AD52"), title)
    XCTAssertTrue(title.hasSuffix("declared-file.janet"), title)
    XCTAssertTrue(title.contains("\u{2026}"), title)
    XCTAssertEqual(ScriptHost.fileTitle("tidy.janet"), "tidy.janet")
    XCTAssertEqual(ScriptHost.fileTitle("bad\u{202E}name.janet"), "script file")

    let wide = String(repeating: "\u{00E9}", count: 80) + ".janet"
    let cut = ScriptHost.fileTitle(wide)

    XCTAssertLessThanOrEqual(cut.utf8.count, ControllerDescriptor.maxNameBytes)
    XCTAssertTrue(cut.hasSuffix(".janet") && cut.contains("\u{2026}"), cut)
  }

  /// Catches a declared file that runs with a loader variable in its image. The variable loads
  /// into the first image of the command, which removes it by re-exec before it reads the file,
  /// so the file's own report shows no `DYLD_` key and no marker.
  func testADeclaredFileStartsCleanWhenALoaderVariableIsSet() async throws {
    reviewAnswer = .allowForSession

    let file = try declared(
      LoaderInjection.probe, permissions: [#"{:kind :capability :name :env}"#])
    let result = try await run(file, allow: ["env"], environment: LoaderInjection.variables)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, LoaderInjection.cleanReport)
    XCTAssertEqual(host.controllerReviews.count, 0, "the review stayed up")
  }

  /// Catches a command that runs the file at its path and not the bytes it sent. The file is
  /// rewritten while the review waits, and the run still prints what the reviewed bytes print.
  func testTheCommandRunsTheBytesItSentAndAnEditAfterReviewChangesNothing() async throws {
    reviewAnswer = nil

    let file = try declared(#"(print "reviewed")"#)
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    try Data(
      "(declare-permissions {:kind :pane-control})\n(print \"edited\")\n".utf8
    ).write(to: file)

    let review = try XCTUnwrap(host.controllerReviews.first)

    await host.decideReview(review.id, .allowForSession)
    expect(await waitUntil { !started.process.isRunning }, "the file never ran")
    XCTAssertEqual(started.output.text, "reviewed\n")
  }

  /// Catches a version that is not the SHA-256 of the whole file, which would orphan every earlier
  /// approval, and a version taken from anything the command said. The digest here was computed
  /// outside the code under test, over the exact text the command reads and sends.
  func testTheVersionIsTheSHA256OfTheWholeFileAsEarlierApprovalsKeyIt() async throws {
    reviewAnswer = nil

    let file = try source(
      "(declare-permissions {:kind :pane-control})\n(print :ran)\n", named: "digest")
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertEqual(
      review.identity.version, "687547e1c963f8097c23ed1982b20f9293fcd6430656017ad3a78af1c477b4a9")
  }

  /// Catches a script read from a pipe that stops running. A script with no declaration is routed
  /// from the bytes the command read, and it never needed a file to name. `/dev/stdin` stands for
  /// the process substitution a shell hands the command.
  func testAnUndeclaredScriptReadFromAPipeStillRuns() async throws {
    let input = Pipe()

    try input.fileHandleForWriting.write(contentsOf: Data("(print :piped)\n".utf8))
    try input.fileHandleForWriting.close()

    let started = try start(URL(fileURLWithPath: "/dev/stdin"), input: input)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !started.process.isRunning }, "the piped script never ran")
    XCTAssertEqual(try started.process.exitStatus(), .exited(0), started.errors.text)
    XCTAssertEqual(started.output.text, "piped\n")
  }

  /// Catches a remembered version that asks again for the same bytes, and one that covers an edit.
  func testTrustThisVersionSkipsTheNextReviewAndAnEditedFileGetsAFreshOne() async throws {
    reviewAnswer = .trustVersion

    let file = try declared(#"(print "one")"#)
    let first = try await run(file)

    XCTAssertEqual(first.status, 0, first.standardError)
    XCTAssertEqual(first.standardOutput, "one\n")
    XCTAssertEqual(seenReviews.count, 1)

    let second = try await run(file)

    XCTAssertEqual(second.status, 0, second.standardError)
    XCTAssertEqual(second.standardOutput, "one\n")
    XCTAssertEqual(seenReviews.count, 1, "trusted bytes asked again")
    XCTAssertEqual(seenRuns.last?.approval.displayText, "Trusted version")

    try Data(
      "(declare-permissions {:name \"Tidy\"} {:kind :pane-control})\n(print \"two\")\n"
        .utf8
    ).write(to: file)

    let edited = try await run(file)

    XCTAssertEqual(edited.standardOutput, "two\n", edited.standardError)
    XCTAssertEqual(seenReviews.count, 2, "an edited file ran without a fresh review")
  }

  /// Catches a file approval that lives in a file of its own, or one that forgets what it is a
  /// version of. Every approval lives in the one policy file, naming its artifact kind, and an
  /// unsigned script with no declared ID is a version of its absolute path.
  func testAFileApprovalIsWrittenToThePolicyFileAndNamesItsPath() async throws {
    reviewAnswer = .trustVersion

    let file = try declared(#"(print "x")"#)
    let result = try await run(file)

    XCTAssertEqual(result.status, 0, result.standardError)

    let names = (try? FileManager.default.contentsOfDirectory(atPath: trust.path)) ?? []

    XCTAssertTrue(names.contains("policy.json"), "\(names)")
    XCTAssertFalse(names.contains("files.json"), "\(names)")

    let policies = ControllerTrustStore(directory: trust).read().policies

    XCTAssertEqual(policies.count, 1)
    XCTAssertEqual(policies.first?.selector.artifact, .file)
    XCTAssertTrue(
      policies.first?.versionOf?.hasSuffix("/" + file.lastPathComponent) == true,
      "\(policies.first?.versionOf ?? "nil")")
    XCTAssertTrue(policies.first?.versionOf?.hasPrefix("/") == true)
  }

  // MARK: Refusals

  /// Catches a refused declaration that still reaches a review or runs. The fixture covers a
  /// refusal made by the command's reader and one made by the app's.
  func testARefusedDeclarationShowsNoReviewAndRunsNothing() async throws {
    reviewAnswer = nil

    let fromTheReader = try source(
      "(declare-permissions {:kind :pane-control})\n(print :ran)\n"
        + "(declare-permissions {:kind :pane-control})\n")
    let reader = try await run(fromTheReader)

    XCTAssertNotEqual(reader.status, 0)
    XCTAssertEqual(reader.standardOutput, "")
    XCTAssertTrue(reader.standardError.contains("appears again"), reader.standardError)

    let fromTheApp = try declared(
      #"(print :ran)"#, permissions: ["{:kind :pane-control :version 2}"])
    let app = try await run(fromTheApp)

    XCTAssertNotEqual(app.status, 0)
    XCTAssertEqual(app.standardOutput, "")
    XCTAssertTrue(
      app.standardError.contains(":pane-control names a :version"),
      app.standardError)

    let native = try declared(
      #"(print :ran)"#, permissions: [#"{:kind :capability :name :ffi}"#])
    let refused = try await run(native)

    XCTAssertNotEqual(refused.status, 0)
    XCTAssertEqual(refused.standardOutput, "")
    XCTAssertTrue(refused.standardError.contains("cannot declare ffi"), refused.standardError)

    XCTAssertTrue(seenReviews.isEmpty)
    XCTAssertTrue(runFolders.isEmpty, "a refused file wrote a copy")
  }

  /// Catches a misspelled declaration form that runs as if nothing was wrong. The binding exists
  /// for the exact name, so another spelling fails as an unbound symbol.
  func testAMisspelledFormFailsAsAnUnboundSymbol() async throws {
    let file = try declared(
      "(print :before)\n(declare-permisions {:kind :pane-control})\n(print :after)")
    let result = try await run(file)

    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(
      result.standardError.contains("unknown symbol declare-permisions"), result.standardError)
    XCTAssertFalse(result.standardOutput.contains("after"))
  }

  /// Catches a declared file that can load a file. An ordinary script beside it does import the
  /// same module, so the fixture proves the loader and not a missing file.
  func testAnImportFromADeclaredFileFindsNothing() async throws {
    try Data("(print :loaded)\n(def value 1)\n".utf8).write(
      to: work.appendingPathComponent("sibling.janet"))

    let ordinary = try source("(import ./sibling)\n(print sibling/value)\n", named: "ordinary")
    let control = try await run(ordinary, allow: ["fs-read"])

    XCTAssertEqual(control.status, 0, control.standardError)
    XCTAssertTrue(control.standardOutput.contains("loaded"), "the fixture proves nothing")

    let file = try declared("(import ./sibling)\n(print :unreachable)")
    let result = try await run(file)

    XCTAssertNotEqual(result.status, 0)
    XCTAssertFalse(result.standardOutput.contains("loaded"), result.standardOutput)
    XCTAssertFalse(result.standardOutput.contains("unreachable"))
    XCTAssertTrue(result.standardError.contains("sibling"), result.standardError)
  }

  /// Catches a file loaded by Janet's own `import` or `dofile` that returns at its first wait
  /// and drops what follows. The file finishes loading before the script goes on, as a package
  /// module does. The order of the lines is the proof, so no time is measured.
  func testAFileThatWaitsWhileItLoadsFinishesBeforeTheScriptGoesOn() async throws {
    let module = work.appendingPathComponent("waits.janet")

    try Data("(print \"start\")\n(do (ev/sleep 0.1) (print \"after\"))\n(def value 7)\n".utf8)
      .write(to: module)

    let importing = try source(
      "(import ./waits)\n(print waits/value)\n(print \"end\")\n", named: "importing")
    let imported = try await run(importing, allow: ["fs-read"])

    XCTAssertEqual(imported.status, 0, imported.standardError)
    XCTAssertEqual(imported.standardOutput, "start\nafter\n7\nend\n")

    let running = try source("(dofile \"\(module.path)\")\n(print \"end\")\n", named: "running")
    let ran = try await run(running, allow: ["fs-read"])

    XCTAssertEqual(ran.status, 0, ran.standardError)
    XCTAssertEqual(ran.standardOutput, "start\nafter\nend\n")
  }

  /// Catches a declared file that reaches the bundled module's calls without the power it
  /// declared. The error names the permission and the declaration, and the calls it did declare
  /// still run.
  func testACallNeedingAnUndeclaredPowerIsRefusedAndNamesThePermission() async throws {
    let file = try declared(
      """
      (import uniterm)
      (defn show [f]
        (let [[_ failure] (protect (f))]
          (print (if (string? failure) failure (string/format "%p" failure)))))
      (show (fn [] (uniterm/list-windows)))
      (show (fn [] (uniterm/write-clipboard "x")))
      """,
      permissions: ["{:kind :clipboard-read}"])
    let result = try await run(file)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(
      result.standardOutput.contains(
        "This script did not declare pane-control in its (declare-permissions ...) form"),
      result.standardOutput)
    XCTAssertTrue(
      result.standardOutput.contains("did not declare clipboard-write"), result.standardOutput)
  }

  /// Catches an empty declaration that grants more than posting status, and one that asks for a
  /// review it has nothing to put in.
  func testAnEmptyDeclarationRunsWithNoPowersBeyondPostingStatus() async throws {
    reviewAnswer = nil

    let file = try source(
      """
      (declare-permissions {:name "x"})
      (import uniterm)
      (uniterm/post-status :info "posted")
      (print (get (protect (uniterm/list-windows)) 1))
      """)
    let result = try await run(file)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("pane-control"), result.standardOutput)
    XCTAssertTrue(seenReviews.isEmpty, "an empty declaration asked for a review")
  }

  /// Catches a declared file's post that shows the file's own claim as proven, or that loses the
  /// session and pane the transport traced it to. The label is the file's ID with its mark, then
  /// the session. The declared display name proves nothing, so it never shows.
  func testADeclaredFilesPostIsLabeledByTheTransport() async throws {
    let file = try source(
      """
      (declare-permissions {:name "Synthetic Poster"})
      (import uniterm)
      (uniterm/post-status :info "posted")
      """)
    let result = try await run(file)

    XCTAssertEqual(result.status, 0, result.standardError)
    let label = try XCTUnwrap(center.history.first?.source.label)

    XCTAssertTrue(
      label.hasSuffix(".janet (declared file), Terminal session in Pane 1"), label)
    XCTAssertFalse(label.contains("Synthetic Poster"), "the declared display name showed")
  }

  /// Catches an `--allow` for a capability the file did not declare, and one it did.
  func testAllowNamesOnlyDeclaredCapabilities() async throws {
    reviewAnswer = .allowForSession

    let note = work.appendingPathComponent("note.txt")

    try Data("12345".utf8).write(to: note)

    let file = try declared(
      "(print (length (slurp \"\(note.path)\")))",
      permissions: [#"{:kind :capability :name :fs-read}"#])
    let undeclared = try await run(file, allow: ["net-connect"])

    XCTAssertNotEqual(undeclared.status, 0)
    XCTAssertEqual(undeclared.standardOutput, "")
    XCTAssertTrue(
      undeclared.standardError.contains(
        "--allow net-connect is not a capability the file declares"),
      undeclared.standardError)

    let denied = try await run(file)

    XCTAssertNotEqual(denied.status, 0)
    XCTAssertTrue(denied.standardError.contains("forbidden by sandbox"), denied.standardError)

    let granted = try await run(file, allow: ["fs-read"])

    XCTAssertEqual(granted.status, 0, granted.standardError)
    XCTAssertEqual(granted.standardOutput, "5\n")
  }

  // MARK: Signatures

  private static let signedHeader = #"{:id "dev.uniterm.fixture.tidy" :name "Tidy"}"#

  /// Writes `file.sig` beside `file`, signed as a script file by `key`.
  @discardableResult
  private func sign(_ file: URL, with key: InMemorySigningKey? = nil) throws -> ControllerSignature
  {
    let signature = try ControllerSignature.sign(
      try Data(contentsOf: file), as: .scriptFile,
      with: try key ?? ControllerFixtures.signingKey())

    try signature.encoded().write(to: URL(fileURLWithPath: file.path + ".sig"))

    return signature
  }

  private func signed(
    _ body: String, header: String = signedHeader,
    permissions: [String] = ["{:kind :pane-control}"], key: InMemorySigningKey? = nil
  ) throws -> URL {
    let file = try declared(body, header: header, permissions: permissions)

    try sign(file, with: key)

    return file
  }

  /// Catches a signed file whose review lacks the signer. The review carries the key's fingerprint
  /// and the declared ID, which is what the panel needs to offer Trust This Identity and to print
  /// the signer.
  func testASignedFileIsReviewedWithItsSignersKeyAndID() async throws {
    reviewAnswer = nil

    let file = try signed(#"(print "ran")"#)
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertTrue(review.isSigned)
    XCTAssertEqual(review.identity.artifact, .file)
    XCTAssertEqual(review.identity.controllerID, "dev.uniterm.fixture.tidy")
    XCTAssertEqual(review.identity.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)
    XCTAssertEqual(started.output.text, "")

    await host.decideReview(review.id, .deny)
  }

  /// Catches an unsigned file that offers identity trust. Without a `.sig` there is no key to pin.
  func testAnUnsignedFileHasNoKeyToTrust() async throws {
    reviewAnswer = nil

    let file = try declared(#"(print "ran")"#, header: Self.signedHeader)
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")
    XCTAssertFalse(try XCTUnwrap(host.controllerReviews.first).isSigned)

    await host.decideReview(try XCTUnwrap(host.controllerReviews.first).id, .deny)
  }

  /// Catches identity trust that is not remembered, or that covers the wrong things. A new version
  /// signed by the same key that asks for nothing new runs without a review. One that asks for more
  /// is reviewed, and the review says what is new. Another key under the same ID, and the same key
  /// under another ID, are reviewed too.
  func testTrustThisIdentityCoversLaterVersionsThatAskForNothingNew() async throws {
    reviewAnswer = .trustIdentity

    let first = try signed(#"(print "one")"#)
    let result = try await run(first)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(seenReviews.count, 1)

    let names = (try? FileManager.default.contentsOfDirectory(atPath: trust.path)) ?? []

    XCTAssertTrue(names.contains("policy.json"), "\(names)")

    reviewAnswer = .deny

    let update = try signed(#"(print "two")"#, key: nil)
    let updated = try await run(update)

    XCTAssertEqual(updated.status, 0, updated.standardError)
    XCTAssertEqual(updated.standardOutput, "two\n")
    XCTAssertEqual(seenReviews.count, 1, "a later version under the trusted identity was reviewed")
    XCTAssertEqual(seenRuns.last?.approval.displayText, "Trusted identity")

    let wider = try signed(
      #"(print "three")"#,
      permissions: ["{:kind :pane-control}", "{:kind :clipboard-read}"])
    let refused = try await run(wider)

    XCTAssertNotEqual(refused.status, 0)
    XCTAssertEqual(refused.standardOutput, "")
    XCTAssertEqual(seenReviews.count, 2, "a version asking for more ran without a review")
    XCTAssertEqual(seenReviews.last?.added, [.clipboardRead])
    XCTAssertNotNil(seenReviews.last?.revises)

    let otherKey = try signed(#"(print "four")"#, key: InMemorySigningKey())
    let byOtherKey = try await run(otherKey)

    XCTAssertNotEqual(byOtherKey.status, 0)
    XCTAssertEqual(seenReviews.count, 3, "another key rode on the trusted identity")

    let otherID = try signed(
      #"(print "five")"#, header: #"{:id "dev.uniterm.fixture.other" :name "Tidy"}"#)
    let byOtherID = try await run(otherID)

    XCTAssertNotEqual(byOtherID.status, 0)
    XCTAssertEqual(seenReviews.count, 4, "another ID rode on the trusted identity")
  }

  private func commands(_ list: String) -> [String] {
    ["{:kind :pane-control}", "{:kind :controller-commands :commands [\(list)]}"]
  }

  private func keys(of review: ControllerReview?) -> [String] {
    (review?.added ?? []).compactMap(\.commandSet).flatMap(\.keys).map(\.spelling).sorted()
  }

  /// Catches commands that widen an approval without consent, and an approval that asks again for
  /// nothing new. Under Trust This Identity a signed version that takes the same keys, fewer keys,
  /// or one key spelled another way runs with no review, whatever it retitles or rebinds. One that
  /// takes a key outside the approved set is reviewed, and the review lists only the new key.
  /// Approving it replaces the narrower approval, and every subset of the wider set runs again
  /// with no review. The run goes through the real command, the real declaration reader, and the
  /// real policy file.
  func testTrustThisIdentityCoversTheSameFewerAndRespelledKeysAndAsksForANewOne() async throws {
    reviewAnswer = .trustIdentity

    let first = try signed(
      #"(print "one")"#,
      permissions: commands(
        #"{:name :next :title "Next" :keys [:right :cmd-shift-g]} {:name :back :title "Back" :keys [:left]}"#
      ))
    let result = try await run(first)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(seenReviews.count, 1)
    XCTAssertEqual(
      seenReviews.first?.requested.compactMap(\.commandSet).first?.commands.count, 2)

    reviewAnswer = .deny

    let same = try signed(
      #"(print "two")"#,
      permissions: commands(
        #"{:name :forward :title "Retitled" :keys [:left :shift-cmd-g]} {:name :next :title "Other" :keys [:right]}"#
      ))
    let reused = try await run(same)

    XCTAssertEqual(reused.status, 0, reused.standardError)
    XCTAssertEqual(reused.standardOutput, "two\n")
    XCTAssertEqual(seenReviews.count, 1, "the same keys, retitled and rebound, asked again")

    let fewer = try signed(
      #"(print "three")"#,
      permissions: commands(#"{:name :next :title "Next" :keys [:right]}"#))
    let narrowed = try await run(fewer)

    XCTAssertEqual(narrowed.status, 0, narrowed.standardError)
    XCTAssertEqual(seenReviews.count, 1, "fewer keys asked again")

    let wider = try signed(
      #"(print "four")"#,
      permissions: commands(#"{:name :next :title "Next" :keys [:right :up]}"#))
    let asked = try await run(wider)

    XCTAssertNotEqual(asked.status, 0)
    XCTAssertEqual(asked.standardOutput, "")
    XCTAssertEqual(seenReviews.count, 2, "a new key ran without a review")
    XCTAssertEqual(keys(of: seenReviews.last), ["up"], "the review listed more than the new key")

    reviewAnswer = .trustIdentity

    let widerAgain = try signed(
      #"(print "five")"#,
      permissions: commands(#"{:name :next :title "Next" :keys [:right :up]}"#))
    let approved = try await run(widerAgain)

    XCTAssertEqual(approved.status, 0, approved.standardError)
    XCTAssertEqual(seenReviews.count, 3)

    let policies = ControllerTrustStore(directory: trust).read().policies
    let held = policies.flatMap { $0.scopes.compactMap(\.commandSet) }

    XCTAssertEqual(held.count, 1, "the approval grew by one entry for each version")
    XCTAssertEqual(
      held.first?.keys.map(\.spelling).sorted(), ["cmd-shift-g", "left", "right", "up"])
    XCTAssertEqual(held.first?.commands, [])

    reviewAnswer = .deny

    for (index, subset) in [#"[:up]"#, #"[:left :right]"#, #"[:cmd-shift-g :up :right]"#]
      .enumerated()
    {
      let narrower = try signed(
        #"(print "subset")"#,
        permissions: commands(#"{:name :next :title "Next" :keys \#(subset)}"#))
      let ran = try await run(narrower)

      XCTAssertEqual(ran.status, 0, "subset \(index): \(ran.standardError)")
    }

    XCTAssertEqual(seenReviews.count, 3, "a subset of the approved keys asked again")
  }

  /// Catches a run that registers a command before the user answered, and a denial that leaves one.
  /// While the review waits the host holds no command for the run, and after a denial it never
  /// does.
  func testNoCommandIsRegisteredBeforeTheAnswerOrAfterADenial() async throws {
    reviewAnswer = nil

    let file = try declared(
      #"(print "ran")"#,
      permissions: commands(#"{:name :next :title "Next" :keys [:right]}"#))
    let started = try start(file)

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")
    XCTAssertTrue(host.commandRuns.isEmpty)

    await host.decideReview(try XCTUnwrap(host.controllerReviews.first).id, .deny)

    XCTAssertTrue(host.commandRuns.isEmpty)
    XCTAssertEqual(started.output.text, "")
  }

  /// Catches a presenter killed by SIGTERM that leaves its commands, its keys, or its waiting read
  /// in the host. The file declares commands and waits in an untimed read, as the example presenter
  /// does between commands. The real command gets SIGTERM, and the host must drop the run, its
  /// commands, and the read. This cannot prove that the slide pane keeps its last slide, since the
  /// window layer here is a fake. The slide image tests and the presenter UI test cover the pane.
  func testSIGTERMEndsACommandRunAndLeavesNoCommandOrReadBehind() async throws {
    let file = try declared(
      """
      (import uniterm)
      (def reader (uniterm/command-events))
      (print "ready")
      (flush)
      (uniterm/next-command reader)
      """,
      permissions: commands(#"{:name :next :title "Next" :keys [:right]}"#))
    let started = try start(file)

    defer { started.process.signal(SIGKILL) }

    expect(await waitUntil { started.output.text.contains("ready") }, started.errors.text)

    let connection = try XCTUnwrap(host.allControllerRuns().first?.connection)

    expect(await waitUntil { self.host.commandReads[connection]?.count == 1 }, "no read waited")
    XCTAssertEqual(host.controllerCommands(of: connection).map(\.name), ["next"])

    started.process.signal(SIGTERM)

    expect(await waitUntil { !started.process.isRunning }, "the helper outlived SIGTERM")
    expect(
      await waitUntil {
        self.host.commandRuns[connection] == nil && self.host.commandReads.isEmpty
      },
      "the host kept the run's commands or its waiting read")
    XCTAssertEqual(host.controllerCommands(of: connection), [])
    XCTAssertTrue(host.commandRuns.isEmpty)
    XCTAssertNil(host.commandReads[connection])
    XCTAssertFalse(
      host.recordCommandEvent(
        connection: connection, command: "next", pane: "p:1", window: "w:1", input: .palette))
  }

  /// Catches a menu-only file that Allow Once leaves without its commands, or an event that carries a
  /// pane. The file declares only the menu bar, with two commands, and the user answers Allow Once.
  /// Its handlers run for a choice of each command, and each event names the menu bar input, no
  /// pane, no window, and the entry's value when there is one.
  func testAMenuOnlyFileUnderAllowOnceReadsItsChoicesThroughEachCommand() async throws {
    reviewAnswer = .allowOnce

    let file = try declared(
      """
      (import uniterm)
      (def reader (uniterm/command-events))
      (print "ready")
      (flush)
      (uniterm/each-command reader
        {:rerun (fn [e] (print "rerun " (e :input) " pane=" (e :pane) " window=" (e :window) " value=" (e :value)) (flush))
         :pick-build (fn [e] (print "pick " (e :input) " value=" (e :value)) (flush) :stop)})
      """,
      permissions: [
        #"{:kind :menu-bar :commands [{:name :rerun :title "Rerun"} {:name :pick-build :title "Builds"}]}"#
      ])
    let started = try start(file)

    defer { started.process.signal(SIGKILL) }

    expect(await waitUntil { started.output.text.contains("ready") }, started.errors.text)

    let connection = try XCTUnwrap(host.allControllerRuns().first?.connection)

    XCTAssertEqual(host.controllerCommands(of: connection), [], "the palette has no menu command")
    XCTAssertTrue(host.recordMenuBarEvent(connection: connection, command: "rerun", value: nil))

    expect(
      await waitUntil { started.output.text.contains("rerun menu-bar pane= window= value=\n") },
      started.output.text + started.errors.text)

    XCTAssertTrue(
      host.recordMenuBarEvent(connection: connection, command: "pick-build", value: "41"))

    expect(
      await waitUntil { started.output.text.contains("pick menu-bar value=41") },
      started.output.text + started.errors.text)
    expect(await waitUntil { !started.process.isRunning }, "each-command did not stop")
  }

  /// Catches the committed menu bar example drifting from what the app runs, and a Control-C that
  /// cannot end it. The real file is declared, reviewed, and run. Its declaration parses to the
  /// menu bar kind alone, its icon call reaches the presenter with the documented symbol and tint,
  /// and one interrupt ends it, which takes the icon down. The run ends on the interrupt, so the
  /// test does not wait out the example's ten minutes.
  func testTheMenuBarExampleRunsPutsItsIconUpAndEndsOnOneInterrupt() async throws {
    let presenter = RecordingMenuBar()

    host.installMenuBar(presenter: presenter)

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let example = root.appendingPathComponent("examples/menu-bar/menu-bar-icon.janet")
    let started = try start(example)

    defer { started.process.signal(SIGKILL) }

    expect(
      await waitUntil { started.output.text.contains("The icon is up") },
      started.output.text + started.errors.text)

    let run = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertEqual(run.name, "Menu Bar Icon Example")
    XCTAssertEqual(run.scopes, [.menuBar])
    XCTAssertEqual(
      presenter.shows.map(\.state), [MenuBarIconState(symbol: "hammer.fill", tint: .red)])

    started.process.signal(SIGINT)

    expect(await waitUntil { !started.process.isRunning }, "one interrupt did not end the example")
    expect(
      await waitUntil { presenter.events.last == .remove(run.connection) },
      "the icon stayed after the example ended")
  }

  /// Catches an identity approval of a package that covers a signed file with the same ID and key.
  /// The approval is written as the controller store writes it, and the file is still reviewed.
  func testAPackageIdentityApprovalDoesNotCoverASignedFile() async throws {
    let store = ControllerTrustStore(directory: trust)

    try store.update { _ in
      [
        ControllerPolicy(
          selector: .identity(
            controllerID: "dev.uniterm.fixture.tidy",
            keyFingerprint: ControllerFixtures.Hello.keyFingerprint),
          name: "Tidy", scopes: [.paneControl], approved: "2026-11-15T10:00:00Z")
      ]
    }
    reviewAnswer = .deny

    let result = try await run(try signed(#"(print "ran")"#))

    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(result.standardOutput, "")
    XCTAssertEqual(seenReviews.count, 1, "a package approval covered a script file")
  }

  /// Catches a `.sig` that falls back to an unsigned run. A signature over other bytes, a
  /// package's signature, and a signature that is not one each refuse the file before any review
  /// and before any of its code runs, even when the same bytes were trusted unsigned.
  func testASignatureThatDoesNotVerifyRefusesTheFileAndNeverFallsBack() async throws {
    reviewAnswer = .trustVersion

    let file = try declared(#"(print "ran")"#, header: Self.signedHeader)
    let unsigned = try await run(file)

    XCTAssertEqual(unsigned.status, 0, unsigned.standardError)
    XCTAssertEqual(seenReviews.count, 1)

    reviewAnswer = nil

    let sidecar = URL(fileURLWithPath: file.path + ".sig")
    let forged = try ControllerSignature.sign(
      Data("(print :other)".utf8), as: .scriptFile, with: try ControllerFixtures.signingKey())
    let packages = try ControllerSignature.sign(
      descriptor: try Data(contentsOf: file), with: try ControllerFixtures.signingKey())

    for (bytes, fragment) in [
      (forged.encoded(), "the file was changed after it was signed"),
      (packages.encoded(), "the file was changed after it was signed"),
      (Data("{}".utf8), "the file's .sig"),
    ] {
      try bytes.write(to: sidecar)

      let result = try await run(file)

      XCTAssertNotEqual(result.status, 0, fragment)
      XCTAssertEqual(result.standardOutput, "", "the trusted bytes ran under a bad signature")
      XCTAssertTrue(result.standardError.contains(fragment), result.standardError)
    }

    XCTAssertEqual(seenReviews.count, 1, "a refused signature reached a review")
    XCTAssertTrue(runFolders.isEmpty, "a refused file wrote a copy")
  }

  /// Catches a signed file with no `:id` that reaches a review. The signature would have nothing to
  /// pin, so the file is refused with a message that says what to add.
  func testASignedFileWithoutAnIDIsRefused() async throws {
    reviewAnswer = nil

    let named = try signed(#"(print "ran")"#, header: #"{:name "Tidy"}"#)
    let noHeader = try source(
      "(declare-permissions {:kind :pane-control})\n(print :ran)\n", named: "bare")

    try sign(noHeader)

    for file in [named, noHeader] {
      let result = try await run(file)

      XCTAssertNotEqual(result.status, 0)
      XCTAssertEqual(result.standardOutput, "")
      XCTAssertTrue(result.standardError.contains("must name an :id"), result.standardError)
    }

    XCTAssertTrue(seenReviews.isEmpty)
    XCTAssertTrue(runFolders.isEmpty, "a refused file wrote a copy")
  }

  /// Catches an undeclared file that reads its `.sig`. In unsafe mode one runs after its own
  /// review. A valid signature beside it grants no identity, and a signature that would not
  /// verify costs it nothing.
  func testASignatureBesideAnUndeclaredFileGrantsNoIdentity() async throws {
    reviewAnswer = nil

    let file = try source(
      "(def header {:id \"dev.uniterm.fixture.tidy\"})\n(print :ran)\n", named: "plain")

    try sign(file)

    let valid = try await run(file)

    XCTAssertEqual(valid.status, 0, valid.standardError)
    XCTAssertEqual(valid.standardOutput, "ran\n")

    try Data("not a signature".utf8).write(to: URL(fileURLWithPath: file.path + ".sig"))

    let broken = try await run(file)

    XCTAssertEqual(broken.status, 0, broken.standardError)
    XCTAssertEqual(broken.standardOutput, "ran\n")
    XCTAssertTrue(seenReviews.isEmpty)
    XCTAssertTrue(
      host.allControllerRuns().allSatisfy { $0.identity.keyFingerprint == nil },
      "a plain run took an identity from a .sig")
  }

  /// Catches a signature looked up beside the link and not the file. A link to a signed file runs
  /// as signed.
  func testTheSignatureIsReadBesideTheResolvedFile() async throws {
    reviewAnswer = .allowForSession

    let file = try signed(#"(print "ran")"#)
    let link = work.appendingPathComponent("link-to-signed.janet")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    let result = try await run(link)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(
      seenReviews.first?.identity.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)
  }

  // MARK: Paths

  /// Catches a symlink that is refused or run from the link's own bytes, and an `(dyn :args)` that
  /// starts with anything but the path the user typed.
  func testAFileReachedThroughASymlinkRunsAndArgsStartWithTheTypedPath() async throws {
    let file = try declared(#"(print (get (dyn :args) 0)) (print (get (dyn :args) 1))"#)
    let link = work.appendingPathComponent("link.janet")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    let result = try await run(link, arguments: ["extra"])

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(result.standardOutput, "\(link.path)\nextra\n")
  }

  // MARK: The input file

  private func canonical(_ url: URL) -> String {
    guard let pointer = Darwin.realpath(url.path, nil) else { return url.path }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  /// A deck in a new folder under the work folder, and the folder's canonical path.
  private func deck(_ text: String = "# Deck\n", folder name: String = "talks") throws -> (
    file: URL, folder: String
  ) {
    let folder = work.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6))")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    try Data(text.utf8).write(to: folder.appendingPathComponent("deck.md"))

    // The file is named by its real path, so that the folder as written is the canonical one.
    let real = canonical(folder)

    return (URL(fileURLWithPath: real).appendingPathComponent("deck.md"), real)
  }

  /// A file that declares only an input file, prints what it was given, and then waits.
  private func presenter(_ tail: String = "(os/sleep 30)") throws -> URL {
    try source(
      """
      (declare-permissions {:name "Presenter"} {:kind :input-file})
      (import uniterm)
      (print (uniterm/input-text))
      (print (uniterm/input-folder))
      (flush)
      \(tail)
      """, named: "presenter")
  }

  /// Catches a run with an input file that starts before the user answers, a sheet that does not
  /// name the folder, and a grant that lasts longer than the run or reaches a path read. Both
  /// choices put the folder in the run's grant. Revoking ends the grant, and the run's end does
  /// not restore it. The declared mark never enters the request, and the run's grant holds no
  /// path-reading power. Neither choice writes the trust store.
  func testBothChoicesGrantTheFolderForTheRunAndTheRevokeEndsIt() async throws {
    let file = try presenter()
    let talk = try deck("# Deck\nCaf\u{E9}\n")

    for choice in [ControllerReviewChoice.allowOnce, .allowForSession] {
      reviewAnswer = nil
      seenReviews = []

      let started = try start(file, arguments: [talk.file.path, "--start", "3"])

      defer { started.process.signal(SIGTERM) }

      expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

      let review = try XCTUnwrap(host.controllerReviews.first)

      XCTAssertEqual(review.requested, [.inputFolder(talk.folder)])
      XCTAssertEqual(started.output.text, "", "the file ran before the review was answered")

      let answered = await host.decideReview(review.id, choice)

      XCTAssertNil(answered)
      expect(
        await waitUntil { started.output.text.contains(talk.folder) }, "the file never ran")
      XCTAssertEqual(
        started.output.text, "# Deck\nCaf\u{E9}\n\n\(talk.folder)\n", started.errors.text)

      let run = try XCTUnwrap(host.allControllerRuns().first)

      var held = InputFolderScope(folder: talk.folder)

      // The run is held to the folder as it was looked up, which passed through no link.
      held.followed = FolderHold(links: [])

      XCTAssertEqual(run.scopes, [ControllerPermission(.inputFolder(held))])
      XCTAssertTrue(run.scopes.allSatisfy { $0.kindName != "input-file" })
      XCTAssertEqual(host.inputFolderGrant(connection: run.connection), talk.folder, "\(choice)")
      XCTAssertNil(host.readAccess(for: run.connection).scope, "the folder granted a path read")
      XCTAssertEqual(host.inputFolderScope(connection: run.connection)?.folder, talk.folder)

      host.revokeControllers([run.connection])

      XCTAssertNil(host.inputFolderGrant(connection: run.connection), "a revoke kept the grant")
      XCTAssertNil(host.inputFolderScope(connection: run.connection), "a revoke kept the scope")

      // A revoke refuses the run's calls and never signals its process. The fixture makes no
      // call after it prints, so the test ends the run itself.
      started.process.signal(SIGTERM)
      expect(await waitUntil { !started.process.isRunning }, "the run kept running")
      XCTAssertNil(
        host.inputFolderGrant(connection: run.connection), "the run's end restored the grant")
      seenRuns = []
    }

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: trust.appendingPathComponent("policy.json").path),
      "a one-run choice wrote the trust store")
  }

  // MARK: Asking again, and lookups that wait

  /// Takes the only run's tab away, as the host does once it finds that the run's link to it broke.
  private func breakTheLink() throws {
    let connection = try XCTUnwrap(host.allControllerRuns().first).connection
    let found = try XCTUnwrap(host.listener.findConnection(connection))

    TestSessionRoot.remove(from: host)
    host.linkBroken(found)
  }

  /// Writes an approval of the reviewed file for `folder` that also covers a run outside a tab.
  private func rememberExternally(_ folder: String, as review: ControllerReview) throws {
    let scope = ControllerPermission.inputFolder(folder, recorded: [])
    let policy = ControllerPolicy(
      selector: .fileVersion(version: review.identity.version), name: review.name, scopes: [scope],
      approved: "2026-12-26T00:00:00Z", versionOf: review.versionOf, externalScopes: [scope])

    _ = try ControllerTrustStore(directory: trust).update { $0 + [policy] }
  }

  /// Catches a run that loses its tab and is admitted again by an approval of a folder above the
  /// real Documents folder, because the protected places were listed under the home folder as
  /// written and not under where it leads.
  func testARunThatAsksAgainJudgesTheProtectedPlacesUnderTheRealHome() async throws {
    reviewAnswer = nil

    let file = try presenter()
    let home = canonical(work) + "/home"
    let written = NSHomeDirectory()

    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    host.folderResolver = { folder in
      if folder == written { return .real(path: home, comparison: .exact, isFolder: true) }

      return await diskFolders(folder)
    }
    host.linkResolver = host.folderResolver

    let talk = try deck(inside: home + "/Documents", named: "talks")
    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    let review = try await nextReview()

    _ = await host.decideReview(review.id, .allowForSession)
    expect(await waitUntil { started.output.text.contains(talk.folder) }, "the file never ran")

    try rememberExternally(home, as: review)
    try breakTheLink()

    expect(
      await waitUntil {
        !self.host.controllerReviews.isEmpty || !self.host.allControllerRuns().isEmpty
      },
      "the run never asked again")
    XCTAssertEqual(host.allControllerRuns(), [], "the folder above Documents admitted the run")
    XCTAssertEqual(host.controllerReviews.map(\.external), [true])
  }

  /// Catches a run that loses its tab and is admitted again by a remembered folder while its input
  /// folder cannot be checked.
  func testARunThatAsksAgainLooksItsInputFolderUpAgain() async throws {
    reviewAnswer = nil

    let file = try presenter()
    let talk = try deck()
    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    let review = try await nextReview()

    _ = await host.decideReview(review.id, .allowForSession)
    expect(await waitUntil { started.output.text.contains(talk.folder) }, "the file never ran")

    try rememberExternally(talk.folder, as: review)
    folders.lose(talk.folder)
    try breakTheLink()

    expect(
      await waitUntil {
        !self.host.controllerReviews.isEmpty || !self.host.allControllerRuns().isEmpty
      },
      "the run never asked again")
    XCTAssertEqual(host.allControllerRuns(), [], "an unchecked folder admitted the run")
    XCTAssertNotNil(host.controllerReviews.first?.uncheckedNotice)
  }

  /// Catches a second run that joins a waiting review and leaves it saying that the folder could
  /// not be checked, though that run just checked it.
  func testARunThatJoinsAReviewLooksAtItsInputFolderAgain() async throws {
    reviewAnswer = nil

    let file = try presenter("")
    let talk = try deck()

    folders.lose(talk.folder)

    let first = try start(file, arguments: [talk.file.path])

    defer { first.process.signal(SIGTERM) }

    let review = try await nextReview()

    XCTAssertFalse(review.canRemember)
    folders.find(talk.folder)

    let second = try start(file, arguments: [talk.file.path])

    defer { second.process.signal(SIGTERM) }

    expect(
      await waitUntil { self.host.controllerReviews.first?.waiting.count == 2 },
      "the second run never joined")
    XCTAssertEqual(host.controllerReviews.count, 1)
    XCTAssertNil(host.controllerReviews.first?.uncheckedNotice)
    XCTAssertEqual(host.controllerReviews.first?.canRemember, true)
  }

  /// A review of one run of a file, and a second run of it whose input folder is still being looked
  /// up, which joins the review only once that lookup is answered.
  private func reviewWithARunOnItsWay() async throws -> (
    review: ControllerReview, held: HeldFolders, folder: String,
    runs: [(process: HelperHandle, output: LineCollector, errors: LineCollector)]
  ) {
    reviewAnswer = nil

    let file = try presenter()
    let talk = try deck()
    let held = HeldFolders()

    host.folderResolver = held.resolving
    host.linkResolver = host.folderResolver

    let first = try start(file, arguments: [talk.file.path])
    let review = try await nextReview()

    await host.reviewLooks[review.id]?.value
    held.hold(talk.folder)

    let second = try start(file, arguments: [talk.file.path])

    expect(
      await waitUntil { held.waiting == [talk.folder] },
      "the second run never looked its input folder up")

    // The pipes stay open with these, so a run that is told it waits does not die on the write.
    return (review, held, talk.folder, [first, second])
  }

  /// Catches a run whose input folder could not be checked, which joins while a trust choice is
  /// still looking the protected places up, and starts as remembered.
  func testAnUncheckedRunThatJoinsDuringTheLastLookupIsNotRemembered() async throws {
    let (review, held, folder, started) = try await reviewWithARunOnItsWay()

    defer { for run in started { run.process.signal(SIGTERM) } }

    let home = ProtectedLocations.current.home
    let gate = HeldFolders()
    let choiceLooked = OSAllocatedUnfairLock(initialState: false)

    defer { gate.answer(home) }

    // Only the choice's look at the home folder waits, so the second run can still join.
    gate.hold(home)
    host.folderResolver = { path in
      let isChoices =
        path == home
        && choiceLooked.withLock { looked in
          defer { looked = true }

          return !looked
        }

      return isChoices ? await gate.resolving(path) : await held.resolving(path)
    }
    host.linkResolver = host.folderResolver

    let choice = Task { await self.host.decideReview(review.id, .trustVersion) }

    expect(await waitUntil { gate.waiting == [home] }, "the choice looked nothing up")
    held.answer(folder, with: .unchecked(SwitchedFolders.reason))
    expect(
      await waitUntil { self.host.controllerReviews.first?.waiting.count == 2 },
      "the second run never joined")
    gate.answer(home)

    let refused = await choice.value

    XCTAssertTrue(refused?.contains(folder) == true, refused ?? "the trust was saved")

    let policies = await host.rememberedTrust().policies

    XCTAssertEqual(policies, [])
    XCTAssertEqual(host.allControllerRuns(), [])

    await host.decideReview(review.id, .deny)
  }

  /// Catches a lookup that keeps waiting on a drive for a command the user has ended, which keeps
  /// the drive's helper from being ended.
  func testEndingTheCommandWithdrawsTheLookupOfItsInputFolder() async throws {
    let held = HeldFolders()
    let talk = try deck()

    host.folderResolver = held.resolving
    host.linkResolver = host.folderResolver
    held.hold(talk.folder)

    defer { held.answer(talk.folder) }

    let started = try start(try presenter(), arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { held.waiting == [talk.folder] }, "the folder was never looked up")
    started.process.signal(SIGTERM)

    expect(await waitUntil { held.withdrawn == [talk.folder] }, "the lookup kept waiting")
    XCTAssertEqual(host.controllerReviews, [])
  }

  /// Catches the same for the home folder that a trust choice looks up.
  func testEndingTheCommandWithdrawsTheLookupOfATrustChoice() async throws {
    reviewAnswer = nil

    let held = HeldFolders()
    let home = NSHomeDirectory()
    let talk = try deck()

    host.folderResolver = held.resolving
    host.linkResolver = host.folderResolver

    let started = try start(try presenter(), arguments: [talk.file.path])

    defer {
      held.answer(home)
      started.process.signal(SIGTERM)
    }

    let review = try await nextReview()

    await host.reviewLooks[review.id]?.value
    held.hold(home)

    let choice = Task { await self.host.decideReview(review.id, .trustVersion) }

    expect(await waitUntil { held.waiting == [home] }, "the choice never looked up home")
    started.process.signal(SIGTERM)

    expect(await waitUntil { held.withdrawn == [home] }, "the lookup kept waiting")

    held.answer(home)

    let refused = await choice.value

    XCTAssertEqual(refused, "The review is no longer waiting.")

    let policies = await host.rememberedTrust().policies

    XCTAssertEqual(policies, [])
  }

  /// A deck in a new folder inside `parent`.
  private func deck(inside parent: String, named name: String) throws -> (
    file: URL, folder: String
  ) {
    let folder = URL(fileURLWithPath: parent).appendingPathComponent(name)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    try Data("# Deck\n".utf8).write(to: folder.appendingPathComponent("deck.md"))

    let real = canonical(folder)

    return (URL(fileURLWithPath: real).appendingPathComponent("deck.md"), real)
  }

  /// Waits for the oldest review and returns it.
  private func nextReview() async throws -> ControllerReview {
    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    return try XCTUnwrap(host.controllerReviews.first)
  }

  /// Catches a remembered folder that does not cover a later run, or covers too much. Trusting the
  /// version stores the folder in the one trust store. A later run on the same folder, or one
  /// inside it, starts with no sheet and holds the folder grant. A run on a different folder, or
  /// on a folder that only shares the prefix, asks again.
  func testARememberedFolderCoversTheSameFolderAndOnesInsideAndNoOther() async throws {
    let file = try presenter()
    let talk = try deck()
    let inside = try deck(inside: talk.folder, named: "2026")
    let parent = URL(fileURLWithPath: talk.folder).deletingLastPathComponent().path
    let sibling = try deck(
      inside: parent, named: URL(fileURLWithPath: talk.folder).lastPathComponent + "-old")

    reviewAnswer = .trustVersion

    let first = try await liveGrant(file, talk)

    XCTAssertEqual(first, talk.folder)
    XCTAssertEqual(seenReviews.count, 1)

    let state = await host.rememberedTrust()

    XCTAssertEqual(state.policies.count, 1)
    XCTAssertEqual(state.policies.first?.inputFolders.map(\.folder), [talk.folder])
    XCTAssertEqual(state.policies.first?.selector.artifact, .file)

    reviewAnswer = nil

    for covered in [talk, inside] {
      let grant = try await liveGrant(file, covered)

      XCTAssertEqual(grant, covered.folder)
      XCTAssertEqual(seenReviews.count, 1, "a covered run asked: \(covered.folder)")
    }

    for other in [sibling, try deck()] {
      let asked = try start(file, arguments: [other.file.path])

      defer { asked.process.signal(SIGTERM) }

      let review = try await nextReview()

      XCTAssertEqual(review.requested.compactMap(\.folderPath), [other.folder])

      await host.decideReview(review.id, .deny)
    }
  }

  private func link(_ path: String, to target: String) throws {
    try? FileManager.default.removeItem(atPath: path)
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
  }

  /// Catches an input folder approved through a link that asks again once the link moves.
  func testAnInputFolderApprovedThroughALinkFollowsItWhereItMoves() async throws {
    let file = try presenter()
    let one = try deck(folder: "one")
    let two = try deck(folder: "two")
    let shown = canonical(work) + "/shown"
    let through = URL(fileURLWithPath: shown).appendingPathComponent("deck.md")

    reviewAnswer = .trustVersion
    try link(shown, to: one.folder)

    let first = try await liveGrant(file, (through, one.folder))

    XCTAssertEqual(seenReviews.count, 1)
    XCTAssertEqual(first, one.folder)

    reviewAnswer = .deny
    try link(shown, to: two.folder)

    let moved = try await liveGrant(file, (through, two.folder))

    XCTAssertEqual(seenReviews.count, 1, "a moved link was asked about again")
    XCTAssertEqual(moved, two.folder)
  }

  /// Catches a denial that a new link to the denied folder gets around.
  func testADenialHoldsThroughANewLinkToTheFolder() async throws {
    reviewAnswer = nil

    let file = try presenter("")
    let talk = try deck()
    let shown = canonical(work) + "/shown"
    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    await host.decideReview(try await nextReview().id, .deny)
    try link(shown, to: talk.folder)

    let again = try await run(file, arguments: [shown + "/deck.md"])

    XCTAssertNotEqual(again.status, 0)
    XCTAssertTrue(again.standardError.contains("You denied this version"), again.standardError)
    XCTAssertTrue(host.controllerReviews.isEmpty, "a denied folder was asked about again")
  }

  /// Catches an approval of an input folder that was saved before links were recorded and is
  /// trusted as before, and one that asks on every run after it was answered.
  func testAnInputFolderApprovalThatRecordedNoLinksAsksOnce() async throws {
    let file = try presenter()
    let talk = try deck()
    let real = URL(fileURLWithPath: talk.folder).appendingPathComponent("deck.md")

    reviewAnswer = .trustVersion
    _ = try await liveGrant(file, (real, talk.folder))

    try ControllerTrustStore(directory: trust).update { policies in
      policies.map { policy in
        let scopes = Set(
          policy.scopes.map { permission -> ControllerPermission in
            guard case .inputFolder(let scope) = permission.kind else { return permission }

            return .inputFolder(scope.folder, recorded: scope.recorded)
          })

        return ControllerPolicy(
          selector: policy.selector, name: policy.name, scopes: scopes, approved: policy.approved,
          versionOf: policy.versionOf)
      }
    }

    _ = try await liveGrant(file, (real, talk.folder))
    XCTAssertEqual(seenReviews.count, 2, "an approval that recorded no links covered the run")

    _ = try await liveGrant(file, (real, talk.folder))
    XCTAssertEqual(seenReviews.count, 2, "it asked again after it was answered")
  }

  /// Sends a declared file that takes an input file, as a program that plays the command would,
  /// naming `written` and `canonical` as its folder.
  private func sendInput(written: String, canonical: String) async throws -> FramedSocket {
    let peer = try await ScriptFixtures.openPeer(host: host)

    try ScriptFixtures.sendFile(peer, bytes: Data("# synthetic\n".utf8))
    try peer.send(
      ScriptHelperMessage.fileDeclaration(
        #"{"permissions":[{"kind":"input-file"}]}"#,
        inputFolder: SentInputFolder(written: written, canonical: canonical)
      ).frame())

    return peer
  }

  /// Catches a sheet that names one input folder while the run holds another. A program says where
  /// its written folder leads, and uniterm's own look cannot confirm it, so only the written folder
  /// may be asked about and granted.
  func testAnUnconfirmedRealFolderIsNeverGranted() async throws {
    host.stop()
    try startHost(helper: AcceptingHelper())
    reviewAnswer = nil

    let written = try deck(folder: "shown").folder
    let other = try deck(folder: "private").folder
    let answers: [(String, FolderResolution)] = [
      ("unchecked", .unchecked("Its drive did not answer.")),
      ("unfollowed", .unfollowed("Its drive did not answer.", links: [])),
      ("not UTF-8", .notUTF8),
    ]

    for (name, answer) in answers {
      host.linkResolver = { path in
        if path == written { return answer }

        return await diskFolders(path)
      }
      host.processSessions = [:]

      let peer = try await sendInput(written: written, canonical: other)

      defer { peer.shutdownAndClose() }

      let review = try await nextReview()

      XCTAssertEqual(review.requested.compactMap(\.folderPath), [written], name)
      XCTAssertEqual(review.requested.compactMap(\.realInputFolder), [written], name)

      _ = await host.decideReview(review.id, .allowOnce)
      expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "\(name): no run")

      let run = try XCTUnwrap(host.allControllerRuns().first)

      XCTAssertEqual(host.inputFolderGrant(connection: run.connection), written, name)

      host.revokeControllers([run.connection])
      peer.shutdownAndClose()
      expect(await waitUntil { self.host.allControllerRuns().isEmpty }, "\(name): run kept")
    }
  }

  /// Catches an approved link to a drive that stopped answering that no longer admits a run, or a
  /// run that is then read where the command says the link leads and not through the link.
  func testAnApprovedLinkToASilentDriveStillAdmitsByItsWrittenFolder() async throws {
    let file = try presenter()
    let talk = try deck()
    let shown = canonical(work) + "/shown"
    let through = URL(fileURLWithPath: shown).appendingPathComponent("deck.md")

    reviewAnswer = .trustVersion
    try link(shown, to: talk.folder)
    _ = try await liveGrant(file, (through, talk.folder))

    host.linkResolver = { path in
      if path == shown {
        return .unfollowed("Its drive did not answer.", links: [LinkPart(path: shown, target: nil)])
      }

      return await diskFolders(path)
    }
    reviewAnswer = .deny

    let silent = try await liveGrant(file, (through, talk.folder))

    XCTAssertEqual(seenReviews.count, 1, "an approved link asked again")
    XCTAssertEqual(silent, shown)
  }

  /// Catches a remembered folder that asks again for another spelling of its name, on a volume
  /// that ignores case, once a link on its path is recorded.
  func testAnotherSpellingOfAnApprovedFolderBelowALinkIsCovered() async throws {
    try XCTSkipIf(
      PathComparison.ofVolume(at: work.path).isCaseSensitive, "this volume tells case apart")

    let file = try presenter()
    let talk = try deck(folder: "one")
    let inner = try deck(inside: talk.folder, named: "Deck")
    let shown = canonical(work) + "/shown"
    let through = { (name: String) in
      URL(fileURLWithPath: shown).appendingPathComponent(name).appendingPathComponent("deck.md")
    }

    reviewAnswer = .trustVersion
    try link(shown, to: talk.folder)
    _ = try await liveGrant(file, (through("Deck"), inner.folder))

    reviewAnswer = .deny
    _ = try await liveGrant(file, (through("deck"), inner.folder))

    XCTAssertEqual(seenReviews.count, 1, "another spelling asked again")
  }

  /// Catches a remembered folder that still covers a run when the home folder, or the folder
  /// itself, could not be checked, and a choice that would remember one then.
  func testAFolderThatCannotBeCheckedIsNeitherMatchedNorRemembered() async throws {
    let file = try presenter()
    let talk = try deck()

    reviewAnswer = .trustVersion
    _ = try await liveGrant(file, talk)
    reviewAnswer = nil

    for (lost, named) in [
      (ProtectedLocations.current.home, "home folder"), (talk.folder, talk.folder),
    ] {
      folders.lose(lost)

      let asked = try start(file, arguments: [talk.file.path])

      defer { asked.process.signal(SIGTERM) }

      expect(
        await waitUntil { self.host.controllerReviews.first?.uncheckedNotice != nil },
        "a remembered folder covered a run with \(named) unchecked")

      let review = try XCTUnwrap(host.controllerReviews.first)

      XCTAssertFalse(review.canRemember)

      let refused = await host.decideReview(review.id, .trustVersion)

      XCTAssertTrue(refused?.contains(named) == true, refused ?? "the trust was saved")

      asked.process.signal(SIGTERM)
      expect(await waitUntil { self.host.controllerReviews.isEmpty }, "the review was kept")
      folders.find(lost)
    }

    let again = try await liveGrant(file, talk)

    XCTAssertEqual(again, talk.folder, "the approval no longer matches its folder")
    XCTAssertEqual(seenReviews.count, 3)
  }

  /// Starts the file on a deck, waits for the run to go live, reads its folder grant, and ends it.
  private func liveGrant(_ file: URL, _ talk: (file: URL, folder: String)) async throws -> String? {
    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")

    let run = try XCTUnwrap(host.allControllerRuns().first)
    let grant = host.inputFolderGrant(connection: run.connection)

    started.process.signal(SIGTERM)
    expect(await waitUntil { !started.process.isRunning }, "the run kept running")
    expect(await waitUntil { self.host.allControllerRuns().isEmpty }, "the run was kept")

    return grant
  }

  /// Catches a remembered run that a denial of a narrower folder turns off. The user denied a
  /// deck in a folder, then trusted the folder above it. A later run on the denied folder is
  /// covered, so it is admitted with no sheet and no denial.
  func testACoveredRunIsAdmittedAfterADenialOfANarrowerFolder() async throws {
    let file = try presenter()
    let talk = try deck()
    let narrow = try deck(inside: talk.folder, named: "sub")

    reviewAnswer = nil

    let denied = try start(file, arguments: [narrow.file.path])

    defer { denied.process.signal(SIGTERM) }

    await host.decideReview(try await nextReview().id, .deny)
    XCTAssertEqual(host.permissionRequests.denials.map(\.folder), [narrow.folder])

    reviewAnswer = .trustVersion
    seenReviews = []

    let trusted = try await liveGrant(file, talk)

    XCTAssertEqual(trusted, talk.folder)
    XCTAssertEqual(seenReviews.count, 1)

    reviewAnswer = nil

    let covered = try await liveGrant(file, narrow)

    XCTAssertEqual(covered, narrow.folder)
    XCTAssertEqual(seenReviews.count, 1, "a covered run met the narrower denial")
  }

  /// Catches a remembered run that outlives its policy's revoke. Revoking the policy ends the live
  /// run, and its folder leaves the grant.
  func testRevokingAPolicyMidRunRemovesTheFolderFromTheLiveGrant() async throws {
    let file = try presenter()
    let talk = try deck()

    reviewAnswer = .trustVersion

    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")

    let run = try XCTUnwrap(host.allControllerRuns().first)
    let remembered = await host.rememberedTrust()
    let policy = try XCTUnwrap(remembered.policies.first)

    XCTAssertEqual(host.inputFolderGrant(connection: run.connection), talk.folder)
    XCTAssertEqual(run.approval, .remembered(policy.selector))

    let failure = await host.forgetPolicy(policy.selector)

    XCTAssertNil(failure)
    XCTAssertNil(host.inputFolderGrant(connection: run.connection), "the revoke kept the grant")
    expect(await waitUntil { self.host.allControllerRuns().isEmpty }, "the revoked run was kept")

    let state = await host.rememberedTrust()

    XCTAssertEqual(state.policies, [])
  }

  /// Catches a remember offered where the store cannot be written. A policy file from a newer
  /// build is read-only here, so the review offers no remember and says why, and Allow Once still
  /// starts the run.
  func testARememberIsOfferedOnlyWhenTheStoreIsWritable() async throws {
    let store = ControllerTrustStore(directory: trust)

    try store.update { _ in
      [
        ControllerPolicy(
          selector: .fileVersion(version: String(repeating: "ab", count: 32)), name: "Other",
          scopes: [.paneControl], approved: "2026-12-01T10:00:00Z")
      ]
    }

    let text = try String(contentsOf: store.fileURL, encoding: .utf8)

    try Data(text.replacingOccurrences(of: "\"format\": 3", with: "\"format\": 99").utf8).write(
      to: store.fileURL)

    let file = try presenter("")
    let talk = try deck()

    reviewAnswer = nil

    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    let review = try await nextReview()

    XCTAssertFalse(review.canRemember)
    XCTAssertNotNil(review.notice)

    let refused = await host.decideReview(review.id, .trustVersion)

    XCTAssertEqual(refused, review.notice)
    XCTAssertEqual(host.controllerReviews.count, 1)

    let allowed = await host.decideReview(review.id, .allowOnce)

    XCTAssertNil(allowed)
  }

  /// Catches a remember past the folder cap that is silently accepted, fails with no word, or
  /// takes the one-run choices away. The refusal names the policy, writes nothing, leaves the
  /// review waiting, and Allow Once still starts the run.
  func testARememberPastTheFolderCapIsRefusedAndTheRunStillOffersTheOneRunChoices() async throws {
    let file = try presenter("")
    let talk = try deck()

    reviewAnswer = nil

    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    let review = try await nextReview()
    let full = ControllerPolicy(
      selector: .fileVersion(version: review.identity.version), name: review.name,
      scopes: Set(
        (0..<InputFolder.maxRemembered).map {
          ControllerPermission.inputFolder("/synthetic/folder-\($0)", recorded: [])
        }), approved: "2026-12-01T10:00:00Z")
    let store = ControllerTrustStore(directory: trust)

    try store.update { _ in [full] }

    let before = try Data(contentsOf: store.fileURL)
    let removals = host.trustRemovals
    let answer = await host.decideReview(review.id, .trustVersion)
    let refused = try XCTUnwrap(answer)

    XCTAssertTrue(refused.contains("\"\(review.name)\""), refused)
    XCTAssertTrue(refused.contains("Allow Once"), refused)
    XCTAssertEqual(host.controllerReviews.count, 1)
    XCTAssertEqual(try Data(contentsOf: store.fileURL), before, "a refused remember wrote")
    XCTAssertEqual(host.trustRemovals, removals)
    XCTAssertEqual(host.trustRemovalsUnderWay, 0)

    let again = await host.decideReview(review.id, .allowForSession)

    XCTAssertNil(again)
    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")
    XCTAssertEqual(
      host.inputFolderGrant(connection: try XCTUnwrap(host.allControllerRuns().first).connection),
      talk.folder)
  }

  /// Catches a refused remember that leaves the removal counters raised. A remember that replaces
  /// an older version and is then refused for the cap removed nothing, so the counts that stand
  /// for a removal in flight go back, and the older approval is still there.
  func testARefusedRememberThatWouldReplaceAnOlderVersionRestoresTheRemovalCounts() async throws {
    let file = try presenter("")
    let talk = try deck()

    reviewAnswer = .trustVersion

    let first = try await run(file, arguments: [talk.file.path])

    XCTAssertEqual(first.status, 0, first.standardError)

    let text = try String(contentsOf: file, encoding: .utf8)

    try Data((text + "\n# a later version\n").utf8).write(to: file)

    reviewAnswer = nil

    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    let review = try await nextReview()

    XCTAssertEqual(review.older.count, 1, "the earlier version was not offered for replacement")

    let full = ControllerPolicy(
      selector: .fileVersion(version: review.identity.version), name: review.name,
      scopes: Set(
        (0..<InputFolder.maxRemembered).map {
          ControllerPermission.inputFolder("/synthetic/folder-\($0)", recorded: [])
        }), approved: "2026-12-01T10:00:00Z")
    let store = ControllerTrustStore(directory: trust)

    try store.update { $0 + [full] }

    let before = try Data(contentsOf: store.fileURL)
    let removals = host.trustRemovals
    let answer = await host.decideReview(review.id, .trustVersion)

    XCTAssertNotNil(answer)
    XCTAssertEqual(host.trustRemovals, removals, "a refusal left a removal counted")
    XCTAssertEqual(host.trustRemovalsUnderWay, 0)
    XCTAssertEqual(try Data(contentsOf: store.fileURL), before)
  }

  /// Catches a covering folder that is added beside the folders it covers. Remembering the parent
  /// replaces the stored folder inside it, so the policy holds one.
  func testRememberingAFolderThatCoversStoredFoldersReplacesThem() async throws {
    let file = try presenter()
    let talk = try deck()
    let inside = try deck(inside: talk.folder, named: "sub")

    reviewAnswer = .trustVersion

    let narrow = try await liveGrant(file, inside)

    XCTAssertEqual(narrow, inside.folder)
    let stored = await host.rememberedTrust()

    XCTAssertEqual(stored.policies.first?.inputFolders.count, 1)

    let wide = try await liveGrant(file, talk)

    XCTAssertEqual(wide, talk.folder)

    let state = await host.rememberedTrust()

    XCTAssertEqual(state.policies.count, 1)
    XCTAssertEqual(state.policies.first?.inputFolders.map(\.folder), [talk.folder])
  }

  /// Catches an input file the command accepts when it should not, or one that reaches the sheet.
  /// Each refusal comes from the command before the declaration is sent, so no sheet is queued, no
  /// run starts, and nothing is written under the runs root.
  func testTheCommandRefusesABadInputBeforeAnySheet() async throws {
    let file = try presenter("")
    let good = try deck()
    let fifo = work.appendingPathComponent("deck.fifo")
    let binary = work.appendingPathComponent("binary.md")

    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    try Data([0x61, 0xFF, 0x62]).write(to: binary)

    let cases: [(arguments: [String], status: Int32, fragment: String)] = [
      ([], 64, "takes an input file, and none was named"),
      (["--start", good.file.path], 64, "input file, which comes first"),
      ([work.appendingPathComponent("none.md").path], 66, "cannot find the input file"),
      ([fifo.path], 65, "is a FIFO"),
      ([binary.path], 65, "not UTF-8"),
      (["/dev/null"], 65, "under /dev"),
      (["/"], 65, "is the root folder"),
    ]

    for (arguments, status, fragment) in cases {
      let result = try await run(file, arguments: arguments)

      XCTAssertEqual(Int(result.status), Int(status), "\(arguments): \(result.standardError)")
      XCTAssertTrue(
        result.standardError.contains(fragment), "\(arguments): \(result.standardError)")
      XCTAssertEqual(result.standardOutput, "")
    }

    XCTAssertEqual(seenReviews.count, 0, "a refused input reached a sheet")
    XCTAssertEqual(seenRuns.count, 0)
    XCTAssertTrue(runFolders.isEmpty, "a refused run wrote a copy")
  }

  /// A file that declares an input file and prints what each kind of input gives it.
  private func inspector() throws -> URL {
    try source(
      """
      (declare-permissions {:name "Inspector"} {:kind :input-file})
      (import uniterm)
      (print (uniterm/input-kind) " " (uniterm/input-name))
      (case (uniterm/input-kind)
        :pdf (let [pages (uniterm/input-pages)]
               (print "pages " (pages :count) " " ((pages :titles) 1) " " ((pages :titles) 3)))
        :folder (print "images " (string/join (uniterm/input-images) ",")))
      (print (uniterm/input-folder))
      (flush)
      """, named: "inspector")
  }

  /// What the page indexer saw of the descriptor it was given.
  private final class Sighting: @unchecked Sendable {
    var calls = 0
    var offset: off_t = -1
    var size: off_t = -1
    var regular = false
  }

  /// Catches a PDF input that is read by the command or the app, or whose answer never reaches the
  /// script. The indexer gets a descriptor at offset 0 of the whole file, so no byte was read before
  /// it. The script sees the kind, the canonical name, the count, and the titles. The grant is the
  /// PDF's folder, and the sheet names it.
  func testAPDFInputIsIndexedFromItsUnreadDescriptorAndReachesTheScript() async throws {
    let talk = try deck()
    let pdf = URL(fileURLWithPath: talk.folder).appendingPathComponent("Slides.PDF")
    let bytes = Data("%PDF-1.4 synthetic bytes the command must not read".utf8)
    let sighting = Sighting()

    try bytes.write(to: pdf)

    indexer = { descriptor in
      var info = stat()

      sighting.calls += 1
      sighting.offset = lseek(descriptor, 0, SEEK_CUR)
      sighting.regular = fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
      sighting.size = info.st_size

      return .success(
        .init(
          pageCount: 7,
          titles: [.init(page: 1, title: "Intro"), .init(page: 3, title: "Caf\u{E9}")]))
    }

    let result = try await run(try inspector(), arguments: [pdf.path])

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(
      result.standardOutput, "pdf Slides.PDF\npages 7 Intro Caf\u{E9}\n\(talk.folder)\n")
    XCTAssertEqual(sighting.calls, 1)
    XCTAssertEqual(sighting.offset, 0)
    XCTAssertEqual(Int(sighting.size), bytes.count)
    XCTAssertTrue(sighting.regular)
    XCTAssertEqual(seenReviews.first?.requested, [.inputFolder(talk.folder)])
  }

  /// Catches a PDF the helper cannot read that still starts the script, or a refusal that loses the
  /// helper's reason. The run ends with the reason and the script prints nothing.
  func testAPDFTheHelperCannotReadEndsTheRunWithItsReasonBeforeTheScriptRuns() async throws {
    let talk = try deck()
    let pdf = URL(fileURLWithPath: talk.folder).appendingPathComponent("locked.pdf")

    try Data("x".utf8).write(to: pdf)

    indexer = { _ in .failure(.init(text: "The PDF is locked.")) }

    let result = try await run(try inspector(), arguments: [pdf.path])

    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.standardError.contains("The PDF is locked."), result.standardError)
    XCTAssertEqual(result.standardOutput, "")
  }

  /// Catches a refusal text that carries an escape or a line break to the user's terminal. An
  /// indexer that fails with both ends the command with one plain line.
  func testAHostileFailureTextReachesTheTerminalAsOnePlainLine() async throws {
    let talk = try deck()
    let pdf = URL(fileURLWithPath: talk.folder).appendingPathComponent("hostile.pdf")

    try Data("x".utf8).write(to: pdf)

    indexer = { _ in .failure(.init(text: "locked\u{1B}[31m\nforged line")) }

    let result = try await run(try inspector(), arguments: [pdf.path])

    XCTAssertNotEqual(result.status, 0)
    let refusal = result.standardError.split(separator: "\n").filter {
      $0.contains("cannot read the PDF")
    }

    XCTAssertFalse(result.standardError.contains("\u{1B}"), result.standardError)
    XCTAssertEqual(refusal.count, 1, result.standardError)
    XCTAssertTrue(refusal.first?.hasSuffix("locked [31m forged line") == true, "\(refusal)")
  }

  /// Catches an index the app forwards without checking. A helper that sent a count of zero is
  /// refused by the app, and the script never runs.
  func testAnIndexThatDoesNotHoldUpIsRefusedByTheApp() async throws {
    let talk = try deck()
    let pdf = URL(fileURLWithPath: talk.folder).appendingPathComponent("odd.pdf")

    try Data("x".utf8).write(to: pdf)

    indexer = { _ in .success(.init(pageCount: 0, titles: [])) }

    let result = try await run(try inspector(), arguments: [pdf.path])

    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.standardError.contains("did not hold up"), result.standardError)
    XCTAssertEqual(result.standardOutput, "")
  }

  /// Catches a folder input that reaches the page indexer, or whose images are not in order. The
  /// command lists the folder, the grant is the folder itself, and no descriptor is passed.
  func testAFolderInputIsListedByTheCommandAndNeverIndexed() async throws {
    let talk = try deck(folder: "images")
    let folder = URL(fileURLWithPath: talk.folder)
    let sighting = Sighting()

    for name in ["b 10.png", "b 2.png", "a.jpg", "notes.txt"] {
      try Data("x".utf8).write(to: folder.appendingPathComponent(name))
    }

    indexer = { _ in
      sighting.calls += 1

      return .failure(.init(text: "a folder reached the indexer"))
    }

    let result = try await run(try inspector(), arguments: [talk.folder])

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertEqual(
      result.standardOutput,
      "folder \(folder.lastPathComponent)\nimages a.jpg,b 2.png,b 10.png\n\(talk.folder)\n")
    XCTAssertEqual(sighting.calls, 0)
    XCTAssertEqual(seenReviews.first?.requested, [.inputFolder(talk.folder)])
  }

  /// Catches a file with no mark taking an argument as its input, and a marked file running
  /// without one. The command reads the mark from the bytes of its one read, which it also sends.
  /// A test cannot change the file mid-read, so this pins where the mark is read and not the race.
  func testAFileWithNoMarkTakesNoInputAndAMarkedFileNeedsOne() async throws {
    let file = try presenter("")
    let before = try await run(file, arguments: [])

    XCTAssertEqual(before.status, 64)
    XCTAssertTrue(before.standardError.contains("takes an input file"))

    let plain = try declared(#"(print "ran")"#)
    let after = try await run(plain, arguments: ["--start", "3"])

    XCTAssertEqual(after.status, 0, after.standardError)
    XCTAssertEqual(after.standardOutput, "ran\n", "a file with no mark took an argument as input")
  }

  /// Catches a startup denial that covers more than the version on the folder the user saw. A run
  /// of that version on that folder is refused with the denial's words. A run on another folder
  /// gets a sheet of its own, and the denial names the folder it covers.
  func testADenialCoversThatVersionOnThatFolderOnly() async throws {
    reviewAnswer = nil

    let file = try presenter("")
    let first = try deck(folder: "one")
    let second = try deck(folder: "two")
    let sibling = first.file.deletingLastPathComponent().appendingPathComponent("other.md")

    try Data("# Other\n".utf8).write(to: sibling)

    let started = try start(file, arguments: [first.file.path])

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    await host.decideReview(try XCTUnwrap(host.controllerReviews.first).id, .deny)

    XCTAssertEqual(host.permissionRequests.denials.map(\.folder), [first.folder])

    let again = try await run(file, arguments: [sibling.path])

    XCTAssertNotEqual(again.status, 0)
    XCTAssertTrue(again.standardError.contains("You denied this version"), again.standardError)
    XCTAssertTrue(host.controllerReviews.isEmpty, "a denied folder was asked about again")

    let elsewhere = try start(file, arguments: [second.file.path])

    defer { elsewhere.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "another folder got no sheet")
    XCTAssertEqual(
      try XCTUnwrap(host.controllerReviews.first).requested, [.inputFolder(second.folder)])

    await host.decideReview(try XCTUnwrap(host.controllerReviews.first).id, .deny)
  }

  /// Catches a restart that brings back a run or its folder grant. The grant lives in the live
  /// run, which is not part of any saved state, so a new host holds no run, no review, and no
  /// grant, and starts no script. The first host is stopped as a quit stops it, with the run live.
  /// Layout restore never reaches the host, so this is the strongest boundary for the grant.
  func testARestartRestoresNoRunAndNoFolderGrant() async throws {
    reviewAnswer = .allowForSession

    let file = try presenter()
    let talk = try deck()
    let started = try start(file, arguments: [talk.file.path])

    defer { started.process.signal(SIGTERM) }

    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")

    let live = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertEqual(host.inputFolderGrant(connection: live.connection), talk.folder)
    XCTAssertFalse(
      (ControllerRun.self as Any) is Encodable.Type, "a run can be written to saved state")

    host.stop()
    expect(await waitUntil { !started.process.isRunning }, "the run outlived its host")
    seenReviews = []
    seenRuns = []

    try startHost()

    XCTAssertTrue(host.allControllerRuns().isEmpty)
    XCTAssertTrue(host.controllerReviews.isEmpty)
    XCTAssertNil(host.inputFolderGrant(connection: live.connection))

    let idle = await waitUntil(timeout: .seconds(2)) {
      !self.host.allControllerRuns().isEmpty || !self.host.controllerReviews.isEmpty
    }

    XCTAssertFalse(idle, "a restart started a script")
    XCTAssertTrue(seenRuns.isEmpty)
  }
}

extension ControllerPermission {
  /// The folder a permission names, when it is an input folder.
  fileprivate var folderPath: String? {
    guard case .inputFolder(let scope) = kind else { return nil }

    return scope.folder
  }

  /// Where the input folder a permission names is read.
  fileprivate var realInputFolder: String? {
    guard case .inputFolder(let scope) = kind else { return nil }

    return scope.realFolder
  }
}
