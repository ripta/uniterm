import ControllerPackage
import ControllerTestSupport
import Darwin
import Foundation
import SourceAccess
import XCTest

@testable import ControllerTrust

/// Remembered approvals: how one request is compared with an approval, and how the policy file
/// is read, written, and kept when it cannot be used.
final class ControllerPolicyTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = try ControllerFixtures.temporaryFolder().appendingPathComponent("controllers")
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func launch(_ directory: String, keys: [String] = []) throws -> ControllerPermission {
    .hostLaunch(
      try HostLaunchScope(executable: "/usr/bin/true", directory: directory, environmentKeys: keys))
  }

  private static let version = String(repeating: "ab", count: 32)

  private static func policy(_ scopes: Set<ControllerPermission>) -> ControllerPolicy {
    ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.policy", version: Self.version),
      name: "Fixture", scopes: scopes, approved: "2026-11-11T10:00:00Z")
  }

  // MARK: Containment

  /// Catches a comparison that lets a broader or new power ride on an approval: another power, a
  /// directory outside the approved one, a sibling folder that shares its prefix, an extra
  /// environment key, or another executable. Narrower and equal requests are covered.
  func testOnlyAnUnchangedOrNarrowerRequestIsCovered() throws {
    let approved: Set<ControllerPermission> = [
      .paneControl, .clipboardRead, try launch("/work/project", keys: ["TOKEN", "HOME_URL"]),
    ]

    XCTAssertEqual(PermissionContainment.uncovered([.paneControl], by: approved), [])
    XCTAssertEqual(
      PermissionContainment.uncovered(
        [try launch("/work/project/sub", keys: ["TOKEN"])], by: approved), [])
    XCTAssertEqual(
      PermissionContainment.uncovered([try launch("/work/project")], by: approved), [])

    for wider in [
      ControllerPermission.clipboardWrite, .capability("fs-read"), try launch("/work"),
      try launch("/work/project-other"), try launch("/work/project", keys: ["TOKEN", "SECRET"]),
      .hostLaunch(
        try HostLaunchScope(executable: "/bin/sh", directory: "/work/project", environmentKeys: [])),
    ] {
      XCTAssertEqual(
        PermissionContainment.uncovered([.paneControl, wider], by: approved), [wider], "\(wider)")
    }
  }

  /// Catches an approval that keeps covering a kind whose meaning grew. A test grows the kind's
  /// edition through an injected table, then checks that the approval made at the older edition
  /// covers nothing of the request, so the user is asked again. A new approval at the grown
  /// edition covers it.
  func testAnApprovalAtAnOlderEditionNoLongerCoversAGrownKind() throws {
    let grown = ControllerPermissionEditions(["pane-control": 1, "clipboard-read": 0])
    let old: Set<ControllerPermission> = [.paneControl, .clipboardRead]
    let asked = ControllerPermission(.paneControl, edition: 1)

    XCTAssertEqual(old.first { $0.kindName == "pane-control" }?.edition, 0)
    XCTAssertEqual(PermissionContainment.uncovered([asked], by: old), [asked])
    XCTAssertEqual(
      PermissionContainment.uncovered([asked, .clipboardRead], by: old), [asked],
      "a kind whose edition did not move stays covered")

    let stored = ControllerPolicyFile.encode([Self.policy(old)])
    let decoded = try ControllerPolicyFile.decode(stored, editions: grown)

    XCTAssertEqual(decoded[0].scopes, old, "an older edition reads, and keeps its edition")
    XCTAssertEqual(decoded[0].uncovered([asked]), [asked])

    let approved = PermissionContainment.merged(old, with: [asked])

    XCTAssertEqual(PermissionContainment.uncovered([asked], by: approved), [])

    let saved = ControllerPolicyFile.encode([Self.policy(approved)])

    XCTAssertEqual(try ControllerPolicyFile.decode(saved, editions: grown)[0].scopes, approved)
  }

  /// Catches an approval at an edition above this build's that reads as something narrower. An
  /// entry written by a build whose kind is at edition 1 is one a build at edition 0 cannot read,
  /// so it grants nothing there and is kept, while the file's other entries still apply. An
  /// approval at a higher edition than a request covers nothing either, since the two meanings
  /// differ.
  func testAnEditionAboveThisBuildsIsKeptUnreadAndNeverCovers() throws {
    let above = ControllerPermission(.paneControl, edition: 1)
    let bytes = ControllerPolicyFile.encode([Self.policy([above])])
    let document = try ControllerPolicyFile.read(bytes)

    XCTAssertEqual(document.policies, [])
    XCTAssertEqual(document.kept.count, 1)

    XCTAssertEqual(PermissionContainment.uncovered([.paneControl], by: [above]), [.paneControl])
    XCTAssertEqual(
      try ControllerPolicyFile.decode(
        bytes, editions: ControllerPermissionEditions(["pane-control": 1]))[0].scopes, [above])
  }

  // MARK: The file format

  /// Catches a codec that loses a selector, a scope, or an edition on the way through the file, or
  /// that writes the same policies two ways.
  func testPoliciesRoundTripThroughTheFile() throws {
    let policies = [
      Self.policy([.paneControl, .clipboardWrite, try launch("/tmp", keys: ["B", "A"])]),
      ControllerPolicy(
        selector: .identity(
          controllerID: "dev.uniterm.fixture.signed",
          keyFingerprint: String(repeating: "c", count: 64)),
        name: "Signed \"one\"", scopes: [.capability("fs-read")], approved: "2026-11-11T11:00:00Z"),
    ]

    let bytes = ControllerPolicyFile.encode(policies)

    XCTAssertEqual(Set(try ControllerPolicyFile.decode(bytes)), Set(policies))
    XCTAssertEqual(ControllerPolicyFile.encode(policies.reversed()), bytes)
  }

  /// Catches a reader that takes a newer format's file for a broken one when the file holds a
  /// boolean, null, negative, or fractional value. It cannot prove that a newer file with other
  /// values this build refuses to parse is kept.
  func testNewerFormatWithValuesOutsideTheIntegerDomainReadsAsNewer() throws {
    for extra in ["true", "false", "null", "-1", "0.5", "1e3"] {
      let text = "{\"format\": 4, \"policies\": [], \"flag\": \(extra)}"

      XCTAssertThrowsError(try ControllerPolicyFile.decode(Data(text.utf8)), extra) { error in
        XCTAssertEqual(error as? ControllerPolicyFileError, .newer("format 4"), extra)
      }
    }
  }

  /// Catches a widened reader that reads a negative or fractional format as a newer one, or an
  /// edition of such a value as a number. A bad format sets the whole file aside. A bad edition
  /// costs only its entry.
  func testCurrentFormatStillRefusesTheNewValueKinds() throws {
    let good = String(
      decoding: ControllerPolicyFile.encode([Self.policy([.paneControl])]), as: UTF8.self)

    for extra in ["true", "null", "-1", "0.5"] {
      let text = "{\"format\": \(extra), \"policies\": []}"

      XCTAssertThrowsError(try ControllerPolicyFile.decode(Data(text.utf8)), text) { error in
        guard case .unreadable? = error as? ControllerPolicyFileError else {
          return XCTFail("\(text) read as \(error)")
        }
      }

      let entry = good.replacingOccurrences(of: "\"edition\": 0", with: "\"edition\": \(extra)")
      let document = try ControllerPolicyFile.read(Data(entry.utf8))

      XCTAssertEqual(document.policies, [], extra)
      XCTAssertEqual(document.kept.count, 1, extra)
    }
  }

  /// Catches a reader that reads an unknown meaning as a narrower known one, or that fails the
  /// file over one entry. A permission kind this build does not know, an edition above this
  /// build's, an unknown field, a scope with a field missing, and a repeated key each make that
  /// one entry unreadable. A newer format is told apart from all of them.
  func testUnknownMeaningsKeepOnlyTheirEntry() throws {
    let good = String(
      decoding: ControllerPolicyFile.encode([Self.policy([.paneControl])]), as: UTF8.self)

    for text in [
      good.replacingOccurrences(
        of: "\"kind\": \"pane-control\"",
        with: "\"kind\": \"pane-everything\", \"reach\": \"far\""),
      good.replacingOccurrences(of: "\"edition\": 0", with: "\"edition\": 2"),
      good.replacingOccurrences(
        of: "\"name\": \"Fixture\"", with: "\"name\": \"Fixture\", \"name\": \"X\""),
      good.replacingOccurrences(of: "\"approved\"", with: "\"trusted\": \"yes\", \"approved\""),
      good.replacingOccurrences(of: "\"artifact\": \"package\"", with: "\"artifact\": \"driver\""),
      good.replacingOccurrences(of: "\"kind\": \"version\"", with: "\"kind\": \"pinned\""),
    ] {
      let document = try ControllerPolicyFile.read(Data(text.utf8))

      XCTAssertEqual(document.policies, [], text)
      XCTAssertEqual(document.kept.count, 1, text)
    }

    XCTAssertThrowsError(
      try ControllerPolicyFile.decode(
        Data(good.replacingOccurrences(of: "\"format\": 3", with: "\"format\": 4").utf8))
    ) { error in
      XCTAssertEqual(error as? ControllerPolicyFileError, .newer("format 4"))
    }
  }

  /// Catches the declared input-file mark reaching the store. A policy drops it when it is built,
  /// and a hand-written entry naming it stays unread, so it grants nothing and the file's other
  /// entries still apply.
  func testNoPolicyHoldsTheInputFileMarkAndAnEntryNamingOneStaysUnread() throws {
    let policy = Self.policy([.paneControl, .inputFile])

    XCTAssertEqual(policy.scopes, [.paneControl])

    let good = String(
      decoding: ControllerPolicyFile.encode([Self.policy([.paneControl])]), as: UTF8.self)
    let text = good.replacingOccurrences(
      of: "\"kind\": \"pane-control\"", with: "\"kind\": \"input-file\"")
    let document = try ControllerPolicyFile.read(Data(text.utf8))

    XCTAssertEqual(document.policies, [])
    XCTAssertEqual(document.kept.count, 1)
  }

  /// Catches a driver's command declaration reaching the store, which would crash the writer. A
  /// policy drops it from its scopes and its external scopes when it is built, and a hand-written
  /// entry naming it stays unread, so the file still reads and nothing is granted.
  func testNoPolicyHoldsADriverCommandDeclarationAndAnEntryNamingOneStaysUnread() throws {
    let policy = ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.policy", version: Self.version),
      name: "Fixture", scopes: [.paneControl, ControllerPermission(.driverCommands)],
      approved: "2026-11-11T10:00:00Z", externalScopes: [ControllerPermission(.driverCommands)])

    XCTAssertEqual(policy.scopes, [.paneControl])
    XCTAssertEqual(policy.externalScopes, [])

    let good = String(decoding: ControllerPolicyFile.encode([policy]), as: UTF8.self)
    let text = good.replacingOccurrences(
      of: "\"kind\": \"pane-control\"", with: "\"kind\": \"driver-commands\"")
    let document = try ControllerPolicyFile.read(Data(text.utf8))

    XCTAssertEqual(document.policies, [])
    XCTAssertEqual(document.kept.count, 1)
  }

  // MARK: The store

  /// Catches a policy file or folder another user can read, or a write that leaves a temp file.
  func testTheFileIsPrivateAndWrittenWhole() throws {
    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [Self.policy([.paneControl])] }

    var info = stat()

    XCTAssertEqual(stat(store.fileURL.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    XCTAssertEqual(stat(folder.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o700)

    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)

    XCTAssertFalse(names.contains { $0.contains(".tmp-") }, "\(names)")
    XCTAssertEqual(store.read().policies, [Self.policy([.paneControl])])
  }

  /// Catches a corrupt file that grants something, that is overwritten and lost, or that blocks
  /// trust from then on. It grants nothing, is kept aside byte for byte, and a later write leaves
  /// the kept copy alone.
  func testACorruptFileGrantsNothingAndIsKeptForRecovery() throws {
    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [Self.policy([.paneControl])] }

    let corrupt = Data("{\"format\": 2, \"policies\": [".utf8)

    try corrupt.write(to: store.fileURL)

    let state = store.read()

    XCTAssertEqual(state.policies, [])
    XCTAssertTrue(state.writable)
    XCTAssertTrue(state.notice?.contains("policy.aside-1.json") == true, "\(state)")
    XCTAssertEqual(store.keptAsideFiles.count, 1)

    try store.update { _ in [Self.policy([.clipboardRead])] }

    XCTAssertEqual(try Data(contentsOf: store.keptAsideFiles[0]), corrupt)
    XCTAssertEqual(store.read().policies, [Self.policy([.clipboardRead])])
  }

  /// Catches a file from before approvals carried an edition that is read as one. Its scopes name
  /// a permission version, which this build must never read as an edition. The file is retired
  /// byte for byte with a notice that each approval is given again once, an empty file in this
  /// format is written at once, and the next approval is saved. The notice shows once.
  func testAFileFromBeforeEditionsIsRetiredWithANoticeOnceAndTheNextApprovalIsSaved() throws {
    let before = Data(
      """
      {
        "format": 1,
        "policies": [
          {
            "approved": "2026-11-11T10:00:00Z",
            "name": "Fixture",
            "scopes": [{"kind": "pane-control", "version": 1}],
            "selector": {"controller": "dev.uniterm.fixture.policy", "kind": "version", "version": "\(Self.version)"}
          }
        ]
      }

      """.utf8)
    let store = ControllerTrustStore(directory: folder)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try before.write(to: store.fileURL)

    let state = store.read()

    XCTAssertEqual(state.policies, [])
    XCTAssertTrue(state.writable)
    XCTAssertTrue(state.notice?.contains("approved again once") == true, "\(state)")
    XCTAssertEqual(
      try Data(contentsOf: store.retiredDirectory.appendingPathComponent("policy.json")), before)
    XCTAssertEqual(store.keptAsideFiles, [], "a retired file is not a kept-aside copy")
    XCTAssertEqual(try ControllerPolicyFile.read(Data(contentsOf: store.fileURL)).policies, [])

    XCTAssertNil(store.read().notice)

    try store.update { _ in [Self.policy([.paneControl])] }

    XCTAssertEqual(store.read().policies, [Self.policy([.paneControl])])
    XCTAssertNil(store.read().notice)
  }

  /// Catches an older build that trusts a newer file's policies, or rewrites the file and loses
  /// them. A newer format grants nothing, writes nothing, and leaves the bytes where they are, so
  /// two builds that run together never move each other's file aside.
  func testANewerFileGrantsNothingAndIsLeftUntouched() throws {
    let store = ControllerTrustStore(directory: folder)
    let current = String(
      decoding: ControllerPolicyFile.encode([Self.policy([.paneControl])]), as: UTF8.self)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for newerText in [
      current.replacingOccurrences(of: "\"format\": 3", with: "\"format\": 7"),
      "{\"format\": 4, \"policies\": [], \"flag\": true}",
      "{\"format\": 4, \"policies\": 12}",
    ] {
      let newer = Data(newerText.utf8)

      try newer.write(to: store.fileURL)

      let state = store.read()

      XCTAssertEqual(state.policies, [])
      XCTAssertFalse(state.writable)
      XCTAssertThrowsError(try store.update { _ in [Self.policy([.paneControl])] })
      XCTAssertEqual(try Data(contentsOf: store.fileURL), newer)
      XCTAssertEqual(store.keptAsideFiles, [])
    }
  }

  /// Catches a store that follows a link in place of its folder and makes the link's target
  /// private, or that waits forever on a policy file that is no regular file, such as a FIFO,
  /// while it holds the lock every other read needs. Both grant nothing, and neither changes or
  /// waits on anything.
  func testALinkedFolderOrASpecialFileGrantsNothingAndBlocksNothing() throws {
    let target = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")

    try FileManager.default.createDirectory(
      at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)

    let linked = ControllerTrustStore(directory: folder).read()
    var info = stat()

    XCTAssertEqual(linked.policies, [])
    XCTAssertNotNil(linked.notice)
    XCTAssertEqual(stat(target.path, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o755, "the store changed a folder it does not own")

    try FileManager.default.removeItem(at: folder)

    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [] }
    try FileManager.default.removeItem(at: store.fileURL)
    XCTAssertEqual(mkfifo(store.fileURL.path, 0o600), 0)

    let finished = DispatchSemaphore(value: 0)
    let result = LockedState()

    Thread.detachNewThread {
      result.set(store.read())
      finished.signal()
    }

    guard finished.wait(timeout: .now() + 5) == .success else {
      // Lets the blocked open go, so the thread does not outlive the test.
      let writer = open(store.fileURL.path, O_WRONLY | O_NONBLOCK)

      if writer >= 0 { close(writer) }

      return XCTFail("a read waited on a FIFO")
    }

    XCTAssertEqual(result.state?.policies, [])
    XCTAssertNotNil(result.state?.notice)
  }

  /// Catches two instances that each rewrite the file from what they read earlier, so one loses
  /// the other's change. Every change rereads the file under the lock.
  func testTwoStoresOnOneFolderKeepEachOthersChanges() throws {
    let first = ControllerTrustStore(directory: folder)
    let second = ControllerTrustStore(directory: folder)
    let other = ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.other", version: Self.version),
      name: "Other", scopes: [.paneControl], approved: "2026-11-11T10:00:00Z")

    try first.update { $0 + [Self.policy([.paneControl])] }
    try second.update { $0 + [other] }

    XCTAssertEqual(Set(first.read().policies), [Self.policy([.paneControl]), other])

    try second.update { $0.filter { $0.selector != other.selector } }

    XCTAssertEqual(first.read().policies, [Self.policy([.paneControl])])
  }

  /// Catches a write the reader would refuse as too large. The next read would leave the whole
  /// file untrusted, and every remembered approval would stop working. The store refuses the write,
  /// keeps the file it had, and says the file looks damaged, never that the user should revoke some.
  func testAWriteOverTheByteLimitIsRefusedAndTheFileKept() throws {
    let store = ControllerTrustStore(directory: folder)

    try store.update { _ in [Self.policy([.paneControl])] }

    let large = try Self.largePolicies(count: 600)

    XCTAssertGreaterThan(ControllerPolicyFile.encode(large).count, ControllerPolicyFile.maxBytes)

    XCTAssertThrowsError(try store.update { _ in large }) { error in
      let text = "\(error)"

      XCTAssertTrue(text.contains(store.fileURL.path), text)
      XCTAssertTrue(text.contains("looks damaged"), text)
      XCTAssertFalse(text.lowercased().contains("revoke"), text)
    }

    let state = store.read()

    XCTAssertEqual(state.policies, [Self.policy([.paneControl])])
    XCTAssertTrue(state.writable)
    XCTAssertEqual(store.keptAsideFiles.count, 0)
  }

  /// Catches a file over the bound that is moved aside or read. It grants nothing, cannot be
  /// written, and stays where it is, byte for byte, as a newer file does.
  func testAFileOverTheBoundGrantsNothingAndStaysWhereItIs() throws {
    let store = ControllerTrustStore(directory: folder)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let big = ControllerPolicyFile.encode(try Self.largePolicies(count: 600))

    // Written past the bound by hand, since the store refuses to.
    try big.write(to: store.fileURL)

    let state = store.read()

    XCTAssertEqual(state.policies, [])
    XCTAssertFalse(state.writable)
    XCTAssertTrue(state.notice?.contains("looks damaged") == true, "\(state)")
    XCTAssertThrowsError(try store.update { _ in [Self.policy([.paneControl])] })
    XCTAssertEqual(try Data(contentsOf: store.fileURL), big)
    XCTAssertEqual(store.keptAsideFiles, [])
  }

  /// Large approvals through host-launch environment keys, which pass the byte bound with few
  /// entries.
  static func largePolicies(count: Int) throws -> [ControllerPolicy] {
    let padding = String(repeating: "K", count: HostLaunchScope.maxKeyBytes - 3)
    let keys = (0..<HostLaunchScope.maxEnvironmentKeys).map { padding + String(format: "%03d", $0) }
    let scope = try HostLaunchScope(
      executable: "/usr/bin/true", directory: "/tmp", environmentKeys: keys)

    return (0..<count).map { index in
      ControllerPolicy(
        selector: .version(
          controllerID: "dev.uniterm.fixture.large\(index)", version: Self.version),
        name: "Large", scopes: [.hostLaunch(scope)], approved: "2026-11-11T10:00:00Z")
    }
  }

  // MARK: Path reading

  private func reads(_ directories: String...) throws -> ControllerPermission {
    .pathRead(try ReadScope(directories: directories))
  }

  /// Catches a path-reading approval compared on raw directories. A narrower scope is covered. A
  /// wider one, a sibling that shares a prefix, and a protected place under an approved folder
  /// that only contains it are not. A request held by two approvals together is covered.
  func testPathReadingIsCoveredOnlyByAScopeThatHoldsItsEffectiveScope() throws {
    let home = NSHomeDirectory()
    let approved: Set<ControllerPermission> = [try reads(home + "/work", home + "/notes")]

    XCTAssertEqual(
      PermissionContainment.uncovered([try reads(home + "/work/project")], by: approved), [])
    XCTAssertEqual(
      PermissionContainment.uncovered([try reads(home + "/work", home + "/notes")], by: approved),
      [])

    for wider in [
      try reads(home), try reads(home + "/work-other"), try reads(home + "/work", home + "/src"),
    ] {
      XCTAssertEqual(PermissionContainment.uncovered([wider], by: approved), [wider], "\(wider)")
    }

    let everything: Set<ControllerPermission> = [try reads(home)]

    for protected in ["Documents", "Documents/x", "Desktop", "Downloads/a.zip"] {
      let asked = try reads(home + "/" + protected)

      XCTAssertEqual(
        PermissionContainment.uncovered([asked], by: everything), [asked],
        "\(protected) is broader than an approved home folder")
    }

    XCTAssertEqual(
      PermissionContainment.uncovered(
        [try reads(home + "/Documents/x")], by: [try reads(home, home + "/Documents")]), [])

    let split: Set<ControllerPermission> = [try reads(home + "/a"), try reads(home + "/b")]

    XCTAssertEqual(
      PermissionContainment.uncovered([try reads(home + "/a/x")], by: split), [])
    XCTAssertEqual(PermissionContainment.uncovered([.paneControl], by: split), [.paneControl])
    XCTAssertEqual(
      PermissionContainment.uncovered(
        [ControllerPermission(.pathRead(try ReadScope(directories: ["/a"])), edition: 1)],
        by: split
      ).count,
      1, "an approval at another edition is never covered")
  }

  /// Catches a merge that lists the power twice, which a later review would show as two powers.
  func testMergingTwoPathReadScopesKeepsOneAndTheirUnion() throws {
    let merged = PermissionContainment.merged(
      [.paneControl, try reads("/a")], with: [try reads("/b"), try reads("/a/c")])

    XCTAssertEqual(merged, [.paneControl, try reads("/a", "/b")])
  }

  /// Catches a path-reading scope lost in the file, or written two ways.
  func testPathReadingRoundTripsThroughTheFile() throws {
    let policies = [Self.policy([.paneControl, try reads("/work/b", "/work/a")])]
    let bytes = ControllerPolicyFile.encode(policies)

    XCTAssertEqual(try ControllerPolicyFile.decode(bytes), policies)
    XCTAssertTrue(
      String(decoding: bytes, as: UTF8.self).contains("\"directories\""), "the scope is written")
    XCTAssertTrue(
      String(decoding: bytes, as: UTF8.self).contains("\"format\": 3"),
      "the policy file format did not change")
  }

  /// Catches a policy file that a merged approval makes unreadable. Approvals add up past the count
  /// one descriptor may declare, and a reader that applied that count would move the whole file
  /// aside, losing every approval in it.
  func testAMergedScopeWiderThanOneDescriptorRoundTripsThroughTheFile() throws {
    var held: Set<ControllerPermission> = []

    for index in 0...ReadScope.maxDirectories {
      held = PermissionContainment.merged(held, with: [try reads("/work/\(index)")])
    }

    let policies = [Self.policy(held)]

    XCTAssertEqual(try ControllerPolicyFile.decode(ControllerPolicyFile.encode(policies)), policies)
  }

  // MARK: Browser powers

  /// Catches an approval of pane control, or of one browser power, that covers another power. ADR-09
  /// keeps one power from granting another, and an approval that predates the browser kinds holds
  /// neither of them.
  func testBrowserPowersAreCoveredOnlyByThemselvesAtTheirOwnEdition() {
    let both: Set<ControllerPermission> = [.browserNavigation, .browserRead]

    XCTAssertEqual(PermissionContainment.uncovered(both, by: [.paneControl]).count, 2)
    XCTAssertEqual(
      PermissionContainment.uncovered([.browserRead], by: [.paneControl, .browserNavigation]),
      [.browserRead])
    XCTAssertEqual(
      PermissionContainment.uncovered([.browserNavigation], by: [.paneControl, .browserRead]),
      [.browserNavigation])
    XCTAssertEqual(PermissionContainment.uncovered(both, by: both), [])
    XCTAssertEqual(
      PermissionContainment.uncovered(
        [ControllerPermission(.browserRead, edition: 2)], by: both
      ).count,
      1, "an approval at another edition is never covered")
    XCTAssertEqual(
      PermissionContainment.uncovered(
        [.browserRead], by: [.paneControl, ControllerPermission(.browserRead, edition: 0)]),
      [.browserRead], "an approval made before page events grew browser read is not covered")
  }

  /// Catches a browser power lost in the file, written with a field it should not carry, or read
  /// from a file that spells it with one.
  func testBrowserPowersRoundTripThroughTheFile() throws {
    let policies = [Self.policy([.paneControl, .browserNavigation, .browserRead])]
    let bytes = ControllerPolicyFile.encode(policies)
    let text = String(decoding: bytes, as: UTF8.self)

    XCTAssertEqual(try ControllerPolicyFile.decode(bytes), policies)
    XCTAssertTrue(text.contains("\"browser-navigation\""))
    XCTAssertTrue(text.contains("\"browser-read\""))
    XCTAssertTrue(text.contains("\"format\": 3"), "the policy file format did not change")

    let extra = text.replacingOccurrences(
      of: "\"kind\": \"browser-read\"", with: "\"kind\": \"browser-read\", \"directories\": []")

    XCTAssertEqual(try ControllerPolicyFile.read(Data(extra.utf8)).kept.count, 1)
  }

  /// Catches the ask power lost in the file, written with a field it should not carry, covered by
  /// another power, or shown with words that hide what it grants.
  func testAskUserRoundTripsAndIsCoveredOnlyByItself() throws {
    let policies = [Self.policy([.paneControl, .askUser])]
    let bytes = ControllerPolicyFile.encode(policies)
    let text = String(decoding: bytes, as: UTF8.self)

    XCTAssertEqual(try ControllerPolicyFile.decode(bytes), policies)
    XCTAssertTrue(text.contains("\"ask-user\""))
    XCTAssertTrue(text.contains("\"format\": 3"), "the policy file format did not change")

    let extra = text.replacingOccurrences(
      of: "\"kind\": \"ask-user\"", with: "\"kind\": \"ask-user\", \"directories\": []")

    XCTAssertEqual(try ControllerPolicyFile.read(Data(extra.utf8)).kept.count, 1)

    XCTAssertEqual(PermissionContainment.uncovered([.askUser], by: [.paneControl]), [.askUser])
    XCTAssertEqual(PermissionContainment.uncovered([.paneControl], by: [.askUser]), [.paneControl])
    XCTAssertEqual(PermissionContainment.uncovered([.askUser], by: [.askUser]), [])
    XCTAssertEqual(
      ControllerPermission.askUser.displayText,
      "Ask you questions in a Questions pane and read your answers")
  }

  /// Catches a stored approval from before the browser kinds that grows to cover them when the
  /// file is read again: the kinds are new, so the old scopes name neither.
  func testAnApprovalFromBeforeTheBrowserKindsCoversNeither() throws {
    let before = [Self.policy([.paneControl, .clipboardRead])]
    let decoded = try ControllerPolicyFile.decode(ControllerPolicyFile.encode(before))

    XCTAssertEqual(
      decoded[0].uncovered([.paneControl, .browserNavigation, .browserRead]),
      [.browserNavigation, .browserRead])
  }

  /// Catches a new power lost in the file, covered by another power, or one that covers another.
  /// ADR-09 keeps each of browser script, browser input, browser cookies, and pane capture its
  /// own power, and an approval stored before they existed holds none of them.
  func testTheNewPowersRoundTripAndEachIsCoveredOnlyByItself() throws {
    let powers: [ControllerPermission] = [
      .browserScript, .browserInput, .browserCookies, .paneCapture, .browserNetworkRead,
      .browserEmulation, .browserConsole, .browserNetworkControl, .browserDebug,
      .browserInspectorRaw,
    ]
    let policies = [Self.policy(Set(powers))]
    let bytes = ControllerPolicyFile.encode(policies)
    let text = String(decoding: bytes, as: UTF8.self)

    XCTAssertEqual(try ControllerPolicyFile.decode(bytes), policies)

    for name in [
      "browser-script", "browser-input", "browser-cookies", "pane-capture",
      "browser-network-read", "browser-emulation", "browser-console", "browser-network-control",
      "browser-debug", "browser-inspector-raw",
    ] {
      XCTAssertTrue(text.contains("\"\(name)\""), name)
    }

    for power in powers {
      for other in powers where other != power {
        XCTAssertEqual(PermissionContainment.uncovered([power], by: [other]), [power])
      }

      XCTAssertEqual(PermissionContainment.uncovered([power], by: [power]), [])
      XCTAssertEqual(
        PermissionContainment.uncovered([power], by: [.browserRead, .browserNavigation]), [power])
    }

    let before = [Self.policy([.paneControl, .browserNavigation, .browserRead])]
    let decoded = try ControllerPolicyFile.decode(ControllerPolicyFile.encode(before))

    XCTAssertEqual(decoded[0].uncovered(Set(powers)), powers.sorted())
  }

  /// Catches display text for browser script that hides what it grants. It names running
  /// JavaScript, dialogs, and the page as the signed-in user.
  func testBrowserScriptDisplayTextNamesWhatItGrants() {
    let text = ControllerPermission.browserScript.displayText.lowercased()

    for word in [
      "javascript", "dialogs", "signed in as you", "change", "dialog's message", "page events",
      "frames", "origins", "frame list", "no browser read",
    ] {
      XCTAssertTrue(text.contains(word), text)
    }

    XCTAssertFalse(text.contains("grants nothing"), text)
  }

  /// Catches review text that hides what a new power grants, or text that names a part no build
  /// grants yet. Browser read names only what it grants now. Browser input names the input it sends
  /// and what a page may do after it. Browser navigation names page settings, pane capture names
  /// PDF output and find in page, and browser cookies names reading and writing session cookies,
  /// since this build grants them.
  /// A part joins its kind's text, with an edition bump, once a build grants it.
  func testTheDisplayTextNamesOnlyWhatABuildGrants() {
    let read = ControllerPermission.browserRead.displayText.lowercased()

    for word in ["event", "frame"] {
      XCTAssertFalse(read.contains(word), read)
    }

    let input = ControllerPermission.browserInput.displayText.lowercased()

    XCTAssertFalse(input.contains("grants nothing"), input)

    for word in [
      "mouse", "key", "scrolling", "pop-ups", "clipboard", "fullscreen", "sound", "downloads",
      "links to other apps",
    ] {
      XCTAssertTrue(input.contains(word), input)
    }

    XCTAssertTrue(input.contains("browser script"), input)
    XCTAssertTrue(input.contains("click or key press"), input)

    let network = ControllerPermission.browserNetworkRead.displayText.lowercased()

    XCTAssertFalse(network.contains("grants nothing"), network)

    for word in [
      "request", "address", "method", "headers", "cookies", "authorization", "body", "8 mib",
      "token",
    ] {
      XCTAssertTrue(network.contains(word), network)
    }

    let emulation = ControllerPermission.browserEmulation.displayText.lowercased()

    XCTAssertFalse(emulation.contains("grants nothing"), emulation)
    XCTAssertTrue(emulation.contains("device scale"), emulation)
    XCTAssertFalse(emulation.contains("timezone"), "timezone is off, so the text omits it")

    let console = ControllerPermission.browserConsole.displayText.lowercased()

    XCTAssertFalse(console.contains("grants nothing"), console)

    for word in ["console messages", "uncaught errors", "dedicated workers", "token"] {
      XCTAssertTrue(console.contains(word), console)
    }

    let control = ControllerPermission.browserNetworkControl.displayText.lowercased()

    XCTAssertFalse(control.contains("grants nothing"), control)

    for word in ["hold, change", "made-up response", "fail", "signed in as you", "cache"] {
      XCTAssertTrue(control.contains(word), control)
    }

    let cookies = ControllerPermission.browserCookies.displayText.lowercased()

    XCTAssertFalse(cookies.contains("grants nothing"), cookies)

    for word in ["read and write", "cookies", "session", "httponly"] {
      XCTAssertTrue(cookies.contains(word), cookies)
    }

    let capture = ControllerPermission.paneCapture.displayText.lowercased()

    XCTAssertFalse(capture.contains("grants nothing"), capture)

    for word in ["image", "earlier commands", "read that file"] {
      XCTAssertTrue(capture.contains(word), capture)
    }

    for word in ["pdf", "find text"] {
      XCTAssertTrue(capture.contains(word), capture)
    }

    let navigation = ControllerPermission.browserNavigation.displayText.lowercased()

    for word in ["user agent", "zoom", "print-media"] {
      XCTAssertTrue(navigation.contains(word), navigation)
    }
  }

  /// Catches an approval that a growth of a browser kind does not ask again about. An approval
  /// stored at browser navigation edition 0, browser read edition 0, or pane capture edition 1
  /// covers none of the kinds as this build means them, so the user is asked again before the new
  /// parts: page settings, page events, PDF output with find in page, cookies, and input. An approval stored at
  /// the build's own editions covers them.
  func testAnApprovalAskedAgainWhenAGrowthMovesABrowserKindsEdition() throws {
    let stored: Set<ControllerPermission> = [
      .paneControl, ControllerPermission(.browserNavigation, edition: 0),
      ControllerPermission(.browserRead, edition: 0),
      ControllerPermission(.paneCapture, edition: 1),
      ControllerPermission(.browserCookies, edition: 0),
      ControllerPermission(.browserInput, edition: 1),
    ]
    let decoded = try ControllerPolicyFile.decode(
      ControllerPolicyFile.encode([Self.policy(stored)]))

    XCTAssertEqual(ControllerPermission.browserNavigation.edition, 1, "page settings grew it")
    XCTAssertEqual(ControllerPermission.browserRead.edition, 1, "page events grew it")
    XCTAssertEqual(ControllerPermission.paneCapture.edition, 2, "PDF output and find grew it")
    XCTAssertEqual(ControllerPermission.browserCookies.edition, 1, "its commands grew it")
    XCTAssertEqual(
      ControllerPermission.browserInput.edition, 2, "script run with activation grew it")
    XCTAssertEqual(
      Set(
        decoded[0].uncovered([
          .paneControl, .browserNavigation, .browserRead, .paneCapture, .browserCookies,
          .browserInput,
        ])), [.browserNavigation, .browserRead, .paneCapture, .browserCookies, .browserInput])

    let all: Set<ControllerPermission> = [
      .paneControl, .browserNavigation, .browserRead, .paneCapture, .browserCookies, .browserInput,
    ]
    let current = try ControllerPolicyFile.decode(
      ControllerPolicyFile.encode([Self.policy(all)]))

    XCTAssertEqual(current[0].uncovered(all), [])
  }

  /// Catches an approval of browser script made before it held commands that still covers them. The
  /// approval at edition 0 covers nothing at edition 1, so the user is asked again before a run
  /// can run script, answer dialogs, or see dialog and frame events through browser script.
  func testAnApprovalOfBrowserScriptAtEditionZeroAsksAgain() throws {
    let stored: Set<ControllerPermission> = [
      .paneControl, ControllerPermission(.browserScript, edition: 0),
    ]
    let decoded = try ControllerPolicyFile.decode(
      ControllerPolicyFile.encode([Self.policy(stored)]))

    XCTAssertEqual(
      decoded[0].uncovered([.paneControl, .browserScript]), [.browserScript])
    XCTAssertEqual(decoded[0].uncovered([.paneControl]), [])
  }

  /// Catches a path-reading scope that an older build would read. A build that lacks the kind
  /// keeps the entry unread: it grants nothing, and a save writes the entry back as it was. The
  /// test stands in for that build by naming a kind this one lacks. The current file differs from
  /// an older build's only in that kind.
  func testAnOlderBuildKeepsAPathReadingEntryUnread() throws {
    let current = String(
      decoding: ControllerPolicyFile.encode([Self.policy([try reads("/work")])]), as: UTF8.self)

    XCTAssertTrue(current.contains("\"format\": 3"))

    let older = current.replacingOccurrences(of: "\"path-read\"", with: "\"path-reading\"")
    let store = ControllerTrustStore(directory: folder)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(older.utf8).write(to: store.fileURL)

    let state = store.read()

    XCTAssertEqual(state.policies, [])
    XCTAssertEqual(state.unreadable, 1)
    XCTAssertTrue(state.writable)

    let other = ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.other", version: Self.version),
      name: "Other", scopes: [.paneControl], approved: "2026-11-11T10:00:00Z")

    try store.update { $0 + [other] }

    XCTAssertEqual(store.read().policies, [other])
    XCTAssertEqual(store.read().unreadable, 1)

    let kept = try ControllerPolicyFile.read(Data(contentsOf: store.fileURL)).kept

    XCTAssertEqual(kept.count, 1)
    XCTAssertTrue(String(decoding: kept[0].bytes, as: UTF8.self).contains("path-reading"))

    for broken in [
      current.replacingOccurrences(of: "\"directories\": [", with: "\"directories\": [\"rel\", "),
      current.replacingOccurrences(of: "\"directories\"", with: "\"folders\""),
    ] {
      let document = try ControllerPolicyFile.read(Data(broken.utf8))

      XCTAssertEqual(document.policies, [])
      XCTAssertEqual(document.kept.count, 1)
    }
  }

  /// Catches a review that shows a path-reading power without its directories.
  func testPathReadingNamesItsDirectories() throws {
    let text = try reads("/work/b", "/work/a").displayText

    XCTAssertTrue(text.contains("/work/a, /work/b"), text)
  }
}

/// The state a read on another thread returned.
private final class LockedState: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: ControllerTrustState?

  func set(_ state: ControllerTrustState) {
    lock.lock()
    stored = state
    lock.unlock()
  }

  var state: ControllerTrustState? {
    lock.lock()
    defer { lock.unlock() }

    return stored
  }
}
