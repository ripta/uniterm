import XCTest

/// Runs the bundled `uniterm` command against the launched app, from a terminal pane in that app,
/// as a user would.
///
/// The UI test runner is sandboxed, and a process it starts inherits the sandbox, so it can
/// neither connect to the app's socket nor copy the command. The app is not sandboxed, and the
/// shell in its terminal is the app's child. The tests therefore write a small shell script into
/// the scratch folder, type its path into the terminal, and read the files the script writes.
///
/// The app listens in a folder of its own, so the command's address is the test instance's
/// well-known socket in that folder. No test connects to the user's real address, and every run
/// names its socket. What only the real app shows is the wiring of the scripting host to the
/// windows, which the package tests replace with a stand-in.
@MainActor
final class ScriptRunUITests: UnitermUITestCase {
  /// Catches a scripting host that is not wired to the real windows. The user enables remote
  /// control on the terminal's pane first. One script posts a status message, lists the windows and
  /// panes, and opens a pane. The status bar shows the message, a
  /// second pane appears, and the listing reaches the command's own standard output.
  ///
  /// The shell runs the command again while it exits 69, no uniterm reachable, for up to ten
  /// seconds. A bound socket file exists before the app listens, so the retry is a real connect.
  /// A script that ran is never run again, since it exits with another status.
  func testARunDrivesTheRealAppFromTheBundledCommand() throws {
    let command = try bundledCommand()
    let app = launchApp()
    let window = app.windows["main-window"]

    _ = waitForTerminal(in: app)
    XCTAssertFalse(window.groups["pane-2"].exists)

    enableRemoteControl(pane: 1, in: app)

    let fixture = scratch + "-run.janet"
    let shell = scratch + "-run.sh"
    let output = scratch + "-run.out"
    let errors = scratch + "-run.err"
    let status = scratch + "-run.status"

    try write(
      """
      (declare-permissions {:name "Synthetic Run"}
        {:kind :pane-control})

      (import uniterm)

      (def windows (uniterm/list-windows))
      (def panes (uniterm/list-panes ((windows 0) :window-id)))
      (def made (uniterm/open-pane :terminal ((panes 0) :pane-id)))

      (uniterm/post-status :info "status from a ui test script")
      (print "windows " (length windows))
      (print "panes " (length panes))
      (print "opened " (string/has-prefix? "p:" (made :pane-id)))
      (print "args " (string/join (slice (dyn :args) 1) " "))
      """, to: fixture)

    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        "\(command)" run --socket "\(testSocket)" "\(fixture)" one two > "\(output)" 2> "\(errors)"
        code=$?
        [ $code -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      echo "exit=$code" > "\(status)"
      """, to: shell)

    defer {
      for path in [fixture, shell, output, errors, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)
    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the command")
    let errorText = (try? String(contentsOfFile: errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errorText)

    let printed = try String(contentsOfFile: output, encoding: .utf8)

    XCTAssertEqual(
      printed.split(separator: "\n").map(String.init),
      ["windows 1", "panes 1", "opened true", "args one two"])

    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 10), "the pane never opened")

    let message = window.staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("status from a ui test script") },
      "the status bar never showed the script's message")
  }

  /// Catches a PDF input that is garbage or locked starting the script anyway, opening a pane, or
  /// ending with no reason. The run asks for approval first, since the PDF's folder is the grant.
  /// After it, the sandboxed reader refuses the file and the command ends the run with a message
  /// that names the PDF and why. The script prints nothing and opens no pane.
  ///
  /// Attaches `bad-pdf-input-ended`.
  func testAPDFInputThatCannotBeReadEndsTheRunAfterApprovalWithAMessage() throws {
    let app = launchApp()
    let window = app.windows["main-window"]

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-bad-pdf-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let pdf = folder.appendingPathComponent("broken.pdf")

    try Data("this is not a pdf".utf8).write(to: pdf)

    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic PDF Reader"}
        {:kind :pane-control}
        {:kind :input-file})

      (import uniterm)

      (print "ran with " (uniterm/input-kind))
      (flush)
      """, named: "bad-pdf", arguments: [pdf.path], in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(run.status), "the shell never finished the command")
    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? ""

    keepElementScreenshot(window, named: "bad-pdf-input-ended")

    XCTAssertNotEqual(result, "exit=0\n", "a PDF that cannot be read ran the script")
    XCTAssertTrue(errors.contains("cannot read the PDF"), errors)
    XCTAssertTrue(errors.contains("not a PDF"), errors)
    XCTAssertEqual(
      (try? String(contentsOfFile: run.output, encoding: .utf8)) ?? "", "",
      "the script ran before the PDF was read")
    XCTAssertFalse(window.groups["pane-2"].exists, "a pane opened for a PDF that cannot be read")
  }

