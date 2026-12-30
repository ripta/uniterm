import ControllerPackage
import Foundation
import SourceAccess
import XCTest

@testable import ControllerTrust

/// What the policy file records of how a folder was reached, how two records add up, and which
/// folders an approval still reaches.
final class LinkedFoldersTests: XCTestCase {
  private static let digest = String(repeating: "cd", count: 32)
  private let places = ProtectedLocations(home: "/Users/pat")

  private func read(
    _ links: [String: Set<String>], unrecorded: [String] = []
  ) -> ControllerPermission {
    let scope = try! ReadScope(approved: Array(links.keys) + unrecorded)

    return .pathRead(scope.approved(links: links))
  }

  private func launch(_ directory: String, _ links: Set<String>?) -> ControllerPermission {
    var scope = try! HostLaunchScope(
      executable: "/usr/bin/true", directory: directory, environmentKeys: [])

    scope.approvedLinks = links

    return .hostLaunch(scope)
  }

  private func policy(
    _ scopes: Set<ControllerPermission>, external: Set<ControllerPermission> = []
  ) -> ControllerPolicy {
    ControllerPolicy(
      selector: .version(controllerID: "dev.uniterm.fixture.linked", version: Self.digest),
      name: "Fixture", scopes: scopes, approved: "2026-12-27T10:00:00Z",
      externalScopes: external)
  }

  private func real(_ path: String, links: [String: String] = [:]) -> FolderResolution {
    .real(
      path: path, comparison: .exact, isFolder: true,
      links: links.map { LinkPart(path: $0.key, target: $0.value) }.sorted())
  }

  // MARK: The file

  /// Catches a record that is lost or changed in a save, for a tab's scopes and for the ones that
  /// cover runs outside a tab, each of which keeps its own.
  func testWhatWasRecordedReadsBack() throws {
    let saved = policy(
      [
        read(["/a": [], "/b/c/d": ["/b", "/b/c/d"]], unrecorded: ["/e"]),
        launch("/f/g", ["/f"]),
      ],
      external: [read(["/b": ["/b"]])])
    let back = try ControllerPolicyFile.decode(ControllerPolicyFile.encode([saved]))

    XCTAssertEqual(back, [saved])
  }

  /// Catches a scope that records nothing being written with the member, which would make an older
  /// build lose the use of an approval it could read before. Its bytes are the ones it was written
  /// with before.
  func testAScopeWithNoRecordIsWrittenWithoutTheMember() throws {
    let old = policy([read([:], unrecorded: ["/a"]), launch("/d", nil)])
    let text = String(decoding: ControllerPolicyFile.encode([old]), as: UTF8.self)

    XCTAssertFalse(text.contains("links"), text)
    XCTAssertEqual(try ControllerPolicyFile.decode(Data(text.utf8)), [old])
  }

  /// Catches a record that a build cannot understand being read in part. The entry is kept byte
  /// for byte and grants nothing, which is also what a build that does not know the member does.
  func testARecordThatCannotBeReadKeepsTheWholeEntry() throws {
    for links in [
      #"{"/a/b": "/a"}"#, #"{"/other": []}"#, #"[]"#, #"{"/a/b": [1]}"#, #"{"/a/b": ["/c"]}"#,
      #"{"/a/b": ["a"]}"#, #"{"/a/b": ["/a/b/c"]}"#, #"{"/a/b": ["/"]}"#,
    ] {
      let entry = """
        {"approved": "2026-12-27T10:00:00Z", "artifact": "package", "name": "Fixture", \
        "scopes": [{"directories": ["/a/b"], "edition": 0, "kind": "path-read", "links": \(links)}], \
        "selector": {"controller": "dev.uniterm.fixture.linked", "kind": "version", \
        "version": "\(Self.digest)"}}
        """
      let document = try ControllerPolicyFile.read(
        Data("{\"format\": 3, \"policies\": [\(entry)]}\n".utf8))

      XCTAssertEqual(document.policies, [], links)
      XCTAssertEqual(
        document.kept.map { String(decoding: $0.bytes, as: UTF8.self) }, [entry], links)
    }
  }

  private func input(
    _ folder: String, _ links: Set<String>?, canonical: String? = nil
  ) -> ControllerPermission {
    var scope = InputFolderScope(folder: folder, recorded: [])

    if let canonical {
      scope = InputFolderScope(folder: folder, protected: places, canonical: canonical)
    }

    scope.approvedLinks = links

    return ControllerPermission(.inputFolder(scope))
  }

