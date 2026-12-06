import XCTest

@testable import WindowKit

/// The palette's matcher, ranking, and dispatch rules, apart from any view.
final class PaletteRankingTests: XCTestCase {
  private func entry(_ title: String, detail: String? = nil, enabled: Bool = true) -> PaletteEntry {
    PaletteEntry(
      id: .command(CommandID(title)), kind: .command, title: title, detail: detail,
      isEnabled: enabled)
  }

  private func candidates(_ titles: [String], recent: [String] = []) -> [PaletteCandidate] {
    titles.enumerated().map { order, title in
      PaletteCandidate(
        entry: entry(title), recencyRank: recent.firstIndex(of: title), order: order)
    }
  }

  private func titles(_ ranked: [PaletteEntry]) -> [String] {
    ranked.map(\.title)
  }

  /// Catches a matcher that requires a contiguous run, or one that ignores order.
  func testAMatchIsAnOrderedSubsequenceIgnoringCase() {
    XCTAssertNotNil(PaletteMatcher.match(query: "sPrt", in: "Split Right"))
    XCTAssertNil(PaletteMatcher.match(query: "trs", in: "Split Right"))
    XCTAssertNil(PaletteMatcher.match(query: "splitrightx", in: "Split Right"))
    XCTAssertEqual(PaletteMatcher.match(query: "", in: "Anything")?.score, 0)
  }

  /// Catches a prefix or contiguous match that a scattered match of the same letters can beat.
  func testAPrefixOutranksAScatteredMatchOfTheSameLetters() throws {
    let prefix = try XCTUnwrap(PaletteMatcher.match(query: "clo", in: "Close Tab or Pane"))
    let scattered = try XCTUnwrap(
      PaletteMatcher.match(query: "clo", in: "Focus Pane Left or Right"))

    XCTAssertGreaterThan(prefix, scattered)
  }

  /// Catches a ranking that lets a detail-only match beat a title match, which is the tab title
  /// versus working directory case.
  func testATitleMatchOutranksAMatchFoundOnlyInTheDetail() {
    let entries = [
      PaletteCandidate(entry: entry("Alpha", detail: "/src/build"), recencyRank: 0, order: 0),
      PaletteCandidate(entry: entry("Zebra build"), recencyRank: nil, order: 1),
    ]

    XCTAssertEqual(titles(PaletteRanking.rank(entries, query: "build")), ["Zebra build", "Alpha"])
  }

  /// Catches a recency boost with no bound. A recent weak match must not beat a strong one.
  func testRecencyCannotLiftAWeakMatchAboveAStrongOne() {
    let ranked = PaletteRanking.rank(
      candidates(["Select Previous Tab", "Split Right"], recent: ["Select Previous Tab"]),
      query: "split")

    XCTAssertEqual(titles(ranked).first, "Split Right")
  }

  /// Catches recency that does not break a tie between equal matches.
  func testRecencyBreaksATieBetweenEqualMatches() {
    let ranked = PaletteRanking.rank(
      candidates(["Split Down", "Split Right"], recent: ["Split Right"]), query: "split")

    XCTAssertEqual(titles(ranked), ["Split Right", "Split Down"])
  }

  /// Catches an empty query that hides what was run last. Recent commands lead, newest first,
  /// then the rest in their natural order.
  func testAnEmptyQueryListsRecentCommandsFirst() {
    let ranked = PaletteRanking.rank(
      candidates(["B", "A", "C", "D"], recent: ["C", "D"]), query: "  ")

    XCTAssertEqual(titles(ranked), ["C", "D", "B", "A"])
  }

  /// A command candidate. The ID is its tag, so two rows with one title stay apart.
  private func command(
    _ tag: String, _ title: String, order: Int, recent: Int? = nil, foreign: Bool = false,
    focused: Bool = false, distance: Int? = nil
  ) -> PaletteCandidate {
    PaletteCandidate(
      entry: PaletteEntry(
        id: .command(CommandID(tag)), kind: .command, title: title, detail: nil, isEnabled: true),
      recencyRank: recent, order: order, isFocusedApplet: focused, isForeign: foreign,
      distance: distance ?? (foreign ? 1 : 0))
  }

