import AppKit
import DirectoryTestSupport
import TerminalTestSupport
import Theme
import XCTest

@testable import TerminalSurface

/// Reads a frame back from a real libghostty session, hosted in a window that is never shown.
///
/// These tests start a real child that draws known colors and a Kitty graphics image, so each costs
/// about a second. A fake session cannot prove what they prove: that the patched libghostty draws
/// the current frame, that the pixels survive the copy out of the render thread, and that a hidden
/// session gives its current cells and not the last frame it showed.
@MainActor
final class TerminalFrameCaptureTests: XCTestCase {
  private var sandbox: URL!
  private var engine: GhosttyTerminalEngine!
  private var pasteboard: NSPasteboard!
  private var window: NSWindow!
  private var sessions: [any TerminalSession] = []

  override func setUp() async throws {
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-frame-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "home"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appending(path: "home/.zshrc"))

    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    engine = try TestTerminal.makeEngine(
      configDirectory: sandbox.appending(path: "config"), home: sandbox.appending(path: "home"),
      pasteboard: pasteboard)

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    for session in sessions { session.close() }

    sessions = []
    engine = nil
    pasteboard.releaseGlobally()
    window.close()
    try? FileManager.default.removeItem(at: sandbox)
  }

  /// Runs a shell script in a session sized to the window. The script ends in `exec sleep`, so
  /// closing the session leaves no process behind.
  private func start(script: String) throws -> any TerminalSession {
    let session = try launch(script: script)
    try size(session)

    return session
  }

  /// Starts the child of a session that has no size yet. The child runs the script once its terminal
  /// has the size that `size(_:)` gives it.
  ///
  /// A session starts on a grid of 800 by 600 pixels, and libghostty applies a resize 25 ms late. A
  /// child that drew before then would color only that small grid, and nothing would color the rest.
  /// So the child compares its own `stty size` with the grid the test wrote. The view's `gridSize`
  /// changes before the terminal does, so it cannot tell the test when to go on.
  private func launch(script: String) throws -> any TerminalSession {
    let gate =
      ": > '\(waiting.path)'; "
      + "until [ -s '\(grid.path)' ] && [ \"$(stty size)\" = \"$(cat '\(grid.path)')\" ]; "
      + "do sleep 0.01; done; "
    let launch = TerminalLaunch.program(
      ["/bin/sh", "-c", gate + script], workingDirectory: .testing(sandbox.path),
      fallbackDirectory: .testing(sandbox.path))
    let session = try engine.makeSession(launch: launch, clipboardPolicy: .interactive)

    sessions.append(session)

    return session
  }

  /// Puts a launched session in the window, and tells its child the grid to wait for.
  private func size(_ session: any TerminalSession) throws {
    session.view.frame = window.contentView!.bounds
    window.contentView!.addSubview(session.view)

    let size = session.gridSize
    try "\(size.rows) \(size.columns)\n".write(to: grid, atomically: true, encoding: .utf8)
  }

  /// The file a child makes once it runs, before it waits for its size.
  private var waiting: URL { sandbox.appending(path: "waiting") }

  /// The file that holds the final grid, as `stty size` prints it.
  private var grid: URL { sandbox.appending(path: "grid") }

  private func frame(of session: any TerminalSession) async -> Result<
    TerminalFrame, TerminalFrameFailure
  > {
    await withCheckedContinuation { continuation in
      session.captureFrame { continuation.resume(returning: $0) }
    }
  }

  private func image(of session: any TerminalSession) async throws -> FramePixels {
    let frame = try await frame(of: session).get()

    return FramePixels(frame.image)
  }

  /// Takes frames until `condition` holds, since the child's output reaches the terminal after the
  /// session starts. It polls every 50 ms for at most 20 seconds, and the first wait of a test
  /// ends in about 0.1 to 0.5 seconds on a warm machine. A real child cannot be given a clock, so
  /// the poll is the cost of a real child. A capture that never shows the output fails the test with
  /// the last frame's counts.
  private func waitForFrame(
    of session: any TerminalSession, _ description: String, timeout: Duration = .seconds(20),
    _ condition: (FramePixels) -> Bool
  ) async throws -> FramePixels {
    let deadline = ContinuousClock.now + timeout
    var last: FramePixels?

    while ContinuousClock.now < deadline {
      let pixels = try await image(of: session)

      if condition(pixels) { return pixels }

      last = pixels
      try await Task.sleep(for: .milliseconds(50))
    }

    let expected = (try? String(contentsOf: grid, encoding: .utf8)) ?? "none"
    XCTFail(
      "timed out waiting for \(description). Last frame: \(last?.summary ?? "none"). "
        + "The child waited for the grid \(expected.trimmingCharacters(in: .newlines)), "
        + "and the view's is now \(session.gridSize.rows) \(session.gridSize.columns)")
    throw CancellationError()
  }

  private static let red = #"\033[48;2;255;0;0m"#
  private static let blue = #"\033[48;2;0;0;255m"#
  private static let clear = #"\033[2J\033[H"#

  /// Catches a fixture whose child can draw before its terminal has its size. The child is running
  /// before the view is sized, which is what a fast machine does by chance. A child that drew at
  /// once would color only the small grid a session starts with, and the frame would stay that way.
  func testAChildThatRunsBeforeItsViewIsSizedStillDrawsTheWholeScreen() async throws {
    let session = try launch(script: #"printf "\#(Self.red)\#(Self.clear)"; exec sleep 600"#)
    let deadline = ContinuousClock.now + .seconds(20)

    while !FileManager.default.fileExists(atPath: waiting.path) {
      guard ContinuousClock.now < deadline else { return XCTFail("the child never ran") }

      try await Task.sleep(for: .milliseconds(5))
    }

    try size(session)

    _ = try await waitForFrame(of: session, "the red screen") {
      $0.count(.red) > $0.width * $0.height / 2
    }
  }

  /// Catches a capture that is blank, in the wrong color, or missing what libghostty draws itself.
  /// The screen is red, with a block of blue cells and a Kitty graphics image of green. Each color
  /// is counted in the frame, so a blank frame, a frame of the wrong size, and a frame without the
  /// image each fail. The expected areas come from the grid, not from the frame.
  func testAFrameHoldsTheColorsAndTheImageThatAreOnScreen() async throws {
    let script =
      #"printf "\#(Self.red)\#(Self.clear)\#(Self.blue)\033[10;1H          \033[0m\033[H"#
      + #"\033_Ga=T,f=24,s=2,v=2,c=10,r=4,q=2;AP8AAP8AAP8AAP8A\033\\\\"; exec sleep 600"#
    let session = try start(script: script)

    let grid = session.gridSize
    let frame = try await waitForFrame(of: session, "the image and the colors") {
      $0.count(.green) > 0 && $0.count(.blue) > 0
    }

    let view = session.view
    let backing = view.convertToBacking(view.bounds.size)

    XCTAssertEqual(frame.width, Int(backing.width), "the frame is not the view's size in pixels")
    XCTAssertEqual(frame.height, Int(backing.height))

    let cell = Double(frame.width * frame.height) / Double(grid.columns * grid.rows)

    XCTAssertGreaterThan(Double(frame.count(.green)), 0.6 * 40 * cell, "the image is missing")
    XCTAssertGreaterThan(Double(frame.count(.blue)), 0.6 * 10 * cell, "the blue cells are missing")
    XCTAssertGreaterThan(
      Double(frame.count(.red)), 0.5 * Double(grid.columns * grid.rows - 60) * cell,
      "the red screen is missing")
  }

  /// Catches a frame that mixes two screens of a child that redraws as fast as it can. Each redraw
  /// is one write, and each frame holds one color down its right side, away from the cursor. It
  /// proves that the update before the draw takes the terminal's state whole, and that no frame is
  /// built from half a redraw.
  ///
  /// It does not prove the draw lock. The render thread runs the message and the draw one after the
  /// other, so no draw overlaps the copy here, and removing the lock would not fail this test. The
  /// lock is structural and untested.
  func testEachFrameOfARedrawingScreenHoldsOneScreen() async throws {
    let script =
      #"while :; do printf "\#(Self.red)\#(Self.clear)"; printf "\#(Self.blue)\#(Self.clear)"; done"#
    let session = try start(script: script)

    _ = try await waitForFrame(of: session, "a redrawing screen") {
      $0.count(.red) + $0.count(.blue) > $0.width * $0.height / 2
    }

    for _ in 0..<60 {
      let frame = try await image(of: session)
      let x = frame.width * 3 / 4
      let colors = Set(
        stride(from: frame.height / 10, to: frame.height * 9 / 10, by: 6).map {
          frame.classify(x, $0)
        })

      XCTAssertEqual(colors.count, 1, "a frame mixed \(colors)")
    }
  }

  /// Catches a live terminal surface that stops taking keys or stops drawing once its view moves to
  /// another window. The shell draws a red screen in the source window and waits for a line. Keys
  /// that the destination window dispatches reach the shell, and the blue screen it answers with
  /// is drawn there.
  ///
  /// It moves the view by hand between two plain windows. It cannot prove the app's Pop Out Pane,
  /// which the windows UI tests drive.
  func testLiveSurfaceAcceptsKeysAndDrawsAfterMovingWindows() async throws {
    let script =
      #"printf "\#(Self.red)\#(Self.clear)"; read line; if [ "$line" = go ]; then printf "\#(Self.blue)\#(Self.clear)"; fi; "#
      + "exec sleep 600"
    let session = try start(script: script)
    let view = session.view
    XCTAssertTrue(window.makeFirstResponder(view))

    _ = try await waitForFrame(of: session, "the red screen in the source window") {
      $0.count(.red) > $0.width * $0.height / 2
    }

    let destination = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 360), styleMask: [.titled],
      backing: .buffered, defer: false)
    destination.isReleasedWhenClosed = false
    defer { destination.close() }

    view.removeFromSuperview()
    let content = try XCTUnwrap(destination.contentView)
    view.frame = content.bounds
    content.addSubview(view)

    XCTAssertTrue(view.window === destination)
    XCTAssertTrue(destination.makeFirstResponder(view))
    XCTAssertTrue(destination.firstResponder === view)

    for (characters, keyCode) in [("g", 5), ("o", 31), ("\r", 36)] as [(String, UInt16)] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: destination.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
      destination.sendEvent(event)
    }

    _ = try await waitForFrame(of: session, "the blue screen in the destination window") {
      $0.count(.blue) > $0.width * $0.height / 2
    }
  }

  /// Catches a stale frame from a hidden session. The screen is red until the child is told to turn
  /// it blue, which happens after the view is hidden and the renderer told it is occluded. A frame
  /// that is the last one drawn would stay red.
  func testAHiddenSessionGivesItsCurrentCellsAndNotItsLastFrame() async throws {
    let script =
      #"printf "\#(Self.red)\#(Self.clear)"; read line; printf "\#(Self.blue)\#(Self.clear)"; "#
      + "exec sleep 600"
    let session = try start(script: script)

    _ = try await waitForFrame(of: session, "the red screen") {
      $0.count(.red) > $0.width * $0.height / 2
    }

    session.view.isHidden = true
    session.setVisible(false)
    session.send(text: "go\n")

    let frame = try await waitForFrame(of: session, "the blue screen while hidden") {
      $0.count(.blue) > $0.width * $0.height / 2
    }

    XCTAssertEqual(frame.count(.red), 0, "the hidden frame still holds the old screen")
  }

  /// Catches a frame tagged with the wrong color space. libghostty converts the color a program asks
  /// for into its surface's space, so a pixel reads back as the color that was asked for only when
  /// the image carries the surface's own tag. The bytes of a color that is not a primary differ
  /// between the two spaces, so an image tagged sRGB instead would read back shifted. The test checks
  /// that the bytes differ from the asked color, which is what makes the tag matter, and then that
  /// the readback matches the asked color. The asked color is the expected value, and nothing is
  /// derived from the capture.
  func testAFrameCarriesTheColorSpaceItsSurfaceIsTaggedWith() async throws {
    let asked = [200, 100, 50]
    let session = try start(
      script: #"printf "\033[48;2;200;100;50m\#(Self.clear)"; exec sleep 600"#)

    let frame = try await waitForFrame(of: session, "the screen of the new color") {
      zip($0.rgb($0.width * 3 / 4, $0.height / 2), asked).allSatisfy { abs($0 - $1) <= 3 }
    }

    let image = try await self.frame(of: session).get().image
    let data = try XCTUnwrap(image.dataProvider?.data as Data?)
    let at = (image.height / 2) * image.bytesPerRow + (image.width * 3 / 4) * 4
    let raw = [Int(data[at + 2]), Int(data[at + 1]), Int(data[at])]

    XCTAssertGreaterThan(
      zip(raw, asked).map { abs($0 - $1) }.max() ?? 0, 6,
      "the surface holds \(raw), which equals what was asked, so the tag would not matter")

    let read = frame.rgb(frame.width * 3 / 4, frame.height / 2)

    for (got, want) in zip(read, asked) {
      XCTAssertEqual(Double(got), Double(want), accuracy: 3, "\(read) is not \(asked)")
    }
  }

  /// Catches two captures that share one buffer. Both are asked before either finishes, and each
  /// gets its own complete frame.
  func testTwoCapturesAtOnceEachGetTheirOwnFrame() async throws {
    let session = try start(script: #"printf "\#(Self.red)\#(Self.clear)"; exec sleep 600"#)

    _ = try await waitForFrame(of: session, "the red screen") {
      $0.count(.red) > $0.width * $0.height / 2
    }

    let results = await withCheckedContinuation {
      (continuation: CheckedContinuation<[Result<TerminalFrame, TerminalFrameFailure>], Never>) in
      let collected = FrameResults()

      for _ in 0..<2 {
        session.captureFrame { result in
          collected.values.append(result)

          if collected.values.count == 2 { continuation.resume(returning: collected.values) }
        }
      }

      XCTAssertTrue(collected.values.isEmpty, "a capture finished before it returned")
    }

    let a = FramePixels(try results[0].get().image)
    let b = FramePixels(try results[1].get().image)

    XCTAssertEqual(a.width, b.width)
    XCTAssertEqual(a.height, b.height)
    XCTAssertGreaterThan(a.count(.red), a.width * a.height / 2)
    XCTAssertGreaterThan(b.count(.red), b.width * b.height / 2)
  }

  /// Catches a capture that never completes when its session closes first. The completion runs
  /// once, which the continuation enforces, since a second call traps. A capture asked of a closed
  /// session fails at once.
  func testACaptureStillPendingWhenTheSessionClosesCompletesOnce() async throws {
    let session = try start(script: #"printf "\#(Self.red)\#(Self.clear)"; exec sleep 600"#)

    let first = await withCheckedContinuation {
      (continuation: CheckedContinuation<Result<TerminalFrame, TerminalFrameFailure>, Never>) in
      session.captureFrame { continuation.resume(returning: $0) }
      session.close()
    }

    sessions = []

    if case .success(let frame) = first { XCTAssertGreaterThan(frame.image.width, 0) }

    let after = await frame(of: session)

    XCTAssertEqual(after.errorValue, .failed)
  }
}

@MainActor
private final class FrameResults {
  var values: [Result<TerminalFrame, TerminalFrameFailure>] = []
}

private enum FrameColor: Hashable {
  case red
  case green
  case blue
  case other
}

/// The pixels of a frame in sRGB, with row 0 on top. It reads through a context of its own, so it
/// proves nothing about how the frame was built.
private struct FramePixels {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  init(_ image: CGImage) {
    width = image.width
    height = image.height

    var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)

    buffer.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)

      context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    bytes = buffer
  }

  func classify(_ x: Int, _ y: Int) -> FrameColor {
    let at = (y * width + x) * 4
    let (r, g, b, a) = (bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3])

    guard a == 255 else { return .other }

    if r > 200, g < 60, b < 60 { return .red }
    if g > 180, r < 80, b < 80 { return .green }
    if b > 200, r < 60, g < 60 { return .blue }

    return .other
  }

  func rgb(_ x: Int, _ y: Int) -> [Int] {
    let at = (y * width + x) * 4

    return [Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2])]
  }

  func count(_ color: FrameColor) -> Int {
    var total = 0

    for y in 0..<height {
      for x in 0..<width where classify(x, y) == color { total += 1 }
    }

    return total
  }

  var summary: String {
    "\(width)x\(height) red \(count(.red)) green \(count(.green)) blue \(count(.blue))"
  }
}

extension Result {
  fileprivate var errorValue: Failure? {
    if case .failure(let failure) = self { return failure }

    return nil
  }
}
