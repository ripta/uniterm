import AppKit
import XCTest

/// Runs the presentation example in the real app: a Janet script, started by the bundled command
/// from the first pane's terminal, lays out the hosted slide, notes, and chart fixtures beside
/// that pane and drives each one. A debug build registers the fixtures behind
/// `UNITERM_TEST_APPLETS`.
///
/// What only the real app shows is the layout on screen, each fixture's view changing under the
/// script's commands, and the badge on each pane the script owns. The package tests prove the
/// scope rules, publication, and restore.
@MainActor
final class PresentationUITests: UnitermUITestCase {
  /// The presenter example places its window on the audience display before it steps. Both of its
  /// tests run on one synthetic display, so the host's own displays never move the window, enter
  /// full screen, or change the outcome.
  private static let oneDisplay = ["UNITERM_PRESENTER_DISPLAYS": "one"]

  /// Catches a layout that never reaches the screen, fixtures that share a pane, a command that
  /// never lands, or a member pane with no control badge.
  func testAScriptLaysOutAndDrivesTheSlidesNotesAndChart() throws {
    let command = try bundledCommand()

    // The capture holds the terminal pane too, so the prompt names no user or host. The script
    // clears the screen before it finishes, which takes the login banner and the scratch paths.
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: ["UNITERM_TEST_APPLETS": "1"])
    let window = mainWindow(in: app)
    let terminal = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let script = scratch + "-presentation.janet"
    let shell = scratch + "-presentation.sh"
    let errors = scratch + "-presentation.err"
    let status = scratch + "-presentation.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Presentation"}
        {:kind :pane-control})

      (import uniterm)

      (def me (get (uniterm/list-windows) 0))
      (def source (me :pane-id))

      (def layout
        (uniterm/request-layout
          source
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :fixture-slides :control :remote-controlled :weight 2}
                      {:split :column
                       :children [{:open :fixture-notes :control :remote-controlled}
                                  {:open :fixture-chart :control :remote-controlled}]}]}))

      (def [_ slides-pane notes-pane chart-pane] (layout :panes))
      (def slides (slides-pane :pane-id))
      (def notes (notes-pane :pane-id))
      (def chart (chart-pane :pane-id))

      (uniterm/send-command slides :fixture-slides 0 :set-deck {:titles ["Intro" "Results"]})
      (uniterm/send-command slides :fixture-slides 0 :show-slide {:index 1})
      (uniterm/send-command notes :fixture-notes 0 :set-notes {:text "Mention the deadline."})
      (uniterm/send-command chart :fixture-chart 0 :set-series {:values [1.5 -2 4]})
      (uniterm/send-command chart :fixture-chart 0 :select-point {:index 2})
      (print "presented")
      """, to: script)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(script)" > "\(status).panes" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      printf '\\033[H\\033[2J\\033[3J'
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [script, shell, errors, status, status + ".panes"] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the script")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)

    XCTAssertEqual(
      try String(contentsOfFile: status + ".panes", encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      "presented")

    let members = window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'"))

    XCTAssertTrue(
      members.element(boundBy: 2).waitForExistence(timeout: 40), "the layout opened fewer panes")

    let panes = (0..<members.count).map {
      String(members.element(boundBy: $0).identifier.dropFirst("pane-".count))
    }

    XCTAssertEqual(panes.count, 3, "the layout opened \(panes)")

    let title = window.staticTexts["fixture-slides-title"]
    let notes = window.staticTexts["fixture-notes-text"]
    let chart = window.staticTexts["fixture-chart-summary"]

    XCTAssertTrue(waitFor(title, timeout: 10) { $0 == "Results" }, "the slides never changed")
    XCTAssertTrue(
      waitFor(notes, timeout: 10) { $0 == "Mention the deadline." }, "the notes never changed")
    XCTAssertTrue(
      waitFor(chart, timeout: 10) { $0 == "3 points, point 3 selected" }, "the chart never changed")

    for pane in panes {
      let frame = window.groups["pane-\(pane)"]

      XCTAssertTrue(frame.exists, "pane \(pane) is not on screen")
      XCTAssertTrue(window.buttons["pane-control-\(pane)"].exists, "pane \(pane) has no badge")
    }

    let frames = panes.map { window.groups["pane-\($0)"].frame }

    for (index, frame) in frames.enumerated() {
      for other in frames.dropFirst(index + 1) {
        let shared = frame.intersection(other)

        XCTAssertTrue(shared.isNull || shared.width * shared.height < 2, "two fixtures overlap")
      }
    }

    XCTAssertTrue(
      waitFor(terminal, timeout: 10) { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "%" },
      "the terminal shows more than the synthetic prompt, so the capture is not kept")

    keepScreenshot(of: window, named: "presentation")
  }

  // MARK: The presenter example

  /// The repo's example file, which the app does not bundle.
  private var presenterExample: String {
    get throws {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent()

      return try String(
        contentsOf: root.appendingPathComponent("examples/presenter/presenter.janet"),
        encoding: .utf8)
    }
  }

  private func makeDeckFolder() throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-presenter-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    return folder
  }

  private func isRed(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
    red > 200 && green < 70 && blue < 70
  }

  private func isBlue(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
    blue > 200 && red < 70 && green < 70
  }

  private func errorText(_ run: ScriptRun) -> String {
    (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "no error output"
  }

  /// Starts the presenter example on a synthetic deck of three slides, answers its review, and
  /// waits until the slide pane shows the first slide and holds the keyboard. The deck's
  /// definitions sit in a slide of their own at the end, so the example must drop that slide.
  ///
  /// With `taggedNotes`, the first slide carries a speaker notes comment, so the presenter wants a
  /// notes window.
  private func startPresenter(
    in app: XCUIApplication, taggedNotes: Bool = false, pageDeck: Bool = false,
    input: PresenterInput = .markdown
  ) throws -> (run: ScriptRun, page: XCUIElement) {
    let folder = try makeDeckFolder()

    if pageDeck || input == .pdf {
      try writePageDeckPDF(to: folder.appendingPathComponent("pages.pdf"))
    }

    try solidPNG(width: 400, height: 200, red: 255, green: 0, blue: 0)
      .write(to: folder.appendingPathComponent("red.png"))
    try solidPNG(width: 400, height: 200, red: 0, green: 0, blue: 255)
      .write(to: folder.appendingPathComponent("blue.png"))

    let deck = folder.appendingPathComponent("deck.md")
    let notes = taggedNotes ? "\n<!-- notes: Greet the room. -->\n" : ""

    let text =
      pageDeck
      ? """
      # Synthetic Talk

      Step with the keys.

      ---

      ## Page

      ![page](pages.pdf#page=2)
      """
      : """
      # Synthetic Talk

      Step with the keys.
      \(notes)
      ---

      ## Red

      ![red][red]

      ---

      ## Blue

      ![blue][blue]

      ```text
      ---
      ```

      ---

      [red]: red.png
      [blue]: blue.png
      """

    try Data(text.utf8).write(to: deck)

    let argument: String
    let slideCount: Int

    switch input {
    case .markdown:
      argument = deck.path
      slideCount = pageDeck ? 2 : 3

    case .pdf:
      argument = folder.appendingPathComponent("pages.pdf").path
      slideCount = 2

    case .folder:
      try FileManager.default.removeItem(at: deck)
      try Data("not an image".utf8).write(to: folder.appendingPathComponent("notes.txt"))
      try Data("not an image".utf8).write(to: folder.appendingPathComponent("._red.png"))
      argument = folder.path
      slideCount = 2
    }

    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      try presenterExample, named: "presenter", arguments: [argument], in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    // The presenter prints its display message before this line, and one read of the file can
    // hold the first alone.
    var started: String?

    XCTAssertTrue(
      pollUntil(timeout: 60) {
        started = try? String(contentsOfFile: run.output, encoding: .utf8)

        return started?.contains("Presenting \(slideCount) slides") == true
          && started?.contains("Stop Presentation") == true
      }, "\(started ?? "no output"). \(errorText(run))")

    let page = window.descendants(matching: .any)["text-viewer-markdown"]

    XCTAssertTrue(page.appears(timeout: 30), "the slide never showed. \(errorText(run))")

    XCTAssertTrue(
      waitFor(slidePane(in: window), timeout: 20) { $0 == "focused" },
      "the slide pane never took the keyboard. \(focusReport(app))")

    return (run, page)
  }

  /// What the presenter is given as its input.
  private enum PresenterInput {
    case markdown
    case pdf
    case folder
  }

  /// A two-page PDF: page 1 is blue and page 2 is red.
  private func writePageDeckPDF(to url: URL) throws {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 200)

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
    try (data as Data).write(to: url)
  }

  /// The pane the presenter opened, which is any pane but the terminal's.
  private func slidePane(in window: XCUIElement) -> XCUIElement {
    window.groups.matching(
      NSPredicate(format: "identifier BEGINSWITH 'pane-' AND identifier != 'pane-1'")
    ).firstMatch
  }

  /// Catches a presenter that does not step with a key, that loses a slide's image, that misses the
  /// end of the deck, or that cannot zoom the slide from the palette and from its key. Steps a deck
  /// with every key, and ends it from the palette, in the real app.
  ///
  /// It runs the repo's example on a deck of three slides, plus a slide of definitions that must
  /// not show. The first key steps with no click, once the slide pane holds the keyboard.
  ///
  /// A slide's image loads from a definition at the foot of the deck. It keeps loading through each
  /// step key and after the terminal is disconnected. A step past the end says so. Stop
  /// Presentation in the palette ends the run, and the pane keeps the last slide.
  ///
  /// Zoom Slide from the palette hides the terminal, and the next key reaches the slide. The
  /// presenter's commands are live only in the panes it owns, so the keyboard is in the slide when
  /// the palette opens. A controller zoom that takes the keyboard from another pane is in a test of
  /// its own, in the pane tree tests.
  ///
  /// Attaches `presenter-slide-1` and one capture for each step after it.
  func testThePresenterExampleStepsADeckAndStopsFromThePalette() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app)

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }
    func showsBlue() -> Bool { share(of: window, matching: isBlue).pixels > 0.01 }

    func step(_ key: XCUIKeyboardKey, toward color: String, named name: String) {
      app.typeKey(key, modifierFlags: [])

      let arrived = pollUntil(timeout: 20) {
        color == "red" ? showsRed() && !showsBlue() : showsBlue() && !showsRed()
      }

      keepElementScreenshot(window, named: name)

      XCTAssertTrue(arrived, "\(name): the slide did not turn \(color). \(errorText(run))")
    }

    XCTAssertFalse(showsRed() || showsBlue(), "the first slide shows an image")
    keepElementScreenshot(window, named: "presenter-slide-1")

    let zoomMark = window.descendants(matching: .any)["status-other-panes-hidden"]

    app.typeKey("k", modifierFlags: .command)

    let zoomPalette = app.descendants(matching: .any)["command-palette"]

    XCTAssertTrue(zoomPalette.appears(timeout: 5), "the palette never showed")
    app.typeText("Zoom Slide")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(
      zoomMark.appears(timeout: 10),
      "Zoom Slide from the palette did not hide the terminal. \(errorText(run))")
    XCTAssertTrue(
      waitFor(slidePane(in: window), timeout: 10) { $0 == "focused" },
      "the slide pane lost the keyboard after Zoom Slide. \(focusReport(app))")
    app.typeKey("z", modifierFlags: [])
    XCTAssertTrue(
      waitUntilGone(zoomMark),
      "the key after Zoom Slide from the palette did not reach the slide, so zoom stayed")

    app.typeKey("z", modifierFlags: [])
    XCTAssertTrue(
      zoomMark.appears(timeout: 10),
      "Zoom Slide did not hide the terminal. \(errorText(run)) "
        + "\(window.staticTexts["status-message"].label) \(focusReport(app))")
    app.typeKey("z", modifierFlags: [])
    XCTAssertTrue(waitUntilGone(zoomMark), "Zoom Slide did not restore the terminal")

    step(.rightArrow, toward: "red", named: "presenter-slide-2-right-arrow-no-click")
    disconnectTerminal(in: app)

    window.descendants(matching: .any)["text-viewer"]
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

    step(.space, toward: "blue", named: "presenter-slide-3-space-after-disconnect")

    app.typeKey(.rightArrow, modifierFlags: [])

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("This is the last slide") },
      "a step past the end said nothing")
    XCTAssertTrue(showsBlue() && !showsRed(), "a step past the end moved the slide")
    keepElementScreenshot(window, named: "presenter-past-the-end")

    step(.pageUp, toward: "red", named: "presenter-slide-2-page-up")
    step(.pageDown, toward: "blue", named: "presenter-slide-3-page-down")
    step(.upArrow, toward: "red", named: "presenter-slide-2-up-arrow")
    step(.downArrow, toward: "blue", named: "presenter-slide-3-down-arrow")
    step(.leftArrow, toward: "red", named: "presenter-slide-2-left-arrow")

    app.typeKey("k", modifierFlags: .command)

    let palette = app.descendants(matching: .any)["command-palette"]

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("Stop Presentation")
    keepElementScreenshot(window, named: "presenter-palette-stop")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    XCTAssertTrue(showsRed(), "the pane lost the last slide when the presenter ended")
    keepElementScreenshot(window, named: "presenter-after-stop")
  }

  /// Catches a slide with a page reference that never shows its page in the presenter. The deck's
  /// second slide names page 2 of a PDF beside it, whose first page is blue and second is red. The
  /// first key steps onto the slide, and the pane must show red from that page and no blue, from
  /// the folder the run's grant reaches.
  ///
  /// Attaches `presenter-pdf-page`.
  func testAPresenterSlideShowsThePDFPageItNames() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app, pageDeck: true)

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }
    func showsBlue() -> Bool { share(of: window, matching: isBlue).pixels > 0.01 }

    XCTAssertFalse(showsRed() || showsBlue(), "the first slide shows a page")

    app.typeKey(.rightArrow, modifierFlags: [])

    let arrived = pollUntil(timeout: 30) { showsRed() && !showsBlue() }

    keepElementScreenshot(window, named: "presenter-pdf-page")

    XCTAssertTrue(arrived, "the slide did not show page 2. \(errorText(run))")

    app.typeKey("k", modifierFlags: .command)

    let palette = app.descendants(matching: .any)["command-palette"]

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("Stop Presentation")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
  }

  /// Catches a bare PDF that does not present one slide per page, or a page that loses its colour
  /// on the way through the command, the app, and the sandboxed helper. The presenter is given
  /// the PDF itself, whose first page is blue and second is red. The first slide shows blue, one
  /// step shows red, and a step past the end says so.
  ///
  /// Attaches `presenter-pdf-input-page-1` and `presenter-pdf-input-page-2`.
  func testThePresenterTakesAPDFAsItsInputOnePagePerSlide() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app, input: .pdf)

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }
    func showsBlue() -> Bool { share(of: window, matching: isBlue).pixels > 0.01 }

    let first = pollUntil(timeout: 30) { showsBlue() && !showsRed() }

    keepElementScreenshot(window, named: "presenter-pdf-input-page-1")
    XCTAssertTrue(first, "the first slide did not show page 1. \(errorText(run))")

    app.typeKey(.rightArrow, modifierFlags: [])

    let second = pollUntil(timeout: 30) { showsRed() && !showsBlue() }

    keepElementScreenshot(window, named: "presenter-pdf-input-page-2")
    XCTAssertTrue(second, "the next slide did not show page 2. \(errorText(run))")

    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(
      waitFor(window.staticTexts["status-message"], timeout: 10) {
        $0.contains("This is the last slide")
      }, "a step past the last page said nothing")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText("Stop Presentation")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
  }

  /// Catches a folder of images that does not present in name order, one slide per image, or a
  /// file that is no image, or a dot file, that becomes a slide. The folder holds a red and a blue
  /// image named so that red comes first, a text file, and an AppleDouble name. Two slides show.
  ///
  /// Attaches `presenter-folder-input-1` and `presenter-folder-input-2`.
  func testThePresenterTakesAFolderOfImagesAsItsInput() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app, input: .folder)

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }
    func showsBlue() -> Bool { share(of: window, matching: isBlue).pixels > 0.01 }

    let first = pollUntil(timeout: 30) { showsBlue() && !showsRed() }

    keepElementScreenshot(window, named: "presenter-folder-input-1")
    XCTAssertTrue(first, "the first slide did not show the first image. \(errorText(run))")

    app.typeKey(.rightArrow, modifierFlags: [])

    let second = pollUntil(timeout: 30) { showsRed() && !showsBlue() }

    keepElementScreenshot(window, named: "presenter-folder-input-2")
    XCTAssertTrue(second, "the next slide did not show the second image. \(errorText(run))")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(app.descendants(matching: .any)["command-palette"].appears(timeout: 5))
    app.typeText("Stop Presentation")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
  }

  /// Catches Go to Slide that does not work in the real app: a digit key that never reaches the
  /// presenter, a status bar that does not show the typed number, a Return that does not jump, a
  /// range that is not posted, Home and End that do not move, and an index that the palette does
  /// not open or that Up and Return cannot jump from. It runs the repo's example on three slides.
  ///
  /// The index is the way to jump on a layout whose digit row needs Shift, such as AZERTY. A test
  /// cannot type that layout, so this drives the index from the palette and leaves the keyboard
  /// itself to a hand check. A real AZERTY keyboard is the check this test cannot make.
  ///
  /// Attaches `presenter-typed-number`, `presenter-number-out-of-range`, and `presenter-index`.
  func testTypedDigitsAndTheIndexJumpToASlideInThePresenter() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app)
    let message = window.staticTexts["status-message"]

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }
    func showsBlue() -> Bool { share(of: window, matching: isBlue).pixels > 0.01 }

    func openIndex() {
      app.typeKey("k", modifierFlags: .command)

      let palette = app.descendants(matching: .any)["command-palette"]

      XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
      app.typeText("Go to Slide")
      app.typeKey(.return, modifierFlags: [])
      XCTAssertTrue(waitUntilGone(palette), "the palette stayed open")
    }

    app.typeKey("3", modifierFlags: [])
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("Go to slide: 3 of 3") },
      "the status bar never showed the typed number: \(message.label). \(errorText(run))")
    keepElementScreenshot(window, named: "presenter-typed-number")

    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 20) { showsBlue() && !showsRed() },
      "Return did not jump to slide 3. \(errorText(run))")
    XCTAssertTrue(waitFor(message, timeout: 10) { $0.contains("Slide 3 of 3") })

    app.typeKey("9", modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("There is no slide 9. Slides run from 1 to 3.") },
      "the range was not posted: \(message.label)")
    XCTAssertTrue(showsBlue(), "an out-of-range number moved the slide")
    keepElementScreenshot(window, named: "presenter-number-out-of-range")

    app.typeKey(.home, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 20) { !showsBlue() && !showsRed() }, "Home did not show the first slide")
    app.typeKey(.end, modifierFlags: [])
    XCTAssertTrue(pollUntil(timeout: 20) { showsBlue() }, "End did not show the last slide")

    openIndex()
    XCTAssertTrue(
      pollUntil(timeout: 20) { !showsBlue() && !showsRed() },
      "the index did not replace the slide. \(errorText(run))")
    XCTAssertTrue(
      waitFor(slidePane(in: window), timeout: 10) { $0 == "focused" },
      "the slide pane lost the keyboard after Go to Slide. \(focusReport(app))")
    keepElementScreenshot(window, named: "presenter-index")

    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 20) { showsRed() && !showsBlue() },
      "Up then Return did not jump to slide 2. \(errorText(run))")

    openIndex()
    XCTAssertTrue(pollUntil(timeout: 20) { !showsRed() }, "the index did not show again")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 20) { showsRed() && !showsBlue() },
      "Escape did not return to the current slide. \(errorText(run))")

    app.typeKey("k", modifierFlags: .command)

    let palette = app.descendants(matching: .any)["command-palette"]

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("Stop Presentation")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
  }

  /// Catches a presenter that opens a notes window on one display, or that never tells the speaker
  /// why the tagged notes are not shown. The deck's first slide has a speaker notes comment. With
  /// one display the run's output says to connect the projector and rerun, no second window opens,
  /// and the slides still step and stop.
  ///
  /// The display is the debug build's synthetic single display. It cannot prove what a real
  /// machine with one screen reports, or the mirrored and three-display outcomes.
  func testThePresenterOnOneDisplaySaysWhyTaggedNotesAreNotShown() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app, taggedNotes: true)
    let output = try String(contentsOfFile: run.output, encoding: .utf8)

    XCTAssertTrue(
      output.contains(
        "Only one display is in use. Connect the projector and rerun to see speaker notes."),
      "the run never said why the notes are not shown: \(output). \(errorText(run))")
    XCTAssertFalse(
      output.contains("To add speaker notes"), "the presenter did not see the tagged notes")
    XCTAssertFalse(mainWindow(2, in: app).exists, "a notes window opened on one display")
    XCTAssertEqual(app.windows.matching(identifier: "main-window").count, 1)

    func showsRed() -> Bool { share(of: window, matching: isRed).pixels > 0.01 }

    XCTAssertFalse(showsRed(), "the first slide shows an image")
    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(
      pollUntil(timeout: 20) { showsRed() },
      "the slides did not step with the notes left out. \(errorText(run))")
    XCTAssertFalse(mainWindow(2, in: app).exists, "a step opened a notes window")

    app.typeKey("k", modifierFlags: .command)

    XCTAssertTrue(
      app.descendants(matching: .any)["command-palette"].appears(timeout: 5),
      "the palette never showed")
    app.typeText("Stop Presentation")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
  }

  /// Catches a presenter that does not end, or ends with an error, when its slide pane is gone and
  /// the user revokes every controller. Ends the presenter with Revoke All Controllers, with
  /// nothing left to step.
  ///
  /// The terminal is disconnected and the slide pane is closed. The terminal holds the keyboard,
  /// and Revoke All Controllers from the palette ends the presenter without an error.
  ///
  /// Attaches `presenter-revoke-palette` and `presenter-after-revoke`.
  func testRevokeAllControllersEndsAPresenterWhoseSlidePaneIsClosed() throws {
    try write("PROMPT='%% '\nRPROMPT=''\n", to: scratch + "-shell/.zshrc")

    let app = launchApp(environment: Self.oneDisplay)
    let window = mainWindow(in: app)
    let (run, _) = try startPresenter(in: app)

    disconnectTerminal(in: app)

    window.descendants(matching: .any)["text-viewer"]
      .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    app.typeKey("w", modifierFlags: .command)

    XCTAssertTrue(
      window.descendants(matching: .any)["text-viewer"].disappears(timeout: 10),
      "the slide pane stayed open")

    let terminal = window.textViews["terminal"]

    terminal.click()

    XCTAssertTrue(
      waitFor(window.groups["pane-1"], timeout: 10) { $0 == "focused" },
      "the terminal never took the keyboard. \(focusReport(app))")

    app.typeKey("k", modifierFlags: .command)

    let palette = app.descendants(matching: .any)["command-palette"]

    XCTAssertTrue(palette.appears(timeout: 5), "the palette never showed")
    app.typeText("Revoke All Controllers")
    keepElementScreenshot(window, named: "presenter-revoke-palette")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(waitForFile(run.status), "exit=0\n", errorText(run))
    keepElementScreenshot(window, named: "presenter-after-revoke")
  }

  /// Disconnects the first pane from its badge menu, as a user does once the slide shows.
  private func disconnectTerminal(in app: XCUIApplication) {
    let window = mainWindow(in: app)

    window.buttons["pane-control-1"].click()

    let disconnect = app.menuItems["pane-control-disconnect"]

    XCTAssertTrue(disconnect.appears(timeout: 5), "the badge showed no menu")
    disconnect.click()

    let badge = window.buttons["pane-control-1"]

    XCTAssertTrue(
      pollUntil(timeout: 10) { !badge.exists || badge.value as? String != "remote-controlled" },
      "the terminal stayed remote-controlled")
  }

  /// Keeps a screenshot of uniterm's own element, never of the screen.
  private func keepScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
