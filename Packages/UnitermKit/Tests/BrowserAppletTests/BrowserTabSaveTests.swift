import AppKit
import AppletKit
import AppletTestSupport
import BrowserModel
import BrowserTestSupport
import DirectoryTestSupport
import StatusKit
import UniformTypeIdentifiers
import WebKit
import XCTest

@testable import BrowserApplet

/// Save Tabs As through the applet, with the panel answered by the test. Each test reads the file
/// the save wrote, or the absence of one, and the message the user would see.
///
/// The panel itself is the system's, and only the UI test sees it. These tests cannot prove that
/// the system panel honors the request's format order or file name.
@MainActor
final class BrowserTabSaveTests: XCTestCase {
  /// A flag a background closure sets and the test reads.
  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func record(_ value: Bool) {
      lock.withLock { values.append(value) }
    }

    var recorded: [Bool] { lock.withLock { values } }
  }

  /// A restored pane that has loaded nothing, so each tab still holds its stored record.
  private func restored(
    _ tabs: [(url: String?, title: String?)], selected: Int,
    directories: DirectoryResolver? = nil
  ) throws -> (applet: BrowserApplet, host: EventHost) {
    let trees: [JSONValue] = tabs.map { tab in
      var fields: [String: JSONValue] = [:]

      if let url = tab.url { fields["url"] = .string(url) }

      if let title = tab.title { fields["title"] = .string(title) }

      return .object(fields)
    }

    let description = AppletDescription(
      type: "browser", version: 1,
      payload: .object(["tabs": .array(trees), "selected": .number(Double(selected))]))
    let applet = try BrowserApplet(
      restoring: description, dataStore: .nonPersistent(),
      services: .testing(directories: directories))
    let host = EventHost()

    applet.host = host
    addTeardownBlock { @MainActor in applet.close() }

    return (applet, host)
  }

  private func answer(
    _ applet: BrowserApplet, with url: URL, as format: TabSetFormat
  ) {
    applet.tabSaving.choose = { _, _ in SavePanelChoice(url: url, contentType: format.contentType) }
  }

  private func posts(_ host: EventHost) -> [(level: StatusLevel, text: String)] {
    host.recording.posts
  }

  // MARK: The panel

  /// Catches a panel that offers the formats in another order, that hides its format control, or
  /// that names the bookmark format as a plain web page. The tab-set type is first, so it is the
  /// default, and the suggested name carries its extension. The name hook makes the file's
  /// extension follow the format chosen.
  func testThePanelOffersTheThreeFormatsWithTheTabSetFirst() {
    let request = BrowserApplet.tabSaveRequest(folder: "/tmp/somewhere")

    XCTAssertEqual(
      request.contentTypes.map(\.identifier),
      ["dev.uniterm.tabs", "dev.uniterm.uri-list", "dev.uniterm.bookmarks-html"])
    XCTAssertTrue(request.showsContentTypes)
    XCTAssertEqual(request.suggestedName, "Tabs.uniterm-tabs")
    XCTAssertEqual(request.folder, "/tmp/somewhere")
    XCTAssertEqual(request.typeNames["dev.uniterm.bookmarks-html"], "Bookmark File (HTML)")
    XCTAssertEqual(request.typeNames["dev.uniterm.tabs"], "uniterm Tab Set")

    let name = request.fileName

    XCTAssertEqual(name?("Tabs.uniterm-tabs", TabSetFormat.bookmarks.contentType), "Tabs.html")
    XCTAssertEqual(name?("Tabs.uniterm-tabs", TabSetFormat.uriList.contentType), "Tabs.uris")
    XCTAssertEqual(name?("Tabs", nil), "Tabs.uniterm-tabs")
  }

  /// Catches a save panel that starts wherever AppKit last left it. It starts in the browser's
  /// downloads folder, and in home while that folder is missing, since a panel handed a missing
  /// folder falls back to the one AppKit remembers.
  func testThePanelStartsInTheDownloadsFolderOrHome() async throws {
    let (applet, _) = try restored(
      [("https://example.com/", "Ex")], selected: 0,
      directories: .onThisDisk(home: FileManager.default.homeDirectoryForCurrentUser.path))
    let downloads = try XCTUnwrap(applet.services.downloadsDirectory())
    var folders: [String] = []

    applet.tabSaving.choose = { request, _ in
      folders.append(request.folder)
      return nil
    }

    await applet.saveTabsAs()

    try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: downloads) }

    await applet.saveTabsAs()

    XCTAssertEqual(
      folders, [FileManager.default.homeDirectoryForCurrentUser.path, downloads.path])
  }

  // MARK: The file

  /// Catches a save that writes the wrong format for the choice, or loses a tab's title, a tab with
  /// nothing storable, or the selection. The same pane saves in all three formats. The expected
  /// bytes are written out by hand.
  func testEachFormatChosenWritesItsOwnFile() async throws {
    let (applet, host) = try restored(
      [("https://example.com/one", "One & Two"), (nil, "Blank")], selected: 1)
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let expected: [(TabSetFormat, String, String)] = [
      (
        .tabSet, "t.uniterm-tabs",
        "{\n  \"type\": \"dev.uniterm.tabs\",\n  \"version\": 1,\n  \"selected\": 1,\n"
          + "  \"tabs\": [\n    {\"url\": \"https://example.com/one\", \"title\": \"One & Two\"},\n"
          + "    {\"title\": \"Blank\"}\n  ]\n}\n"
      ),
      (.uriList, "t.uris", "https://example.com/one\r\n"),
      (
        .bookmarks, "t.html",
        "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n"
          + "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n"
          + "<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n"
          + "    <DT><A HREF=\"https://example.com/one\">One &amp; Two</A>\n</DL><p>\n"
      ),
    ]

    for (format, name, text) in expected {
      let url = folder.appending(path: name)

      answer(applet, with: url, as: format)
      await applet.saveTabsAs()

      XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), text, "\(format)")
      XCTAssertEqual(posts(host).last?.level, .info, "\(format)")
      XCTAssertEqual(posts(host).last?.text, "Saved the tabs as \u{201C}\(name)\u{201D}.")
    }
  }

  /// Catches a save of a restored tab that never loaded which writes its stored values unfiltered.
  /// A tab an opened file or an old layout filled with a `javascript:` URL, a URL over 32 KiB, or
  /// a URL that does not parse writes no URL in any format, and its title is cut to 512
  /// characters. No step traps.
  func testARestoredTabThatNeverLoadedSavesItsStoredValuesFiltered() async throws {
    let long = "https://example.com/" + String(repeating: "z", count: 32 * 1024)
    let (applet, _) = try restored(
      [
        ("javascript:alert(1)", "Script"), (long, "Long"), ("http://[", "Broken"),
        ("https://example.com/kept", String(repeating: "t", count: 700)),
      ], selected: 0)
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for format in TabSetFormat.allCases {
      let url = folder.appending(path: format.fileName(for: "f"))

      answer(applet, with: url, as: format)
      await applet.saveTabsAs()

      let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)

      XCTAssertFalse(text.contains("javascript:"), "\(format)")
      XCTAssertFalse(text.contains("zzzz"), "\(format)")
      XCTAssertFalse(text.contains("http://["), "\(format)")
      XCTAssertTrue(text.contains("https://example.com/kept"), "\(format)")
      XCTAssertFalse(text.contains(String(repeating: "t", count: 513)), "\(format)")
      XCTAssertEqual(
        text.contains(String(repeating: "t", count: 512)), format != .uriList,
        "\(format): a list holds no titles, and the other formats hold the cut one")
    }

    let tabSet = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: Data(contentsOf: folder.appending(path: "f.uniterm-tabs"))) as? [String: Any])
    let entries = try XCTUnwrap(tabSet["tabs"] as? [[String: Any]])

    XCTAssertEqual(entries.count, 4)
    XCTAssertEqual(
      entries.map { $0["url"] as? String }, [nil, nil, nil, "https://example.com/kept"])
    XCTAssertEqual(entries[0]["title"] as? String, "Script")
  }

  /// Catches a `blob:` page's address in a saved file. A tab that moved from a page of the fixture
  /// server to a `blob:` page it made saves the server's page, since the blob is not storable.
  func testATabThatMovedToABlobPageSavesThePageBeforeIt() async throws {
    let harness = try await BrowserHarness.make { _ in
      Pages.page(
        "Source",
        "<script>location = URL.createObjectURL(new Blob(['<title>Blob</title>x'], {type: 'text/html'}))</script>"
      )
    }
    defer { harness.stop() }

    let source = harness.server.url("/").absoluteString

    harness.applet.submit(address: source)
    await harness.host.until("the blob page shows") {
      [tab = harness.tab, applet = harness.applet] in
      tab.currentURL?.scheme == "blob" && applet.title == "Blob" && !tab.isLoading
    }

    let folder = folder()
    let url = folder.appending(path: "blob.uris")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    answer(harness.applet, with: url, as: .uriList)
    await harness.applet.saveTabsAs()

    XCTAssertEqual(String(decoding: try Data(contentsOf: url), as: UTF8.self), source + "\r\n")
  }

  // MARK: Refusals

  /// Catches a `.uris` or bookmark save from a pane with nothing storable that writes an empty file
  /// uniterm would refuse to open. The save says why and writes nothing. A tab-set save of the
  /// same pane still writes its entries.
  func testAListOrBookmarkSaveWithNothingStorableIsRefused() async throws {
    let (applet, host) = try restored([(nil, "Blank"), ("javascript:void(0)", nil)], selected: 0)
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for format in [TabSetFormat.uriList, .bookmarks] {
      let url = folder.appending(path: format.fileName(for: "none"))

      answer(applet, with: url, as: format)
      await applet.saveTabsAs()

      XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(format)")
      XCTAssertEqual(posts(host).last?.level, .warning, "\(format)")
      XCTAssertTrue(
        posts(host).last?.text.contains(format.displayName) ?? false,
        posts(host).last?.text ?? "")
    }

    let url = folder.appending(path: "none.uniterm-tabs")

    answer(applet, with: url, as: .tabSet)
    await applet.saveTabsAs()

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
  }

  /// Catches a file past the size limit that is written anyway. The save names the limit and
  /// writes nothing, and an earlier file at the path stays.
  func testASaveLargerThanTheLimitIsRefusedAndNamesIt() async throws {
    let (applet, host) = try restored(
      [("https://example.com/a-fairly-long-path", "A")], selected: 0)
    let folder = folder()
    let url = folder.appending(path: "big.uris")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("earlier".utf8).write(to: url)

    applet.tabSaving.limit = 16
    answer(applet, with: url, as: .uriList)
    await applet.saveTabsAs()

    XCTAssertEqual(try Data(contentsOf: url), Data("earlier".utf8))
    XCTAssertEqual(posts(host).last?.level, .warning)
    XCTAssertTrue(
      posts(host).last?.text.contains("16 bytes") ?? false, posts(host).last?.text ?? "")
  }

  // MARK: The write

  /// Catches a failed write that is silent or that damages the earlier file. The folder is
  /// read-only, so the real write cannot place its temporary file. The alert is an error that
  /// names the file, and the earlier file's bytes are unchanged.
  func testAFailedWriteRaisesAnErrorNamingTheFileAndKeepsTheEarlierOne() async throws {
    let (applet, host) = try restored([("https://example.com/", "Ex")], selected: 0)
    let folder = folder()
    let url = folder.appending(path: "kept.uniterm-tabs")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("earlier".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    addTeardownBlock {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    answer(applet, with: url, as: .tabSet)
    await applet.saveTabsAs()

    XCTAssertEqual(try Data(contentsOf: url), Data("earlier".utf8))
    XCTAssertEqual(posts(host).last?.level, .error)
    XCTAssertTrue(
      posts(host).last?.text.contains("\u{201C}kept.uniterm-tabs\u{201D} could not be saved")
        ?? false, posts(host).last?.text ?? "")
  }

  /// Catches a second save that starts while a write is in flight, and a write failure lost when
  /// the pane closes during the write. The first write is held open. A second Save Tabs As asks
  /// nothing and the command is off. The pane then closes, the held write fails, and the user
  /// still hears it.
  func testOneWriteRunsAtATimeAndAFailureAfterCloseStillReachesTheUser() async throws {
    let (applet, host) = try restored([("https://example.com/", "Ex")], selected: 0)
    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)
    var asked = 0

    applet.tabSaving.choose = { _, _ in
      asked += 1
      return SavePanelChoice(
        url: URL(fileURLWithPath: "/nonexistent/held.uniterm-tabs"),
        contentType: TabSetFormat.tabSet.contentType)
    }
    applet.tabSaving.write = { _, _, _ in
      startedSignal.yield()

      for await _ in release { break }

      return .failure(CocoaError(.fileWriteNoPermission))
    }

    let first = Task { await applet.saveTabsAs() }

    for await _ in started { break }

    XCTAssertFalse(applet.canSaveTabs, "the command stayed on during the write")

    await applet.saveTabsAs()

    XCTAssertEqual(asked, 1, "a second save asked while the first wrote")

    applet.close()
    releaseSignal.yield()
    await first.value

    XCTAssertEqual(posts(host).last?.level, .error)
    XCTAssertTrue(
      posts(host).last?.text.contains("\u{201C}held.uniterm-tabs\u{201D}") ?? false,
      posts(host).last?.text ?? "")
  }

  /// Catches a write failure lost when the pane's window closes during the write. The window takes
  /// the pane's host with it, so the applet holds no host by the time the write fails. The route the
  /// save took from the host when it began must still carry the failure.
  func testAFailureAfterTheWindowClosedTakesTheRouteTheSaveBeganWith() async throws {
    let (applet, host) = try restored([("https://example.com/", "Ex")], selected: 0)
    let (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    let (release, releaseSignal) = AsyncStream.makeStream(of: Void.self)

    applet.tabSaving.write = { _, _, _ in
      startedSignal.yield()

      for await _ in release { break }

      return .failure(CocoaError(.fileWriteNoPermission))
    }

    let save = Task {
      await applet.writeTabs(
        to: SavePanelChoice(
          url: URL(fileURLWithPath: "/nonexistent/orphan.uniterm-tabs"),
          contentType: TabSetFormat.tabSet.contentType))
    }

    for await _ in started { break }

    applet.close()
    applet.host = nil
    releaseSignal.yield()

    _ = await save.value

    XCTAssertEqual(posts(host).last?.level, .error)
    XCTAssertTrue(
      posts(host).last?.text.contains("\u{201C}orphan.uniterm-tabs\u{201D}") ?? false,
      posts(host).last?.text ?? "")
  }

  /// Catches a tab save that replaces a file which appeared at its new name after the panel closed.
  /// The tabs are encoded after the panel closes and before the write.
  func testAFileThatAppearsAtTheNewNameIsKeptAndTheErrorSaysSo() async throws {
    let (applet, host) = try restored([("https://example.com/", "Ex")], selected: 0)
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let target = folder.appendingPathComponent("Tabs.uris")

    answer(applet, with: target, as: .uriList)
    applet.tabSaving.onEncode = {
      try? Data("another program's".utf8).write(to: target)
    }

    await applet.saveTabsAs()

    XCTAssertEqual(try Data(contentsOf: target), Data("another program's".utf8))
    XCTAssertEqual(posts(host).map(\.level), [.error])
    XCTAssertEqual(
      posts(host).map(\.text),
      [
        "\u{201C}Tabs.uris\u{201D} was not saved. A file appeared there, so nothing was replaced. "
          + "Save again."
      ])
  }

  /// Catches a tab save that no longer replaces the file the panel already asked about.
  func testTheFileThePanelAgreedToReplaceIsReplaced() async throws {
    let (applet, _) = try restored([("https://example.com/", "Ex")], selected: 0)
    let folder = folder()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let target = folder.appendingPathComponent("Tabs.uris")

    try Data("earlier".utf8).write(to: target)
    answer(applet, with: target, as: .uriList)

    await applet.saveTabsAs()

    XCTAssertNotEqual(try Data(contentsOf: target), Data("earlier".utf8))
  }

  /// Catches a save that writes after its pane closed while the panel was up. The user's pick
  /// arrives after the close, and nothing is written or said.
  func testAPaneThatClosesWhileThePanelIsUpWritesNothing() async throws {
    let (applet, host) = try restored([("https://example.com/", "Ex")], selected: 0)
    let folder = folder()
    let url = folder.appending(path: "late.uniterm-tabs")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    applet.tabSaving.choose = { [applet] _, _ in
      applet.close()
      return SavePanelChoice(url: url, contentType: TabSetFormat.tabSet.contentType)
    }

    await applet.saveTabsAs()

    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertTrue(posts(host).isEmpty)
  }

  /// Catches a save of a large pane that filters and encodes on the main thread. The encode hook
  /// runs where the encode does, and a pane of 2,000 tabs saves every one.
  func testALargePaneEncodesOffTheMainThread() async throws {
    let tabs = (0..<2000).map {
      (url: Optional("https://example.com/\($0)"), title: Optional("T\($0)"))
    }
    let (applet, _) = try restored(tabs, selected: 1999)
    let flag = Flag()
    let folder = folder()
    let url = folder.appending(path: "large.uris")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    applet.tabSaving.onEncode = { flag.record(Thread.isMainThread) }
    answer(applet, with: url, as: .uriList)
    await applet.saveTabsAs()

    XCTAssertEqual(flag.recorded, [false])

    let lines = String(decoding: try Data(contentsOf: url), as: UTF8.self)
      .components(separatedBy: "\r\n")

    XCTAssertEqual(lines.count, 2001)
    XCTAssertEqual(lines[1999], "https://example.com/1999")
  }
}