  /// Catches an input folder's record that is lost in a save.
  func testWhatWasRecordedOfAnInputFolderReadsBack() throws {
    let saved = ControllerPolicy(
      selector: .fileVersion(version: Self.digest), name: "Fixture",
      scopes: [input("/a/b", ["/a"]), input("/c", [])], approved: "2026-12-27T10:00:00Z")

    XCTAssertEqual(
      try ControllerPolicyFile.decode(ControllerPolicyFile.encode([saved])), [saved])
  }

  /// Catches the walk, the policy file's reader, and coverage disagreeing on a marked folder behind
  /// a link, so that its approval is recorded without the link, or is never read back.
  func testAnApprovalOfAMarkedFolderBehindALinkIsWrittenReadBackAndStillCoversIt() throws {
    let folder = "/a/link/\u{301}b"
    let identity = FileIdentity(device: 1, inode: 2)
    var walk = try XCTUnwrap(LinkWalk(folder))

    while let next = walk.next {
      if next == "/a/link" {
        walk.linked(to: ("/elsewhere", identity))
      } else {
        walk.passed(identity)
      }
    }

    let found = [
      folder: walk.conclude(
        .real(path: "/elsewhere/\u{301}b", comparison: .exact, isFolder: true), identity: identity)
    ]
    let approved = wanted(folder).recordingFolders(found)

    XCTAssertEqual(approved, read([folder: ["/a/link"]]))

    for permission in [approved, launch(folder, ["/a/link"])] {
      let saved = policy([permission])

      XCTAssertEqual(
        try ControllerPolicyFile.decode(ControllerPolicyFile.encode([saved])), [saved])
    }

    let coverage = coverage(wanted(folder), by: approved, found: found, home: places)

    XCTAssertEqual(coverage.uncovered, [])
    XCTAssertEqual(coverage.grant.count, 1)
  }

  /// Catches a link below an approved folder, at a marked name, taken for a part the approval saw
  /// as real, or the folder not being found inside the approved one at all.
  func testALinkAtAMarkedNameBelowTheApprovedFolderWasNotRecorded() {
    let folder = "/a/\u{301}b"
    let link = LinkPart(path: folder, target: "/elsewhere")
    let coverage = coverage(
      wanted(folder), by: read(["/a": []]),
      found: [folder: real("/elsewhere", links: [folder: "/elsewhere"])], home: places)

    XCTAssertEqual(
      coverage.reasons, [.linked(folder: folder, link: link, before: .unrecorded)])
  }

  /// Catches a record of a link at or below a part that was not reached being dropped, when the
  /// name there starts with a mark or is spelled the other way.
  func testALinkRecordedBelowAPartThatWasNotReachedIsKept() throws {
    for (folder, unreached) in [
      ("/r/x/\u{301}y", "/r/x"), ("/r/cafe\u{301}/y", "/r/caf\u{E9}"),
    ] {
      let held = launch(folder, []).followingAsShown(
        [folder: .missing(links: [], unreached: unreached)],
        recorded: [launch(folder, [folder])])

      guard case .hostLaunch(let scope) = held.kind else { return XCTFail("\(held)") }

      XCTAssertEqual(scope.followed?.links, [folder], folder)
    }
  }

  /// Catches names of a link and its folder coming to be compared as bytes, which would make an
  /// approval that reads today unreadable.
  func testALinkSpelledTheOtherWayIsStillOnItsDirectorysPath() throws {
    let saved = policy([read(["/a/caf\u{E9}/b": ["/a/cafe\u{301}"]])])

    XCTAssertEqual(
      try ControllerPolicyFile.decode(ControllerPolicyFile.encode([saved])), [saved])
  }

  /// Catches a saved entry whose path hides a `..` before a marked name being read. It is kept byte
  /// for byte, grants nothing, and is written back unchanged.
  func testAnEntryWhosePathHidesADotDotIsKeptAndGrantsNothing() throws {
    let hidden = "/a/../\u{301}x"

    for scope in [
      #"{"directories": ["\#(hidden)"], "edition": 0, "kind": "path-read"}"#,
      #"{"directories": ["/a/b"], "edition": 0, "kind": "path-read", "links": {"/a/b": ["\#(hidden)"]}}"#,
      #"{"directory": "\#(hidden)", "edition": 0, "environment": [], "executable": "/usr/bin/true", "kind": "host-launch"}"#,
      #"{"edition": 0, "folder": "\#(hidden)", "kind": "input-folder", "recorded": []}"#,
    ] {
      let entry = """
        {"approved": "2026-12-27T10:00:00Z", "artifact": "package", "name": "Fixture", \
        "scopes": [\(scope)], \
        "selector": {"controller": "dev.uniterm.fixture.linked", "kind": "version", \
        "version": "\(Self.digest)"}}
        """
      let document = try ControllerPolicyFile.read(
        Data("{\"format\": 3, \"policies\": [\(entry)]}\n".utf8))

      XCTAssertEqual(document.policies, [], scope)
      XCTAssertEqual(document.kept.map(\.bytes), [[UInt8](entry.utf8)], scope)

      let written = ControllerPolicyFile.encode(document.policies, kept: document.kept)

      XCTAssertNotNil(written.range(of: Data(entry.utf8)), scope)
    }
  }

