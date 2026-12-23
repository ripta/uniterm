import BrowserModel
import Foundation
import XCTest

/// The tab file formats as bytes. Each expected file is written out by hand from the format's
/// rules, never produced by the writer, so a change to the writer's output fails here.
final class TabSetFileTests: XCTestCase {
  private func text(_ set: TabSet, _ format: TabSetFormat) throws -> String {
    String(decoding: try set.encoded(as: format), as: UTF8.self)
  }

  // MARK: Tab set

  /// Pins the version-1 bytes. Catches a reordered key, a dropped tag or version, a selection
  /// that moved, an entry that writes a null for a missing value, and an escape that changed. The
  /// tag and the version open the file, an entry with nothing storable has no `url`, and an entry
  /// with neither value is an empty object.
  func testTheTabSetFormatWritesTheVersionOneBytes() throws {
    let set = TabSet(
      entries: [
        TabSet.Entry(url: "https://example.com/a?q=1#top", title: "Say \"hi\" \\ back\nnow"),
        TabSet.Entry(title: "Caf\u{E9} \u{2615}"),
        TabSet.Entry(),
        TabSet.Entry(url: "about:blank", title: "bell\u{07}"),
      ], selected: 1)

    let expected =
      "{\n"
      + "  \"type\": \"dev.uniterm.tabs\",\n"
      + "  \"version\": 1,\n"
      + "  \"selected\": 1,\n"
      + "  \"tabs\": [\n"
      + "    {\"url\": \"https://example.com/a?q=1#top\", \"title\": \"Say \\\"hi\\\" \\\\ back\\nnow\"},\n"
      + "    {\"title\": \"Caf\u{E9} \u{2615}\"},\n"
      + "    {},\n"
      + "    {\"url\": \"about:blank\", \"title\": \"bell\\u0007\"}\n"
      + "  ]\n"
      + "}\n"

    XCTAssertEqual(try text(set, .tabSet), expected)
  }