  /// Catches a script's file open that the real app does not route, or that lands outside the pane
  /// the script names. The script reads under path-read and holds pane control. A folder opens in
  /// a new terminal pane beside the script's own, and a Markdown file named into a text viewer the
  /// script opened lands there as a tab. The script prints both outcomes.
  ///
  /// Attaches `script-file-open`.
  func testAScriptOpensAFolderInANewPaneAndAFileAsATabInThePaneItNames() throws {
    let app = launchApp()
    let window = app.windows["main-window"]

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-file-open-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    let project = folder.appendingPathComponent("project", isDirectory: true)
    let notes = folder.appendingPathComponent("notes.md")

    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try Data("# Synthetic notes from a ui test\n".utf8).write(to: notes)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic File Open"}
        {:kind :pane-control}
        {:kind :path-read :directories ["\(folder.path)"]})

      (import uniterm)

      (def own ((uniterm/list-windows) 0))
      (def made (uniterm/open-file "\(project.path)"))
      (def viewer (uniterm/open-pane :text-viewer (own :pane-id) :control :remote-controlled))
      (def tab (uniterm/open-file "\(notes.path)" :pane (viewer :pane-id)))

      (print "folder " (made :outcome) " " (made :new-pane))
      (print "file " (tab :outcome) " " (= (tab :pane-id) (viewer :pane-id)))
      """, named: "file-open", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(run.status), "the shell never finished the script")
    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errors)

    // A pane's identifier carries its node ID, and the group the first open made took an ID of its
    // own, so the panes are counted rather than named. The viewer opened last, so once it shows,
    // both opens have landed.
    let panes = window.groups.matching(NSPredicate(format: "identifier MATCHES 'pane-[0-9]+'"))

    XCTAssertTrue(
      window.descendants(matching: .any)["text-viewer"].appears(timeout: 10),
      "the text viewer never opened")
    XCTAssertEqual(panes.count, 3, "the script's two opens did not leave three panes")

    keepElementScreenshot(window, named: "script-file-open")

    let printed = try String(contentsOfFile: run.output, encoding: .utf8)

    XCTAssertEqual(
      printed.split(separator: "\n").map(String.init),
      ["folder opened true", "file opened true"])
  }

  /// Catches a command that hangs or misleads when no app listens, and a copy of the command that
  /// runs anyway. A missing socket is reported as no app with the status no other failure uses.
  /// A copy of the bundled command, outside any bundle, is refused with a message to reinstall.
  func testTheBundledCommandReportsNoAppAndRefusesACopyOfItself() throws {
    let command = try bundledCommand()
    let app = launchApp()

    _ = waitForTerminal(in: app)

    let fixture = scratch + "-noop.janet"
    let shell = scratch + "-refuse.sh"
    let copy = scratch + "-uniterm-copy"
    let missing = scriptDirectory + "/missing.sock"
    let noneOut = scratch + "-none.err"
    let refusedOut = scratch + "-refused.err"
    let status = scratch + "-refuse.status"

    try write("(print 1)\n", to: fixture)

    try write(
      """
      "\(command)" run --socket "\(missing)" "\(fixture)" > /dev/null 2> "\(noneOut)"
      none=$?
      cp "\(command)" "\(copy)"
      "\(copy)" run --socket "\(missing)" "\(fixture)" > /dev/null 2> "\(refusedOut)"
      refused=$?
      echo "none=$none refused=$refused" > "\(status)"
      """, to: shell)

    defer {
      for path in [fixture, shell, copy, noneOut, refusedOut, status] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    let result = try XCTUnwrap(waitForFile(status), "the shell never finished the commands")

    XCTAssertEqual(result, "none=69 refused=78\n")

    let none = try String(contentsOfFile: noneOut, encoding: .utf8)
    let refused = try String(contentsOfFile: refusedOut, encoding: .utf8)

    XCTAssertTrue(none.contains("no uniterm is reachable"), none)
    XCTAssertTrue(refused.contains("Reinstall"), refused)
  }

  // MARK: Captures

  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// Janet that reads the PNG behind a capture chunk by chunk, writes its bytes to standard output,
  /// frees the handle, and returns how many bytes it read. A script's sandbox opens no file, so the
  /// shell's redirect is what puts the image on disk.
  private static let writePNG = """
    (defn write-png [shot]
      (var offset 0)
      (var more true)

      (while more
        (def data ((uniterm/read-capture (shot :handle) offset) :data))

        (if (empty? data)
          (set more false)
          (do
            (file/write stdout data)
            (+= offset (length data)))))

      (file/flush stdout)
      (uniterm/discard-capture (shot :handle))

      offset)
    """

  /// Catches a script's capture of its own tab that is refused, that hands back a handle no read
  /// answers, or whose chunks do not join into the PNG the reply sized. The package tests answer a
  /// script's capture from a stand-in host, and the exec pane's test covers a driver. Only this
  /// sends a script's capture through the real window to a real terminal.
  ///
  /// The test reads the PNG's signature and its length. It cannot prove the image shows the
  /// terminal's text.
  func testAScriptCapturesItsOwnTabAndReadsThePNG() throws {
    let app = launchApp()

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let run = try startScript(
      """
      (declare-permissions {:name "Synthetic Capture"}
        {:kind :pane-control}
        {:kind :pane-capture})

