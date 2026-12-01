import ControllerPackage
import ControllerTestSupport
import Foundation
import XCTest

@testable import ControllerTrust

/// How an approval of the `controller-commands` kind covers a later request. The approval holds
/// keys alone, so the commands and titles of a later version never widen it.
final class ControllerCommandsCoverageTests: XCTestCase {
  private let paneControl = #"{"kind":"pane-control"}"#

  private func commands(_ list: String) -> String {
    #"{"kind":"controller-commands","commands":[\#(list)]}"#
  }

  private func parse(_ permissions: String) throws -> FileDeclaration {
    try FileDeclaration.parse(#"{"permissions":[\#(permissions)]}"#)
  }

  private func request(_ list: String) throws -> ControllerPermission {
    let declaration = try parse(paneControl + "," + commands(list))

    return try XCTUnwrap(declaration.permissions.first { $0.commandSet != nil })
  }

  /// Catches an approval that asks again for the same keys, fewer keys, or the same key spelled
  /// another way, and one that fails to ask for a new key.
  func testAnApprovalCoversTheSameFewerAndReSpelledKeysAndNotANewOne() throws {
    let approved = try request(
      #"{"name":"a","title":"A","keys":["cmd-shift-g","right","left"]}"#
    ).approvedForm

    XCTAssertEqual(approved.commandSet?.commands, [])

    func uncovered(_ list: String) throws -> Int {
      PermissionContainment.uncovered([try request(list)], by: [approved]).count
    }

    XCTAssertEqual(
      try uncovered(#"{"name":"a","title":"A","keys":["left","right","cmd-shift-g"]}"#), 0)
    XCTAssertEqual(try uncovered(#"{"name":"a","title":"A","keys":["right"]}"#), 0)
    XCTAssertEqual(try uncovered(#"{"name":"a","title":"A"}"#), 0)
    XCTAssertEqual(try uncovered(#"{"name":"a","title":"A","keys":["shift-command-g"]}"#), 0)
    XCTAssertEqual(try uncovered(#"{"name":"a","title":"A","keys":["right","up"]}"#), 1)
    XCTAssertEqual(try uncovered(#"{"name":"a","title":"A","keys":["cmd-g"]}"#), 1)
  }

  /// Catches a retitle or a rebind that asks again. A command's title, its name, and which command
  /// a key triggers are data. They never widen the approval.
  func testChangingOnlyTitlesOrWhichCommandAKeyTriggersReusesTheApproval() throws {
    let approved = try request(
      #"{"name":"a","title":"A","keys":["right"]},{"name":"b","title":"B","keys":["left"]}"#
    ).approvedForm
    let later = try request(
      #"{"name":"b","title":"Renamed","keys":["right"]},{"name":"c","title":"New","keys":["left"]}"#
    )

    XCTAssertEqual(PermissionContainment.uncovered([later], by: [approved]), [])
  }

  /// Catches an approval that does not fold into the narrower ones it covers or sits beside, so a
  /// policy would grow with each version, and one that drops a key it was asked for.
  func testApprovingAWiderSetReplacesTheNarrowerOne() throws {
    let narrow = try request(#"{"name":"a","title":"A","keys":["right"]}"#).approvedForm
    let other = try request(#"{"name":"a","title":"A","keys":["up"]}"#).approvedForm
    let wide = try request(#"{"name":"a","title":"A","keys":["right","left","up"]}"#)

    let merged = PermissionContainment.merged([narrow, other, .paneControl], with: [wide])

    XCTAssertEqual(merged.filter { $0.commandSet != nil }.count, 1)
    XCTAssertEqual(
      merged.compactMap(\.commandSet).first?.keys.map(\.spelling).sorted(), ["left", "right", "up"])
    XCTAssertEqual(merged.compactMap(\.commandSet).first?.commands, [])
    XCTAssertTrue(merged.contains(.paneControl))

    for subset in [#"["right"]"#, #"["left","up"]"#, #"[]"#] {
      let again = try request(#"{"name":"z","title":"Z","keys":\#(subset)}"#)

      XCTAssertEqual(PermissionContainment.uncovered([again], by: merged), [], subset)
    }
  }

  /// Catches a new key that lands beside the keys already approved, which would grow the policy
  /// with each version. Keys that overlap without one set holding the other fold into one entry.
  func testApprovingAKeyBesideTheHeldOnesFoldsThemIntoOneEntry() throws {
    let held = try request(#"{"name":"a","title":"A","keys":["left","right","cmd-g"]}"#)
      .approvedForm
    let asked = try request(#"{"name":"a","title":"A","keys":["right","up"]}"#)
    let merged = PermissionContainment.merged([held, .paneControl], with: [asked])

    XCTAssertEqual(merged.compactMap(\.commandSet).count, 1)
    XCTAssertEqual(
      merged.compactMap(\.commandSet).first?.keys.map(\.spelling).sorted(),
      ["cmd-g", "left", "right", "up"])
    XCTAssertEqual(PermissionContainment.uncovered([asked], by: merged), [])
  }

  /// The spellings of `count` distinct keys, from `start`.
  private func distinctKeys(_ start: Int, _ count: Int) -> [String] {
    let prefixes = [
      "", "cmd-", "ctrl-", "opt-", "cmd-ctrl-", "cmd-opt-", "ctrl-opt-", "cmd-ctrl-opt-",
    ]
    let letters = Array("abcdefghijklmnopqrstuvwxyz")

    return (start..<start + count).map { prefixes[$0 / 26] + String(letters[$0 % 26]) }
  }

  /// One declaration of `count` keys in commands of 8 keys each.
  private func wide(_ start: Int, _ count: Int, name: String) throws -> ControllerPermission {
    let spelled = distinctKeys(start, count)
    let groups = stride(from: 0, to: count, by: 8).map { first in
      let keys = spelled[first..<min(first + 8, count)].map { "\"\($0)\"" }.joined(separator: ",")

      return #"{"name":"\#(name)\#(first)","title":"T","keys":[\#(keys)]}"#
    }

    return try request(groups.joined(separator: ","))
  }

  /// Catches a fold that stores more keys than the reader takes. Two versions of 40 different keys
  /// each fold to 80, which the reader would refuse and which would cost the whole store. The fold
  /// stops at the bound and stores the newly approved set alone, so the file stays readable.
  func testAFoldPastTheStoredBoundReplacesInsteadOfOverflowing() throws {
    let first = try wide(0, 40, name: "a")
    let second = try wide(40, 40, name: "b")

    XCTAssertEqual(first.commandSet?.keys.count, 40)
    XCTAssertEqual(second.commandSet?.keys.count, 40)

    var held = PermissionContainment.merged([], with: [first])

    held = PermissionContainment.merged(held, with: [second])

    let stored = try XCTUnwrap(held.compactMap(\.commandSet).first)

    XCTAssertEqual(held.compactMap(\.commandSet).count, 1)
    XCTAssertEqual(stored.keys, second.commandSet?.keys, "the new approval was not stored alone")
    XCTAssertLessThanOrEqual(stored.keys.count, ControllerCommandSet.maxKeys)

    // Overlapping sets that still fit fold, up to the bound exactly.
    let fits = PermissionContainment.merged(
      PermissionContainment.merged([], with: [try wide(0, 40, name: "a")]),
      with: [try wide(24, 40, name: "c")])

    XCTAssertEqual(fits.compactMap(\.commandSet).first?.keys.count, 64)

    try withStore { folder in
      let store = ControllerTrustStore(directory: folder)
      let made = ControllerPolicy(
        selector: .version(
          controllerID: "dev.uniterm.fixture.a", version: String(repeating: "ab", count: 32)),
        name: "Fixture", scopes: held.union([.paneControl]), approved: "2026-12-01T10:00:00Z")
      let other = ControllerPolicy(
        selector: .version(
          controllerID: "dev.uniterm.fixture.b", version: String(repeating: "cd", count: 32)),
        name: "Other", scopes: [.paneControl], approved: "2026-12-01T10:00:00Z")

      try store.update { _ in [made, other] }

      let state = store.read()

      XCTAssertEqual(Set(state.policies), [made, other])
      XCTAssertEqual(state.unreadable, 0)
      XCTAssertEqual(store.keptAsideFiles, [])
    }
  }

  /// Catches one entry that costs the whole store. An approval that holds more keys than the reader
  /// takes is one unreadable entry. It grants nothing, the entry beside it still applies, and no
  /// file is moved aside.
  func testAnOverBoundApprovalCostsOnlyItsOwnEntry() throws {
    try withStore { folder in
      let store = ControllerTrustStore(directory: folder)
      let many = distinctKeys(0, 65).map { "\"\($0)\"" }.joined(separator: ",")
      let digest = String(repeating: "cd", count: 32)
      let good = ControllerPolicy(
        selector: .version(
          controllerID: "dev.uniterm.fixture.good", version: String(repeating: "ab", count: 32)),
        name: "Good", scopes: [.paneControl], approved: "2026-12-01T10:00:00Z")

      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try store.update { _ in [good] }

      let written = try String(contentsOf: store.fileURL, encoding: .utf8)
      let big =
        #"{"approved": "2026-12-01T10:00:00Z", "artifact": "package", "name": "Big", "scopes": [{"edition": 0, "keys": [\#(many)], "kind": "controller-commands"}], "selector": {"controller": "dev.uniterm.fixture.big", "kind": "version", "version": "\#(digest)"}}"#
      let both = written.replacingOccurrences(of: "\"policies\": [", with: "\"policies\": [\(big),")

      XCTAssertNotEqual(both, written)

      try Data(both.utf8).write(to: store.fileURL)

      let state = store.read()

      XCTAssertEqual(state.policies, [good])
      XCTAssertEqual(state.unreadable, 1)
      XCTAssertEqual(store.keptAsideFiles, [])
    }
  }

  /// Catches a narrower approval that replaces a wider one, and a different edition that is
  /// covered.
  func testANarrowerApprovalNeverReplacesAWiderOneAndAnOtherEditionIsNotCovered() throws {
    let wide = try request(#"{"name":"a","title":"A","keys":["right","left"]}"#)
    let narrow = try request(#"{"name":"a","title":"A","keys":["right"]}"#)
    let merged = PermissionContainment.merged([wide.approvedForm], with: [narrow])

    XCTAssertEqual(merged.compactMap(\.commandSet).first?.keys.count, 2)

    let older = ControllerPermission(wide.approvedForm.kind, edition: wide.edition + 1)

    XCTAssertEqual(PermissionContainment.uncovered([narrow], by: [older]).count, 1)
  }

  // MARK: The store

  private func withStore(_ body: (URL) throws -> Void) throws {
    let folder = try ControllerFixtures.temporaryFolder().appendingPathComponent("controllers")

    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    try body(folder)
  }

  private func policy(keys: String) throws -> ControllerPolicy {
    ControllerPolicy(
      selector: .version(
        controllerID: "dev.uniterm.fixture.a", version: String(repeating: "ab", count: 32)),
      name: "Fixture", scopes: [.paneControl, try request(keys)], approved: "2026-12-01T10:00:00Z")
  }

  /// Catches a stored approval that gains a title or a command, or that loses a key. The file
  /// holds the canonical key spellings alone, and reads back as the same approval.
  func testAnApprovalIsStoredAsItsKeysAloneAndReadsBack() throws {
    try withStore { folder in
      let store = ControllerTrustStore(directory: folder)
      let made = try policy(
        keys: #"{"name":"a","title":"Secret Title","keys":["shift-command-g","right"]}"#)

      try store.update { _ in [made] }

      let text = try String(contentsOf: store.fileURL, encoding: .utf8)

      XCTAssertTrue(text.contains("\"controller-commands\""), text)
      XCTAssertTrue(text.contains("\"cmd-shift-g\""), text)
      XCTAssertFalse(text.contains("Secret Title"), text)
      XCTAssertFalse(text.contains("shift-command"), text)

      let state = store.read()

      XCTAssertEqual(state.policies, [made])
      XCTAssertEqual(state.unreadable, 0)
      XCTAssertEqual(
        state.policies.first?.scopes.compactMap(\.commandSet).first?.keys.map(\.spelling).sorted(),
        ["cmd-shift-g", "right"])
    }
  }

  /// Catches a build without the kind that moves the file aside, drops the entry, or grants from
  /// it. The older build reads the store as newer. It keeps the entry unread, counts it, and leaves
  /// the file where it is.
  func testABuildWithoutTheKindReadsAStoreHoldingItAsNewerAndMovesNothingAside() throws {
    try withStore { folder in
      let current = ControllerTrustStore(directory: folder)
      let made = try policy(keys: #"{"name":"a","title":"A","keys":["right"]}"#)

      try current.update { _ in [made] }

      let before = try Data(contentsOf: current.fileURL)
      let older = ControllerTrustStore(
        directory: folder, editions: ControllerPermissionEditions(["pane-control": 0]))
      let state = older.read()

      XCTAssertEqual(state.policies, [])
      XCTAssertEqual(state.unreadable, 1)
      XCTAssertEqual(older.keptAsideFiles, [])
      XCTAssertEqual(try Data(contentsOf: current.fileURL), before)

      try older.update { $0 }

      XCTAssertEqual(current.read().policies, [made], "a save by the older build lost the entry")
      XCTAssertEqual(older.keptAsideFiles, [])
    }
  }

  /// Catches a stored key that the reader takes in a spelling the writer never makes, or twice. A
  /// spelling that is not canonical could mean another key to a later build.
  func testAStoredKeyIsReadOnlyInItsCanonicalSpellingOnce() throws {
    try withStore { folder in
      let store = ControllerTrustStore(directory: folder)

      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

      for keys in [#"["shift-cmd-g"]"#, #"["right","right"]"#, #"["nonsense"]"#, #"[1]"#] {
        let digest = String(repeating: "ab", count: 32)
        let text =
          #"{"format": 3, "policies": [{"approved": "2026-12-01T10:00:00Z", "artifact": "package", "name": "F", "scopes": [{"edition": 0, "keys": \#(keys), "kind": "controller-commands"}], "selector": {"controller": "dev.uniterm.fixture.a", "kind": "version", "version": "\#(digest)"}}]}"#

        try Data(text.utf8).write(to: store.fileURL)

        let state = store.read()

        XCTAssertEqual(state.policies, [], keys)
        XCTAssertEqual(state.unreadable, 1, keys)
        XCTAssertEqual(store.keptAsideFiles, [], keys)
      }
    }
  }
}
