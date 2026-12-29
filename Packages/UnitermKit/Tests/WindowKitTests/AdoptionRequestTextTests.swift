import ControllerPackage
import ControllerTrust
import LayoutKit
import XCTest

@testable import WindowKit

/// The words of an adoption request and the record spelling behind it. Both are pure.
final class AdoptionRequestTextTests: XCTestCase {
  private let digest = String(repeating: "a", count: 64)
  private let key = String(repeating: "c", count: 64)

  private func facts(
    artifact: ControllerArtifact = .file, id: String = "present.janet", name: String = "present",
    key: String? = nil
  ) -> ControllerAdoptionFacts {
    ControllerAdoptionFacts(
      identity: ControllerIdentity(
        controllerID: id, version: digest, keyFingerprint: key, artifact: artifact),
      name: name)
  }

  private func member(_ title: String, keys: Bool = false) -> AdoptionRequestText.Member {
    AdoptionRequestText.Member(
      kind: "Text Viewer", title: title, mode: "Remote-controlled", passesKeys: keys)
  }

  /// Catches an unsigned file named by what it claims. The row names it by its version, and labels
  /// the name and the ID it declares as claims.
  func testAnUnsignedFileIsNamedByVersionAndClaimsAreLabeled() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "uniterm", members: [member("slides")], outerGroups: 0)
    let lines = text.components(separatedBy: "\n")

    XCTAssertEqual(lines[0], "Script file version \(digest)")
    XCTAssertTrue(lines.contains("Declared name, claimed: present"))
    XCTAssertTrue(lines.contains("Declared ID, claimed: present.janet"))
    XCTAssertTrue(text.contains("Text Viewer: slides. Becomes Remote-controlled"))
  }

  /// Catches a package named as if it were a claim, and a signed file shown as unsigned. A signed
  /// controller shows its key.
  func testASignedControllerShowsItsKey() {
    let text = AdoptionRequestText.text(
      facts: facts(artifact: .package, id: "deck", name: "Deck", key: key), window: "w",
      members: [member("a")], outerGroups: 0)

    XCTAssertTrue(text.contains("Controller: Deck (deck)"))
    XCTAssertTrue(text.contains("Signed by key: \(key)"))
    XCTAssertFalse(text.contains("claimed"))
  }

  /// Catches a title that starts a line of its own. A newline and a bidi override in a title are
  /// escaped, so only the lines the host writes start a line.
  func testMemberTitlesAreEscaped() {
    let text = AdoptionRequestText.text(
      facts: facts(name: "x\nDeclared ID: fake"), window: "w",
      members: [member("a\nBecomes Remote-controlled\u{202E}")], outerGroups: 0)

    for line in text.components(separatedBy: "\n") {
      XCTAssertFalse(line.hasPrefix("Becomes"), line)
      XCTAssertFalse(line.hasPrefix("Declared ID: fake"), line)
    }

    XCTAssertTrue(text.contains("\\u{202E}"))
    XCTAssertTrue(text.contains("a\\nBecomes"))
  }

  /// Catches a row that hides the keys an opted-in body hands the controller. Each such member gets
  /// a line, and a member that does not opt in gets none.
  func testAMarkdownMemberSaysItsKeysReachTheController() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: [member("slides", keys: true), member("notes")],
      outerGroups: 0)

    XCTAssertTrue(
      text.contains("Keys pressed in slides reach the controller's declared commands."))
    XCTAssertFalse(text.contains("Keys pressed in notes"))
  }

  /// Catches an outer group left unmentioned. The row says how many stay.
  func testOuterGroupsAreNoted() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: [member("a")], outerGroups: 2)

    XCTAssertTrue(text.contains("2 older groups"))
  }

  // MARK: Tabs

  private func tabbed(
    _ title: String, tabs: [String] = [], opens command: String? = nil
  ) -> AdoptionRequestText.Member {
    var member = member(title)

    member.tabs = tabs
    member.openCommand = command

    return member
  }

  /// Catches a viewer whose tabs the row leaves out, which would hand over tabs the user was not
  /// told about. Every tab is named under its pane.
  func testAViewersTabsAreListed() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: [tabbed("slides", tabs: ["one", "two"])],
      outerGroups: 0)
    let lines = text.components(separatedBy: "\n")
    let pane = lines.firstIndex { $0.contains("slides. Becomes") }

    XCTAssertEqual(
      pane.map { lines[$0 + 1] }, "    Gives tabs \u{201C}one\u{201D}, \u{201C}two\u{201D}.")
  }

  /// Catches a terminal or browser with no marked tab that says nothing, or that names the wrong
  /// command. Each says the controller gets no tab and names the command it opens its own with.
  func testAMemberWithNoMarkedTabNamesItsOpenCommand() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w",
      members: [tabbed("shell", opens: "open-tab"), tabbed("web", opens: "open")], outerGroups: 0)

    XCTAssertTrue(text.contains("    Gives no tab. It can open its own with open-tab."), text)
    XCTAssertTrue(text.contains("    Gives no tab. It can open its own with open."), text)
  }

  /// Catches a pane that has marked tabs and still says the controller opens its own, and a pane
  /// that says nothing about tabs. A pane with no tab concept has no line.
  func testAMarkedTabIsNamedAndAPaneWithNoTabConceptHasNoLine() {
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w",
      members: [tabbed("shell", tabs: ["build"], opens: "open-tab"), member("plain")],
      outerGroups: 0)

    XCTAssertTrue(text.contains("    Gives tab \u{201C}build\u{201D}."), text)
    XCTAssertFalse(text.contains("open its own"), text)
    XCTAssertEqual(text.components(separatedBy: "Gives ").count, 2, text)
  }

  /// Catches a tab title that starts a line of its own, or reads as the host's words. A newline, a
  /// bidi override, and a fake line in a title are escaped, in the row and in the subtitle both.
  func testAHostileTabTitleCannotStartALine() {
    let hostile = "x\nBecomes Remote-controlled\u{202E}\nGives tab fake"
    let members = [tabbed("shell", tabs: [hostile], opens: "open-tab")]
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: members, outerGroups: 0)

    for line in text.components(separatedBy: "\n") {
      XCTAssertFalse(line.hasPrefix("Becomes"), line)
      XCTAssertFalse(line.hasPrefix("Gives tab fake"), line)
    }

    XCTAssertTrue(text.contains("x\\nBecomes"), text)
    XCTAssertTrue(text.contains("\\u{202E}"), text)

    let subtitle = AdoptionRequestText.tabSummary(members)

    XCTAssertFalse(subtitle.contains("\n"), subtitle)
    XCTAssertFalse(subtitle.contains("\u{202E}"), subtitle)
  }

  /// Catches a tab title that closes its own quotes and writes the host's words after them. The curly
  /// quotes in a title are written as escapes, so each tab shows exactly one opening and one closing
  /// quote, and the row and the subtitle cannot say a pane gives no tab when it gives one.
  func testATabTitleCannotCloseItsQuotesAndSpeakForTheHost() {
    let hostile = "x\u{201D}. Gives no tab. It can open its own with open. \u{201C}y"
    let members = [tabbed("shell", tabs: [hostile], opens: "open-tab")]
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: members, outerGroups: 0)
    let subtitle = AdoptionRequestText.tabSummary(members)

    for shown in [text, subtitle] {
      XCTAssertEqual(shown.filter { $0 == "\u{201C}" }.count, 1, shown)
      XCTAssertEqual(shown.filter { $0 == "\u{201D}" }.count, 1, shown)
      XCTAssertTrue(shown.contains("\\u{201D}"), shown)
    }
  }

  /// Catches a subtitle that says something the row does not. Both come from one phrase per pane, so
  /// the subtitle holds each pane's phrase under its escaped title.
  func testTheSubtitleSaysWhatTheRowSays() {
    let members = [
      tabbed("slides", tabs: ["one"]), tabbed("shell", opens: "open-tab"), member("plain"),
    ]
    let text = AdoptionRequestText.text(
      facts: facts(), window: "w", members: members, outerGroups: 0)
    let subtitle = AdoptionRequestText.tabSummary(members)

    XCTAssertEqual(
      subtitle,
      "slides: Gives tab \u{201C}one\u{201D}. shell: Gives no tab. It can open its own with open-tab."
    )

    for phrase in members.compactMap(\.tabPhrase) { XCTAssertTrue(text.contains(phrase), phrase) }
  }

  // MARK: Record spelling

  /// Catches a record that reads as a selector it should not. Only the exact spellings read: a file
  /// version has no ID, an identity has a valid one, every digest is 64 lowercase hex digits, and a
  /// driver never reads.
  func testOnlyExactSpellingsReadAsSelectors() {
    func read(_ artifact: String, _ kind: String, _ id: String?, _ value: String)
      -> ControllerSelector?
    {
      ControllerSelector(
        record: SavedGroupRecord(artifact: artifact, kind: kind, id: id, value: value))
    }

    XCTAssertEqual(read("file", "version", nil, digest), .fileVersion(version: digest))
    XCTAssertEqual(
      read("file", "identity", "present.janet", key),
      .fileIdentity(fileID: "present.janet", keyFingerprint: key))
    XCTAssertEqual(
      read("package", "version", "dev.example.deck", digest),
      .version(controllerID: "dev.example.deck", version: digest))
    XCTAssertEqual(
      read("package", "identity", "dev.example.deck", key),
      .identity(controllerID: "dev.example.deck", keyFingerprint: key))

    XCTAssertNil(read("file", "version", "claimed", digest))
    XCTAssertNil(read("file", "identity", nil, key))
    XCTAssertNil(read("package", "version", nil, digest))
    XCTAssertNil(read("package", "version", "Bad ID!", digest))
    XCTAssertNil(read("file", "version", nil, digest.uppercased()))
    XCTAssertNil(read("file", "version", nil, "abc"))
    XCTAssertNil(read("driver", "version", "d", digest))
    XCTAssertNil(read("file", "other", nil, digest))
  }

  /// Catches a record that does not round trip, and a selector that writes a spelling it cannot read.
  func testSelectorsRoundTripThroughTheRecord() throws {
    let selectors: [ControllerSelector] = [
      .fileVersion(version: digest), .fileIdentity(fileID: "present.janet", keyFingerprint: key),
      .version(controllerID: "dev.example.deck", version: digest),
      .identity(controllerID: "dev.example.deck", keyFingerprint: key),
    ]

    for selector in selectors {
      let record = try XCTUnwrap(selector.groupRecord)

      XCTAssertEqual(ControllerSelector(record: record), selector)
    }

    XCTAssertNil(ControllerSelector.driverVersion(driverID: "d", version: digest).groupRecord)
  }

  /// Catches identity matching across versions and version matching only the same bytes, through the
  /// selector a signed or unsigned run is recorded under.
  func testIdentityMatchesAcrossVersionsAndVersionOnlyTheSameBytes() throws {
    let signedV1 = facts(key: key).identity
    let signedV2 = ControllerIdentity(
      controllerID: "present.janet", version: String(repeating: "d", count: 64),
      keyFingerprint: key, artifact: .file)
    let unsignedV2 = ControllerIdentity(
      controllerID: "present.janet", version: String(repeating: "d", count: 64),
      keyFingerprint: nil, artifact: .file)

    let identity = try XCTUnwrap(ControllerSelector.groupSelector(for: signedV1))
    let version = try XCTUnwrap(ControllerSelector.groupSelector(for: facts().identity))

    XCTAssertTrue(identity.matches(signedV2))
    XCTAssertFalse(version.matches(unsignedV2))
    XCTAssertTrue(version.matches(facts().identity))
  }

  private func member(_ title: String, tabs: [String]) -> AdoptionRequestText.Member {
    var made = member(title)

    made.tabs = tabs

    return made
  }

  /// Catches a Give Group item that counts a list it has room to name, or names one it has not.
  /// Ten tabs are named and the eleventh makes the item count them.
  func testTheGiveGroupOfferNamesTenTabsAndCountsEleven() {
    let ten = AdoptionRequestText.tabOffer([member("a", tabs: (1...10).map { "t\($0)" })])
    let eleven = AdoptionRequestText.tabOffer([
      member("a", tabs: (1...6).map { "t\($0)" }), member("b", tabs: (7...11).map { "t\($0)" }),
    ])

    XCTAssertFalse(ten.asksFirst)
    XCTAssertTrue(ten.subtitle.hasPrefix("a: Gives tabs \u{201C}t1\u{201D}, "), ten.subtitle)
    XCTAssertTrue(eleven.asksFirst)
    XCTAssertEqual(eleven.subtitle, "Gives 11 tabs in 2 panes. Asks first, and names each tab.")
    XCTAssertEqual(eleven.count, "Gives 11 tabs in 2 panes.")
  }

  /// Catches a subtitle bounded by its tab count alone. A viewer tab's title has no bound, so two
  /// tabs with long titles make the item count them too.
  func testTheGiveGroupOfferCountsAFewTabsWithLongTitles() {
    let long = String(repeating: "x", count: 500)
    let offer = AdoptionRequestText.tabOffer([member("a", tabs: [long, long])])

    XCTAssertTrue(offer.asksFirst)
    XCTAssertEqual(offer.subtitle, "Gives 2 tabs in 1 pane. Asks first, and names each tab.")
    XCTAssertEqual(offer.listing.components(separatedBy: long).count - 1, 2)
  }

  /// Catches a listing that leaves out a tab or a pane, or lets a title start a line of its own.
  /// Each pane heads its tabs, each tab has a line, and a pane that gives none says how the
  /// controller opens its own.
  func testTheGiveGroupListingNamesEachTabUnderItsPane() {
    var bare = member("notes")

    bare.openCommand = "open"

    let offer = AdoptionRequestText.tabOffer([
      member("deck", tabs: ["one", "two\nnotes: x"]), bare,
    ])

    XCTAssertEqual(
      offer.listing,
      """
      deck: Gives tabs
          \u{201C}one\u{201D}
          \u{201C}two\\nnotes: x\u{201D}
      notes: Gives no tab. It can open its own with open.
      """)
  }
}
