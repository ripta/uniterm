import AppKit
import CoreText
import ImageIO
import PDFKit
import XCTest

/// What a test reads from a PNG that Save Screenshot As wrote.
struct SavedScreenshot {
  let width: Int
  let height: Int

  /// True when every pixel holds the first pixel's color, as a capture of an empty layer does.
  let isOneFlatColor: Bool
}

/// Helpers for the tests that save a pane's screenshot. The save panel is answered through the
/// file hook the launch helper sets, so the system's panel never shows. Nothing here copies, so
/// the clipboard is never touched.
extension UnitermUITestCase {
  /// Chooses File > Save Screenshot As for the focused pane and answers the save panel with
  /// `target`. It returns once the status bar says the file is saved, so the PNG is whole when the
  /// caller reads it. Returns what the app asked the panel for.
  @discardableResult
  func saveFocusedTabScreenshot(
    to target: URL, in app: XCUIApplication, window: XCUIElement
  ) throws -> String {
    let asked = savePanelAnswer + ".asked"

    app.menuBars.menuBarItems["File"].click()

    let item = app.menuBars.menuItems["Save Screenshot As\u{2026}"]

    XCTAssertTrue(item.appears(timeout: 5), "File has no Save Screenshot As")
    XCTAssertTrue(item.isEnabled, "Save Screenshot As is disabled for the focused pane")
    item.click()

    let request = try XCTUnwrap(
      waitForFile(asked, timeout: 15), "the app never asked for a save panel")

    // The hook never removes this file, so a later save in the same test would read a stale one.
    try FileManager.default.removeItem(atPath: asked)

    XCTAssertTrue(request.hasPrefix("sheet "), "the save panel did not hang from the window")
    XCTAssertTrue(request.hasSuffix(".png\n"), "the suggested name is not a PNG: \(request)")

    try (target.path + "\n").write(toFile: savePanelAnswer, atomically: true, encoding: .utf8)

    let message = window.staticTexts["status-message"]
    let saved = "Saved a screenshot as \u{201C}\(target.lastPathComponent)\u{201D}"

    XCTAssertTrue(
      waitFor(message, timeout: 20) { $0.contains(saved) },
      "the status bar never said the screenshot was saved. It says "
        + "'\(message.exists ? message.value as? String ?? "" : "nothing")'")

    return request
  }

  /// Decodes a saved PNG and reads its pixel size and whether it is one flat color.
  func readSavedScreenshot(at url: URL) throws -> SavedScreenshot {
    let data = try Data(contentsOf: url)

    XCTAssertEqual(
      Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      "\(url.lastPathComponent) is not a PNG")

    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)

    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }

      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

      return true
    }

    XCTAssertTrue(drawn, "\(url.lastPathComponent) could not be drawn to read its pixels")

    let first = Array(pixels.prefix(4))
    var isFlat = true

    for at in stride(from: 4, to: pixels.count, by: 4) where Array(pixels[at..<at + 4]) != first {
      isFlat = false
      break
    }

    return SavedScreenshot(width: width, height: height, isOneFlatColor: isFlat)
  }

  /// The backing scale of the screen that holds the window's middle. A capture is in pixels at
  /// that scale. XCUI frames count from the top left of the primary screen, and AppKit's from its
  /// bottom left.
  func backingScale(under window: XCUIElement) -> CGFloat {
    let frame = window.frame
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    let middle = CGPoint(x: frame.midX, y: primaryHeight - frame.midY)
    let screen = NSScreen.screens.first { $0.frame.contains(middle) } ?? NSScreen.main

    return screen?.backingScaleFactor ?? 2
  }

  /// Expects a saved PNG to be `element`'s size in pixels and to hold more than one color. A
  /// capture of the wrong view has another size, and a capture of an empty layer is flat.
  func expectSavedScreenshot(
    at url: URL, toCover element: XCUIElement, in window: XCUIElement
  ) throws {
    let saved = try readSavedScreenshot(at: url)
    let scale = backingScale(under: window)
    let frame = element.frame

    XCTAssertEqual(
      CGFloat(saved.width), frame.width * scale, accuracy: 2,
      "the PNG is \(saved.width) pixels wide for a view \(frame.width) points wide at \(scale)x")
    XCTAssertEqual(
      CGFloat(saved.height), frame.height * scale, accuracy: 2,
      "the PNG is \(saved.height) pixels high for a view \(frame.height) points high at \(scale)x")
    XCTAssertFalse(saved.isOneFlatColor, "the PNG is one flat color")
  }
}

