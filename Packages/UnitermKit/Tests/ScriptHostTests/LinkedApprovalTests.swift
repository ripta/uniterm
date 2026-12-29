import ControllerPackage
import ControllerTestSupport
import ControllerTrust
import Darwin
import Foundation
import PaneModel
import ProcessTestSupport
import ScriptTestSupport
import SourceAccess
import StatusKit
import XCTest

@testable import ScriptHost

/// What a remembered approval of a folder does once the links on its path change, through real
/// packages, real links, and the policy file a relaunch reads.
///
/// An approval given through a link follows it wherever it leads. An approval of a real folder asks
/// again once the path leads through a link, and so does one saved before uniterm recorded which it
/// was.
@MainActor
final class LinkedApprovalTests: XCTestCase {
  private var directory: URL!
  private var work: URL!
  private var trust: URL!
  private var base = ""
  private var host: ScriptHost!
  private var folders: SwitchedFolders!
  private var settings: TestScriptSettings!
  private let spawned = SpawnedProcesses()

  override func setUp() async throws {
    work = try ControllerFixtures.temporaryFolder()
    trust = work.appendingPathComponent("trust")

    // The temporary folder is itself reached through a link, so a folder that is meant to be a
    // real one is named by its real path.
    let pointer = try XCTUnwrap(realpath(work.path, nil))

    base = String(cString: pointer)
    free(pointer)

    folders = SwitchedFolders()
    settings = TestScriptSettings(mode: .unsafe)
    try launch()
  }

  override func tearDown() async throws {
    host.stop()
    settings.remove()
    try? FileManager.default.removeItem(at: directory)
    try? FileManager.default.removeItem(at: work)
  }