      (import uniterm)

      \(Self.writePNG)

      (def shot (uniterm/capture :own-tab))

      (eprint "size " (shot :size) " read " (write-png shot) " clamped " (shot :clamped))
      """, named: "capture", in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    let result = try XCTUnwrap(waitForFile(run.status), "the shell never finished the script")
    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errors)

    let image = try Data(contentsOf: URL(fileURLWithPath: run.output))

    XCTAssertEqual(Array(image.prefix(8)), Self.pngSignature, "the script's output is not a PNG")
    XCTAssertTrue(
      errors.contains("size \(image.count) read \(image.count) clamped false"),
      "the reply's size, the bytes read, and the \(image.count) bytes written disagree: \(errors)")
  }

  /// Catches a capture of a minimized window that gives a terminal no image, and one that draws a
  /// viewer the user cannot see instead of refusing it by the published name. A terminal draws its
  /// frame fresh from its cells, so its capture needs no window on screen. A text viewer draws its
  /// own views, and its capture of a minimized window is refused with `window-minimized`.
  ///
  /// The script opens a text viewer beside its terminal and waits on its standard input. The test
  /// minimizes the window with its minimize button and writes the file the shell waits for, which
  /// lets the script go on. A script's own tab is always a terminal, so the viewer is a pane the
  /// script opened, captured as a pane.
  ///
  /// The app shows a test nothing that says when a window has finished minimizing. The capture's
  /// own refusal is the only signal, so the script captures the viewer until it is refused, at most
  /// 100 times, and stops at the first failure of any kind. The terminal is captured after that
  /// refusal, so the window is minimized when its image is taken. The test therefore cannot catch a
  /// viewer capture that succeeds for a moment after the window has minimized.
  func testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused() throws {
    let app = launchApp()
    let window = mainWindow(in: app)

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    let release = scratch + "-minimized.release"
    let run = try startHeldScript(
      """
      (declare-permissions {:name "Synthetic Minimized Capture"}
        {:kind :pane-control}
        {:kind :pane-capture})

      (import uniterm)