/// Each applet's saved screenshot beside the pane it was taken of, as a person sees them.
///
/// The package tests compare a capture's pixels inside a test host. These keep the real app's
/// result: a pane on the left, and on the right an image viewer showing the PNG that Save
/// Screenshot As wrote of that pane's tab. Each screenshot has a launch of its own, so no earlier
/// pane or window is in the picture. Every pane shows synthetic content from local files.
@MainActor
final class ScreenshotReviewUITests: UnitermUITestCase {
  private static let check = "uterm-054-m1-captures-beside-their-panes"

  private static let shell =
    #"{"type":"terminal","version":1,"payload":{"mode":"shell","tabs":[{"workingDirectory":null}],"selectedTab":0}}"#

  // MARK: Fixtures

  private func makeFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-captures-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  /// Plants a window that holds one pane, wide enough for an image viewer to open beside it.
  ///
  /// A file opens beside a pane that is at least as wide as it is tall, and below one that is
  /// taller. So a test whose source pane shares the window with another asks for less height.
  ///
  /// More width does not help. CI's display is 1024 points wide, and a wider window is cut to it.
  private func plantPane(_ applet: String, width: Int = 1300, height: Int = 640) throws {
    try plantLayout(
      """
      {"version":1,"windows":[{"frame":{"x":40,"y":80,"width":\(width),"height":\(height)},\
      "highWaterMark":1,
      "tree":{"kind":"pane","id":1,"applet":\(applet)}}]}
      """)
  }

  private func plantViewer(type: String, file: URL, extra: String = "") throws {
    let start = file.deletingLastPathComponent().path

    try plantPane(
      """
      {"type":"\(type)","version":1,"payload":{"startDirectory":"\(start)","path":"\(file.path)"\(extra)}}
      """)
  }