  private func tags(_ ranked: [PaletteEntry]) -> [String] {
    ranked.map { entry in
      guard case .command(let id) = entry.id else { return "" }

      return id.rawValue
    }
  }

  /// Catches a focused-type tier in the query's sort. With a viewer focused and neither Open run
  /// recently, its pane-local "Open\u{2026}" ties uniterm's "Open File or Folder" on every match
  /// score, so registration order puts uniterm's row first. The foreign rows come after both.
  func testTypingOpenWithAViewerFocusedStillListsUnitermsOpenFirst() {
    let ranked = PaletteRanking.rank(
      [
        command("uniterm", "Open File or Folder", order: 0),
        command("own", "Open\u{2026}", order: 5, focused: true),
        command("far", "Open\u{2026}", order: 6, foreign: true, distance: 2),
        command("near", "Open\u{2026}", order: 7, foreign: true, distance: 1),
      ], query: "open")

    XCTAssertEqual(tags(ranked), ["uniterm", "own", "near", "far"])
  }

  /// Catches a foreign row that recency lifts above the focused type's own match. With a text viewer
  /// focused, the browser registered first, and "reload" typed, Return reloads the viewer. The
  /// browser's run is the most recent, which is the largest boost, and it still ranks below.
  func testAForeignRowRanksBelowItsMatchByMoreThanRecency() {
    let ranked = PaletteRanking.rank(
      [
        command("browser", "Reload", order: 0, recent: 0, foreign: true),
        command("viewer", "Reload", order: 1, focused: true),
      ], query: "reload")

    XCTAssertEqual(tags(ranked), ["viewer", "browser"])
  }

  /// Catches a ranking that lets Cmd-0 in a terminal win "actual" over the focused image viewer's
  /// own Actual Size. Every run path records recency, so recency alone cannot keep the focused
  /// type ahead.
  func testARecentForeignRunDoesNotWinOverTheFocusedTypesOwnMatch() {
    let ranked = PaletteRanking.rank(
      [
        command("terminal", "Actual Size", order: 0, recent: 0, foreign: true),
        command("image", "Actual Size", order: 3, focused: true),
      ], query: "actual")

    XCTAssertEqual(tags(ranked), ["image", "terminal"])
  }

  /// Catches a "select tab 3" that picks a foreign type's command over the focused pane's own,
  /// once UTERM-062 gives more types a Select Tab command.
  func testSelectTabThreePicksTheFocusedPanesCommandFirst() {
    let ranked = PaletteRanking.rank(
      [
        command("terminal", "Select Tab 3", order: 0, foreign: true),
        command("browser", "Select Tab 3", order: 1, foreign: true),
        command("viewer", "Select Tab 3", order: 2, focused: true),
      ], query: "select tab 3")

    XCTAssertEqual(tags(ranked).first, "viewer")
  }

  /// Catches foreign rows of equal score that fall back to registration order, when the nearer
  /// pane should list first. A recent row still leads its equals, since recency comes before
  /// distance.
  func testAmongForeignRowsWhoseScoresTieTheNearerPaneListsFirst() {
    let candidates = [
      command("far", "Clear Screen", order: 0, foreign: true, distance: 3),
      command("near", "Clear Screen", order: 1, foreign: true, distance: 1),
      command("none", "Clear Screen", order: 2, foreign: true, distance: .max),
    ]

    XCTAssertEqual(tags(PaletteRanking.rank(candidates, query: "clear")), ["near", "far", "none"])
    XCTAssertEqual(tags(PaletteRanking.rank(candidates, query: "")), ["far", "near", "none"])
  }

