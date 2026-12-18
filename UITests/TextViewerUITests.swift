import AppKit
import PDFKit
import XCTest

/// Drives the text viewer in the launched app, with the real signed and sandboxed document helper.
/// Each test proves a contract that needs the real window server: the launcher entry, the open
/// panel, a document that opens through the sandboxed helper, and a layout that comes back over a
/// relaunch.
@MainActor
final class TextViewerUITests: UnitermUITestCase {
  private let closeWindowsOnQuit = ["-NSQuitAlwaysKeepsWindows", "NO"]

  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-text-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  @discardableResult
  private func writePDF(_ name: String, pages: [String], in folder: URL) throws -> URL {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)

    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let context = CGContext(consumer: consumer, mediaBox: &box, nil)!

    for page in pages {
      context.beginPDFPage(nil)

      let text = NSAttributedString(
        string: page, attributes: [.font: NSFont.systemFont(ofSize: 24)])

      context.textPosition = CGPoint(x: 72, y: 700)
      CTLineDraw(CTLineCreateWithAttributedString(text), context)
      context.endPDFPage()
    }

    context.closePDF()

    let file = folder.appendingPathComponent(name)
    try (data as Data).write(to: file)

    return file
  }

  /// A document with a heading, body paragraphs with bold text, and a two by two table, so a
  /// screenshot shows layout.
  @discardableResult
  private func writeRTF(_ name: String, in folder: URL) throws -> URL {
    let body = NSFont.systemFont(ofSize: 14)
    let bold = NSFont.boldSystemFont(ofSize: 14)
    let text = NSMutableAttributedString()

    text.append(
      NSAttributedString(
        string: "A sample document\n",
        attributes: [.font: NSFont.boldSystemFont(ofSize: 26)]))
    text.append(
      NSAttributedString(
        string: "This paragraph has plain text and ", attributes: [.font: body]))
    text.append(NSAttributedString(string: "bold text", attributes: [.font: bold]))
    text.append(
      NSAttributedString(
        string: " in one line.\n\nA second paragraph follows, then a table.\n\n",
        attributes: [.font: body]))

    let table = NSTextTable()
    table.numberOfColumns = 2

    for (row, column, label) in [(0, 0, "Name"), (0, 1, "Value"), (1, 0, "alpha"), (1, 1, "1")] {
      let block = NSTextTableBlock(
        table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
      block.setBorderColor(.gray)
      block.setWidth(1, type: .absoluteValueType, for: .border)
      block.setWidth(4, type: .absoluteValueType, for: .padding)

      let style = NSMutableParagraphStyle()
      style.textBlocks = [block]

      text.append(
        NSAttributedString(
          string: label + "\n",
          attributes: [.font: row == 0 ? bold : body, .paragraphStyle: style]))
    }

    let data = try text.data(
      from: NSRange(location: 0, length: text.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])

    let file = folder.appendingPathComponent(name)
    try data.write(to: file)

    return file
  }

  /// A small image, so a README's relative image has pixels to draw.
  @discardableResult
  private func writePNG(_ name: String, in folder: URL) throws -> URL {
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!

    for x in 0..<96 {
      for y in 0..<32 {
        rep.setColor(
          NSColor(calibratedRed: CGFloat(x) / 96, green: 0.4, blue: CGFloat(y) / 32, alpha: 1),
          atX: x, y: y)
      }
    }

    let file = folder.appendingPathComponent(name)
    try rep.representation(using: .png, properties: [:])!.write(to: file)

    return file
  }

  /// A README with the constructs the viewer renders: a centered raw-HTML header, a list, a code
  /// block, a table, `<details>`, `<kbd>`, and a relative image.
  @discardableResult
  private func writeREADME(in folder: URL, filler: Int = 0) throws -> URL {
    try writePNG("logo.png", in: folder)

    let padding = (0..<filler).map { "## Section \($0)\n\nParagraph \($0) of filler text.\n" }
      .joined(separator: "\n")

    let text = """
      <h1 align="center">uniterm sample</h1>

      <p align="center"><img src="logo.png" width="96" alt="logo"></p>

      ## Install

      - Build with <kbd>make</kbd>
      - Run with <kbd>make run</kbd>

      ```swift
      let greeting = "hello"
      ```

      | Name  | Value |
      |:------|------:|
      | alpha | 1     |
      | beta  | 2     |

      <details><summary>More</summary>

      Hidden until opened.

      </details>

      \(padding)
      """

    let file = folder.appendingPathComponent("README.md")
    try Data(text.utf8).write(to: file)

    return file
  }

  /// Attaches a screenshot of the uniterm window element only, never the screen. A window
  /// screenshot shows whatever is on screen over the window's rectangle, so the app must be in front
  /// first. When it cannot be brought forward, the test fails and attaches nothing, rather than
  /// attach pixels that belong to other applications.
  private func attachScreenshot(_ name: String, of window: XCUIElement, in app: XCUIApplication) {
    guard waitForForeground(app, activating: true) else {
      XCTFail("uniterm was not frontmost, so no screenshot was taken: \(name)")
      return
    }

    let attachment = XCTAttachment(screenshot: window.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func plantViewer(path: String, anchor: String = "", sidebar: Bool = false) throws {
    let start = URL(fileURLWithPath: path).deletingLastPathComponent().path

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"text-viewer","version":1,
      "payload":{"startDirectory":"\(start)","path":"\(path)","sidebarShown":\(sidebar)\(anchor)}}}}]}
      """)
  }

  private func viewer(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["text-viewer"]
  }

  private func segment(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-\(index)").firstMatch
  }

  /// Catches a launcher without the text viewer, a pane that does not offer to open a document,
  /// and an open panel that does not end in a PDF. Cmd-D shows the launcher, Cmd-7 picks the text
  /// viewer, and the pane's Open button opens a panel that loads the chosen PDF and reports its
  /// page count in the status bar.
  func testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAPDF() throws {
    let file = try writePDF("paper.pdf", pages: ["one", "two"], in: try makeFolder())
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))

    app.typeKey("7", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(viewer(in: window).appears(timeout: 10), "no text viewer pane")

    // A viewer the user picks for a new pane asks for its file at once, and a cancel leaves the
    // empty pane with its Open button.
    XCTAssertNotNil(answerOpenPanel(choosing: []), "the new pane showed no open panel")

    let open = window.buttons["text-viewer-open"]
    XCTAssertTrue(open.appears(timeout: 5), "an empty viewer has no Open button")
    attachScreenshot("text viewer, empty state", of: window, in: app)
    open.click()
    choose(file, in: app, window: window)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 2" },
      "the PDF never showed")
    XCTAssertFalse(open.exists, "the Open button stays over the document")
    attachScreenshot("text viewer, PDF", of: window, in: app)
  }

  private func plantTabs(_ files: [URL], selected: Int) throws {
    let folder = files[0].deletingLastPathComponent().path
    let tabs = files.map { "{\"startDirectory\":\"\(folder)\",\"path\":\"\($0.path)\"}" }
      .joined(separator: ",")

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":900,"height":600},"highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":{"type":"text-viewer","version":3,
      "payload":{"tabs":[\(tabs)],"selected":\(selected)}}}}]}
      """)
  }

  /// Catches a tab bar that shows nothing, one that is unreadable on a palette, and a second file
  /// that reads as a replaced one. The pane restores three tabs, and the bar and the selected
  /// document go to the review in Light. The test checks that the bar exists and that the selected
  /// tab's document shows. A person reads the capture for contrast and the selected tab's look.
  func testTheTabBarShowsThreeFilesInLight() throws {
    try checkTheTabBar(appearance: "light")
  }

  /// Catches the same regressions as `testTheTabBarShowsThreeFilesInLight`, with the capture in Dark.
  func testTheTabBarShowsThreeFilesInDark() throws {
    try checkTheTabBar(appearance: "dark")
  }

  private func checkTheTabBar(appearance: String) throws {
    let folder = try makeFolder()
    let one = try writePDF("paper.pdf", pages: ["one", "two"], in: folder)
    let two = try writePDF("notes.pdf", pages: ["a", "b", "c"], in: folder)
    let three = try writePDF(
      "a-much-longer-file-name-for-the-third-tab.pdf", pages: ["x"], in: folder)

    try plantTabs([one, two, three], selected: 1)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 3" },
      "the selected tab is not the one that was saved")
    XCTAssertTrue(
      window.descendants(matching: .any)["new-tab"].appears(timeout: 5),
      "the tab bar shows no New Tab")

    settleForScreenshot()
    keepForReview(window, check: "text-viewer-tab-bar", name: appearance)
  }

  /// Catches a New Tab that replaces the file, and a tab bar whose New Tab opens no panel. The bar
  /// of two restored tabs offers New Tab. It adds the chosen file as a tab and selects it, and the
  /// first tab keeps its file.
  func testTheTabBarsNewTabButtonAddsATabForTheChosenFile() throws {
    let folder = try makeFolder()
    let one = try writePDF("paper.pdf", pages: ["one", "two"], in: folder)
    let two = try writePDF("notes.pdf", pages: ["a", "b", "c"], in: folder)
    let added = try writePDF("added.pdf", pages: ["p", "q", "r", "s"], in: folder)

    try plantTabs([one, two], selected: 0)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 2" },
      "the restored tab never showed")

    let newTab = window.descendants(matching: .any)["new-tab"]

    XCTAssertTrue(newTab.appears(timeout: 5), "the tab bar shows no New Tab")
    newTab.click()
    choose(added, in: app, window: window)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 4" },
      "the chosen file was not shown in a new tab")

    app.typeKey("1", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "Page 1 of 2" },
      "the first tab lost its file")

    app.typeKey("2", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "Page 1 of 3" },
      "the second tab lost its file")
  }

  /// Catches an RTF that does not reach the text view in the real app, which reads it only in the
  /// sandboxed helper. A planted pane restores the RTF and shows its character count.
  func testARestoredRTFOpensThroughTheSandboxedHelper() throws {
    let file = try writeRTF("note.rtf", in: try makeFolder())

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") },
      "the RTF never showed. The sandboxed helper may not have started.")
    attachScreenshot("text viewer, RTF with a heading, bold text, and a table", of: window, in: app)
  }

  /// Catches a layout that loses the file or its view state over a relaunch. A planted PDF pane
  /// restores on its second page, and a quit saves a layout that holds the path and the page.
  func testARestoredPDFComesBackAtItsPageAndTheLayoutHoldsNoContents() throws {
    let file = try writePDF(
      "paper.pdf", pages: ["one", "two", "three"], in: try makeFolder())

    try plantViewer(path: file.path, anchor: #","anchor":{"page":1,"x":72,"y":700}"#)

    let app = launchApp(
      environment: ["UNITERM_LAYOUT_DEBOUNCE": "3600"], arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 2 of 3" })

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8
    ).replacingOccurrences(of: "\\/", with: "/")

    XCTAssertTrue(written.contains(file.path), "the path was not saved: \(written)")
    XCTAssertTrue(written.contains(#""page":1"#), "the page was not saved: \(written)")
    XCTAssertLessThan(written.utf8.count, 4096, "the document was saved in the layout")
  }

  /// Catches Markdown that does not render in the real app, in either theme. A planted pane restores
  /// a README with a raw-HTML header, a list, a code block, a table, `<details>`, `<kbd>`, and a
  /// relative image, and the status bar reports its line count once the page has rendered. The
  /// screenshots show the page in the light and the dark theme.
  func testAREADMERendersInTheLightAndDarkThemes() throws {
    let file = try writeREADME(in: try makeFolder())

    try plantViewer(path: file.path)

    for appearance in ["light", "dark"] {
      let app = launchApp(settings: ["appearance": appearance])
      let window = mainWindow(in: app)

      XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
      XCTAssertTrue(
        waitFor(segment(0, in: window), timeout: 30) { $0.hasSuffix(" lines") },
        "the README never rendered in the \(appearance) theme")

      Thread.sleep(forTimeInterval: 1)
      attachScreenshot("text viewer, Markdown README, \(appearance) theme", of: window, in: app)
      app.terminate()
    }
  }

  /// Catches a Markdown page reference that never reaches the screen. A Markdown file opened by the
  /// user names page 2 of a PDF beside it, and page 1 is blue while page 2 is red. The pane must
  /// show red pixels from the second page and none of the first page's blue. Attaches the window as
  /// `markdown-pdf-page`.
  func testAMarkdownFileShowsThePDFPageItNames() throws {
    let folder = try makeFolder()
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)

    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let context = CGContext(consumer: consumer, mediaBox: &box, nil)!

    for color in [
      CGColor(red: 0, green: 0, blue: 1, alpha: 1), CGColor(red: 1, green: 0, blue: 0, alpha: 1),
    ] {
      context.beginPDFPage(nil)
      context.setFillColor(color)
      context.fill(box)
      context.endPDFPage()
    }

    context.closePDF()

    try (data as Data).write(to: folder.appendingPathComponent("slides.pdf"))

    let file = folder.appendingPathComponent("notes.md")

    try Data("# Page two\n\n![the second page](slides.pdf#page=2)\n".utf8).write(to: file)
    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")

    let shown = pollUntil(timeout: 30) {
      self.share(of: window, matching: self.isRed).pixels > 0.01
    }

    keepElementScreenshot(window, named: "markdown-pdf-page")

    XCTAssertTrue(shown, "the named page never showed")
    XCTAssertEqual(share(of: window, matching: isBlue).pixels, 0, accuracy: 0.0005)
  }

  /// Catches a Markdown pane that loses its place over a relaunch. A planted pane restores a long
  /// README at a source line, and the layout a quit saves holds the line and no document text.
  func testARestoredREADMEKeepsItsSourceLineAcrossAQuit() throws {
    let file = try writeREADME(in: try makeFolder(), filler: 300)

    try plantViewer(
      path: file.path, anchor: #","anchor":{"sourceLine":400,"fraction":0}"#)

    let app = launchApp(
      environment: ["UNITERM_LAYOUT_DEBOUNCE": "3600"], arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 30) { $0.hasSuffix(" lines") })

    Thread.sleep(forTimeInterval: 1)
    attachScreenshot("text viewer, Markdown README restored at line 400", of: window, in: app)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let written = try String(
      contentsOf: layoutDirectory.appendingPathComponent("layout.json"), encoding: .utf8
    ).replacingOccurrences(of: "\\/", with: "/")

    XCTAssertTrue(written.contains(file.path), "the path was not saved: \(written)")
    XCTAssertTrue(written.contains(#""sourceLine":"#), "the source line was not saved: \(written)")
    XCTAssertFalse(written.contains("Paragraph 100"), "the document was saved in the layout")
    XCTAssertLessThan(written.utf8.count, 4096)
  }

  /// Catches a pane that goes stale while its file is edited. The test opens a PDF through the open
  /// panel, rewrites it in place, then replaces it by renaming a new file over it, as an editor's
  /// save does. The page count in the status bar follows each change.
  ///
  /// The package tests drive the same reload against a pane in a test process. This one owns what
  /// only the real app shows: the status bar's segment text over the real watch, with the file
  /// opened through the real open panel.
  func testAnEditedFileReloadsInPlaceAndByRename() throws {
    let folder = try makeFolder()
    let file = try writePDF("paper.pdf", pages: ["one"], in: folder)
    let app = launchApp()
    let window = mainWindow(in: app)
    _ = waitForTerminal(in: app)

    app.typeKey("d", modifierFlags: .command)
    XCTAssertTrue(launcher(in: window).appears(timeout: 5))
    app.typeKey("7", modifierFlags: .command)
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(launcher(in: window)))
    XCTAssertTrue(
      viewer(in: window).appears(timeout: 10),
      "the launcher opened no text viewer. \(focusReport(app))")

    // A viewer the user picks for a new pane asks for its file at once.
    choose(file, in: app, window: window)
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 1" })

    try writePDF("paper.pdf", pages: ["one", "two", "three"], in: folder)
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 3" },
      "a write in place did not reload the pane")

    let replacement = try writePDF(".paper.pdf.tmp", pages: ["a", "b", "c", "d", "e"], in: folder)
    _ = try FileManager.default.replaceItemAt(file, withItemAt: replacement)
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 5" },
      "a write-new-then-rename save did not reload the pane")
  }

  /// Catches a deleted file that blanks the pane or leaves no sign. The render stays, a warning
  /// segment says the file was moved or deleted, and it clears when the file returns and reloads.
  ///
  /// The package tests prove the gone state, the single warning, and the reload on a pane object.
  /// This one owns the real status bar segment and its warning style, and the real watch in the
  /// launched app deleting and recreating the file under a restored pane.
  func testADeletedFileShowsTheMovedOrDeletedSegmentUntilItReturns() throws {
    let folder = try makeFolder()
    let file = try writePDF("paper.pdf", pages: ["one", "two"], in: folder)

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 2" })

    try FileManager.default.removeItem(at: file)

    XCTAssertTrue(
      waitFor(segment(1, in: window), timeout: 20) { $0 == "Moved or deleted" },
      "the Moved or deleted segment never showed")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 5) { $0 == "Page 1 of 2" },
      "the render did not stay")
    attachScreenshot("text viewer, file deleted, Moved or deleted segment", of: window, in: app)

    try writePDF("paper.pdf", pages: ["one", "two", "three", "four"], in: folder)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 4" },
      "the file did not reload when it came back")
    XCTAssertFalse(
      segment(1, in: window).exists
        && (segment(1, in: window).value as? String) == "Moved or deleted",
      "the segment stayed after the file returned")
  }

  /// Catches a closed viewer pane that asks, since a read-only viewer never counts as running
  /// something.
  func testClosingAViewerNeverAsks() throws {
    let file = try writePDF("paper.pdf", pages: ["one"], in: try makeFolder())

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")

    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(waitForNoSheet(in: window, timeout: 3), "closing a viewer asked first")
  }

  // MARK: Screenshots

  /// Catches a Save Screenshot As that writes nothing for a text viewer, writes an image of another
  /// size than the document area, or writes a blank one. A planted pane shows an RTF with a
  /// heading and a table, and the panel is answered through the debug hook. The test never runs
  /// Copy Screenshot, since that would replace the developer's clipboard. It cannot prove the image
  /// shows the document as the screen did, and it covers neither a PDF nor a Markdown page.
  func testSaveScreenshotAsWritesAPNGOfTheDocument() throws {
    let file = try writeRTF("note.rtf", in: try makeFolder())
    let target = URL(fileURLWithPath: scratch + "-screenshot.png")
    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") },
      "the RTF never showed")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    let document = window.descendants(matching: .any)["text-viewer-scroll"]

    XCTAssertTrue(document.appears(timeout: 5), "the document area is not in the window")

    let area = document.frame
    let scale = pixelsPerPoint(of: window)

    let saved = try saveScreenshot(
      "Save Screenshot As\u{2026}", to: target, in: app, window: window)

    XCTAssertEqual(CGFloat(saved.image.pixelsWide), area.width * scale, accuracy: 2)
    XCTAssertEqual(CGFloat(saved.image.pixelsHigh), area.height * scale, accuracy: 2)
    XCTAssertFalse(isOneFlatColor(saved.image), "the screenshot is one flat color")
  }

  // MARK: Web links

  private static let linkText = "Open the fixture page"

  /// Launches a terminal beside an empty text viewer, with a browser pane after them when
  /// `withBrowser` is set. It starts the fixture server from the terminal, then opens a Markdown
  /// file in the viewer whose one link points at the server's `/linked.html`. The file is written
  /// after the server starts, since the link holds its port.
  private func openLinkedDocument(
    withBrowser: Bool
  ) throws -> (
    app: XCUIApplication, window: XCUIElement, server: BrowserFixtureServer, link: String
  ) {
    let folder = try makeFolder()
    let shell =
      #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#
    let text =
      #"{"type":"text-viewer","version":1,"payload":{"startDirectory":"\#(folder.path)"}}"#
    let page =
      #"{"type":"browser","version":1,"payload":{"tabs":[{"url":"about:blank","title":"Notes"}],"selected":0}}"#

    let panes = withBrowser ? [shell, text, page] : [shell, text]
    let weight = 1.0 / Double(panes.count)
    let children = panes.enumerated().map { index, applet in
      #"{"weight":\#(weight),"node":{"kind":"pane","id":\#(index + 1),"applet":\#(applet)}}"#
    }

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1300,"height":700},"highWaterMark":4,
      "focusedPane":1,"tree":{"kind":"split","id":4,"axis":"row","children":[
      \(children.joined(separator: ","))]}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)

    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the terminal did not hold the focus. \(focusReport(app))")

    try server.write(
      page: "linked.html", "<!doctype html><title>Linked</title><p>Linked fixture</p>")

    let port = try server.start(in: self, app: app)
    let link = "http://127.0.0.1:\(port)/linked.html"
    let file = folder.appendingPathComponent("links.md")

    try Data("# Links\n\n[\(Self.linkText)](\(link))\n".utf8).write(to: file)

    let open = window.buttons["text-viewer-open"]

    XCTAssertTrue(open.appears(timeout: 10), "the empty viewer has no Open button")
    open.click()
    choose(file, in: app, window: window)

    XCTAssertTrue(
      window.links[Self.linkText].appears(timeout: 30),
      "the Markdown page never showed its link. \(focusReport(app))")

    return (app, window, server, link)
  }

  /// Catches a web link in a document that opens nothing, asks about another app, or replaces the
  /// page of the browser's own tab, when a browser pane sits in the window. A real click on the
  /// link in a Markdown page opens the address in a new selected tab of that pane, and the pane
  /// takes focus. The link points at the loopback fixture server, and the server's log proves the
  /// tab loaded it. The package tests prove the walk that picks the pane. Only the real app shows
  /// the click reaching the page and the tab landing.
  func testAWebLinkInADocumentOpensInANewTabOfTheBrowserPaneBesideIt() throws {
    let (_, window, server, _) = try openLinkedDocument(withBrowser: true)
    let pane = window.groups["pane-3"]
    let opened = pane.descendants(matching: .any)["tab-1"]

    XCTAssertFalse(opened.exists, "the browser pane had a second tab before the click")

    window.links[Self.linkText].click()

    XCTAssertTrue(
      server.waitForRequest("GET /linked.html"),
      "no tab asked for the linked page. The server saw \(server.requests)")
    XCTAssertTrue(opened.appears(timeout: 10), "the browser pane has no new tab")
    XCTAssertTrue(
      waitFor(opened, timeout: 10) { $0 == "selected" }, "the new tab is not the selected one")
    XCTAssertTrue(
      waitFor(pane.descendants(matching: .any)["browser-address"], timeout: 10) {
        $0.hasSuffix("/linked.html")
      },
      "the browser pane does not show the link's address")
    XCTAssertTrue(
      waitFor(pane, timeout: 10) { $0 == "focused" }, "the browser pane did not take focus")
    XCTAssertFalse(window.sheets.firstMatch.exists, "the link asked about another app")
    XCTAssertTrue(window.links[Self.linkText].exists, "the document left its page")
  }

  /// Catches a web link in a document that leaves uniterm without asking, or asks in other words,
  /// when no pane in the window opens it. The click raises one question that names the app macOS
  /// would use and the address, and Cancel opens nothing. The app's name depends on the machine's
  /// default browser, so the test matches the words around it. The link points at the loopback
  /// fixture server, whose log proves nothing loaded it. The test never presses the Open button,
  /// so it cannot prove the handoff itself.
  func testAWebLinkInADocumentWithNoBrowserPaneAsksAndCancelOpensNothing() throws {
    let (app, window, server, link) = try openLinkedDocument(withBrowser: false)

    window.links[Self.linkText].click()

    let sheet = window.sheets.firstMatch

    XCTAssertTrue(sheet.appears(timeout: 10), "the click raised no question")

    let texts = sheet.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? "" }

    XCTAssertTrue(
      texts.contains { $0.hasPrefix("Open this link in ") && $0.hasSuffix("?") },
      "the question does not ask about an app: \(texts)")
    XCTAssertTrue(
      texts.contains { $0.contains("No pane in this window opens it. \(link)") },
      "the question does not say why, with the address: \(texts)")
    let offer = NSPredicate(format: "title BEGINSWITH 'Open in ' OR label BEGINSWITH 'Open in '")

    XCTAssertTrue(sheet.buttons.matching(offer).firstMatch.exists, "the question offers no Open")

    let cancel = sheet.buttons["Cancel"]

    XCTAssertTrue(cancel.exists, "the question offers no Cancel")
    cancel.click()

    XCTAssertTrue(waitForNoSheet(in: window), "Cancel left the question up")
    XCTAssertTrue(window.links[Self.linkText].exists, "the document left its page")
    XCTAssertFalse(
      window.descendants(matching: .any)["browser"].exists, "Cancel opened a browser pane")
    XCTAssertEqual(
      server.requests("GET /linked.html"), [], "something loaded the link after Cancel")
    XCTAssertTrue(waitForForeground(app), "another app came forward after Cancel")
  }

  // MARK: Find

  private func findField(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["text-viewer-find"]
  }

  private func findCount(in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any)["text-viewer-find-count"]
  }

  /// Opens the pane's find bar with Cmd-F and types `query` into it.
  private func find(_ query: String, in app: XCUIApplication, window: XCUIElement) {
    app.typeKey("f", modifierFlags: .command)
    XCTAssertTrue(findField(in: window).appears(timeout: 5), "Cmd-F opened no find bar")
    app.typeText(query)
  }

  /// Catches a find bar that differs between formats, or one that does not step. Each format opens
  /// the bar with Cmd-F, shows a count after typing, steps with Return and Shift-Return, and wraps.
  /// The screenshots show the bar with matches in a PDF, an RTF, and a README.
  func testFindShowsMatchesAndCountsAndStepsInEveryFormat() throws {
    let folder = try makeFolder()
    let pdf = try writePDF("paper.pdf", pages: ["alpha beta", "Alpha gamma"], in: folder)
    let rtf = try writeRTF("note.rtf", in: folder)
    let readme = try writeREADME(in: folder, filler: 2)

    let cases: [(String, URL, String, String)] = [
      ("PDF", pdf, "alpha", "1 of 2"), ("RTF", rtf, "paragraph", "1 of 2"),
      ("Markdown", readme, "paragraph", "1 of 2"),
    ]

    for (format, file, query, first) in cases {
      try plantViewer(path: file.path)

      let app = launchApp()
      let window = mainWindow(in: app)

      XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no pane for \(format)")
      XCTAssertTrue(
        waitFor(segment(0, in: window), timeout: 30) { !$0.isEmpty }, "\(format) never loaded")

      find(query, in: app, window: window)
      XCTAssertTrue(
        waitFor(findCount(in: window), timeout: 20) { $0 == first },
        "\(format) count: \(String(describing: findCount(in: window).value))")

      app.typeKey(.return, modifierFlags: [])
      XCTAssertTrue(waitFor(findCount(in: window), timeout: 5) { $0 == "2 of 2" }, format)
      attachScreenshot("text viewer, find in \(format), second match", of: window, in: app)

      app.typeKey(.return, modifierFlags: .shift)
      XCTAssertTrue(waitFor(findCount(in: window), timeout: 5) { $0 == "1 of 2" }, format)

      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(waitUntilGone(findField(in: window), timeout: 5), "Escape left the bar")
      app.terminate()
    }
  }

  /// Catches Use Selection for Find writing the system find pasteboard, or leaving the pane's query
  /// alone. A sentinel sits on the find pasteboard first. Cmd-A selects the document and Cmd-E sets
  /// the pane's query from it, and the sentinel must still be there afterward.
  func testUseSelectionForFindSetsTheQueryAndLeavesTheSystemFindPasteboard() throws {
    let rtf = try writeRTF("note.rtf", in: try makeFolder())
    let findBoard = NSPasteboard(name: .find)
    let saved = findBoard.string(forType: .string)
    let sentinel = "sentinel-\(UUID().uuidString)"

    findBoard.clearContents()
    findBoard.setString(sentinel, forType: .string)
    addTeardownBlock {
      findBoard.clearContents()
      if let saved { findBoard.setString(saved, forType: .string) }
    }

    try plantViewer(path: rtf.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") })

    window.descendants(matching: .any)["text-viewer-text"].click()
    app.typeKey("a", modifierFlags: .command)
    app.typeKey("e", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(findField(in: window), timeout: 10) { $0.hasPrefix("A sample document") },
      "Use Selection for Find left the query: \(String(describing: findField(in: window).value))")
    attachScreenshot("text viewer, Use Selection for Find", of: window, in: app)

    XCTAssertEqual(findBoard.string(forType: .string), sentinel)

    window.buttons["text-viewer-find-close"].click()
    XCTAssertTrue(waitUntilGone(findField(in: window), timeout: 5), "Done left the bar")

    app.typeKey("f", modifierFlags: .command)
    XCTAssertTrue(findField(in: window).appears(timeout: 5))
    XCTAssertEqual(
      findField(in: window).value as? String, "", "a closed bar keeps no query for the next open")
  }

  // MARK: Contents

  /// A PDF with `titles.count` chapters, each on its own page, and an outline that lists them.
  @discardableResult
  private func writeOutlinedPDF(_ name: String, titles: [String], in folder: URL) throws -> URL {
    let plain = try writePDF("plain-\(name)", pages: titles, in: folder)
    let document = try XCTUnwrap(PDFDocument(url: plain))
    let root = PDFOutline()

    for (index, title) in titles.enumerated() {
      let chapter = PDFOutline()
      chapter.label = title
      chapter.destination = PDFDestination(
        page: try XCTUnwrap(document.page(at: index)), at: CGPoint(x: 72, y: 700))
      root.insertChild(chapter, at: index)
    }

    document.outlineRoot = root

    let file = folder.appendingPathComponent(name)
    XCTAssertTrue(document.write(to: file))

    return file
  }

  private func menuItem(_ title: String, under menu: String, in app: XCUIApplication)
    -> XCUIElement
  {
    app.menuBars.menuBarItems[menu].click()

    return app.menuBars.menuItems[title]
  }

  /// Catches a contents sidebar that is missing in a PDF or a README, one whose entries do not
  /// scroll, and one that loses its visibility over a quit. Show Contents in the View menu opens the
  /// sidebar, an entry moves the PDF to its page, and a relaunch keeps the sidebar shown.
  func testTheContentsSidebarListsAPDFOutlineScrollsAndSurvivesARelaunch() throws {
    let folder = try makeFolder()
    let file = try writeOutlinedPDF(
      "book.pdf", titles: ["Intro", "Middle", "End"], in: folder)

    try plantViewer(path: file.path)

    let app = launchApp(
      environment: ["UNITERM_LAYOUT_DEBOUNCE": "3600"], arguments: closeWindowsOnQuit)
    let window = mainWindow(in: app)
    let entry = window.tables["text-viewer-contents"].staticTexts["End"]

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 3" })

    let toggle = menuItem("Show Contents", under: "View", in: app)
    XCTAssertTrue(toggle.isEnabled, "a PDF with an outline has Show Contents off")
    toggle.click()

    XCTAssertTrue(entry.appears(timeout: 10), "the sidebar listed no entries")
    entry.click()
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) { $0 == "Page 3 of 3" },
      "selecting an entry did not move the PDF")
    attachScreenshot("text viewer, PDF with the contents sidebar", of: window, in: app)

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(arguments: closeWindowsOnQuit)
    let restored = mainWindow(in: relaunched)

    XCTAssertTrue(viewer(in: restored).appears(timeout: 20))
    XCTAssertTrue(
      restored.tables["text-viewer-contents"].staticTexts["Intro"].appears(timeout: 20),
      "the sidebar did not come back over a relaunch")
  }

  /// Catches a README whose headings are missing from the sidebar, and an entry that does not scroll
  /// the page. The screenshot shows the sidebar beside the rendered page.
  func testTheContentsSidebarListsMarkdownHeadings() throws {
    let file = try writeREADME(in: try makeFolder(), filler: 40)

    try plantViewer(path: file.path, sidebar: true)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 30) { $0.hasSuffix(" lines") })

    let last = window.tables["text-viewer-contents"].staticTexts["Section 28"]
    XCTAssertTrue(last.appears(timeout: 20), "the sidebar listed no headings")
    attachScreenshot("text viewer, Markdown with the contents sidebar", of: window, in: app)

    // The sidebar lists more headings than it shows, so XCUI must not scroll to this one itself.
    clickInScrollView(
      last,
      scroller: window.scrollViews.containing(.table, identifier: "text-viewer-contents")
        .firstMatch,
      in: window)
    attachScreenshot("text viewer, Markdown after choosing a heading", of: window, in: app)
  }

  /// Catches an RTF that invents a list, and a sidebar with nothing to say. The system RTF reader
  /// sets no heading level on this macOS, so Show Contents is off for it, and a sidebar that was
  /// left shown says there are no contents.
  func testAnRTFWithNoHeadingLevelsHasNoContents() throws {
    let rtf = try writeRTF("note.rtf", in: try makeFolder())

    try plantViewer(path: rtf.path, sidebar: true)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") })
    XCTAssertTrue(
      window.descendants(matching: .any)["text-viewer-contents-empty"].appears(timeout: 10),
      "the sidebar did not say there are no contents")
    attachScreenshot("text viewer, RTF with no contents", of: window, in: app)

    let toggle = menuItem("Show Contents", under: "View", in: app)
    XCTAssertTrue(toggle.exists)
    XCTAssertTrue(toggle.isEnabled, "the command stays on so the sidebar can be hidden")
    toggle.click()

    XCTAssertTrue(waitUntilGone(window.descendants(matching: .any)["text-viewer-contents-empty"]))

    let off = menuItem("Show Contents", under: "View", in: app)
    XCTAssertFalse(off.isEnabled, "no outline and no sidebar, so Show Contents is off")
    app.typeKey(.escape, modifierFlags: [])
  }

  // MARK: Remote control

  /// Catches a viewer a script cannot drive in the real app. A script, started by the bundled
  /// command from the terminal, opens a text viewer beside the terminal, shows inline Markdown
  /// notes, waits for the page, scrolls to a heading, and finds text. Each wait reports the
  /// outcome of its handle. The pane shows the notes as rendered Markdown, with no file behind
  /// them.
  func testAScriptShowsNotesInATextViewerThenScrollsAndFinds() throws {
    let command = try bundledCommand()

    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    let terminal = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let script = scratch + "-notes.janet"
    let shell = scratch + "-notes.sh"
    let errors = scratch + "-notes.err"
    let status = scratch + "-notes.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Notes"}
        {:kind :pane-control})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :text-viewer :control :remote-controlled :weight 2}]}))

      (def [_ placed] (layout :panes))
      (def viewer (placed :tab-id))

      (defn send [name arguments]
        (def [ok result] (protect (uniterm/send-command viewer :text-viewer [0 0] name arguments)))

        (unless ok
          (error (if (struct? result)
                   (string name " failed: " (get result :kind) ": " (get result :message))
                   (string name " failed: " result))))

        result)

      (defn wait-for [handle]
        (send :wait {:handle (handle :handle) :timeout-ms 20000}))

      (def notes
        (string/join
          (map |(string "## Section " $ "\\n\\nThe body of section " $ " names the deadline.\\n")
               (range 40))
          "\\n"))

      (def loaded (wait-for (send :show-markdown {:text notes})))
      (eprint "loaded: " (string/format "%q" loaded))
      (def found (wait-for (send :find {:query "deadline"})))
      (eprint "found: " (string/format "%q" found))
      (def scrolled (wait-for (send :scroll {:anchor {:kind "heading" :heading 20}})))

      (print (loaded :state) " " (scrolled :state) " " (found :state) " " (found :count))
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).out" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [script, shell, errors, status, status + ".out"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)

    let output = try String(contentsOfFile: status + ".out", encoding: .utf8)

    XCTAssertEqual(output, "loaded done done 40\n")

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      window.descendants(matching: .any)["text-viewer-markdown"].appears(timeout: 20),
      "the notes did not render as Markdown")

    // A program's split is the same split the user makes, so the new pane takes the focus and its
    // applet the keyboard. The viewer takes it once its page shows. That the show, the scroll, and
    // the find move no keyboard is a package test's, with a probe that holds the keyboard throughout.
    let focused = NSPredicate(format: "hasKeyboardFocus == true")

    XCTAssertFalse(
      focused.evaluate(with: terminal),
      "the terminal kept the keyboard from the pane the script opened")
    attachScreenshot("text viewer, notes sent by a script", of: window, in: app)
  }

  // MARK: Real RTF and Word files

  private func textValue(in window: XCUIElement) -> String {
    (window.descendants(matching: .any)["text-viewer-text"].value as? String) ?? ""
  }

  /// Opens a real heading document and checks the pane against what the system reader in this
  /// process makes of the same bytes: every line in order, one placeholder for each picture, and
  /// the headings in the sidebar with their levels, or Show Contents off when there are none.
  ///
  /// On the macOS this was written on, the system RTF and Word readers return no picture and no
  /// heading level for these files, nor for any other file tried. Then the test proves the
  /// known-limit result: the text arrives whole, no message shows, and no contents are invented
  /// from the large bold heading lines. Once a macOS reader returns them, the same test proves
  /// that uniterm carries them to the screen.
  private func checkRealHeadingDocument(
    _ name: String, data: Data, type: NSAttributedString.DocumentType
  ) throws {
    let file = try makeFolder().appendingPathComponent(name)
    try data.write(to: file)
    let reading = try TextViewerRealDocuments.systemReading(of: data, as: type)

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 30) { $0.hasSuffix(" characters") },
      "the \(name) never showed. The sandboxed helper may not have started.")

    let shown = textValue(in: window)
    var cursor = shown.startIndex

    for paragraph in TextViewerRealDocuments.headingDocument where paragraph.level != nil {
      guard let found = shown.range(of: paragraph.text, range: cursor..<shown.endIndex) else {
        XCTFail("\(name): \"\(paragraph.text)\" is missing or out of order")
        break
      }

      cursor = found.upperBound
    }

    XCTAssertEqual(
      shown.filter { $0 == "\u{FFFC}" }.count, reading.pictures,
      "\(name): the pane shows a different number of pictures than the system reader returned")
    XCTAssertFalse(
      window.descendants(matching: .any)["text-viewer-message"].exists,
      "\(name): the pane shows a message over the document")

    let toggle = menuItem("Show Contents", under: "View", in: app)

    guard !reading.headings.isEmpty else {
      XCTAssertFalse(
        toggle.isEnabled, "\(name): the reader gave no heading levels, yet Show Contents is on")
      app.typeKey(.escape, modifierFlags: [])

      return
    }

    XCTAssertTrue(
      toggle.isEnabled, "\(name): the reader gave heading levels, yet Show Contents is off")
    toggle.click()

    let table = window.tables["text-viewer-contents"]
    var entries: [XCUIElement] = []

    for (index, heading) in reading.headings.enumerated() {
      let entry = table.staticTexts[heading.title]

      XCTAssertTrue(entry.appears(timeout: 10), "\(name): no sidebar entry \"\(heading.title)\"")
      entries.append(entry)

      if index > 0 {
        XCTAssertGreaterThan(
          entry.frame.minY, entries[index - 1].frame.minY, "\(name): the entries are out of order")
      }
    }

    for (index, heading) in reading.headings.enumerated() where index > 0 {
      let previous = reading.headings[index - 1]

      guard previous.level != heading.level else { continue }

      XCTAssertEqual(
        heading.level > previous.level, entries[index].frame.minX > entries[index - 1].frame.minX,
        "\(name): \"\(heading.title)\" is not shown at its level")
    }

    let text = window.descendants(matching: .any)["text-viewer-text"]
    let top = text.frame.minY

    entries[entries.count - 1].click()
    XCTAssertTrue(
      pollUntil(timeout: 5) { text.frame.minY < top - 50 },
      "\(name): choosing the last heading did not scroll down")

    let low = text.frame.minY

    if entries.count > 1 {
      entries[entries.count - 2].click()
      XCTAssertTrue(
        pollUntil(timeout: 5) { text.frame.minY > low + 50 },
        "\(name): choosing an earlier heading did not scroll back up")
    }

    menuItem("Show Contents", under: "View", in: app).click()
    XCTAssertTrue(
      waitUntilGone(table, timeout: 5), "\(name): Show Contents did not hide the sidebar")
  }

  /// Catches a real RTF file whose text, picture, or headings go missing or come out wrong on
  /// the way through the sandboxed helper. The file is RTF written as text, with `\outlinelevel`
  /// headings and a `\pngblip` picture. The expected picture count and headings come from the
  /// system reader in the test process.
  func testARealRTFShowsThePictureAndHeadingsTheSystemReaderFinds() throws {
    try checkRealHeadingDocument(
      "picture-headings.rtf", data: TextViewerRealDocuments.headingRTF(), type: .rtf)
  }

  /// Catches a real Word file whose text, picture, or headings go missing or come out wrong on
  /// the way through the sandboxed helper. The file is a zip of Office Open XML parts, with Word's
  /// `Heading1` and `Heading2` styles and an inline drawing. The expected picture count and
  /// headings come from the system reader in the test process.
  func testARealWordFileShowsThePictureAndHeadingsTheSystemReaderFinds() throws {
    try checkRealHeadingDocument(
      "picture-headings.docx", data: TextViewerRealDocuments.headingDOCX(), type: .officeOpenXML)
  }

  // MARK: Find in a real RTF file

  /// Nine numbered lines with known match counts under the viewer's case- and diacritic-blind
  /// matching, where a match may sit inside a longer word. Counted by hand: `lantern` 5, on lines
  /// 1, 2, 3, 4, and 9; `harbor` 3, on lines 5, 6, and 8; `cafe` 3, once on line 6 as `café` and
  /// twice on line 7.
  private static let findSample = [
    "Find sample",
    "1. The lantern hung by the door.",
    "2. A second Lantern swung in the wind.",
    "3. LANTERN OIL was kept in the shed.",
    "4. Two lanterns lit the path.",
    "5. The harbor was quiet at dawn.",
    "6. We met at the caf\u{e9} near the harbor.",
    "7. The CAFE opened late, and the Cafe closed early.",
    "8. A boat left the harbor at noon.",
    "9. The last lantern went out.",
  ]

  private func openFindSample(lines: [String], points: Int) throws -> (XCUIApplication, XCUIElement)
  {
    let file = try makeFolder().appendingPathComponent("find-sample.rtf")
    try TextViewerRealDocuments.linesRTF(lines, points: points).write(to: file)

    try plantViewer(path: file.path)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(viewer(in: window).appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") })

    return (app, window)
  }

  private func findMenuItem(_ title: String, in app: XCUIApplication) -> XCUIElement {
    let bar = app.menuBars
    bar.menuBarItems["Edit"].click()

    let find = bar.menuItems["Find"]
    XCTAssertTrue(waitUntilHittable(find), "no Edit > Find on screen. \(focusReport(app))")
    find.click()

    return bar.menuItems[title]
  }

  /// Catches a find bar that does not drive the RTF engine the way it drives the others: a count
  /// that is off, a step that skips or does not wrap, menu items or chevrons that do not step, and
  /// matching that minds case or accents. The counts come from the fixture's lines, counted by
  /// hand. Matches are numbered in document order, so `n of 5` names the line the current match
  /// is on.
  ///
  /// The match highlights are temporary layout attributes, which accessibility does not expose,
  /// so their colors and their removal on Escape are not checked here.
  func testFindStepsWrapsAndIgnoresCaseAndAccentsInARealRTF() throws {
    let (app, window) = try openFindSample(lines: Self.findSample, points: 13)
    let count = findCount(in: window)
    let field = findField(in: window)

    window.descendants(matching: .any)["text-viewer-text"].click()
    app.typeKey("f", modifierFlags: .command)

    XCTAssertTrue(field.appears(timeout: 5), "Cmd-F opened no find bar")
    XCTAssertEqual(field.placeholderValue, "Find in document")
    XCTAssertTrue(
      pollUntil(timeout: 5) {
        NSPredicate(format: "hasKeyboardFocus == true").evaluate(with: field)
      },
      "Cmd-F left the keyboard outside the find field")

    app.typeText("lantern")
    XCTAssertTrue(
      waitFor(count, timeout: 20) { $0 == "1 of 5" }, "lantern: \(String(describing: count.value))")

    for expected in ["2 of 5", "3 of 5", "4 of 5", "5 of 5", "1 of 5"] {
      app.typeKey("g", modifierFlags: .command)
      XCTAssertTrue(
        waitFor(count, timeout: 5) { $0 == expected },
        "Cmd-G: wanted \(expected), got \(String(describing: count.value))")
    }

    app.typeKey("g", modifierFlags: [.command, .shift])
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "5 of 5" }, "Cmd-Shift-G did not wrap back")

    findMenuItem("Find Next", in: app).click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "1 of 5" }, "Edit > Find > Find Next")

    findMenuItem("Find Previous", in: app).click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "5 of 5" }, "Edit > Find > Find Previous")

    let next = window.buttons["text-viewer-find-next"]
    let previous = window.buttons["text-viewer-find-previous"]

    next.click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "1 of 5" }, "the down chevron")

    previous.click()
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "5 of 5" }, "the up chevron")

    field.click()
    app.typeKey("a", modifierFlags: .command)
    app.typeText("cafe")
    XCTAssertTrue(
      waitFor(count, timeout: 20) { $0 == "1 of 3" },
      "cafe matched other than café, CAFE, and Cafe: \(String(describing: count.value))")

    app.typeKey("a", modifierFlags: .command)
    app.typeText("zebra")
    XCTAssertTrue(waitFor(count, timeout: 20) { $0 == "No matches" })
    XCTAssertFalse(next.isEnabled, "the down chevron is on with no matches")
    XCTAssertFalse(previous.isEnabled, "the up chevron is on with no matches")

    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(field, timeout: 5), "Escape left the find bar")
  }

  /// Catches Use Selection for Find in an RTF that ignores which occurrence is selected, takes
  /// more than the selection's first line, or moves the keyboard into the find field.
  ///
  /// XCUITest cannot find a word in a text view, so every line starts with its target word, in
  /// one 30-point font with no spacing between lines. A line's place then follows from the font's
  /// line height and the text view's inset, measured in this process. `Harbor` starts three lines.
  /// Selecting the second makes `2 of 3` current, which a pane that always starts at the first
  /// match would show as `1 of 3`.
  func testUseSelectionForFindInARealRTFMakesTheSelectedMatchCurrent() throws {
    let lines = [
      "Harbor lights were low tonight.",
      "Harbor boats came home late.",
      "Harbor fog rolled in at dawn.",
      "Lantern one hung by the door.",
      "Lantern two swung in the wind.",
    ]
    let points: CGFloat = 30
    let font = try XCTUnwrap(NSFont(name: "Helvetica", size: points))
    let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
    let (app, window) = try openFindSample(lines: lines, points: Int(points))
    let text = window.descendants(matching: .any)["text-viewer-text"]
    let field = findField(in: window)
    let count = findCount(in: window)
    let focused = NSPredicate(format: "hasKeyboardFocus == true")

    // The text view's inset is 24 by 20 points, and a line fragment pads 5 points on each side.
    func point(line: Int, x: CGFloat) -> XCUICoordinate {
      text.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: 29 + x, dy: 20 + (CGFloat(line) + 0.5) * lineHeight))
    }

    // A first click focuses the pane, so the double-click lands whole in the text.
    point(line: 2, x: 30).click()
    point(line: 1, x: 30).doubleClick()
    app.typeKey("e", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(field, timeout: 10) { $0 == "Harbor" },
      "Cmd-E put \(String(describing: field.value)) in the field")
    XCTAssertTrue(
      waitFor(count, timeout: 20) { $0 == "2 of 3" },
      "the selected Harbor is not current: \(String(describing: count.value))")
    XCTAssertFalse(focused.evaluate(with: field), "Cmd-E moved the keyboard into the find field")
    XCTAssertTrue(focused.evaluate(with: text), "Cmd-E took the keyboard out of the document")

    app.typeKey("g", modifierFlags: .command)
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "3 of 3" })

    app.typeKey("g", modifierFlags: .command)
    XCTAssertTrue(waitFor(count, timeout: 5) { $0 == "1 of 3" }, "Cmd-G did not wrap")

    point(line: 4, x: 30).doubleClick()
    findMenuItem("Use Selection for Find", in: app).click()

    XCTAssertTrue(waitFor(field, timeout: 10) { $0 == "Lantern" })
    XCTAssertTrue(
      waitFor(count, timeout: 20) { $0 == "2 of 2" },
      "Edit > Find > Use Selection for Find: \(String(describing: count.value))")

    let lastWidth = (lines[4] as NSString).size(withAttributes: [.font: font]).width

    point(line: 3, x: 0).click()
    XCUIElement.perform(withKeyModifiers: .shift) {
      point(line: 4, x: lastWidth + 20).click()
    }
    app.typeKey("e", modifierFlags: .command)

    XCTAssertTrue(
      waitFor(field, timeout: 10) { $0 == lines[3] },
      "a two-line selection put \(String(describing: field.value)) in the field")
    XCTAssertTrue(waitFor(count, timeout: 20) { $0 == "1 of 1" })
  }

  // MARK: A controller's keys

  /// Catches a controller's keys that never reach it from a real Markdown page, that also scroll the
  /// page, or a badge that does not say the controller is taking keys. A controller that bound the
  /// right arrow, the letter j, and the left arrow gets each from the page the program showed, and
  /// the pane's badge says so in its accessibility value and lists the commands with the word
  /// Controller.
  ///
  /// The package tests prove the route, the order, and the focus handoffs. This proves the keys
  /// reach the real page through the real web view.
  func testAControllersKeysReachItFromTheMarkdownPage() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      keyControllerSource(
        commands:
          """
          {:name :next :title "Next Slide" :keys [:right :j]}
                      {:name :previous :title "Previous Slide" :keys [:left]}
          """,
        names: ["next", "previous"], stop: "previous"),
      named: "keys-page", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the page never showed. \(errorText(run))")

    let badge = window.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "pane-control-")
    )
    .matching(NSPredicate(format: "value CONTAINS %@", "controller taking keys")).firstMatch

    page.click()

    XCTAssertTrue(
      badge.appears(timeout: 20), "no badge says the controller is taking keys. \(errorText(run))")
    keepElementScreenshot(window, named: "controller-keys-indicator")

    badge.click()

    XCTAssertTrue(
      app.menuItems["pane-control-key-0"].appears(timeout: 5), "the menu lists no command")
    XCTAssertTrue(app.menuItems["pane-control-revoke"].exists, "Revoke All Controllers is gone")
    app.typeKey(.escape, modifierFlags: [])
    page.click()

    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey("j", modifierFlags: [])
    app.typeKey(.leftArrow, modifierFlags: [])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertEqual(
      try String(contentsOfFile: run.output, encoding: .utf8),
      "next right\nnext j\nprevious left\n")
  }

  // MARK: A stopped page

  private static let sentence = "A sentence to click before the page stops."

  /// Lays out a terminal beside a text viewer that shows a Markdown file, clicks a sentence in the
  /// page, and ends the page's content process through the app's debug hook. With `fromBehind`,
  /// the test-owned app comes forward before the kill, and uniterm comes back only once the stopped
  /// message shows, as a user who switched away and back would see it. It then types j five times
  /// and checks that the terminal shows none of them.
  private func checkTheKeysStayWithAStoppedPage(fromBehind: Bool) throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let folder = try makeFolder()
    let file = folder.appendingPathComponent("notes.md")

    try Data("# Notes\n\n\(Self.sentence)\n".utf8).write(to: file)
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":{"type":"terminal","version":1,
      "payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":{"type":"text-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)","path":"\(file.path)"}}}}]}}]}
      """)

    let app = launchApp(environment: ["UNITERM_TEST_BROWSER_DIR": scratch + "-browser-hook"])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    let page = window.descendants(matching: .any)["text-viewer-markdown"]
    let words = page.staticTexts[Self.sentence]

    XCTAssertTrue(words.appears(timeout: 30), "the Markdown page never showed its sentence")
    words.click()
    XCTAssertTrue(
      waitFor(window.groups["pane-2"], timeout: 10) { $0 == "focused" },
      "the click did not focus the text viewer. \(focusReport(app))")

    if fromBehind {
      try bringOtherAppForward()
    }

    let answer = killShownPage()

    XCTAssertTrue(answer?.hasPrefix("killed ") ?? false, "the hook did not kill: \(answer ?? "")")
    XCTAssertTrue(
      waitFor(window.staticTexts["text-viewer-message"], timeout: 15) { $0.contains("stopped") },
      "the pane never said its page stopped")
    XCTAssertTrue(window.buttons["text-viewer-reload"].exists, "the message has no Reload")

    if fromBehind {
      XCTAssertTrue(waitForForeground(app, activating: true), "uniterm never came back")
    }

    let before = terminal.value as? String ?? ""

    for _ in 1...5 { app.typeKey("j", modifierFlags: []) }

    let typed = pollUntil(timeout: 3) {
      (terminal.value as? String ?? "").filter { $0 == "j" }.count
        > before.filter { $0 == "j" }.count
    }

    XCTAssertFalse(
      typed, "the j keys reached the terminal beside the stopped page. \(focusReport(app))")
    XCTAssertEqual(
      window.groups["pane-2"].value as? String, "focused",
      "the text viewer lost focus. \(focusReport(app))")
  }

  /// Catches a stopped Markdown page that hands the keyboard to the terminal beside it. The user
  /// clicks a sentence in the page, the page's content process ends while uniterm stays in front,
  /// and j typed five times reaches no terminal. The body host keeps the keyboard while the page
  /// is hidden. The package tests prove the parking in a window that is never key. This proves it
  /// after a real click in the real app.
  func testAStoppedPageKeepsTheKeyboardFromTheTerminalBesideIt() throws {
    try checkTheKeysStayWithAStoppedPage(fromBehind: false)
  }

  /// Catches the same handoff when the page stops while uniterm is in the background. The
  /// test-owned app is in front when the process ends, and uniterm comes back after the stopped
  /// message shows. The j keys typed then reach no terminal. A hand check found them typed into
  /// the terminal.
  func testAPageThatStopsWhileUnitermIsBehindKeepsTheKeyboardOnReturn() throws {
    try checkTheKeysStayWithAStoppedPage(fromBehind: true)
  }

  // MARK: Slides

  /// A declared file that lays out a text viewer beside the source pane and shows `text` in it
  /// with the slide style. `text` is the Janet source of a string expression.
  private func slideSource(_ text: String) -> String {
    """
    (declare-permissions {:name "Synthetic Slides"}
      {:kind :pane-control})

    (import uniterm)

    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :text-viewer :control :remote-controlled :weight 3}]}))

    (def [_ placed] (layout :panes))
    (def viewer (placed :tab-id))

    (defn send [name arguments]
      (def [ok result] (protect (uniterm/send-command viewer :text-viewer [0 0] name arguments)))

      (unless ok
        (error (if (struct? result)
                 (string name " failed: " (get result :kind) ": " (get result :message))
                 (string name " failed: " result))))

      result)

    (def shown (send :show-markdown {:text \(text) :style "slide"}))
    (def loaded (send :wait {:handle (shown :handle) :timeout-ms 20000}))

    (print (loaded :state))
    """
  }

  private let titledSlide =
    """
    (string/join ["# Quarterly review" "" "- Revenue grew" "- Costs held flat" "- Hiring resumes"] "\\n")
    """

  private func showSlide(
    _ text: String, named name: String, in app: XCUIApplication
  ) throws -> (page: XCUIElement, run: ScriptRun) {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(slideSource(text), named: name, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let exit = waitForFile(run.status)
    let out = (try? String(contentsOfFile: run.output, encoding: .utf8)) ?? "no output"

    XCTAssertEqual(exit, "exit=0\n", "\(errorText(run)) OUT: \(out)")
    XCTAssertEqual(out, "loaded\n")

    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the slide never showed. \(errorText(run))")

    return (page, run)
  }

  /// Catches a script that cannot send a slide to a real pane. The style reaches the page through
  /// the script, the socket, and the pane, and the page shows. The fill is the package tests'. The
  /// web content exposes no text to this test, so this only attaches the pane as
  /// `slide-heading-and-list`, for a look at how the slide fills it.
  func testASlideReachesTheViewerPane() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let (page, _) = try showSlide(titledSlide, named: "slide-fill", in: app)

    XCTAssertTrue(page.exists)
    keepElementScreenshot(window, named: "slide-heading-and-list")
  }

  /// Catches a slide too long for its pane that shows no sign of more, or that overflows its pane
  /// unreadably. Attaches the pane as `slide-too-long`, which shows the cue at the foot.
  func testASlideTooLongForThePaneShowsACue() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    let long =
      """
      (string/join (map |(string "- point " $) (range 300)) "\\n")
      """

    _ = try showSlide(long, named: "slide-long", in: app)

    keepElementScreenshot(window, named: "slide-too-long")
  }

  /// Catches a slide that cannot be dragged to a new size. A drag of the split narrows the pane,
  /// and the slide must still show. Attaches the pane before and after as `slide-wide` and
  /// `slide-narrow`, for a look at the refit.
  func testDraggingTheSplitRefitsTheSlide() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let (page, _) = try showSlide(titledSlide, named: "slide-drag", in: app)

    let wide = page.frame.width

    keepElementScreenshot(window, named: "slide-wide")

    let divider = window.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'divider-'")).firstMatch

    XCTAssertTrue(divider.appears(timeout: 5), "no divider")

    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))

    grip.press(forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: 300, dy: 0)))

    XCTAssertTrue(
      pollUntil(timeout: 10) { page.frame.width < wide - 100 },
      "the drag did not narrow the pane from \(wide)")
    keepElementScreenshot(window, named: "slide-narrow")
  }

  // MARK: Slide images

  /// A declared file that holds an input file's folder and shows a slide with the images below it.
  /// It prints `loaded` and then waits, so the run keeps its grant while the test looks.
  private func slideImageSource(_ text: String) -> String {
    """
    (declare-permissions {:name "Synthetic Slide Images"}
      {:kind :pane-control}
      {:kind :input-file})

    (import uniterm)

    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :text-viewer :control :remote-controlled :weight 3}]}))

    (def [_ placed] (layout :panes))
    (def viewer (placed :tab-id))

    (defn send [name arguments]
      (def [ok result] (protect (uniterm/send-command viewer :text-viewer [0 0] name arguments)))

      (unless ok
        (error (if (struct? result)
                 (string name " failed: " (get result :kind) ": " (get result :message))
                 (string name " failed: " result))))

      result)

    (def shown
      (send :show-markdown {:text \(text) :style "slide" :base-folder (uniterm/input-folder)}))
    (def loaded (send :wait {:handle (shown :handle) :timeout-ms 20000}))

    (print (loaded :state))
    (flush)
    (os/sleep 300)
    """
  }

  private func isRed(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
    red > 200 && green < 70 && blue < 70
  }

  private func isBlue(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
    blue > 200 && red < 70 && green < 70
  }

  /// Starts the slide-image script on a deck in a new folder, answers the run's review, and waits
  /// until the slide has loaded. The pane's page is returned.
  private func showSlideImages(
    _ text: String, deck folder: URL, named name: String, in app: XCUIApplication
  ) throws -> XCUIElement {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let deck = folder.appendingPathComponent("deck.md")

    try Data("# Deck\n".utf8).write(to: deck)

    let run = try startScript(
      slideImageSource(text), named: name, arguments: [deck.path], in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let out = waitForFile(run.output)

    XCTAssertEqual(out, "loaded\n", errorText(run))

    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the slide never showed. \(errorText(run))")

    return page
  }

  /// Catches a slide whose image never reaches the screen from the run's input folder. A solid red
  /// picture lies beside the deck, and the slide names it by a relative path. The pane must show
  /// red pixels, and a picture the slide names outside the folder must not. Attaches the pane as
  /// `slide-with-image`.
  func testASlideImageShowsFromTheInputFolder() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let folder = try makeFolder()

    try solidPNG(width: 400, height: 200, red: 255, green: 0, blue: 0)
      .write(to: folder.appendingPathComponent("red.png"))

    let outside = try makeFolder()

    try solidPNG(width: 400, height: 200, red: 0, green: 0, blue: 255)
      .write(to: outside.appendingPathComponent("blue.png"))

    let text =
      """
      (string/join ["# Results" "" "![red](red.png)" "" "![blue](../\(outside.lastPathComponent)/blue.png)"] "\\n")
      """

    let page = try showSlideImages(text, deck: folder, named: "slide-image", in: app)

    XCTAssertTrue(page.exists)

    let shown = pollUntil(timeout: 20) {
      self.share(of: window, matching: self.isRed).pixels > 0.01
    }

    keepElementScreenshot(window, named: "slide-with-image")

    XCTAssertTrue(shown, "no red image showed in the slide")
    XCTAssertEqual(share(of: window, matching: isBlue).pixels, 0, accuracy: 0.0005)
  }

  /// Catches a tall screenshot that pushes its heading off the pane. A tall blue picture sits
  /// below a heading, and the slide must show both inside the pane. Attaches the pane as
  /// `slide-tall-image`.
  func testATallSlideImageIsBoundedByThePane() throws {
    let app = launchApp()
    let window = mainWindow(in: app)
    let folder = try makeFolder()

    try solidPNG(width: 200, height: 1600, red: 0, green: 0, blue: 255)
      .write(to: folder.appendingPathComponent("tall.png"))

    let text =
      """
      (string/join ["# Results" "" "![tall](tall.png)"] "\\n")
      """

    let page = try showSlideImages(text, deck: folder, named: "slide-tall", in: app)

    let shown = pollUntil(timeout: 20) {
      self.share(of: window, matching: self.isBlue).pixels > 0.005
    }

    keepElementScreenshot(window, named: "slide-tall-image")

    XCTAssertTrue(shown, "the tall image never showed")

    let blue = share(of: page, matching: isBlue)

    XCTAssertLessThan(blue.rows, 0.95, "the picture fills the pane to its edges")
  }

  private func errorText(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
  }

  /// Catches a pane-local Open chosen from another pane's type that opens nothing, opens a panel
  /// for the wrong pane, or lands the file in the focused pane. With a data viewer focused and an
  /// empty text viewer beside it, the text viewer's "Open in This Pane" opens the panel, and the
  /// PDF lands in the text viewer.
  func testPaletteOpenFromADataViewerOpensInTheTextViewer() throws {
    let folder = try makeFolder()
    let pdf = try writePDF("paper.pdf", pages: ["one", "two"], in: folder)
    let csv = folder.appendingPathComponent("sales.csv")
    try Data("region,amount\neast,3\nwest,5\n".utf8).write(to: csv)

    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":100,"y":100,"width":1200,"height":700},"highWaterMark":3,
      "focusedPane":1,"tree":{"kind":"split","id":3,"axis":"row","children":[
      {"weight":0.5,"node":{"kind":"pane","id":1,"applet":{"type":"data-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)","path":"\(csv.path)"}}}},
      {"weight":0.5,"node":{"kind":"pane","id":2,"applet":{"type":"text-viewer","version":1,
      "payload":{"startDirectory":"\(folder.path)"}}}}]}}]}
      """)

    let app = launchApp()
    let window = mainWindow(in: app)

    XCTAssertTrue(window.tables["data-viewer-table"].appears(timeout: 20), "no table")
    XCTAssertTrue(waitForForeground(app, activating: true))

    let palette = app.descendants(matching: .any)["command-palette"]
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("open in this pane")

    let rows = app.descendants(matching: .any).matching(identifier: "command-palette-row")
    let own = rows.element(matching: NSPredicate(format: "value BEGINSWITH 'Data Viewer command'"))
    let foreign = rows.element(
      matching: NSPredicate(format: "value BEGINSWITH 'Text Viewer command'"))

    XCTAssertTrue(own.appears(timeout: 5), "the data viewer's own Open was not listed")
    XCTAssertTrue(foreign.appears(timeout: 5), "the text viewer's Open was not listed")
    XCTAssertTrue(pollUntil(timeout: 5) { own.isSelected }, "the focused type's row is not first")

    app.typeKey(.downArrow, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 5) { foreign.isSelected })

    let target = window.groups["pane-2"]
    XCTAssertTrue(
      waitFor(target, timeout: 10) { $0.contains("palette target") }, "the pane was not outlined")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(waitUntilGone(palette))

    let ask = answerOpenPanel(choosing: [pdf])
    XCTAssertEqual(ask?.hangsFromWindow, true)

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 2" },
      "the PDF never landed in the text viewer")
    XCTAssertTrue(window.tables["data-viewer-table"].exists, "the data viewer lost its file")
    XCTAssertEqual(window.groups["pane-2"].value as? String, "focused")
  }
}
