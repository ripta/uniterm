import AppKit
import AppletTestSupport
import XCTest

@testable import AppletKit
@testable import SourceAccess
@testable import TextViewerApplet
@testable import TextViewerModel

/// What a reader was asked, and a gate that holds its answers. A test that wants no real disk
/// gives the grant this reader, and one that wants to see a read in flight closes the gate.
private final class Reads: @unchecked Sendable {
  private let lock = NSLock()
  private var asked: [String] = []
  private var closed: Bool
  private var held: [CheckedContinuation<Void, Never>] = []
  private var running = 0
  private var highest = 0
  private let respond: @Sendable (String) -> Data?

  init(
    gated: Bool = false,
    respond: @escaping @Sendable (String) -> Data? = { _ in Pixels.png(width: 5) }
  ) {
    closed = gated
    self.respond = respond
  }

  var names: [String] { lock.withLock { asked } }

  /// The most reads that were open at one moment.
  var peak: Int { lock.withLock { highest } }

  func read(_ request: ImageFolderRead) async -> Data? {
    lock.withLock {
      asked.append(request.name)
      running += 1
      highest = max(highest, running)
    }

    defer { lock.withLock { running -= 1 } }

    await withCheckedContinuation { continuation in
      let passes = lock.withLock { () -> Bool in
        if closed {
          held.append(continuation)

          return false
        }

        return true
      }

      if passes { continuation.resume() }
    }

    return respond(request.name)
  }

  func open() {
    let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      closed = false

      defer { held = [] }

      return held
    }

    for continuation in waiting { continuation.resume() }
  }
}

/// What the page says about one image once every image has settled.
private struct Shown: Equatable {
  var hasSource: Bool
  var width: Double
  var boxWidth: Double
  var boxHeight: Double

  /// The image's layout as the page saw it: whether it finished, its alt text, and the style that
  /// sizes its box. A failed alt-text check prints it, so a box of another size names its cause.
  var layout = ""
}

/// A slide's images through `show-markdown`, reached the way a controller reaches them: dispatch
/// hands the viewer a read of the run's input folder, and the page asks the viewer's scheme for
/// each image. Each test names the regression it catches.
@MainActor
final class SlideImageTests: XCTestCase {
  private let projector = NSSize(width: 1280, height: 720)

  private struct Disk {
    let base: String

    var grant: String { base + "/grant" }
    var outside: String { base + "/outside" }
    var home: String { base + "/home" }
    var protected: ProtectedLocations { ProtectedLocations(home: home) }

    func input(folder: String? = nil, reads: Reads? = nil) -> AppletInputFolder {
      var reader: ImageFolderReader?

      if let reads { reader = { request in await reads.read(request) } }

      return AppletInputFolder(
        folder: folder ?? grant, comparison: .exact, protected: protected,
        lookup: diskImageFolderLookup, reader: reader)
    }
  }

