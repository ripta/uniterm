import BrowserModel
import Foundation
import XCTest

/// The reader of tab files. Every value is a file uniterm did not write, so each test hands it bytes
/// a person or another program could have made.
final class TabSetReaderTests: XCTestCase {
  private func tabSet(_ json: String) throws(TabSetReadFailure) -> OpenedTabSet {
    try TabSet.reading(Data(json.utf8), as: .tabSet)
  }

  private func uriList(_ text: String) throws(TabSetReadFailure) -> OpenedTabSet {
    try TabSet.reading(Data(text.utf8), as: .uriList)
  }

  private func failure(_ data: Data, _ format: TabSetFormat) -> TabSetReadFailure? {
    do throws(TabSetReadFailure) {
      _ = try TabSet.reading(data, as: format)
      return nil
    } catch {
      return error
    }
  }

  private func failure(_ text: String, _ format: TabSetFormat = .tabSet) -> TabSetReadFailure? {
    failure(Data(text.utf8), format)
  }

  // MARK: text/uri-list

  /// Catches a reader that splits only on LF, so every CRLF line keeps a CR or merges, or one that
  /// takes a comment for an address. Lines end in CRLF and in LF in one file, a comment and blank
  /// lines sit between them, and surrounding spaces are dropped.
  func testAURIListReadsCRLFAndLFLinesAndSkipsComments() throws {
    let list = try uriList(
      "# saved tabs\r\nhttps://a.example/\r\n\r\n  https://b.example/x?q=1  \n#https://c.example/\nhttps://d.example/"
    )

    XCTAssertEqual(
      list.tabs.map(\.url),
      ["https://a.example/", "https://b.example/x?q=1", "https://d.example/"])
    XCTAssertEqual(list.tabs.map(\.title), [nil, nil, nil])
    XCTAssertEqual(list.selected, 0)
  }

  /// Catches a byte order mark read as part of the first address.
  func testAByteOrderMarkIsNotPartOfTheFirstAddress() throws {
    XCTAssertEqual(
      try uriList("\u{FEFF}https://a.example/\r\n").tabs.map(\.url), ["https://a.example/"])
  }

  /// Catches a list of comments and blank lines that opens an empty pane, and bytes that are not
  /// UTF-8 read as text.
  func testAURIListWithNoAddressOrNotTextIsRefused() {
    XCTAssertEqual(failure("# nothing\r\n\r\n   \n", .uriList), .noAddresses)
    XCTAssertEqual(failure("", .uriList), .noAddresses)
    XCTAssertEqual(failure(Data([0xFF, 0xFE, 0x00]), .uriList), .notText)
  }

  // MARK: Tab set