  // MARK: Merging

  private func merged(
    _ existing: Set<ControllerPermission>, with added: Set<ControllerPermission>
  ) -> Set<ControllerPermission> {
    PermissionContainment.merged(existing, with: added, protected: places)
  }

  /// Catches a merge that drops a record, keeps the older of two answers, or skips the record of a
  /// folder that another one holds as written.
  func testAMergeKeepsEveryRecordAndTheNewerAnswerWins() {
    XCTAssertEqual(
      merged([read(["/a": ["/a"]])], with: [read(["/b": []])]),
      [read(["/a": ["/a"], "/b": []])])
    XCTAssertEqual(merged([read(["/a": []])], with: [read(["/a": ["/a"]])]), [read(["/a": ["/a"]])])
    XCTAssertEqual(
      merged([read([:], unrecorded: ["/a"])], with: [read(["/a": []])]), [read(["/a": []])])
    XCTAssertEqual(
      merged([read(["/a": ["/a"]])], with: [read([:], unrecorded: ["/a"])]), [read(["/a": ["/a"]])])

    // A folder below a held one needs its own record when it has a link, or when the one above
    // records nothing.
    XCTAssertEqual(
      merged([read(["/a": []])], with: [read(["/a/b": ["/a/b"]])]),
      [read(["/a": [], "/a/b": ["/a/b"]])])
    XCTAssertEqual(
      merged([read(["/a/x": ["/a"]])], with: [read(["/a/x/b": ["/a"]])]),
      [read(["/a/x": ["/a"], "/a/x/b": ["/a"]])])
    XCTAssertEqual(
      merged([read([:], unrecorded: ["/a"])], with: [read(["/a/b": []])]),
      [read(["/a/b": []], unrecorded: ["/a"])])
    XCTAssertEqual(merged([read(["/a": []])], with: [read(["/a/b": []])]), [read(["/a": []])])

    XCTAssertEqual(
      merged([launch("/a", nil)], with: [launch("/a", ["/a"])]), [launch("/a", ["/a"])])
    XCTAssertEqual(merged([launch("/a", ["/a"])], with: [launch("/a", [])]), [launch("/a", [])])
    XCTAssertEqual(
      merged([launch("/a", [])], with: [launch("/a/b", ["/a/b"])]),
      [launch("/a", []), launch("/a/b", ["/a/b"])])
    XCTAssertEqual(merged([launch("/a", [])], with: [launch("/a/b", [])]), [launch("/a", [])])
  }

  /// Catches a new answer that records no links of an input folder, because an older entry
  /// already covered it, and an approved link dropped for a folder above it.
  func testAnInputFolderKeepsItsRecordThroughAMerge() {
    XCTAssertEqual(merged([input("/a", nil)], with: [input("/a", [])]), [input("/a", [])])
    XCTAssertEqual(
      merged([input("/a/b", ["/a/b"])], with: [input("/a", [])]),
      [input("/a", []), input("/a/b", ["/a/b"])])
  }

  // MARK: Coverage

  private func coverage(
    _ wanted: ControllerPermission, by approved: ControllerPermission,
    found: [String: FolderResolution], home: ProtectedLocations?
  ) -> FolderCoverage {
    FolderCoverage.of(
      [wanted], approvedBy: [approved], found: found, places: home, protected: places)
  }

  private func wanted(_ directory: String) -> ControllerPermission {
    .pathRead(try! ReadScope(approved: [directory]))
  }