  /// Catches a tab-set file that a JSON reader cannot read, or that reads back other values than
  /// were written. Foundation's own parser reads the file, independent of the writer.
  func testATabSetFileParsesAsJSONWithItsValues() throws {
    let set = TabSet(
      entries: [
        TabSet.Entry(url: "https://example.com/", title: "\u{1F600} \"q\" \u{1F}"),
        TabSet.Entry(title: "only a title"),
      ], selected: 0)

    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: try set.encoded(as: .tabSet)) as? [String: Any])
    let tabs = try XCTUnwrap(object["tabs"] as? [[String: Any]])

    XCTAssertEqual(object["type"] as? String, "dev.uniterm.tabs")
    XCTAssertEqual(object["version"] as? Int, 1)
    XCTAssertEqual(object["selected"] as? Int, 0)
    XCTAssertEqual(tabs[0]["url"] as? String, "https://example.com/")
    XCTAssertEqual(tabs[0]["title"] as? String, "\u{1F600} \"q\" \u{1F}")
    XCTAssertNil(tabs[1]["url"])
    XCTAssertEqual(tabs[1]["title"] as? String, "only a title")
  }

  // MARK: text/uri-list

  /// Catches a `.uris` file with LF line ends, a missing end on the last line, a tab with no URL
  /// written as an empty line, and a byte that could break a line. RFC 2483 asks for one URI per
  /// line, each ended by CRLF.
  func testAURIListHoldsOneURIPerCRLFLineAndSkipsEmptyEntries() throws {
    let set = TabSet(
      entries: [
        TabSet.Entry(url: "https://example.com/a", title: "A"),
        TabSet.Entry(title: "blank"),
        TabSet.Entry(url: "https://example.com/caf\u{E9} x", title: nil),
      ], selected: 1)

    XCTAssertEqual(
      try text(set, .uriList),
      "https://example.com/a\r\nhttps://example.com/caf%C3%A9%20x\r\n")
  }

  /// Catches a `.uris` save from a pane with nothing storable, which would write an empty file
  /// that uniterm's open refuses.
  func testAURIListWithNoStorableTabIsRefused() {
    let set = TabSet(entries: [TabSet.Entry(title: "blank")], selected: 0)

    XCTAssertThrowsError(try set.encoded(as: .uriList)) { error in
      XCTAssertEqual(error as? TabSet.EncodeFailure, .nothingStorable(.uriList))
    }
  }

  // MARK: Bookmark HTML

  /// Pins the Netscape bookmark file. Catches a page-chosen title or URL that is not HTML-escaped,
  /// which would let a page write markup into the file. A tab with no title shows its URL, and a
  /// tab with no URL is left out. A quote followed by a combining mark is still escaped.
  func testABookmarkFileEscapesPageChosenValuesAndListsEachTab() throws {
    let set = TabSet(
      entries: [
        TabSet.Entry(
          url: "https://example.com/?a=1&b='2'", title: "<script>alert(\"x\")</script> & co"),
        TabSet.Entry(title: "blank"),
        TabSet.Entry(url: "https://example.com/plain", title: nil),
        TabSet.Entry(url: "https://example.com/mark", title: "\"\u{301}"),
      ], selected: 0)

    let expected = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
      <TITLE>Bookmarks</TITLE>
      <H1>Bookmarks</H1>
      <DL><p>
          <DT><A HREF="https://example.com/?a=1&amp;b=&#39;2&#39;">&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &amp; co</A>
          <DT><A HREF="https://example.com/plain">https://example.com/plain</A>
          <DT><A HREF="https://example.com/mark">&quot;\u{301}</A>
      </DL><p>

      """

    XCTAssertEqual(try text(set, .bookmarks), expected)
  }

  func testABookmarkFileWithNoStorableTabIsRefused() {
    let set = TabSet(entries: [TabSet.Entry(), TabSet.Entry(title: "t")], selected: 0)

    XCTAssertThrowsError(try set.encoded(as: .bookmarks)) { error in
      XCTAssertEqual(error as? TabSet.EncodeFailure, .nothingStorable(.bookmarks))
    }
  }

  // MARK: Filters

  /// Catches a tab-set file that carries the group owner's mark. The mark belongs to the layout
  /// payload only, so a marked record saves the bytes an unmarked one does.
  func testTheMarkNeverEntersATabSetFile() throws {
    let marked = TabSet(
      storing: [.init(url: "https://example.com/a", title: "A", openedByGroupOwner: true)],
      selected: 0)
    let plain = TabSet(
      storing: [.init(url: "https://example.com/a", title: "A")], selected: 0)

    for format in [TabSetFormat.tabSet, .uriList, .bookmarks] {
      XCTAssertEqual(try text(marked, format), try text(plain, format))
    }

    XCTAssertFalse(try text(marked, .tabSet).contains("openedByGroupOwner"))
  }

  /// Catches a save that trusts a tab's stored values. A `javascript:`, `blob:`, `data:`, or
  /// `file:` URL, a URL over 32 KiB, and a string that does not parse each become nothing
  /// storable, without a trap. A title over 512 characters is cut, and an empty title is none.
  /// The tab count and the selection are kept.
  func testStoredValuesPassTheLayoutFiltersAgain() throws {
    let long = "https://example.com/" + String(repeating: "a", count: 32 * 1024)
    let title = String(repeating: "t", count: 600)
    let records = [
      BrowserDescription.Tab(url: "javascript:alert(1)", title: "script"),
      BrowserDescription.Tab(url: "blob:https://example.com/1234", title: "blob"),
      BrowserDescription.Tab(url: "data:text/html,hi", title: "data"),
      BrowserDescription.Tab(url: "file:///etc/hosts", title: "file"),
      BrowserDescription.Tab(url: long, title: "long"),
      BrowserDescription.Tab(url: "http://[", title: "broken"),
      BrowserDescription.Tab(url: "https://example.com/ok", title: title),
      BrowserDescription.Tab(url: "https://user:secret@example.com/x?token=1", title: ""),
    ]

    let set = TabSet(storing: records, selected: 6)

    XCTAssertEqual(set.entries.count, 8)
    XCTAssertEqual(set.selected, 6)
    XCTAssertEqual(set.entries.prefix(6).map(\.url), [nil, nil, nil, nil, nil, nil])
    XCTAssertEqual(set.entries[6].url, "https://example.com/ok")
    XCTAssertEqual(set.entries[6].title?.count, 512)
    XCTAssertEqual(set.entries[7].url, "https://user:secret@example.com/x?token=1")
    XCTAssertNil(set.entries[7].title)

    let uris = try text(set, .uriList)

    XCTAssertFalse(uris.contains("javascript:"))
    XCTAssertFalse(uris.contains("blob:"))
    XCTAssertFalse(uris.contains("data:"))
    XCTAssertFalse(uris.contains("aaaa"))
  }

  // MARK: Size

  /// Catches a file past the limit that is written anyway. The check covers every format and
  /// measures the encoded bytes.
  func testAFilePastTheLimitIsRefusedInEveryFormat() throws {
    let set = TabSet(
      entries: [TabSet.Entry(url: "https://example.com/" + String(repeating: "b", count: 200))],
      selected: 0)

    for format in TabSetFormat.allCases {
      XCTAssertThrowsError(try set.encoded(as: format, limit: 100), "\(format)") { error in
        XCTAssertEqual(error as? TabSet.EncodeFailure, .tooLarge(limit: 100))
      }

      XCTAssertNoThrow(try set.encoded(as: format, limit: 4096), "\(format)")
    }
  }

  /// Pins the limit at 32 MiB, the map's and the Markdown viewer's bound, and the words that name
  /// it.
  func testTheLimitIs32MiBAndIsNamedInWords() {
    XCTAssertEqual(TabSet.maximumFileBytes, 33_554_432)
    XCTAssertEqual(TabSet.describe(limit: TabSet.maximumFileBytes), "32 MiB")
    XCTAssertEqual(TabSet.describe(limit: 2048), "2 KiB")
    XCTAssertEqual(TabSet.describe(limit: 100), "100 bytes")
  }

  // MARK: Names

  /// Catches a saved name whose extension does not follow the chosen format. A bare name gains the
  /// format's extension, another format's extension is traded, the format's own is kept in any
  /// case, and an unknown one is kept with the format's added.
  func testTheFileNameFollowsTheChosenFormat() {
    XCTAssertEqual(TabSetFormat.tabSet.fileName(for: "Tabs"), "Tabs.uniterm-tabs")
    XCTAssertEqual(TabSetFormat.uriList.fileName(for: "Tabs"), "Tabs.uris")
    XCTAssertEqual(TabSetFormat.bookmarks.fileName(for: "Tabs"), "Tabs.html")
    XCTAssertEqual(TabSetFormat.bookmarks.fileName(for: "Tabs.uniterm-tabs"), "Tabs.html")
    XCTAssertEqual(TabSetFormat.uriList.fileName(for: "Tabs.html"), "Tabs.uris")
    XCTAssertEqual(TabSetFormat.uriList.fileName(for: "Tabs.uri"), "Tabs.uri")
    XCTAssertEqual(TabSetFormat.bookmarks.fileName(for: "Tabs.HTM"), "Tabs.HTM")
    XCTAssertEqual(TabSetFormat.tabSet.fileName(for: "notes.v2"), "notes.v2.uniterm-tabs")
  }

  /// Pins the formats' published names and their order, which is the save panel's order.
  func testTheFormatsAndTheirNames() {
    XCTAssertEqual(TabSetFormat.allCases, [.tabSet, .uriList, .bookmarks])
    XCTAssertEqual(
      TabSetFormat.allCases.map(\.identifier),
      ["dev.uniterm.tabs", "dev.uniterm.uri-list", "dev.uniterm.bookmarks-html"])
    XCTAssertEqual(TabSetFormat.allCases.map(\.fileExtension), ["uniterm-tabs", "uris", "html"])
    XCTAssertTrue(TabSetFormat.bookmarks.displayName.contains("Bookmark"))
    XCTAssertEqual(TabSetFormat(identifier: "dev.uniterm.uri-list"), .uriList)
    XCTAssertNil(TabSetFormat(identifier: "public.html"))
  }
}