  /// Catches a reader that drops the titles, reorders the tabs, or loses the selection.
  func testATabSetKeepsEveryTabInOrderWithItsTitleAndTheSelection() throws {
    let opened = try tabSet(
      #"{"type": "dev.uniterm.tabs", "version": 1, "selected": 2, "tabs": ["#
        + #"{"url": "https://a.example/", "title": "A"}, {"url": "https://b.example/"}, "#
        + #"{"url": "https://c.example/", "title": "C"}]}"#)

    XCTAssertEqual(
      opened.tabs,
      [
        .init(url: "https://a.example/", title: "A"), .init(url: "https://b.example/"),
        .init(url: "https://c.example/", title: "C"),
      ])
    XCTAssertEqual(opened.selected, 2)
  }

  /// Catches a tab file that hands a tab the mark. A file a person or another program wrote cannot
  /// say who opened a tab, so every tab it opens is unmarked.
  func testATabSetFileCannotMarkATab() throws {
    let opened = try tabSet(
      #"{"type": "dev.uniterm.tabs", "version": 1, "selected": 0, "tabs": ["#
        + #"{"url": "https://a.example/", "openedByGroupOwner": true}]}"#)

    XCTAssertEqual(opened.tabs, [.init(url: "https://a.example/")])
    XCTAssertFalse(opened.tabs[0].openedByGroupOwner)
  }

  /// Catches an empty list, a selection past the end, and a negative selection that open anyway.
  func testATabSetWithNoTabsOrASelectionOutOfRangeIsRefused() {
    let head = #"{"type": "dev.uniterm.tabs", "version": 1, "#
    let one = #""tabs": [{"url": "https://a.example/"}]}"#

    XCTAssertEqual(failure(head + #""tabs": []}"#), .noTabs)
    XCTAssertEqual(
      failure(head + #""selected": 1, "# + one), .selectedOutOfRange(selected: 1, count: 1))
    XCTAssertEqual(
      failure(head + #""selected": -1, "# + one), .selectedOutOfRange(selected: -1, count: 1))
  }

  /// Catches a missing selection that refuses the file. It selects the first tab.
  func testAMissingSelectionSelectsTheFirstTab() throws {
    XCTAssertEqual(
      try tabSet(
        #"{"type": "dev.uniterm.tabs", "version": 1, "tabs": [{"url": "https://a.example/"}, {}]}"#
      ).selected, 0)
  }

  /// Catches a JSON file with another tag, or with none, that opens as tabs. The extension routed
  /// it here, and the tag decides whether it is a tab set.
  func testAFileWhoseTagNamesAnotherTypeIsRefused() {
    let tabs = #""version": 1, "tabs": [{"url": "https://a.example/"}]"#

    XCTAssertEqual(failure(#"{"type": "dev.uniterm.layout", "# + tabs + "}"), .notATabSet)
    XCTAssertEqual(failure("{" + tabs + "}"), .notATabSet)
    XCTAssertEqual(failure("not json"), .malformed("it is not valid JSON"))

    guard case .malformed = failure("[1, 2]") else {
      return XCTFail("a top level that is not an object was not refused as malformed")
    }
  }

  /// Catches a newer file read as corrupt, or read at all, and a message that does not name the
  /// version. A file whose tabs this build could not even decode still reports its version.
  func testANewerVersionIsRefusedNamingTheVersion() {
    let newer = failure(#"{"type": "dev.uniterm.tabs", "version": 2, "tabs": "a later shape"}"#)

    XCTAssertEqual(newer, .newerVersion(found: 2, supported: 1))
    XCTAssertTrue((newer?.message(fileName: "Tabs.uniterm-tabs") ?? "").contains("version 2"))
    XCTAssertEqual(
      failure(#"{"type": "dev.uniterm.tabs", "version": 0, "tabs": [{}]}"#),
      .malformed("it has no version from 1 up"))
  }

  /// Catches a version too large for a whole number, or one with a fraction, that is reported as a
  /// file that is not JSON. Each gets a message that says what is wrong with its version.
  func testAVersionTooLargeOrNotWholeIsRefusedForItsVersion() {
    let head = #"{"type": "dev.uniterm.tabs", "version": "#
    let tail = #", "tabs": [{}]}"#

    XCTAssertEqual(
      failure(head + "100000000000000000000000000000" + tail),
      .malformed("its version is larger than any this build of uniterm reads"))
    XCTAssertEqual(
      failure(head + "1.5" + tail), .malformed("its version is not a whole number"))
    XCTAssertEqual(
      failure(head + "-100000000000000000000000000000" + tail),
      .malformed("it has no version from 1 up"))
  }

  /// Catches a reader that refuses keys a later build adds. Unknown keys at the top level and in an
  /// entry are ignored, so an older build opens any file whose known keys keep their meaning.
  func testUnknownKeysAreIgnoredAtTheTopAndInEachEntry() throws {
    let opened = try tabSet(
      #"{"type": "dev.uniterm.tabs", "version": 1, "name": "Work", "tabs": ["#
        + #"{"url": "https://a.example/", "favicon": "https://a.example/i.png", "pinned": true}]}"#)

    XCTAssertEqual(opened.tabs, [.init(url: "https://a.example/")])
  }

  /// Catches a known key of the wrong kind that is read as absent. The file is refused.
  func testAKnownKeyOfTheWrongKindRefusesTheFile() {
    for json in [
      #"{"type": "dev.uniterm.tabs", "version": 1, "selected": "0", "tabs": [{}]}"#,
      #"{"type": "dev.uniterm.tabs", "version": 1, "tabs": [{"url": 7}]}"#,
      #"{"type": "dev.uniterm.tabs", "version": 1, "tabs": {}}"#,
      #"{"type": "dev.uniterm.tabs", "version": "1", "tabs": [{}]}"#,
    ] {
      guard case .malformed = failure(json) else {
        XCTFail("not refused as malformed: \(json)")
        continue
      }
    }
  }

  /// Catches an entry with no address that is dropped, so the tabs after it shift and the selection
  /// lands on the wrong tab. A missing, null, or empty `url` is a blank tab that keeps its title.
  func testAnEntryWithNoURLIsABlankTabThatKeepsItsPlaceAndTitle() throws {
    let opened = try tabSet(
      #"{"type": "dev.uniterm.tabs", "version": 1, "selected": 1, "tabs": ["#
        + #"{"url": "https://a.example/"}, {"title": "Draft"}, {"url": null, "title": null}, "#
        + #"{"url": ""}]}"#)

    XCTAssertEqual(
      opened.tabs, [.init(url: "https://a.example/"), .init(title: "Draft"), .init(), .init()])
    XCTAssertEqual(opened.selected, 1)
  }

  // MARK: Bounds

  /// Catches an address over 32 KiB that is stored, and a title that is not cut to 512 characters.
  /// The tab stays, with no address, so the count and the selection hold.
  func testALongURLIsNotStoredAndATitleIsCut() throws {
    let long =
      "https://a.example/" + String(repeating: "x", count: BrowserDescription.maximumURLBytes)
    let title = String(repeating: "t", count: 600)

    let opened = try uriList(long + "\r\nhttps://b.example/\r\n")

    XCTAssertEqual(opened.tabs, [.init(), .init(url: "https://b.example/")])

    let set = try tabSet(
      #"{"type": "dev.uniterm.tabs", "version": 1, "tabs": [{"url": ""# + long + #"", "title": ""#
        + title + #""}]}"#)

    XCTAssertNil(set.tabs[0].url)
    XCTAssertEqual(set.tabs[0].title?.count, BrowserDescription.maximumTitleCharacters)
  }

  /// Catches a reader that applies the save filter, so a refused address loses its tab or its text.
  /// The scheme policy decides at load. The reader keeps a `javascript:` address and an address that
  /// does not parse as they are.
  func testTheReaderKeepsAddressesTheSchemePolicyRefuses() throws {
    let opened = try uriList("javascript:alert(1)\r\nfile:///etc/hosts\r\nnot a url\r\n")

    XCTAssertEqual(
      opened.tabs.map(\.url), ["javascript:alert(1)", "file:///etc/hosts", "not a url"])
  }

  // MARK: Round trip

  /// Catches a save and an open that disagree. A tab set saved from records opens with the same
  /// addresses, titles, blank entries, and selection.
  func testATabSetRoundTripsThroughSaveAndOpen() throws {
    let records: [BrowserDescription.Tab] = [
      .init(url: "https://a.example/?q=1#f", title: "A \"quoted\" \u{202E} title"),
      .init(title: "Blank"), .init(url: "https://b.example/"),
    ]

    let saved = try TabSet(storing: records, selected: 1).encoded(as: .tabSet)
    let opened = try TabSet.reading(saved, as: .tabSet)

    XCTAssertEqual(opened.tabs, records)
    XCTAssertEqual(opened.selected, 1)

    let list = try TabSet(storing: records, selected: 0).encoded(as: .uriList)

    XCTAssertEqual(
      try TabSet.reading(list, as: .uriList).tabs.map(\.url),
      ["https://a.example/?q=1#f", "https://b.example/"])
  }

  // MARK: Format

  /// Catches a `.uris` file whose preferred type another app declares that is not read as a URI
  /// list, and a bookmark file that is read at all. The router's type wins, and the extension
  /// covers a type uniterm does not name.
  func testTheFormatComesFromTheTypeOrElseTheExtension() {
    XCTAssertEqual(
      TabSet.readableFormat(forType: "dev.uniterm.tabs", fileExtension: "json"), .tabSet)
    XCTAssertEqual(
      TabSet.readableFormat(forType: "dev.uniterm.uri-list", fileExtension: "txt"), .uriList)
    XCTAssertEqual(
      TabSet.readableFormat(forType: "com.other.uris", fileExtension: "URIS"), .uriList)
    XCTAssertEqual(TabSet.readableFormat(forType: "com.other.uri", fileExtension: "uri"), .uriList)
    XCTAssertEqual(
      TabSet.readableFormat(forType: "dyn.abc", fileExtension: "uniterm-tabs"), .tabSet)
    XCTAssertNil(
      TabSet.readableFormat(forType: "dev.uniterm.bookmarks-html", fileExtension: "html"))
    XCTAssertNil(TabSet.readableFormat(forType: "public.json", fileExtension: "json"))
  }

  /// Catches a refusal that says nothing the user can act on. Each names the file, and the size
  /// refusal names the limit.
  func testEveryRefusalNamesTheFile() {
    let failures: [TabSetReadFailure] = [
      .tooLarge(limit: TabSet.maximumFileBytes), .unsupportedFormat, .notText, .malformed("x"),
      .notATabSet, .newerVersion(found: 3, supported: 1), .noTabs,
      .selectedOutOfRange(selected: 4, count: 2), .noAddresses,
    ]

    for failure in failures {
      XCTAssertTrue(failure.message(fileName: "Work.uris").contains("\u{201C}Work.uris\u{201D}"))
    }

    XCTAssertTrue(
      TabSetReadFailure.tooLarge(limit: TabSet.maximumFileBytes).message(fileName: "a")
        .contains("32 MiB"))
  }
}