  private func canonical(_ path: String) -> String {
    guard let pointer = realpath(path, nil) else { return path }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  private func disk() throws -> Disk {
    let scratch = try Scratch(self)
    let disk = Disk(base: canonical(scratch.url.path))
    let manager = FileManager.default

    for name in ["grant/deck/sub", "outside", "home/Documents", "home/notes"] {
      try manager.createDirectory(
        atPath: disk.base + "/" + name, withIntermediateDirectories: true)
    }

    try Pixels.png(width: 5).write(to: URL(fileURLWithPath: disk.grant + "/deck/a.png"))
    try Pixels.png(width: 6).write(to: URL(fileURLWithPath: disk.grant + "/deck/sub/c.png"))
    try Pixels.png(width: 7).write(to: URL(fileURLWithPath: disk.grant + "/top.png"))
    try Pixels.png(width: 8).write(to: URL(fileURLWithPath: disk.outside + "/secret.png"))
    try Data("not an image".utf8).write(to: URL(fileURLWithPath: disk.grant + "/deck/bad.png"))
    try Pixels.png(width: 3).write(to: URL(fileURLWithPath: disk.home + "/Documents/shot.png"))
    try Pixels.png(width: 4).write(to: URL(fileURLWithPath: disk.home + "/notes/n.png"))

    try manager.createSymbolicLink(
      atPath: disk.grant + "/deck/abs.png", withDestinationPath: disk.outside + "/secret.png")
    try manager.createSymbolicLink(
      atPath: disk.grant + "/deck/rel.png", withDestinationPath: "../../outside/secret.png")
    try manager.createSymbolicLink(
      atPath: disk.grant + "/escape", withDestinationPath: disk.outside)

    return disk
  }

  private func rig(
    _ input: AppletInputFolder?, size: NSSize? = nil
  ) -> RemoteRig {
    let rig = RemoteRig(size: size ?? projector)

    rig.inputFolder = input

    return rig
  }

  /// Waits for every image to finish, or fail, and then for the fit that follows a load. Each wait
  /// is on the page's own events, so no clock decides when the images are done.
  private func settled(_ rig: RemoteRig) async -> [Shown] {
    let body = """
      const images = Array.from(document.querySelectorAll('img'));

      await Promise.all(images.map(function (image) {
        if (image.complete) return 0;

        return new Promise(function (resolve) {
          image.addEventListener('load', resolve, { once: true });
          image.addEventListener('error', resolve, { once: true });
        });
      }));

      await new Promise(function (resolve) { setTimeout(resolve, 0); });
      await new Promise(function (resolve) { setTimeout(resolve, 0); });

      return images.map(function (image) {
        const box = image.getBoundingClientRect();

        const style = getComputedStyle(image);

        return { source: image.hasAttribute('src'), width: image.naturalWidth,
                 boxWidth: box.width, boxHeight: box.height,
                 layout: ['complete=' + image.complete, 'alt=' + image.alt,
                          'display=' + style.display, 'font=' + style.fontSize + ' ' + style.fontFamily,
                          'line=' + style.lineHeight, 'border=' + style.borderWidth,
                          'padding=' + style.padding, 'size=' + style.width + 'x' + style.height,
                          'slide=' + document.documentElement.className + ' ' +
                            document.documentElement.getAttribute('style')].join(', ') };
      });
      """

    guard let rows = await rig.applet.content.markdownView?.run(body) as? [[String: Any]] else {
      XCTFail("the page gave no images")

      return []
    }

    return rows.map { row in
      Shown(
        hasSource: row["source"] as? Bool ?? true,
        width: (row["width"] as? NSNumber)?.doubleValue ?? -1,
        boxWidth: (row["boxWidth"] as? NSNumber)?.doubleValue ?? -1,
        boxHeight: (row["boxHeight"] as? NSNumber)?.doubleValue ?? -1,
        layout: row["layout"] as? String ?? "")
    }
  }

  /// Each image's box as the page lays it out now, with no wait for a load.
  private func boxes(_ rig: RemoteRig) async -> [NSSize] {
    let body = """
      return Array.from(document.querySelectorAll('img')).map(function (image) {
        const box = image.getBoundingClientRect();

        return [box.width, box.height];
      });
      """
    let rows = await rig.applet.content.markdownView?.run(body) as? [[NSNumber]] ?? []

    return rows.map { NSSize(width: $0[0].doubleValue, height: $0[1].doubleValue) }
  }

  private func fit(_ rig: RemoteRig) async -> (
    size: Double, ideal: Double, floor: Double, overflow: Bool
  )? {
    guard
      let fields = await rig.applet.content.markdownView?.run("return window.umViewer.slideFit()")
        as? [String: Any],
      let size = (fields["size"] as? NSNumber)?.doubleValue,
      let ideal = (fields["ideal"] as? NSNumber)?.doubleValue,
      let floor = (fields["floor"] as? NSNumber)?.doubleValue
    else { return nil }

    return (size, ideal, floor, fields["overflow"] as? Bool ?? false)
  }

  private func needFit(_ rig: RemoteRig) async throws -> (
    size: Double, ideal: Double, floor: Double, overflow: Bool
  ) {
    guard let found = await fit(rig) else {
      XCTFail("the page reported no fit")

      throw XCTSkip("no fit")
    }

    return found
  }

  private func endProcessAndReload(_ rig: RemoteRig) async throws {
    let view = try XCTUnwrap(rig.applet.content.markdownView)
    let before = view.generation

    view.onTerminated?()
    rig.applet.reload()

    let rendered = await Harness.eventually {
      guard let current = rig.applet.content.markdownView else { return false }

      return current.generation > before && current.isRendered
    }

    XCTAssertTrue(rendered, "the reload never rendered")
  }

  /// A page's image counts as shown as alt text when it has no source, no pixels, and the box that
  /// a missing image has.
  private func assertAltText(
    _ shown: Shown, like missing: Shown, _ message: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertFalse(shown.hasSource, message, file: file, line: line)
    XCTAssertEqual(shown.width, 0, message, file: file, line: line)
    let layouts = "\(message)\nshown: \(shown.layout)\nmissing: \(missing.layout)"

    XCTAssertEqual(
      shown.boxWidth, missing.boxWidth, accuracy: 0.01, layouts, file: file, line: line)
    XCTAssertEqual(
      shown.boxHeight, missing.boxHeight, accuracy: 0.01, layouts, file: file, line: line)
  }

  // MARK: Loading

  /// Catches an image that does not load from a base folder inside the grant, and a walk that
  /// refuses a `..` that stays inside the grant. A nested image, a plain one, and one a level up
  /// from the base folder all load.
  func testARelativeImageLoadsFromABaseFolderInsideTheGrant() async throws {
    let disk = try disk()
    let rig = rig(disk.input())
    defer { rig.applet.close() }

    await rig.showSlide(
      "![pic](a.png)\n\n![pic](sub/c.png)\n\n![pic](../top.png)", base: disk.grant + "/deck")

    let images = await settled(rig)

    XCTAssertEqual(images.map(\.width), [5, 6, 7])
  }

  // MARK: Confinement

  /// Catches an image that reaches outside the granted folder, or one that reads differently from
  /// a missing file. Each of a `..` out of the grant, an absolute link, a relative link, a link
  /// to a folder outside, a missing file, and a file that does not decode as an image shows alt
  /// text in the box a missing image has, so the page tells a controller nothing about what exists.
  func testEveryImageThatCannotBeShownLooksLikeAMissingOne() async throws {
    let disk = try disk()
    let rig = rig(disk.input())
    defer { rig.applet.close() }

    let names = [
      "missing.png", "../../outside/secret.png", "abs.png", "rel.png", "../escape/secret.png",
      "bad.png",
    ]

    await rig.showSlide(
      names.map { "![pic](\($0))" }.joined(separator: "\n\n") + "\n\n![pic](a.png)",
      base: disk.grant + "/deck")

    let images = await settled(rig)

    XCTAssertEqual(images.count, names.count + 1)

    let missing = try XCTUnwrap(images.first)

    XCTAssertGreaterThan(missing.boxWidth, 0, "a missing image leaves no alt text")

    for (name, shown) in zip(names, images) { assertAltText(shown, like: missing, name) }

    XCTAssertEqual(images.last?.width, 5, "the deck's own image did not load")
  }

  /// Catches an alt-text box that keeps the type size it was first measured at. WebKit sizes the
  /// box once, so an image with no source from the start and one that fails after a refit differ
  /// unless the fit measures them again.
  ///
  /// The pane shrinks between the two, which forces the order a slow runner reaches by chance: a
  /// fit that runs between two images' failures. It cannot show that every fit in the app measures
  /// the boxes, only the one a resize starts.
  func testAnAltTextBoxFollowsTheTypeThroughARefit() async throws {
    let disk = try disk()
    let reads = Reads(gated: true) { _ in nil }
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide(
      "![pic](https://example.invalid/early.png)\n\n![pic](late.png)", base: disk.grant + "/deck")

    let asked = await Harness.eventually { reads.names == ["late.png"] }

    XCTAssertTrue(asked, "the held image was never asked for")

    let wide = try await needFit(rig)
    let before = await boxes(rig)
    let early = try XCTUnwrap(before.first)

    rig.resize(to: NSSize(width: 640, height: 360))

    // The refit follows the page's resize event and a timer, in another process. Nothing signals
    // it to the host, so the page is asked until it reports the smaller type.
    var narrow = wide
    let deadline = ContinuousClock.now + .seconds(10)

    while narrow.size >= wide.size, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))