      \(Self.writePNG)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :text-viewer :control :remote-controlled}]}))

      (def [_ placed] (layout :panes))
      (def viewer (placed :pane-id))

      (file/read stdin :line)

      (var refusal nil)
      (var captures 0)

      (while (and (nil? refusal) (< captures 100))
        (def [ok result] (protect (uniterm/capture viewer :of :pane)))

        (if ok
          (do
            (uniterm/discard-capture (result :handle))
            (++ captures)
            (os/sleep 0.1))
          (set refusal
               (if (struct? result)
                 (string (result :kind) " " (result :message))
                 (string "error " result)))))

      (eprint "viewer " (or refusal "captured every time"))

      (def shot (uniterm/capture :own-tab))

      (eprint "terminal size " (shot :size) " read " (write-png shot))
      """, named: "minimized", release: release, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    XCTAssertTrue(
      window.buttons["text-viewer-open"].appears(timeout: 30),
      "the script never opened its viewer. Its standard error: "
        + ((try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "none"))

    let minimize = window.buttons[XCUIIdentifierMinimizeWindow]

    XCTAssertTrue(waitUntilHittable(minimize), "the window's minimize button cannot take a click")
    minimize.click()

    try write("go\n", to: release)

    let result = try XCTUnwrap(waitForFile(run.status), "the shell never finished the script")
    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errors)

    let lines = errors.split(separator: "\n").map(String.init)

    XCTAssertTrue(
      lines.contains { $0.hasPrefix("viewer ") && $0.contains(" window-minimized: ") },
      "the viewer's capture was not refused as window-minimized: \(errors)")

    let image = try Data(contentsOf: URL(fileURLWithPath: run.output))

    XCTAssertEqual(
      Array(image.prefix(8)), Self.pngSignature,
      "the terminal's capture in a minimized window is not a PNG: \(errors)")
    XCTAssertTrue(
      lines.contains("terminal size \(image.count) read \(image.count)"),
      "the reply's size, the bytes read, and the \(image.count) bytes written disagree: \(errors)")
  }

  /// Catches a script's capture of a real terminal tab, a real web page, or a real map that comes
  /// back the wrong size or blank. The package tests prove each capture against fixture views in a
  /// test host. Only the real app shows that a terminal, a loaded page, and MapKit's view give an
  /// image of what the pane shows.
  ///
  /// The script opens a browser pane and a map pane with no file beside its own terminal, opens a
  /// loopback page in a tab of its own, then waits until the test has seen the page load. It captures its own tab, the page's
  /// tab, and the map's tab, each by its handle, and writes the three PNGs one after another to its
  /// standard output. Each PNG must be its view's size at the screen's scale, and not one flat
  /// color. The test cannot prove the images show the right pixels. A person reads that in the
  /// window's screenshot and the three captures it keeps under the review id `uterm-054-m5-program-captures`.
  ///
  /// A map whose tiles failed to load refuses its capture by design, with `tiles-unavailable`. The
  /// test then skips once the terminal's and the page's images have passed, since the machine has no
  /// map to capture.
  func testAScriptCapturesARealTerminalPageAndMap() throws {
    let capturesCheck = "uterm-054-m5-program-captures"
    let app = launchApp()
    let window = mainWindow(in: app)
    let server = BrowserFixtureServer(scratch: scratch)

    addTeardownBlock { server.stop() }

    _ = waitForTerminal(in: app)
    enableRemoteControl(pane: 1, in: app)

    try server.write(
      page: "capture.html",
      """
      <!doctype html><title>Capture</title><h1>Capture fixture</h1>
      <div style="background:#2a6fdb;width:240px;height:120px"></div>
      <p>The amber lantern swings over the quiet harbor.</p>
      """)

    let port = try server.start(in: self, app: app)
    let release = scratch + "-real-captures.release"
    let run = try startHeldScript(
      """
      (declare-permissions {:name "Synthetic Real Captures"}
        {:kind :pane-control}
        {:kind :pane-capture}
        {:kind :browser-navigation})

      (import uniterm)

      \(Self.writePNG)

      (def me (get (uniterm/list-windows) 0))
      (def layout
        (uniterm/request-layout
          (me :pane-id)
          {:split :row
           :children [{:pane-id (me :pane-id)}
                      {:open :browser :control :remote-controlled}
                      {:open :map-viewer :control :remote-controlled}]}))

      (def [_ web atlas] (layout :panes))
      (def page
        (uniterm/send-command (web :pane-id) :browser 0 :open
                              {:url "http://127.0.0.1:\(port)/capture.html"}))

      (file/read stdin :line)

      (eprint "terminal " (write-png (uniterm/capture :own-tab)))
      (eprint "browser " (write-png (uniterm/capture (page :tab-id))))

      (def [ok result] (protect (uniterm/capture (atlas :tab-id))))

      (if ok
        (eprint "map " (write-png result))
        (eprint "map refused "
                (if (struct? result) (string (result :kind) " " (result :message)) result)))
      """, named: "real-captures", release: release, in: app)

    answerFirstReview(in: app, pressing: "pending-requests-allow-session")

    // The pane also holds the tab the layout opened, which loads nothing, so the page's web view is
    // the one that shows the fixture's heading.
    let page = window.webViews.containing(
      NSPredicate(format: "value == 'Capture fixture' OR label == 'Capture fixture'")
    ).firstMatch
    let mapView = window.descendants(matching: .any)["map-viewer-map"]

    XCTAssertTrue(
      page.staticTexts["Capture fixture"].appears(timeout: 30),
      "the page never showed. The server saw \(server.requests). The script's standard error: "
        + ((try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? "none"))
    XCTAssertTrue(mapView.appears(timeout: 20), "the script's map pane never showed")

    XCTAssertTrue(
      waitForForeground(app, activating: true),
      "uniterm was not frontmost, so no screenshot was taken")
    settleForScreenshot()
    keepForReview(window, check: capturesCheck, name: "window")

    try write("go\n", to: release)

    let result = try XCTUnwrap(waitForFile(run.status), "the shell never finished the script")
    let errors = (try? String(contentsOfFile: run.errors, encoding: .utf8)) ?? ""

    XCTAssertEqual(result, "exit=0\n", errors)

    let lines = errors.split(separator: "\n").map(String.init)

    func length(of name: String) -> Int? {
      lines.first { $0.hasPrefix(name + " ") }.flatMap { Int($0.dropFirst(name.count + 1)) }
    }

    let output = try Data(contentsOf: URL(fileURLWithPath: run.output))
    let folder = URL(fileURLWithPath: scratch + "-real-captures", isDirectory: true)
    var offset = 0

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    // The PNGs sit in the output in the order the script captured them, each as long as the script
    // said it read.
    func nextPNG(_ name: String) throws -> URL {
      let count = try XCTUnwrap(
        length(of: name), "the script gave no length for \(name): \(errors)")
      let bytes = output.subdata(in: offset..<min(offset + count, output.count))
      let file = folder.appendingPathComponent("\(name).png")

      XCTAssertEqual(bytes.count, count, "the output holds less of \(name) than the script read")
      XCTAssertEqual(Array(bytes.prefix(8)), Self.pngSignature, "\(name)'s capture is not a PNG")
      try bytes.write(to: file)
      offset += count

      // The capture is the script's own image, not a screenshot the test takes, so it is kept as
      // data under the name a review screenshot carries.
      let kept = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.png")

      kept.name = "review--\(capturesCheck)--\(name)-capture"
      kept.lifetime = .keepAlways
      add(kept)

      return file
    }

    let terminal = window.groups["pane-1"].textViews["terminal"]

    try expectSavedScreenshot(at: try nextPNG("terminal"), toCover: terminal, in: window)
    try expectSavedScreenshot(at: try nextPNG("browser"), toCover: page, in: window)

    if let refusal = lines.first(where: { $0.hasPrefix("map refused ") }) {
      XCTAssertTrue(refusal.contains("tiles-unavailable"), "the map's capture failed: \(refusal)")
      throw XCTSkip("the map's tiles did not load on this machine, so its capture is refused")
    }

    try expectSavedScreenshot(at: try nextPNG("map"), toCover: mapView, in: window)
    XCTAssertEqual(offset, output.count, "the output holds more than the three PNGs")
  }

  /// Starts a script as `startScript` does, with its standard input held closed to it until the
  /// test writes the file at `release`. The script waits by reading a line, since its sandbox opens
  /// no file.
  ///
  /// The feeder also stops when the command ends, so a command that found no uniterm yet is run
  /// again instead of waiting on a line nobody reads. The command's status crosses the pipe's
  /// subshell through a file.
  private func startHeldScript(
    _ source: String, named name: String, release: String, in app: XCUIApplication
  ) throws -> ScriptRun {
    let command = try bundledCommand()
    let script = scratch + "-\(name).janet"
    let shell = scratch + "-\(name).sh"
    let ended = scratch + "-\(name).ended"
    let code = scratch + "-\(name).code"
    let run = ScriptRun(
      status: scratch + "-\(name).status", output: scratch + "-\(name).out",
      errors: scratch + "-\(name).err")

    try write(source, to: script)
    try write(
      """
      attempts=0
      while [ $attempts -lt 100 ]; do
        rm -f "\(ended)"
        ( while [ ! -e "\(release)" ] && [ ! -e "\(ended)" ]; do sleep 0.1; done; echo released ) |
          { "\(command)" run --socket "\(testSocket)" "\(script)" > "\(run.output)" 2> "\(run.errors)"
            echo $? > "\(code)"
            : > "\(ended)"; }
        code=$(cat "\(code)")
        [ "$code" -ne 69 ] && break
        attempts=$((attempts + 1))
        sleep 0.1
      done
      echo "exit=$code" > "\(run.status)"
      """, to: shell)

    addTeardownBlock {
      for path in [script, shell, ended, code, release, run.status, run.output, run.errors] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    return run
  }
}