  /// Catches a foreign row that cannot stay behind an enabled own row when the own row ties it on
  /// everything but the penalty, and the focused type's row is the only other candidate.
  func testAForeignRowStillRanksWhenTheFocusedTypesRowIsAbsent() {
    let ranked = PaletteRanking.rank(
      [command("browser", "Reload", order: 0, foreign: true)], query: "reload")

    XCTAssertEqual(tags(ranked), ["browser"])
  }

  /// Catches a scope tie-break that outranks match quality. A full title still finds its own row.
  func testATypedTitleStillRanksItsOwnRowAboveAForeignOne() {
    let candidates = [
      command("own", "Open Recent", order: 0),
      command("foreign", "Open\u{2026}", order: 1, foreign: true),
    ]

    XCTAssertEqual(tags(PaletteRanking.rank(candidates, query: "Open Recent")).first, "own")
    XCTAssertEqual(tags(PaletteRanking.rank(candidates, query: "open\u{2026}")).first, "foreign")
  }

  /// Catches the empty query listing the focused pane's commands below the window's, among the
  /// commands never run.
  func testAnEmptyQueryListsFocusedAppletCommandsFirstAmongTheRest() {
    let ranked = PaletteRanking.rank(
      [
        command("recent", "Open\u{2026}", order: 0, recent: 0),
        command("recentOpen", "Open Recent", order: 1),
        command("foreign", "Open\u{2026}", order: 2, foreign: true),
        command("focused", "Open in This Pane\u{2026}", order: 9, focused: true),
      ], query: "")

    XCTAssertEqual(tags(ranked), ["recent", "focused", "recentOpen", "foreign"])
  }

  /// Catches a ranking that keeps entries the query does not match.
  func testNonMatchingEntriesAreDropped() {
    XCTAssertTrue(PaletteRanking.rank(candidates(["Split Right"]), query: "zzz").isEmpty)
  }

  /// Catches a toggle that does more than hide, and a Cmd-W that closes while the palette shows.
  func testDispatchRulesWhileThePaletteShows() {
    XCTAssertEqual(PaletteDispatch.rule(for: .splitRight, paletteShown: false), .run)
    XCTAssertEqual(PaletteDispatch.rule(for: .close, paletteShown: false), .run)
    XCTAssertEqual(PaletteDispatch.rule(for: .showCommandPalette, paletteShown: true), .dismissOnly)
    XCTAssertEqual(PaletteDispatch.rule(for: .close, paletteShown: true), .dismissOnly)
    XCTAssertEqual(PaletteDispatch.rule(for: .splitRight, paletteShown: true), .dismissThenRun)
    XCTAssertEqual(PaletteDispatch.rule(for: .quit, paletteShown: true), .dismissThenRun)
  }
}

/// The text rules for what a palette row shows.
final class PaletteTextTests: XCTestCase {
  /// Catches a bidi override or a line break that survives into a row. A title could otherwise
  /// reorder the text after it or forge a second row.
  func testControlAndBidiCharactersAreNeutralized() {
    XCTAssertEqual(PaletteText.neutralized("a\u{202E}b\u{2067}c\u{200F}d\u{061C}"), "abcd")
    XCTAssertEqual(
      PaletteText.neutralized("one\r\ntwo\u{2028}three\tfour\u{7}"), "one two three four")
    XCTAssertEqual(PaletteText.neutralized("  spaced   out  "), "spaced out")
    XCTAssertEqual(PaletteText.neutralized("\u{202E}\u{1B}"), "")
  }

  /// Catches a title long enough to push the kind label off the row.
  func testTextIsCapped() {
    XCTAssertEqual(
      PaletteText.neutralized(String(repeating: "x", count: 500)).count,
      PaletteText.maximumLength)
  }

  /// Catches emoji sequences that lose their joiner, since only bidi controls are dropped.
  func testEmojiJoinersSurvive() {
    XCTAssertEqual(PaletteText.neutralized("👩\u{200D}💻"), "👩\u{200D}💻")
  }
}