      narrow = try await needFit(rig)
    }

    guard narrow.size < wide.size else {
      return XCTFail("the smaller pane never refit the slide: \(narrow)")
    }

    reads.open()

    let images = await settled(rig)

    guard images.count == 2 else { return XCTFail("the page gave \(images.count) images") }

    XCTAssertFalse(images[0].hasSource)
    XCTAssertFalse(images[1].hasSource)
    XCTAssertLessThan(
      images[0].boxWidth, early.width,
      "the box kept the size of the larger type: \(images[0].layout)")
    assertAltText(images[1], like: images[0], "an image that failed after the refit")
  }

  /// Catches a protected place under the grant that serves an image, or one whose answer differs
  /// by whether the file is there. The grant is the home, so `Documents` lies inside it and is
  /// left out. The file that exists and the one that does not look like any missing image.
  func testAProtectedPlaceUnderTheGrantLooksLikeAMissingFile() async throws {
    let disk = try disk()
    let rig = rig(disk.input(folder: disk.home))
    defer { rig.applet.close() }

    await rig.showSlide(
      "![pic](notes/none.png)\n\n![pic](Documents/shot.png)\n\n![pic](Documents/none.png)\n\n"
        + "![pic](documents/shot.png)\n\n![pic](notes/n.png)",
      base: disk.home)

    let images = await settled(rig)

    XCTAssertEqual(images.count, 5)

    let missing = images[0]

    for (name, shown) in zip(["present", "absent", "refolded"], images[1...3]) {
      assertAltText(shown, like: missing, name)
    }

    XCTAssertEqual(images[4].width, 4, "a file outside the protected place did not load")
  }

  /// Catches a base folder that is a link out of the grant, and a missing one, serving anything.
  /// Neither is refused at dispatch, since the check is lexical. Both show alt text, like a
  /// missing image.
  func testABaseFolderThatLeavesTheGrantOrIsMissingShowsAltText() async throws {
    let disk = try disk()
    let rig = rig(disk.input())
    defer { rig.applet.close() }

    await rig.showSlide("![pic](secret.png)", base: disk.grant + "/escape")

    let leaving = await settled(rig)

    await rig.showSlide("![pic](a.png)", base: disk.grant + "/nodeck")

    let absent = await settled(rig)

    XCTAssertEqual(leaving.count, 1)
    XCTAssertEqual(absent.count, 1)
    assertAltText(leaving[0], like: absent[0], "a base folder that is a link out")
  }

  /// Catches remote, root-relative, `file:`, data, and PDF-page images reaching the reader. They
  /// stay refused even with a grant, and only the relative image is ever asked for.
  func testOnlyARelativeImageNameReachesTheReader() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide(
      """
      ![pic](https://127.0.0.1:1/x.png)

      ![pic](/etc/hosts.png)

      ![pic](data:image/png;base64,AAAA)

      <img src="file:///etc/hosts.png" alt="pic">

      ![pic](talk.pdf#page=2)

      ![pic](a.png)
      """, base: disk.grant + "/deck")

    let images = await settled(rig)

    XCTAssertEqual(images.count, 6)
    XCTAssertEqual(images.map(\.hasSource), [false, false, false, false, false, true])
    XCTAssertEqual(images.last?.width, 5)
    XCTAssertEqual(reads.names, ["a.png"])
  }

  // MARK: Refusal before any effect

  /// Catches a base folder that is accepted outside the grant, from a caller with no grant, or
  /// without the slide style. Each is refused before the pane changes, no handle is made, and the
  /// reader is never asked.
  func testARefusedBaseFolderChangesNothingAndReadsNothing() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide("# Kept ZEBRA\n\n![pic](a.png)", base: disk.grant + "/deck")

    let handles = rig.applet.remote.table.entries.count
    let asked = reads.names

    func attempt(_ arguments: [String: JSONValue], _ expected: AppletCommandError.Code) async {
      let box = rig.send("show-markdown", .object(arguments))
      let error = await rig.failure(box)

      XCTAssertEqual(error?.code, expected, "\(arguments)")
    }

    let text = JSONValue.string("# Lost\n")
    let slide = JSONValue.string("slide")

    await attempt(
      ["text": text, "style": slide, "base-folder": .string(disk.outside)], .refused)
    await attempt(
      ["text": text, "style": slide, "base-folder": .string(disk.grant + "/../outside")],
      .badArgument)
    await attempt(["text": text, "base-folder": .string(disk.grant)], .badArgument)

    rig.inputFolder = nil

    await attempt(["text": text, "style": slide, "base-folder": .string(disk.grant)], .refused)

    XCTAssertEqual(rig.applet.remote.table.entries.count, handles)
    XCTAssertEqual(reads.names, asked)
    XCTAssertTrue(rig.applet.showsSlide)

    let shown = await rig.pageText()

    XCTAssertTrue(shown.contains("Kept ZEBRA"))
  }

  /// Catches a schema that bumps, or a base folder that is required. The viewer stays at 0.0, and
  /// an older viewer's schema, which has no such field, refuses the argument by its name.
  func testTheSchemaStaysAtZeroAndAnOlderViewerRefusesTheBaseFolderByName() throws {
    let schema = TextViewerApplet.remoteSchema

    XCTAssertEqual(schema.version, AppletSchemaVersion(0, 0))

    let command = try XCTUnwrap(schema.commands.first { $0.name == "show-markdown" })

    XCTAssertEqual(command.arguments.fields["base-folder"]?.isRequired, false)

    let older = AppletObjectSchema([
      "text": .init(.string(maxBytes: 100)),
      "style": .init(.choice(["slide"]), required: false),
    ])

    XCTAssertThrowsError(
      try older.validate(
        ["text": .string("# a"), "style": .string("slide"), "base-folder": .string("/a")],
        at: "arguments")
    ) { error in
      let failure = error as? AppletCommandError

      XCTAssertEqual(failure?.code, .badArgument)
      XCTAssertTrue(
        failure?.message.contains("\"base-folder\"") == true, "\(String(describing: failure))")
    }
  }

  // MARK: Fit

  /// Catches an image the pane does not bound, and a heading with a tall screenshot that falls to
  /// the floor. A 4000 pixel tall image takes no more than the pane's height, and the slide fits
  /// above its floor with nothing to scroll.
  func testATallImageIsBoundedByThePaneAndTheSlideFitsAboveTheFloor() async throws {
    let disk = try disk()

    try Pixels.png(width: 100, height: 4000).write(
      to: URL(fileURLWithPath: disk.grant + "/deck/tall.png"))

    let rig = rig(disk.input())
    defer { rig.applet.close() }

    await rig.showSlide("# Results\n\n![pic](tall.png)", base: disk.grant + "/deck")

    let images = await settled(rig)
    let found = try await needFit(rig)
    let pane = await rig.applet.content.markdownView?.run(
      "return document.documentElement.clientHeight")
    let overflow = await rig.applet.content.markdownView?.run(
      "const r = document.documentElement; return r.scrollHeight <= r.clientHeight + 1")

    XCTAssertEqual(images.first?.width, 100)
    XCTAssertLessThanOrEqual(
      images.first?.boxHeight ?? .infinity, (pane as? NSNumber)?.doubleValue ?? 0)
    XCTAssertGreaterThan(found.size, found.floor)
    XCTAssertFalse(found.overflow)
    XCTAssertEqual(overflow as? Bool, true)
  }

  /// Catches an image that loads lazily, which a slide would never scroll to. A lazy image far
  /// below the fold is asked for without any scroll, as is a Markdown image after it.
  func testImagesLoadEagerlyEvenFarBelowTheFold() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    let filler = (0..<300).map { "- point \($0) of a very long slide" }.joined(separator: "\n")

    await rig.showSlide(
      "\(filler)\n\n<img loading=\"lazy\" src=\"below.png\" alt=\"pic\">\n\n![pic](later.png)",
      base: disk.grant + "/deck")

    let asked = await Harness.eventually(seconds: 5) { reads.names.count == 2 }

    guard asked else {
      return XCTFail("a lazy image below the fold was never asked for: \(reads.names)")
    }

    let images = await settled(rig)

    XCTAssertEqual(images.count, 2)
    XCTAssertEqual(reads.names.sorted(), ["below.png", "later.png"])
    XCTAssertEqual(images.map(\.width), [5, 5])
  }

  /// Catches a load reply that waits on an image, and a late image that leaves the slide as it was
  /// sized. The reader is held, so the reply must come first. Once the image arrives, the slide
  /// refits to make room for it.
  func testALateImageRefitsTheSlideAndTheLoadNeverWaitsForIt() async throws {
    let disk = try disk()
    let reads = Reads(gated: true) { _ in Pixels.png(width: 100, height: 3000) }
    let rig = rig(disk.input(reads: reads), size: NSSize(width: 1280, height: 600))
    defer { rig.applet.close() }

    let handle = await rig.showSlide(
      "# Results\n\n- one\n- two\n\n![pic](late.png)", base: disk.grant + "/deck")

    XCTAssertNotNil(handle, "the load reply waited for the held image")

    let arrived = await Harness.eventually { reads.names == ["late.png"] }

    XCTAssertTrue(arrived, "the image was never asked for")

    let before = try await needFit(rig)

    reads.open()

    let images = await settled(rig)
    let after = try await needFit(rig)

    XCTAssertEqual(images.first?.width, 100)
    XCTAssertEqual(before.size, before.ideal, accuracy: 0.01)
    XCTAssertLessThan(after.size, before.size)
    XCTAssertFalse(after.overflow)
  }

  // MARK: Bounds

  private func rig(with limits: TextViewerLimits, _ input: AppletInputFolder) -> RemoteRig {
    let rig = RemoteRig(
      applet: Harness.applet(settings: Harness.settings(limits: limits)), size: projector)

    rig.inputFolder = input

    return rig
  }

  /// Catches a slide that reads every image it names at once. Eager loading drops WebKit's lazy
  /// throttle, so a slide naming many images must still hold no more reads than the limit. Every
  /// read is held until all the page has asked is waiting, then they all finish, and none is lost.
  func testASlideNeverRunsMoreImageReadsThanTheLimit() async throws {
    let disk = try disk()
    let reads = Reads(gated: true)
    var limits = TextViewerLimits.standard
    limits.maxConcurrentSlideImageReads = 2

    let rig = rig(with: limits, disk.input(reads: reads))
    defer { rig.applet.close() }

    let names = (0..<6).map { "![pic](n\($0).png)" }.joined(separator: "\n\n")

    await rig.showSlide(names, base: disk.grant + "/deck")

    let started = await Harness.eventually { reads.names.count >= 2 }

    XCTAssertTrue(started)

    _ = await rig.pageText()

    XCTAssertEqual(reads.names.count, 2, "a third read started while two were held")

    reads.open()

    let images = await settled(rig)

    XCTAssertEqual(images.map(\.width), Array(repeating: 5, count: 6))
    XCTAssertEqual(reads.names.count, 6)
    XCTAssertEqual(reads.peak, 2)
  }

  /// Catches the reads that a slide has still to start being started after its page stopped wanting
  /// them.
  func testCancellingWithdrawsTheReadsThatHaveNotStarted() async throws {
    let disk = try disk()
    let reads = Reads(gated: true)
    var limits = TextViewerLimits.standard
    limits.maxConcurrentSlideImageReads = 1

    let rig = rig(with: limits, disk.input(reads: reads))
    defer { rig.applet.close() }

    let names = (0..<3).map { "![pic](n\($0).png)" }.joined(separator: "\n\n")

    await rig.showSlide(names, base: disk.grant + "/deck")

    let started = await Harness.eventually { reads.names.count == 1 }

    XCTAssertTrue(started)

    _ = await rig.pageText()

    let scheme = try XCTUnwrap(rig.applet.content.markdownView).scheme

    scheme.cancelDraws()
    reads.open()

    for _ in 0..<200 { await Task.yield() }

    _ = await rig.pageText()

    XCTAssertEqual(reads.names.count, 1, "a withdrawn read started")
  }

  /// Catches a slide served without a total. Past the byte budget, further images show as missing
  /// ones and are not even read. The budget holds two images, so the third and later are alt text.
  func testImagesPastTheSlidesByteBudgetShowAsMissing() async throws {
    let disk = try disk()
    let reads = Reads()
    var limits = TextViewerLimits.standard

    limits.maxConcurrentSlideImageReads = 1
    limits.maxSlideImageBytes = 2 * Pixels.png(width: 5).count

    let rig = rig(with: limits, disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide(
      (0..<4).map { "![pic](n\($0).png)" }.joined(separator: "\n\n"), base: disk.grant + "/deck")

    let images = await settled(rig)

    XCTAssertEqual(images.filter { $0.width == 5 }.count, 2)
    XCTAssertEqual(images.filter { !$0.hasSource && $0.width == 0 }.count, 2)
    XCTAssertEqual(reads.names.count, 2, "a read started with the budget spent")
  }

  // MARK: The grant ends

  /// Catches an image read after the grant ended, and a Reload that cannot show images again. A
  /// Reload after the run ends reads nothing and shows alt text. A Reload while the grant holds
  /// shows the images again, including after the page's process ended.
  func testAReloadShowsImagesOnlyWhileTheGrantHolds() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide("![pic](a.png)\n\n![pic](gone.png)", base: disk.grant + "/deck")

    let first = await settled(rig)

    XCTAssertEqual(first.first?.width, 5)
    XCTAssertEqual(reads.names.count, 2)

    try await endProcessAndReload(rig)

    let again = await settled(rig)

    XCTAssertEqual(again.first?.width, 5, "a Reload under a live grant shows no image")
    XCTAssertEqual(reads.names.count, 4)

    rig.live = false

    try await endProcessAndReload(rig)

    let ended = await settled(rig)

    XCTAssertEqual(ended.map(\.hasSource), [false, false])
    XCTAssertEqual(ended.map(\.width), [0, 0])
    XCTAssertEqual(reads.names.count, 4, "a read started after the grant ended")
    XCTAssertTrue(rig.applet.showsSlide, "the slide lost its style with the grant")
  }

  /// Catches a read in flight when the grant ends that still serves its bytes. The read is held,
  /// the run's authority ends, and the image shows as alt text.
  func testAReadInFlightWhenTheGrantEndsServesNothing() async throws {
    let disk = try disk()
    let reads = Reads(gated: true)
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide("![pic](a.png)", base: disk.grant + "/deck")

    let arrived = await Harness.eventually { reads.names == ["a.png"] }

    XCTAssertTrue(arrived)

    rig.live = false
    reads.open()

    let images = await settled(rig)

    XCTAssertEqual(images.map(\.hasSource), [false])
    XCTAssertEqual(images.map(\.width), [0])
  }

  /// Catches a folder that changes under a slide. A caller whose run now holds another folder
  /// serves nothing for the slide it sent under the first.
  func testAnotherFolderServesNothingForAnEarlierSlide() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = rig(disk.input(reads: reads))
    defer { rig.applet.close() }

    await rig.showSlide("![pic](a.png)", base: disk.grant + "/deck")

    let first = await settled(rig)

    XCTAssertEqual(first.first?.width, 5)

    rig.inputFolder = disk.input(folder: disk.home, reads: reads)

    try await endProcessAndReload(rig)

    let second = await settled(rig)

    XCTAssertEqual(second.map(\.width), [0])
    XCTAssertEqual(reads.names.count, 1)
  }

  /// Catches an undo that reopens a slide with a grant it no longer holds. The reopened slide
  /// keeps its style and shows alt text, though the run still holds its folder.
  func testASlideReopenedByUndoShowsAltText() async throws {
    let disk = try disk()
    let reads = Reads()
    let rig = RemoteRig(applet: Harness.applet(startDirectory: "/tmp"), size: projector)

    rig.inputFolder = disk.input(reads: reads)

    await rig.showSlide("![pic](a.png)", base: disk.grant + "/deck")

    let shown = await settled(rig)

    XCTAssertEqual(shown.first?.width, 5)

    let described = rig.applet.describe()

    rig.applet.close()

    let reopened = try Harness.restoredDescription(described)
    let again = RemoteRig(applet: reopened, size: projector)

    defer { reopened.close() }

    again.inputFolder = disk.input(reads: reads)
    reopened.start(origin: .user)

    let rendered = await Harness.eventually { reopened.content.markdownView?.isRendered == true }

    XCTAssertTrue(rendered)
    XCTAssertTrue(reopened.showsSlide)

    let images = await settled(again)

    XCTAssertEqual(images.map(\.hasSource), [false])
    XCTAssertEqual(images.map(\.width), [0])
    XCTAssertEqual(reads.names.count, 1)
  }
}