  private func launch() throws {
    directory = try ScriptFixtures.makeSocketDirectory()

    let center = StatusCenter()

    host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: directory),
      issueProducer: { center.requestProducer(for: $0) }, windows: FakeWindowAPI(),
      controllers: ControllerSettings(
        runsRoot: work.appendingPathComponent("runs"),
        helper: BundleHelperIdentity(helperURL: try HardenedHelper.url()), trustDirectory: trust),
      clipboard: MemoryClipboard(text: ""), settings: settings.store)
    host.folderResolver = folders.resolving
    host.linkResolver = host.folderResolver
    host.start()
    recordTestProcessAsSessionRoot(host)
  }

  private func relaunch() throws {
    host.stop()
    try? FileManager.default.removeItem(at: directory)
    try launch()
  }

  // MARK: Folders and packages

  private func folder(_ name: String) throws -> String {
    let path = base + "/" + name

    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)

    return path
  }

  private func link(_ path: String, to target: String) throws {
    try? FileManager.default.removeItem(atPath: path)
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
  }

  private func package(
    reading directories: [String], launchingIn launch: String? = nil, stays: Bool = false,
    signedWith key: (any ControllerSigningKey)? = nil
  ) throws -> URL {
    let body = stays ? "(print \"started\")\n(flush)\n(os/sleep 30)\n" : "(print \"ran\")\n"
    var builder = ControllerPackageBuilder(files: [
      "main.janet": Data(("(import uniterm)\n" + body).utf8)
    ])
    var permissions: [String] = []

    if !directories.isEmpty {
      let list = directories.map { "\"\($0)\"" }.joined(separator: ", ")

      permissions.append("{\"kind\": \"path-read\", \"directories\": [\(list)]}")
    }

    if let launch {
      permissions.append(
        "{\"kind\": \"host-launch\", \"executable\": \"/usr/bin/true\", "
          + "\"directory\": \"\(launch)\", \"environment\": []}")
    }

    builder.id = "dev.uniterm.fixture.linked"
    builder.permissions = permissions

    return try builder.write(
      signedWith: key, to: work.appendingPathComponent("package-\(UUID().uuidString.prefix(6))"))
  }

  private func run(_ package: URL) async throws -> HelperRun {
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") }

    environment["UNITERM_SOCKET"] = nil

    let helper = try HelperHandle.spawn(
      executable: try HardenedHelper.url(),
      arguments: ["run", "--socket", host.instanceAddress, package.path],
      environment: environment,
      deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)])

    spawned.add(helper)

    return try await ScriptFixtures.finish(helper)
  }

  /// Runs a package that ends by itself, and says whether uniterm asked first. A review is answered
  /// with `answer`, so the run ends either way.
  private func asks(
    _ package: URL, answering answer: ControllerReviewChoice = .trustVersion,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws -> Bool {
    let ended = Flag()
    let running = Task {
      let result = try await self.run(package)

      ended.set()

      return result
    }

    expect(
      await waitUntil { ended.isSet || !self.host.controllerReviews.isEmpty },
      "the run neither ended nor asked", file: file, line: line)

    let review = host.controllerReviews.first

    if let review {
      let refused = await host.decideReview(review.id, answer)

      XCTAssertNil(refused, file: file, line: line)
    }

    let result = try await running.value

    if answer != .deny {
      XCTAssertEqual(result.status, 0, result.standardError, file: file, line: line)
    }

    return review != nil
  }

  private func started(
    _ package: URL, answering answer: ControllerReviewChoice
  ) async throws -> (ControllerRun, Task<HelperRun, any Error>) {
    let running = Task { try await self.run(package) }

    expect(
      await waitUntil {
        !self.host.allControllerRuns().isEmpty || !self.host.controllerReviews.isEmpty
      }, "the run neither started nor asked")

    if let review = host.controllerReviews.first {
      let refused = await host.decideReview(review.id, answer)

      XCTAssertNil(refused)
    }

    expect(await waitUntil { !self.host.allControllerRuns().isEmpty }, "the run never started")

    return (try XCTUnwrap(host.allControllerRuns().first), running)
  }

  private func end(_ run: ControllerRun, _ running: Task<HelperRun, any Error>) async throws {
    spawned.kill(run.pid)
    _ = try await running.value
    expect(await waitUntil { self.host.allControllerRuns().isEmpty })
  }

  private func covers(_ run: ControllerRun, _ directory: String) async -> Bool {
    await host.coversLaunch(
      connection: run.connection, executable: "/usr/bin/true", directory: directory,
      environmentKeys: []) != nil
  }

  private func protected() -> String {
    NSHomeDirectory() + "/Documents"
  }

  /// Rewrites the policy file as a build that records no links wrote it.
  private func forgetTheLinks() throws {
    try ControllerTrustStore(directory: trust).update { policies in
      policies.map { policy in
        func plain(_ scopes: Set<ControllerPermission>) -> Set<ControllerPermission> {
          Set(
            scopes.map { permission in
              guard case .pathRead(let scope) = permission.kind,
                let bare = try? ReadScope(approved: scope.directories)
              else { return permission }

              return ControllerPermission(.pathRead(bare), edition: permission.edition)
            })
        }

        return ControllerPolicy(
          selector: policy.selector, name: policy.name, scopes: plain(policy.scopes),
          approved: policy.approved, versionOf: policy.versionOf,
          externalScopes: plain(policy.externalScopes))
      }
    }
  }

  // MARK: The three rules

  /// Catches a remembered read that follows a folder the user approved as a real one, once a link
  /// stands in its place and leads into a protected place. The answer to the new question is an
  /// approval through a link, which follows it from then on.
  func testARealFolderThatBecomesALinkAsksOnceAndThenFollowsTheLink() async throws {
    let pics = try folder("pics")
    let other = try folder("other")
    let reader = try package(reading: [pics])
    let first = try await asks(reader)
    let again = try await asks(reader)

    try link(pics, to: protected())

    let swapped = try await asks(reader)
    let approved = try await asks(reader)

    try link(pics, to: other)

    let moved = try await asks(reader)

    XCTAssertTrue(first)
    XCTAssertFalse(again)
    XCTAssertTrue(swapped, "the approval followed a folder that became a link")
    XCTAssertFalse(approved, "the new answer was not recorded")
    XCTAssertFalse(moved, "an approval through a link did not follow it")
  }

  /// Catches an approval through a link that asks again when the link moves, a second time, or into
  /// a protected place.
  func testAnApprovalThroughALinkFollowsItWhereverItLeads() async throws {
    let one = try folder("one")
    let two = try folder("two")
    let shown = base + "/shown"

    try link(shown, to: one)

    let reader = try package(reading: [shown])
    let first = try await asks(reader)

    try link(shown, to: two)

    let moved = try await asks(reader)

    try link(shown, to: protected())

    let protectedNow = try await asks(reader)

    XCTAssertTrue(first)
    XCTAssertFalse(moved)
    XCTAssertFalse(protectedNow)
  }

  /// Catches a check of the last name alone, which misses a link that took the place of a folder
  /// above the approved one.
  func testALinkAboveTheApprovedFolderAsksAgain() async throws {
    let pics = try folder("parent/pics")

    _ = try folder("elsewhere/pics")

    let reader = try package(reading: [pics])

    _ = try await asks(reader)
    try link(base + "/parent", to: base + "/elsewhere")

    let asked = try await asks(reader)

    XCTAssertTrue(asked)
  }

  /// Catches an approval saved before links were recorded that is trusted as before, and one that
  /// asks on every launch after it was answered.
  func testAnApprovalThatRecordedNoLinksAsksOnce() async throws {
    let reader = try package(reading: [try folder("pics")])

    _ = try await asks(reader)
    try forgetTheLinks()

    let old = try await asks(reader)

    try relaunch()

    let after = try await asks(reader)

    XCTAssertTrue(old, "an approval that recorded no links covered the run")
    XCTAssertFalse(after, "it asked again after it was answered")
  }

  /// Catches an approved link asking again while the drive behind it is silent. The link is seen,
  /// so the approval of it admits the run. A real folder turned into a link is still asked about.
  func testADriveThatIsSilentBehindAnApprovedLinkAsksNothing() async throws {
    let shown = base + "/shown"
    let pics = try folder("pics")

    try link(shown, to: try folder("one"))

    let linked = try package(reading: [shown], stays: true)
    let real = try package(reading: [pics])
    let launched = try package(reading: [], launchingIn: shown, stays: true)

    let (first, firstRun) = try await started(linked, answering: .trustVersionKeepingOlder)

    try await end(first, firstRun)
    _ = try await asks(real, answering: .trustVersionKeepingOlder)

    let (launcher, launcherRun) = try await started(launched, answering: .trustVersionKeepingOlder)

    try await end(launcher, launcherRun)
    folders.hang(behind: shown)

    let running = Task { try await self.run(linked) }

    expect(
      await waitUntil {
        !self.host.allControllerRuns().isEmpty || !self.host.controllerReviews.isEmpty
      }, "the run neither started nor asked")
    XCTAssertTrue(host.controllerReviews.isEmpty, "an approved link was asked about again")

    if let review = host.controllerReviews.first {
      await host.decideReview(review.id, .allowForSession)
      expect(await waitUntil { !self.host.allControllerRuns().isEmpty })
    }

    try await end(try XCTUnwrap(host.allControllerRuns().first), running)

    // A launch is judged when it launches, and nothing is there to judge.
    let (waiting, waitingRun) = try await started(launched, answering: .allowOnce)
    let launches = await covers(waiting, shown)

    XCTAssertFalse(launches)
    try await end(waiting, waitingRun)

    try link(pics, to: try folder("outside"))
    folders.hang(behind: pics)

    let realAsks = try await asks(real, answering: .allowOnce)

    XCTAssertTrue(realAsks, "a link nothing approved was admitted")
  }

  /// Catches a folder that could not be checked being taken for a real one or for a link. Nothing
  /// says which of its parts are links now, so neither kind of approval covers it.
  func testAFolderThatCannotBeCheckedIsNotCovered() async throws {
    let pics = try folder("pics")
    let shown = base + "/shown"

    try link(shown, to: try folder("one"))

    let real = try package(reading: [pics])
    let linked = try package(reading: [shown])

    _ = try await asks(real)
    _ = try await asks(linked, answering: .trustVersionKeepingOlder)
    folders.lose(pics)
    folders.lose(shown)

    for package in [real, linked] {
      let running = Task { try await self.run(package) }

      expect(
        await waitUntil { self.host.controllerReviews.first?.uncheckedNotice != nil },
        "an unchecked folder was covered")

      if let review = host.controllerReviews.first {
        await host.decideReview(review.id, .allowOnce)
      }

      _ = try await running.value
    }

    folders.find(pics)
    folders.find(shown)

    let realAgain = try await asks(real)
    let linkedAgain = try await asks(linked)

    XCTAssertFalse(realAgain, "what was recorded was replaced while the folder was away")
    XCTAssertFalse(linkedAgain, "what was recorded was replaced while the folder was away")
  }

  // MARK: Each part of a path

  /// A written path of three folders of its own, under `name`.
  private func nested(_ name: String) throws -> [String] {
    _ = try folder(name + "/one/two/three")

    let top = base + "/" + name + "/one"

    return [top, top + "/two", top + "/two/three"]
  }

  /// Moves the folder at `path` away and leaves a link to it, so what the path holds stays.
  private func turnIntoLink(_ path: String) throws {
    let store = base + "/store-" + UUID().uuidString

    try FileManager.default.moveItem(atPath: path, toPath: store)
    try link(path, to: store)
  }

  /// Points the link at `path` at a copy of what it leads to.
  private func retarget(_ path: String) throws {
    let store = base + "/store-" + UUID().uuidString
    let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)

    try FileManager.default.copyItem(atPath: target, toPath: store)
    try link(path, to: store)
  }

  /// With a link at one part of the path when it was approved: that link is followed wherever it
  /// leads, and each other part asks once when it becomes a link, after which it is followed too.
  private func assertEachPart(
    named name: String, _ package: (String) throws -> URL,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    for linked in 0..<3 {
      let parts = try nested("\(name)-\(linked)")
      let asked = try package(parts[2])

      try turnIntoLink(parts[linked])
      _ = try await asks(asked)
      try retarget(parts[linked])

      let moved = try await asks(asked)

      XCTAssertFalse(moved, "the link at part \(linked) moved", file: file, line: line)

      for other in 0..<3 where other != linked {
        try turnIntoLink(parts[other])

        let became = try await asks(asked)
        let answered = try await asks(asked)

        try retarget(parts[other])

        let followed = try await asks(asked)

        XCTAssertTrue(
          became, "part \(other) became a link beside the one at \(linked)", file: file, line: line)
        XCTAssertFalse(answered, "part \(other) was not recorded", file: file, line: line)
        XCTAssertFalse(followed, "part \(other) was not followed", file: file, line: line)
      }
    }
  }

  /// Catches a link at one part of a read folder's path standing for every part of it.
  func testEachPartOfAReadFolderIsRememberedByItself() async throws {
    try await assertEachPart(named: "reads") { try self.package(reading: [$0]) }
  }

  /// Catches the same for the folder a host launch names.
  func testEachPartOfALaunchFolderIsRememberedByItself() async throws {
    try await assertEachPart(named: "launch") {
      try self.package(reading: [], launchingIn: $0)
    }
  }

  /// Catches a run allowed for itself that follows a link put at any part of the path which was a
  /// real folder, or that stops following the one it was shown.
  func testAGrantForThisRunHoldsEachPartOfThePath() async throws {
    for linked in 0..<3 {
      for other in 0..<3 where other != linked {
        let parts = try nested("live-\(linked)-\(other)")

        try turnIntoLink(parts[linked])

        let launcher = try package(reading: [], launchingIn: parts[2], stays: true)
        let (admitted, running) = try await started(launcher, answering: .allowForSession)

        try retarget(parts[linked])

        let moved = await covers(admitted, parts[2])

        try turnIntoLink(parts[other])

        let became = await covers(admitted, parts[2])

        try await end(admitted, running)

        XCTAssertTrue(moved, "the link shown at part \(linked) was not followed")
        XCTAssertFalse(became, "part \(other) became a link beside the one at \(linked)")
      }
    }
  }

  /// Catches a later, wider approval losing which parts of a folder's path were links.
  func testAWiderApprovalKeepsWhichPartsWereLinks() async throws {
    let key = try ControllerFixtures.signingKey()
    let parts = try nested("wider")

    try turnIntoLink(parts[0])
    _ = try await asks(try package(reading: [parts[2]], signedWith: key), answering: .trustIdentity)

    let wider = try package(reading: [parts[2], try folder("other")], signedWith: key)

    _ = try await asks(wider, answering: .trustIdentity)
    try retarget(parts[0])

    let moved = try await asks(wider)

    try turnIntoLink(parts[2])

    let became = try await asks(wider)

    XCTAssertFalse(moved)
    XCTAssertTrue(became)
  }

  /// Catches a folder that is not there below an approved link being taken for a new link. It has
  /// no link of its own, so it is a folder that is missing.
  func testAMissingFolderBelowAnApprovedLinkIsJustMissing() async throws {
    let key = try ControllerFixtures.signingKey()
    let shown = base + "/shown"

    try link(shown, to: try folder("one"))
    _ = try await asks(try package(reading: [shown], signedWith: key), answering: .trustIdentity)

    let asked = try await asks(try package(reading: [shown + "/missing"], signedWith: key))

    XCTAssertFalse(asked)
  }

  // MARK: What the sheet is told

  /// Catches a version that adds a folder hiding that another one became a link, since the two are
  /// one permission. Trust would then record the link without a word of it.
  func testAnAddedFolderDoesNotHideThatAnotherBecameALink() async throws {
    let key = try ControllerFixtures.signingKey()
    let pics = try folder("pics")
    let other = try folder("other")
    let outside = try folder("outside")

    _ = try await asks(try package(reading: [pics], signedWith: key), answering: .trustIdentity)
    try link(pics, to: outside)

    let wider = try package(reading: [pics, other], signedWith: key)
    let running = Task { try await self.run(wider) }

    expect(await waitUntil { self.host.controllerReviews.first != nil }, "the run never asked")

    let review = try XCTUnwrap(host.controllerReviews.first)

    XCTAssertEqual(
      review.askedAgain,
      [.linked(folder: pics, link: LinkPart(path: pics, target: outside), before: .real)])

    await host.decideReview(review.id, .deny)
    _ = try await running.value
  }

  // MARK: Parts that were not reached

  private func takeAway(_ path: String) throws {
    try FileManager.default.moveItem(atPath: path, toPath: path + "-away")
  }

  private func bringBack(_ path: String) throws {
    try FileManager.default.moveItem(atPath: path + "-away", toPath: path)
  }

  /// Catches a trust given while a parent is away, as an unmounted drive is, replacing the record
  /// of a link below it with none.
  func testATrustWhileAParentIsAwayKeepsTheLinksBelowIt() async throws {
    let key = try ControllerFixtures.signingKey()
    let drive = try folder("drive")
    let shown = drive + "/link"

    try link(shown, to: try folder("one"))

    let pictures = try package(reading: [shown], launchingIn: shown, signedWith: key)

    _ = try await asks(pictures, answering: .trustIdentity)
    try takeAway(drive)

    let wider = try package(
      reading: [shown, try folder("other")], launchingIn: shown, stays: true, signedWith: key)
    let (admitted, running) = try await started(wider, answering: .trustIdentity)

    try bringBack(drive)

    let launches = await covers(admitted, shown)

    try await end(admitted, running)

    XCTAssertTrue(launches, "the live run was not held to the link recorded before")

    let later = try package(
      reading: [shown, try folder("other")], launchingIn: shown, signedWith: key)
    let asked = try await asks(later, answering: .deny)

    XCTAssertFalse(asked, "the record of the link was not kept")
  }

  /// Catches the same for a link below one whose target is missing.
  func testATrustWhileALinkLeadsNowhereKeepsTheLinksBelowIt() async throws {
    let key = try ControllerFixtures.signingKey()
    let drive = try folder("drive")
    let inner = try folder("drive/inner")
    let through = base + "/through"

    try link(through, to: inner)
    try link(inner + "/link", to: try folder("one"))

    let shown = through + "/link"

    _ = try await asks(try package(reading: [shown], signedWith: key), answering: .trustIdentity)
    try takeAway(drive)

    let wider = try package(reading: [shown, try folder("other")], signedWith: key)

    _ = try await asks(wider, answering: .trustIdentity)
    try bringBack(drive)

    let asked = try await asks(wider, answering: .deny)

    XCTAssertFalse(asked, "a link not reached lost its record")
  }

  // MARK: Links that lead nowhere

  /// Catches a link whose target is missing being recorded as a real folder, which asks again once
  /// the drive or folder it leads to is back.
  func testALinkWithAMissingTargetIsRecordedAsALink() async throws {
    let shown = base + "/shown"

    try link(shown, to: base + "/away")

    let reader = try package(reading: [shown])

    _ = try await asks(reader)
    _ = try folder("away")

    let back = try await asks(reader)

    XCTAssertFalse(back, "it asked again when the link's target came back")
  }

  /// Catches a later approval, made while the target is away, replacing the record of the link.
  func testAnApprovalWhileTheTargetIsAwayKeepsTheLink() async throws {
    let key = try ControllerFixtures.signingKey()
    let shown = base + "/shown"

    try link(shown, to: try folder("one"))
    _ = try await asks(try package(reading: [shown], signedWith: key), answering: .trustIdentity)
    try FileManager.default.removeItem(atPath: base + "/one")

    let wider = try package(reading: [shown, try folder("other")], signedWith: key)

    _ = try await asks(wider, answering: .trustIdentity)
    try link(shown, to: try folder("two"))

    let moved = try await asks(wider)

    XCTAssertFalse(moved, "the record of the link was replaced while its target was away")
  }

  // MARK: Folders below, and approvals that add up

  /// Catches a folder below an approved one that is a link leading out of it, which a later
  /// version of the same signer may name under the identity approval. A real folder below it stays
  /// covered.
  func testAFolderBelowAnApprovedOneThatIsALinkAsks() async throws {
    let key = try ControllerFixtures.signingKey()
    let top = try folder("top")
    let below = try folder("top/below")

    try link(top + "/out", to: try folder("outside"))

    _ = try await asks(try package(reading: [top], signedWith: key), answering: .trustIdentity)

    let real = try await asks(try package(reading: [below], signedWith: key))
    let leads = try package(reading: [top + "/out"], signedWith: key)
    let out = try await asks(leads, answering: .trustIdentity)
    let answered = try await asks(leads)

    XCTAssertFalse(real)
    XCTAssertTrue(out, "a link below the approved folder widened it")
    XCTAssertFalse(answered)
  }

  /// Catches a merge that loses what one of two approvals recorded of a folder. After both are
  /// answered, the linked folder still follows its link and the real one still asks.
  func testTwoApprovalsThatAddUpKeepWhatEachRecorded() async throws {
    let key = try ControllerFixtures.signingKey()
    let top = try folder("top")
    let shown = top + "/shown"

    try link(shown, to: try folder("one"))

    let first = try package(reading: [top], signedWith: key)
    let second = try package(reading: [shown], signedWith: key)

    _ = try await asks(first, answering: .trustIdentity)
    _ = try await asks(second, answering: .trustIdentity)

    try link(shown, to: try folder("two"))

    let moved = try await asks(second)
    let other = try await asks(first)

    XCTAssertFalse(moved, "the merge lost that the folder was approved through a link")
    XCTAssertFalse(other)

    try link(top, to: try folder("three"))

    let swapped = try await asks(first)

    XCTAssertTrue(swapped, "the merge lost that the folder was approved as a real one")
  }

  // MARK: Host launches and one run

  /// Catches a remembered host launch that follows a folder which became a link, both in the run
  /// that is live when it happens and in the next one.
  func testAHostLaunchFolderThatBecomesALinkAsks() async throws {
    let launch = try folder("launch")
    let launcher = try package(reading: [], launchingIn: launch, stays: true)
    let (admitted, running) = try await started(launcher, answering: .trustVersion)
    let before = await covers(admitted, launch)

    try link(launch, to: try folder("outside"))

    let after = await covers(admitted, launch)

    try await end(admitted, running)

    let next = Task { try await self.run(launcher) }

    expect(
      await waitUntil {
        !self.host.allControllerRuns().isEmpty || !self.host.controllerReviews.isEmpty
      })

    let asked = !host.controllerReviews.isEmpty

    if let review = host.controllerReviews.first { await host.decideReview(review.id, .deny) }

    if let run = host.allControllerRuns().first { spawned.kill(run.pid) }

    _ = try await next.value

    XCTAssertTrue(before)
    XCTAssertFalse(after, "the live run followed the link")
    XCTAssertTrue(asked, "the next run followed the link")
  }

  /// Catches a grant for this run alone that follows a folder which became a link while the run
  /// was live. The target of the link is never a place the run is told about.
  func testAGrantForThisRunDoesNotFollowAFolderThatBecomesALink() async throws {
    let pics = try folder("pics")
    let outside = try folder("outside")
    let reader = try package(reading: [pics], stays: true)

    try link(pics + "-shown", to: outside)

    let (admitted, running) = try await started(reader, answering: .allowForSession)

    XCTAssertFalse(host.readAccess(for: admitted.connection).mayShow(source: outside + "/a"))

    try link(pics, to: outside)

    // The first read access asks for the lookup, and a later one holds its answer.
    expect(
      await waitUntil {
        _ = self.host.readAccess(for: admitted.connection)

        return self.host.resolvedReadDirectories[pics] != nil
      }, "the folder was never looked up")

    XCTAssertFalse(
      host.readAccess(for: admitted.connection).mayShow(source: outside + "/a"),
      "the run was told of the link's target")

    try await end(admitted, running)
  }
}

private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool { lock.withLock { value } }

  func set() {
    lock.withLock { value = true }
  }
}

private final class SpawnedProcesses: @unchecked Sendable {
  private let lock = NSLock()
  private var helpers: [HelperHandle] = []

  func add(_ helper: HelperHandle) {
    lock.withLock { helpers.append(helper) }
  }

  func kill(_ pid: pid_t) {
    lock.withLock { helpers.first { $0.pid == pid } }?.signal(SIGKILL)
  }
}