  /// A prompt that names no user and no host, since the terminal's pane is in the picture.
  private func writeSyntheticPrompt() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")
  }

  private func writeGradientPNG(_ name: String, in folder: URL) throws -> URL {
    let width = 400
    let height = 240
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))

    for x in 0..<width {
      for y in 0..<height {
        rep.setColor(
          NSColor(
            deviceRed: CGFloat(x) / CGFloat(width), green: CGFloat(y) / CGFloat(height),
            blue: 0.5, alpha: 1), atX: x, y: y)
      }
    }

    let file = folder.appendingPathComponent(name)

    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)

    return file
  }

  private func writePDF(_ name: String, lines: [String], in folder: URL) throws -> URL {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))

    context.beginPDFPage(nil)

    for (index, line) in lines.enumerated() {
      let text = NSAttributedString(
        string: line, attributes: [.font: NSFont.systemFont(ofSize: index == 0 ? 28 : 16)])

      context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 36)
      CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }

    context.endPDFPage()
    context.closePDF()

    // The contents sidebar shows only for a PDF with an outline, so the page gets one entry.
    let document = try XCTUnwrap(PDFDocument(data: data as Data))
    let root = PDFOutline()
    let entry = PDFOutline()

    entry.label = try XCTUnwrap(lines.first)
    entry.destination = PDFDestination(
      page: try XCTUnwrap(document.page(at: 0)), at: CGPoint(x: 72, y: 700))
    root.insertChild(entry, at: 0)
    document.outlineRoot = root

    let file = folder.appendingPathComponent(name)

    XCTAssertTrue(document.write(to: file), "the PDF with its outline was not written")

    return file
  }

  // MARK: Reads

  private func paneGroups(in window: XCUIElement) -> XCUIElementQuery {
    window.groups.matching(NSPredicate(format: "identifier MATCHES 'pane-[0-9]+'"))
  }

  private func segment(_ index: Int, in window: XCUIElement) -> XCUIElement {
    window.descendants(matching: .any).matching(identifier: "status-applet-\(index)").firstMatch
  }

  /// True when some line of the terminal's text is exactly `line`.
  private func hasLine(_ line: String, in text: String) -> Bool {
    text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == line }
  }

  // MARK: The capture beside its pane

  /// Saves a screenshot of the focused pane's tab, opens the PNG with Cmd-O, and keeps the window
  /// once an image viewer beside `source` shows that PNG. When `source` is itself an image viewer,
  /// the PNG opens as a new tab there instead.
  ///
  /// It asserts what a test can read. `expect` checks the PNG's pixel size against the pane, given
  /// the PNG and the screen's backing scale. The PNG is not one flat color, the image viewer opened
  /// in this window to the right of the source pane, and its status segment reports the PNG's
  /// size. Whether the image matches the pane is the reviewer's call.
  private func keepCapture(
    named name: String, of source: XCUIElement, in app: XCUIApplication, window: XCUIElement,
    expect: (SavedScreenshot, CGFloat) -> Void
  ) throws {
    let png = try makeFolder().appendingPathComponent("\(name).png")
    let before = Set(paneGroups(in: window).allElementsBoundByIndex.map(\.identifier))

    try saveFocusedTabScreenshot(to: png, in: app, window: window)

    let saved = try readSavedScreenshot(at: png)

    XCTAssertFalse(saved.isOneFlatColor, "\(name): the PNG is one flat color")
    expect(saved, backingScale(under: window))

    app.typeKey("o", modifierFlags: .command)
    choose(png, in: app, window: window)

    // A file opens as a tab in the nearest pane of its viewer, so a capture of an image viewer joins
    // that pane rather than opening beside it.
    if source.descendants(matching: .any)["image-viewer"].exists {
      let added = source.descendants(matching: .any)["tab-1"]

      XCTAssertTrue(added.appears(timeout: 20), "\(name): the PNG got no tab in the image viewer")
      XCTAssertEqual(added.label, png.lastPathComponent, "\(name): the new tab is not the PNG")
      XCTAssertTrue(
        waitFor(added, timeout: 10) { $0 == "selected" }, "\(name): the PNG's tab is not selected")
      XCTAssertEqual(
        paneGroups(in: window).count, before.count, "\(name): the PNG opened a pane of its own")

      let size = "\(saved.width.formatted()) \u{00D7} \(saved.height.formatted())"

      XCTAssertTrue(
        waitFor(segment(0, in: window), timeout: 20) { $0 == size },
        "\(name): the image viewer never reported the PNG's size, \(size)")

      settleForScreenshot()
      keepForReview(window, check: Self.check, name: name)

      return
    }

    var opened: XCUIElement?

    XCTAssertTrue(
      pollUntil(timeout: 20) {
        opened = paneGroups(in: window).allElementsBoundByIndex.first {
          !before.contains($0.identifier)
        }

        return opened != nil
      }, "\(name): the PNG opened no pane in this window. \(focusReport(app))")
    XCTAssertFalse(
      mainWindow(2, in: app).exists, "\(name): the PNG opened in a window of its own")

    let beside = try XCTUnwrap(opened)

    XCTAssertTrue(
      beside.descendants(matching: .any)["image-viewer"].appears(timeout: 10),
      "\(name): the pane beside the source is no image viewer")
    XCTAssertGreaterThanOrEqual(
      beside.frame.minX, source.frame.maxX - 1,
      "\(name): the image viewer is not to the right of the pane it shows")

    beside.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    let size = "\(saved.width.formatted()) \u{00D7} \(saved.height.formatted())"

    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == size },
      "\(name): the image viewer never reported the PNG's size, \(size)")

    settleForScreenshot()
    keepForReview(window, check: Self.check, name: name)
  }

  /// As `keepCapture`, for a capture that is the whole of `content`.
  private func keepCapture(
    named name: String, of source: XCUIElement, content: XCUIElement, in app: XCUIApplication,
    window: XCUIElement
  ) throws {
    let frame = content.frame

    try keepCapture(named: name, of: source, in: app, window: window) { saved, scale in
      XCTAssertEqual(
        CGFloat(saved.width), frame.width * scale, accuracy: 2,
        "\(name): the PNG is \(saved.width) pixels wide for \(frame.width) points at \(scale)x")
      XCTAssertEqual(
        CGFloat(saved.height), frame.height * scale, accuracy: 2,
        "\(name): the PNG is \(saved.height) pixels high for \(frame.height) points at \(scale)x")
    }
  }

  // MARK: Viewers

  /// Keeps an image viewer and its screenshot. It also catches a capture of the viewer that is
  /// not the pane's size, or that holds the backdrop alone with no image.
  func testAnImageViewersScreenshotBesideItsPaneForReview() throws {
    let file = try writeGradientPNG("gradient.png", in: try makeFolder())

    try plantViewer(type: "image-viewer", file: file, extra: #","kind":"file","sort":"name""#)

    let app = launchApp()
    let window = mainWindow(in: app)
    let pane = window.groups["pane-1"]
    let viewer = pane.descendants(matching: .any)["image-viewer"]

    XCTAssertTrue(viewer.appears(timeout: 20), "no image viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "400 \u{00D7} 240" },
      "the image never showed")

    try keepCapture(named: "image", of: pane, content: viewer, in: app, window: window)
  }

  /// Keeps a text viewer showing a text document, with its find bar open, and its screenshot. It
  /// also catches a capture as tall as the pane, which one that takes the find bar too would be.
  ///
  /// The document is RTF with one font, since the viewer reads no `.txt` file.
  func testATextDocumentsScreenshotBesideItsPaneForReview() throws {
    let file = try makeFolder().appendingPathComponent("notes.rtf")
    let lines = (1...12).map { "Line \($0): the amber lantern swings over the quiet harbor." }
    let notes = NSAttributedString(
      string: (["Synthetic notes", ""] + lines).joined(separator: "\n"),
      attributes: [.font: NSFont.systemFont(ofSize: 14)])

    try notes.data(
      from: NSRange(location: 0, length: notes.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
    ).write(to: file)
    try plantViewer(type: "text-viewer", file: file, extra: #","sidebarShown":false"#)

    let app = launchApp()
    let window = mainWindow(in: app)
    let pane = window.groups["pane-1"]

    XCTAssertTrue(
      pane.descendants(matching: .any)["text-viewer"].appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0.hasSuffix(" characters") },
      "the text viewer never reported the file's length")

    pane.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    app.typeKey("f", modifierFlags: .command)

    let find = pane.descendants(matching: .any)["text-viewer-find"]

    XCTAssertTrue(find.appears(timeout: 5), "Cmd-F opened no find bar")
    app.typeText("amber")
    XCTAssertTrue(
      waitFor(pane.descendants(matching: .any)["text-viewer-find-count"], timeout: 10) {
        !$0.isEmpty
      }, "the find bar never counted its matches")

    let viewer = pane.descendants(matching: .any)["text-viewer"].frame

    try keepCapture(named: "text-plain", of: pane, in: app, window: window) { saved, scale in
      XCTAssertEqual(CGFloat(saved.width), viewer.width * scale, accuracy: 2)
      XCTAssertLessThan(
        CGFloat(saved.height), (viewer.height - 20) * scale,
        "the PNG is as tall as the pane, so it holds the find bar")
    }
  }

  /// Keeps a text viewer showing a PDF, with its contents sidebar open, and its screenshot. It
  /// also catches a capture as wide as the pane, which one that takes the sidebar would be. A page
  /// left undrawn is for the reviewer to see, since the view around a blank page is not flat.
  func testAPDFsScreenshotBesideItsPaneForReview() throws {
    let file = try writePDF(
      "paper.pdf",
      lines: [
        "Synthetic paper", "The amber lantern swings over the quiet harbor.",
        "A second line follows the first.", "A third line ends the page.",
      ], in: try makeFolder())

    try plantViewer(type: "text-viewer", file: file)

    let app = launchApp()
    let window = mainWindow(in: app)
    let pane = window.groups["pane-1"]

    XCTAssertTrue(
      pane.descendants(matching: .any)["text-viewer"].appears(timeout: 20), "no text viewer pane")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 20) { $0 == "Page 1 of 1" },
      "the text viewer never reported the PDF's page")

    app.menuBars.menuBarItems["View"].click()

    let showContents = app.menuBars.menuItems["Show Contents"]

    XCTAssertTrue(showContents.isEnabled, "a PDF with an outline has Show Contents off")
    showContents.click()
    XCTAssertTrue(
      pane.tables["text-viewer-contents"].staticTexts["Synthetic paper"].appears(timeout: 10),
      "the contents sidebar does not list the PDF's one entry")

    pane.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()

    let viewer = pane.descendants(matching: .any)["text-viewer"].frame

    try keepCapture(named: "text-pdf", of: pane, in: app, window: window) { saved, scale in
      XCTAssertLessThan(
        CGFloat(saved.width), (viewer.width - 50) * scale,
        "the PNG is as wide as the pane, so it holds the contents sidebar")
      XCTAssertEqual(CGFloat(saved.height), viewer.height * scale, accuracy: 2)
    }
  }

  /// Keeps a data viewer with a small table and its screenshot. It also catches a capture as tall
  /// as the pane, which one that takes the file row and the filter would be.
  func testADataViewersScreenshotBesideItsPaneForReview() throws {
    let file = try makeFolder().appendingPathComponent("sales.csv")

    try Data(
      "region,units,amount\neast,3,120.50\nwest,5,310.00\nnorth,2,88.25\nsouth,7,402.75\n".utf8
    ).write(to: file)
    try plantViewer(type: "data-viewer", file: file)

    let app = launchApp()
    let window = mainWindow(in: app)
    let pane = window.groups["pane-1"]
    let table = pane.tables["data-viewer-table"]

    XCTAssertTrue(table.appears(timeout: 20), "no table")
    XCTAssertTrue(
      waitFor(segment(0, in: window), timeout: 10) {
        $0.hasSuffix("4 rows") && !$0.contains("Loading")
      }, "the data viewer never counted the file's rows")
    XCTAssertTrue(
      pane.descendants(matching: .any)["data-viewer-file-name"].exists, "the file row is missing")

    let viewer = pane.descendants(matching: .any)["data-viewer"].frame

    try keepCapture(named: "data", of: pane, in: app, window: window) { saved, scale in
      XCTAssertEqual(CGFloat(saved.width), viewer.width * scale, accuracy: 2)
      XCTAssertLessThan(
        CGFloat(saved.height), (viewer.height - 20) * scale,
        "the PNG is as tall as the pane, so it holds the file row and the filter")
    }
  }

  // MARK: Questions

  /// Keeps a Questions pane with two forms, so its tab bar shows, and a screenshot of the selected
  /// form with a typed answer. It also catches a capture as tall as the pane, which one that takes
  /// the tab bar would be.
  func testAQuestionsFormsScreenshotBesideItsPaneForReview() throws {
    let requests = URL(fileURLWithPath: scratch + "-questions", isDirectory: true)

    addTeardownBlock { try? FileManager.default.removeItem(at: requests) }

    try writeSyntheticPrompt()
    try plantPane(Self.shell, width: 980, height: 500)

    let app = launchApp(environment: ["UNITERM_TEST_QUESTIONS_DIR": requests.path])
    let window = mainWindow(in: app)
    let asker = waitForTerminal(in: app)

    // The asker's terminal is in the picture, so the login line goes before any form opens.
    app.typeText("printf \"\\033[H\\033[2J\\033[3J\"\n")
    XCTAssertTrue(
      waitFor(asker, timeout: 20) { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "%" },
      "the terminal shows more than the synthetic prompt, so the capture is not kept. "
        + "Screen: \(asker.value as? String ?? "")")

    func ask(_ base: String, requester: String, name: String, spec: String) throws {
      try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
      try Data(#"{"requester": "\#(requester)", "name": "\#(name)", "spec": \#(spec)}"#.utf8)
        .write(to: requests.appendingPathComponent(base + ".json"), options: .atomic)
    }

    try ask(
      "request-1", requester: "notes", name: "Notes script",
      spec: """
        {"title": "Release notes", "items": [
          {"id": "summary", "text": "What changed?", "type": "string"}]}
        """)

    XCTAssertTrue(
      window.descendants(matching: .any)["question-summary"].appears(timeout: 10),
      "the first form never opened")

    try ask(
      "request-2", requester: "branch", name: "Branch script",
      spec: """
        {"title": "New branch", "items": [
          {"block": "notice", "level": "info", "text": "The branch starts from main."},
          {"id": "name", "text": "Branch name?", "detail": "Lowercase letters and dashes.",
           "type": "string", "required": true, "placeholder": "feature/thing"}],
         "actions": [
          {"id": "create", "label": "Create", "role": "primary"},
          {"id": "cancel", "role": "cancel"}]}
        """)

    let secondTab = window.descendants(matching: .any)["tab-1"]

    XCTAssertTrue(secondTab.appears(timeout: 10), "two forms showed no tab bar")
    secondTab.click()

    let field = window.descendants(matching: .any)["question-name"]

    XCTAssertTrue(field.appears(timeout: 10), "the second form never showed")
    field.click()
    app.typeText("feature/review")
    XCTAssertTrue(
      waitFor(field, timeout: 5) { $0 == "feature/review" }, "typing never reached the form")

    let pane = window.groups["pane-2"]
    let applet = pane.descendants(matching: .any)["questions-applet"]

    XCTAssertTrue(applet.exists, "the form is not in the pane beside the terminal")

    let whole = applet.frame

    try keepCapture(named: "questions", of: pane, in: app, window: window) { saved, scale in
      XCTAssertEqual(CGFloat(saved.width), whole.width * scale, accuracy: 2)
      XCTAssertLessThan(
        CGFloat(saved.height), (whole.height - 20) * scale,
        "the PNG is as tall as the pane, so it holds the tab bar")
    }
  }

  // MARK: Terminal and REPL

  /// Keeps a terminal with colored output and its screenshot, in Light. It also catches a capture
  /// that is not the terminal's size or holds no text, as a view capture of libghostty's layer is.
  func testALightTerminalsScreenshotBesideItsPaneForReview() throws {
    try keepTerminalCapture(appearance: "light")
  }

  /// As `testALightTerminalsScreenshotBesideItsPaneForReview`, in Dark.
  func testADarkTerminalsScreenshotBesideItsPaneForReview() throws {
    try keepTerminalCapture(appearance: "dark")
  }

  private func keepTerminalCapture(appearance: String) throws {
    let colors = scratch + "-colors.sh"

    addTeardownBlock { try? FileManager.default.removeItem(atPath: colors) }

    // The script clears the screen first, which takes the login line and the typed path.
    try write(
      """
      printf '\\033[H\\033[2J\\033[3J'
      printf '\\033[31mred\\033[0m \\033[32mgreen\\033[0m \\033[33myellow\\033[0m '
      printf '\\033[34mblue\\033[0m \\033[35mmagenta\\033[0m \\033[36mcyan\\033[0m\\n'
      printf '\\033[1mbold\\033[0m \\033[4munderline\\033[0m \\033[7mreverse\\033[0m\\n'
      printf '\\033[41;97m white on red \\033[0m \\033[44;97m white on blue \\033[0m\\n'
      echo "colors-$((40+2))"
      """, to: colors)

    try writeSyntheticPrompt()
    try plantPane(Self.shell)

    let app = launchApp(settings: ["appearance": appearance])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)

    runInTerminal(colors, in: app)

    XCTAssertTrue(
      waitFor(terminal, timeout: 40) {
        $0.contains("white on blue") && self.promptFollows("colors-42", in: $0)
      }, "the colored lines never printed. Screen: \(terminal.value as? String ?? "")")
    XCTAssertFalse(
      (terminal.value as? String ?? "").contains("colors.sh"),
      "the screen still shows the typed path, so the capture is not kept")

    // The colors alone are a review of their own, apart from the capture's.
    settleForScreenshot()
    keepForReview(window, check: "uterm-001-m9-terminal-colors", name: "terminal-\(appearance)")

    try keepCapture(
      named: "terminal-\(appearance)", of: window.groups["pane-1"], content: terminal, in: app,
      window: window)
  }

  /// Keeps a REPL with one evaluated form and its screenshot. It also catches a capture that is
  /// not the REPL's size or holds no text.
  func testAReplsScreenshotBesideItsPaneForReview() throws {
    try plantPane(#"{"type":"repl","version":1,"payload":{"history":[]}}"#)

    let app = launchApp()
    let window = mainWindow(in: app)
    let pane = window.groups["pane-1"]
    let terminal = pane.textViews["terminal"]

    XCTAssertTrue(terminal.appears(timeout: 20), "the REPL pane never showed a terminal")
    XCTAssertTrue(
      waitFor(terminal, timeout: 40) { $0.contains("repl:1:> ") },
      "the REPL never showed its prompt")
    XCTAssertTrue(waitForForeground(app, activating: true), "the app never became frontmost")

    terminal.click()
    app.typeText("(+ 1 2)\n")
    XCTAssertTrue(
      waitFor(terminal, timeout: 20) { self.hasLine("3", in: $0) },
      "the sum never printed. \(focusReport(app))")

    let inner = terminal.frame
    let outer = pane.frame

    // The REPL's tab is its whole view: the terminal and the strip under it, which shows only when
    // the helper has ended. So the PNG is at least the terminal and at most the pane.
    try keepCapture(named: "repl", of: pane, in: app, window: window) { saved, scale in
      XCTAssertGreaterThanOrEqual(CGFloat(saved.width), inner.width * scale - 2)
      XCTAssertLessThanOrEqual(CGFloat(saved.width), outer.width * scale + 2)
      XCTAssertGreaterThanOrEqual(CGFloat(saved.height), inner.height * scale - 2)
      XCTAssertLessThanOrEqual(CGFloat(saved.height), outer.height * scale + 2)
    }
  }
}