  /// Catches a part that was not reached taking "link" from the record of a folder that does not
  /// cover this one, so that a part approved as real follows a link with no question.
  func testAPartThatWasNotReachedIsKeptOnlyFromARecordThatCoversTheFolder() throws {
    let folder = "/r/x/z"
    let away = [folder: FolderResolution.missing(links: [], unreached: "/r/x")]

    // A merge holds one read scope, so both folders' records are in it.
    let cases: [(held: Set<ControllerPermission>, this: ControllerPermission)] = [
      (held: [read(["/r/x/y": ["/r/x"], folder: []])], this: read([folder: []])),
      (held: [launch("/r/x/y", ["/r/x"]), launch(folder, [])], this: launch(folder, [])),
    ]

    for (held, this) in cases {
      XCTAssertEqual(
        PermissionContainment.merged(
          held, with: [this], protected: places, unreached: [folder: "/r/x"]), held)

      XCTAssertEqual(
        this.followingAsShown(away, recorded: held),
        this.following([folder: FolderHold(links: [])]))
    }

    // A folder that lies in an approved one takes what that approval recorded of its parts.
    for (above, this) in [
      (read(["/r/x": ["/r/x"]]), read([folder: []])),
      (launch("/r/x", ["/r/x"]), launch(folder, [])),
    ] {
      XCTAssertEqual(
        this.followingAsShown(away, recorded: [above]),
        this.following([folder: FolderHold(links: ["/r/x"])]))
    }
  }

  /// Catches a run that reaches an approved folder under its real name asking again, one that
  /// follows a link nobody approved, and one in a protected place covered that way.
  func testAnInputFolderInsideWhereAnApprovedLinkLeadsIsCovered() {
    let approved = input("/w/shown", ["/w/shown"])
    let found = [
      "/w/shown": real("/Users/pat", links: ["/w/shown": "/Users/pat"]),
      "/Users/pat/talks": real("/Users/pat/talks"),
      "/Users/pat/Documents": real("/Users/pat/Documents"),
    ]

    let inside = input("/Users/pat/talks", nil)
    let covered = coverage(inside, by: approved, found: found, home: places)

    XCTAssertEqual(covered.reachedByRealPath, [inside])
    XCTAssertEqual(covered.uncovered, [])

    let documents = input("/Users/pat/Documents", nil)
    let held = coverage(documents, by: approved, found: found, home: places)

    XCTAssertEqual(held.reachedByRealPath, [])

    let unrecorded = coverage(inside, by: input("/w/shown", nil), found: found, home: places)

    XCTAssertEqual(unrecorded.reachedByRealPath, [])
  }

  /// Catches a link that was not there when the folder was approved covering the run, at any part
  /// of the path, and a part that was a link not being followed.
  func testEachPartOfThePathIsHeldByWhatWasRecordedOfIt() {
    let parts = ["/w", "/w/one", "/w/one/two"]
    let folder = "/w/one/two"

    for linked in parts {
      let approved = read([folder: [linked]])
      let followed = coverage(
        wanted(folder), by: approved, found: [folder: real("/x", links: [linked: "/y"])],
        home: places)

      XCTAssertEqual(followed.uncovered, [], linked)
      XCTAssertEqual(
        followed.grant,
        [wanted(folder).following([folder: FolderHold(links: [linked])])], linked)

      for other in parts where other != linked {
        let became = coverage(
          wanted(folder), by: approved,
          found: [folder: real("/x", links: [linked: "/y", other: "/z"])], home: places)

        XCTAssertEqual(became.uncovered, [wanted(folder)], other)
        XCTAssertEqual(
          became.reasons,
          [.linked(folder: folder, link: LinkPart(path: other, target: "/z"), before: .real)], other
        )
      }
    }
  }

  /// Catches a drive that stops answering behind an approved link asking the user again, and one
  /// behind a link that nothing approved being admitted.
  func testALinkThatCannotBeFollowedIsAdmittedOnlyWhenItWasApproved() {
    let folder = "/w/shown/notes"
    let silent = FolderResolution.unfollowed(
      "no answer", links: [LinkPart(path: "/w/shown", target: nil)])

    for approvedFolder in [folder, "/w/shown"] {
      let found = Dictionary([(folder, silent), (approvedFolder, silent)]) { first, _ in first }
      let admitted = coverage(
        wanted(folder), by: read([approvedFolder: ["/w/shown"]]), found: found, home: places)

      XCTAssertEqual(admitted.uncovered, [], approvedFolder)

      let real = coverage(
        wanted(folder), by: read([approvedFolder: []]), found: found, home: places)

      XCTAssertEqual(real.uncovered, [wanted(folder)], approvedFolder)
    }

    // The link that cannot be followed is one more than the approval recorded.
    let further = FolderResolution.unfollowed(
      "no answer",
      links: [
        LinkPart(path: "/w", target: "/y"), LinkPart(path: "/w/shown", target: nil),
      ])
    let refused = coverage(
      wanted(folder), by: read([folder: ["/w"]]), found: [folder: further], home: places)

    XCTAssertEqual(refused.uncovered, [wanted(folder)])
  }

  /// Catches a link below the approved folder being called new, though nothing recorded it.
  func testALinkBelowTheApprovedFolderIsNotCalledNew() {
    let link = LinkPart(path: "/w/shown/notes", target: "/z")
    let found = [
      "/w/shown": real("/w/shown"),
      "/w/shown/notes": real("/z", links: ["/w/shown/notes": "/z"]),
    ]
    let asked = coverage(
      wanted("/w/shown/notes"), by: read(["/w/shown": []]), found: found, home: places)

    XCTAssertEqual(
      asked.reasons, [.linked(folder: "/w/shown/notes", link: link, before: .unrecorded)])
  }

  /// Catches a folder below a link that leads into a place the approval of the link left out. The
  /// written path names no protected place, so only the real one shows it.
  func testAFolderBelowALinkStaysOutOfThePlacesBelowItsTarget() {
    let approved = read(["/w/shown": ["/w/shown"]])
    let links = ["/w/shown": "/Users/pat"]
    let found = [
      "/w/shown": real("/Users/pat", links: links),
      "/w/shown/Documents": real("/Users/pat/Documents", links: links),
      "/w/shown/notes": real("/Users/pat/notes", links: links),
    ]

    XCTAssertEqual(
      coverage(wanted("/w/shown/notes"), by: approved, found: found, home: places).uncovered, [])

    let into = coverage(wanted("/w/shown/Documents"), by: approved, found: found, home: places)

    XCTAssertEqual(into.uncovered, [wanted("/w/shown/Documents")])
    XCTAssertEqual(
      into.reasons,
      [
        .protectedBelow(
          folder: "/w/shown/Documents", approved: "/w/shown", to: "/Users/pat/Documents")
      ])

    let unknown = coverage(wanted("/w/shown/notes"), by: approved, found: found, home: nil)

    XCTAssertEqual(unknown.uncovered, [wanted("/w/shown/notes")])
    XCTAssertEqual(
      unknown.reasons, [.homeUnchecked(folder: "/w/shown/notes", approved: "/w/shown")])

    // The folder above has to be seen to say what lies below it.
    var unseen = found

    unseen["/w/shown"] = .unchecked("no")

    XCTAssertEqual(
      coverage(wanted("/w/shown/notes"), by: approved, found: unseen, home: places).reasons,
      [.unseen(path: "/w/shown", folder: "/w/shown/notes")])
  }

  /// Catches a link approval that stops following when its link leads into a protected place, and
  /// a folder that is not there below an approved link being asked about.
  func testAFolderApprovedThroughALinkIsFollowedWhereverItLeads() {
    let approved = read(["/w/shown": ["/w/shown"]])
    let links = ["/w/shown": "/Users/pat/Documents"]

    XCTAssertEqual(
      coverage(
        wanted("/w/shown"), by: approved,
        found: ["/w/shown": real("/Users/pat/Documents", links: links)], home: nil
      ).uncovered, [])

    let below = "/w/shown/gone"
    let missing = FolderResolution.missing(
      links: [LinkPart(path: "/w/shown", target: "/elsewhere")])

    XCTAssertEqual(
      coverage(
        wanted(below), by: approved,
        found: ["/w/shown": real("/elsewhere", links: links), below: missing], home: places
      ).uncovered, [])
  }

  /// Catches a real folder judged by its spelling, and a folder that is not there or was not
  /// checked.
  func testARealFolderHoldsByWhatTheSystemSays() {
    let approved = read(["/w/Pics": []])

    for (answer, reached) in [
      (real("/w/pics"), true), (.gone, true), (.unchecked("no"), false), (.notUTF8, false),
    ] {
      let found = coverage(
        wanted("/w/Pics"), by: approved, found: ["/w/Pics": answer], home: places)

      XCTAssertEqual(found.uncovered.isEmpty, reached, "\(answer)")
    }

    let unchecked = coverage(
      wanted("/w/Pics"), by: approved, found: ["/w/Pics": .unchecked("no")], home: places)

    XCTAssertEqual(
      unchecked.reasons, [.unseen(path: "/w/Pics", folder: "/w/Pics")],
      "an unchecked folder was called a link or unrecorded")
  }

  /// Catches an approval that recorded nothing being said to know which link is new.
  func testAnApprovalThatRecordedNothingSaysOnlyThat() {
    let found = ["/w/pics": real("/elsewhere", links: ["/w/pics": "/elsewhere"])]

    XCTAssertEqual(
      coverage(
        wanted("/w/pics"), by: read([:], unrecorded: ["/w/pics"]), found: found, home: places
      )
      .reasons, [.unrecorded])
  }
}
