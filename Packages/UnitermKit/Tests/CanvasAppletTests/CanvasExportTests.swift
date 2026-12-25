import AppKit
import AppletKit
import AppletTestSupport
import CanvasModel
import ExecDriver
import StatusKit
import Theme
import UniformTypeIdentifiers
import XCTest

@testable import CanvasApplet

/// The SVG export, for the user and for programs: `export-svg`, `read-result`, and
/// `discard-result` through shared dispatch, the handles' caps and lifetimes, and Export as SVG
/// with a save panel and a write the test replaces.
///
/// A program's file is read back and compared byte for byte with the file the user's export
/// writes. What the file holds is proven in `CanvasSVGTests`. These cannot prove that a real driver
/// or a real script reads the chunks over its wire. `CanvasWindowTests` and `CanvasScriptTests`
/// prove those.
@MainActor
final class CanvasExportTests: XCTestCase {
  /// A canvas with the bounds and save panel given. `configure` sets its hooks before any command.
  private func harness(
    configure: (CanvasApplet) -> Void = { _ in }, limits: ResultLimits = .live,
    picker: @escaping SavePicker = { _, _ in nil }
  ) -> CanvasHarness {
    let harness = CanvasHarness {
      CanvasApplet(waitScheduler: $0, savePicker: picker, resultLimits: limits)
    }

    configure(harness.applet)
    addTeardownBlock { @MainActor in harness.close() }

    return harness
  }

  /// Chunk ceilings small enough that a small scene reads in several chunks.
  private static var smallChunks: ResultLimits {
    var limits = ResultLimits()

    limits.driverChunkBytes = 300
    limits.scriptChunkBytes = 200

    return limits
  }

  /// A filled box, a circle, a text with markup, and an arrow between the box and the circle,
  /// committed by `grant`.
  private func draw(_ canvas: CanvasHarness, as grant: String = "driver 1") {
    canvas.ok(
      "add",
      Draw.add(
        "nodes", Draw.rect("a", style: ["fill": .string("blue")]), Draw.circle("b"),
        .object([
          "type": .string("text"), "id": .string("t"), "anchor": Draw.point(20, 200),
          "text": .string("Hello & <world>"),
        ])), as: grant)
    canvas.ok(
      "add", ["layer": .string("edges"), "shapes": .array([Draw.connector("e", "a", "b")])],
      as: grant)
    canvas.ok("commit", as: grant)
  }

  private func export(
    _ canvas: CanvasHarness, as grant: String = "driver 1", kind: AppletCallerKind = .driver,
    file: StaticString = #filePath, line: UInt = #line
  ) -> String? {
    switch canvas.send("export-svg", as: grant, kind: kind) {
    case .success(let reply):
      guard case .string(let handle)? = reply["handle"] else {
        XCTFail("no handle in \(reply)", file: file, line: line)
        return nil
      }

      return handle

    case .failure(let error):
      XCTFail("export-svg failed: \(error.message)", file: file, line: line)
      return nil
    }
  }

  private func read(
    _ canvas: CanvasHarness, _ handle: String, at offset: Int = 0, as grant: String = "driver 1",
    kind: AppletCallerKind = .driver
  ) -> Result<JSONValue, AppletCommandError> {
    canvas.send(
      "read-result", ["handle": .string(handle), "offset": .number(Double(offset))], as: grant,
      kind: kind)
  }

  /// Reads a whole file a chunk at a time, each read at the offset the bytes so far reach, until a
  /// read answers with no bytes. Returns the bytes, the offset each reply named, and the total.
  private func readAll(
    _ canvas: CanvasHarness, _ handle: String, as grant: String = "driver 1",
    kind: AppletCallerKind = .driver, file: StaticString = #filePath, line: UInt = #line
  ) -> (data: Data, offsets: [Int], total: Int?) {
    var data = Data()
    var offsets: [Int] = []
    var total: Int?

    while offsets.count < 10_000 {
      guard case .success(let reply) = read(canvas, handle, at: data.count, as: grant, kind: kind),
        case .string(let text)? = reply["data"], let chunk = Data(base64Encoded: text)
      else {
        XCTFail("a read failed at \(data.count)", file: file, line: line)
        break
      }

      offsets.append(Int(reply["offset"]?.numberValue ?? -1))
      total = reply["total"]?.numberValue.map { Int($0) }

      if chunk.isEmpty { break }

      data.append(chunk)
    }

    return (data, offsets, total)
  }

  /// Waits until every program's export has finished building, off the main thread.
  private func waitForBuilds(
    _ canvas: CanvasHarness, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let deadline = Date().addingTimeInterval(30)

    while canvas.applet.exports.isBuilding {
      guard Date() < deadline else {
        return XCTFail("an export never finished building", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  private func waitForReply(
    _ reply: CanvasHarness.Reply, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let deadline = Date().addingTimeInterval(30)

    while reply.result == nil {
      guard Date() < deadline else {
        return XCTFail("the read never answered", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  private func temporaryFile(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("canvas-export-\(UUID().uuidString)-\(name)")

    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    return url
  }

  /// The file the user's Export as SVG writes for the scene the canvas shows.
  private func usersExport(_ canvas: CanvasHarness) async throws -> Data {
    let target = temporaryFile("Canvas.svg")

    canvas.applet.exporting.choose = { _, _ in SavePanelChoice(url: target, contentType: .svg) }

    await canvas.applet.exportSVG()

    return try Data(contentsOf: target)
  }

  /// Catches an export that replaces a file which appeared at its new name after the panel closed.
  /// The measure is made on the writing thread before the file is streamed, so it stands in for the
  /// other program.
  func testAFileThatAppearsAtTheExportsNewNameIsKept() async throws {
    let canvas = harness()
    let target = temporaryFile("appeared.svg")

    let host = RecordingHost()

    canvas.applet.host = host
    draw(canvas)
    canvas.applet.exporting.choose = { _, _ in SavePanelChoice(url: target, contentType: .svg) }
    canvas.applet.exporting.measure = {
      try? Data("another program's".utf8).write(to: target)

      return CanvasFonts()
    }

    await canvas.applet.exportSVG()

    XCTAssertEqual(try Data(contentsOf: target), Data("another program's".utf8))
    XCTAssertEqual(
      host.posts.last?.text,
      "\u{201C}\(target.lastPathComponent)\u{201D} was not exported. A file appeared there, so "
        + "nothing was replaced. Export again.")
  }

  /// Catches an export that no longer replaces the file the panel already asked about.
  func testTheExportReplacesTheFileThePanelAgreedTo() async throws {
    let canvas = harness()
    let target = temporaryFile("taken.svg")

    try Data("earlier".utf8).write(to: target)
    draw(canvas)
    canvas.applet.exporting.choose = { _, _ in SavePanelChoice(url: target, contentType: .svg) }

    await canvas.applet.exportSVG()

    XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("<svg"))
  }

  // MARK: A program's export

  /// Catches a program's export that differs from the user's file, and chunks whose offsets do not
  /// line up, for either kind of program. Each kind reads at its own ceiling, so the file arrives in
  /// several chunks, and the last read, at the total, answers with no bytes.
  func testAProgramsExportIsByteForByteTheUsersExportReadInChunks() async throws {
    let canvas = harness(limits: Self.smallChunks)

    draw(canvas)

    let user = try await usersExport(canvas)

    XCTAssertTrue(String(decoding: user, as: UTF8.self).hasPrefix("<svg "))

    for (kind, ceiling) in [(AppletCallerKind.driver, 300), (.script, 200)] {
      let handle = try XCTUnwrap(export(canvas, kind: kind))

      await waitForBuilds(canvas)

      let read = readAll(canvas, handle, kind: kind)

      XCTAssertEqual(read.data, user, "\(kind)'s export is not the user's file")
      XCTAssertEqual(read.total, user.count)
      XCTAssertEqual(
        read.offsets, Array(stride(from: 0, to: user.count, by: ceiling)) + [user.count], "\(kind)")
      XCTAssertGreaterThan(read.offsets.count, 2, "\(kind)'s file came in one chunk")
    }
  }

  /// Catches a read of a file still building that answers early, with nothing, or never. It waits,
  /// and the build's end answers it with the first chunk.
  func testAReadWhileTheBuildRunsWaitsAndTheFinishAnswersIt() async throws {
    let gate = BuildGate()
    let canvas = harness { applet in
      applet.buildSVG = { _, _, _ in
        await gate.wait()

        return .success(Data("<svg/>".utf8))
      }
    }

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))
    let reply = canvas.begin("read-result", ["handle": .string(handle)])

    XCTAssertNil(reply.result, "the read answered before the file was built")

    await gate.open()
    await waitForReply(reply)

    guard case .success(let value)? = reply.result else {
      return XCTFail("the read failed: \(String(describing: reply.result))")
    }

    XCTAssertEqual(value["data"], .string(Data("<svg/>".utf8).base64EncodedString()))
    XCTAssertEqual(value["offset"], .number(0))
    XCTAssertEqual(value["total"], .number(6))
  }

  /// Catches an export past the per-result bound that is cut to fit or kept. It reads as an error
  /// that names the bound.
  func testAnExportPastTheResultBoundReadsAsAnErrorNamingIt() async throws {
    var limits = ResultLimits()

    limits.bytesPerResult = 300

    let canvas = harness(limits: limits)

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)

    guard case .success(let reply) = read(canvas, handle),
      case .string(let message)? = reply["error"]?["message"]
    else { return XCTFail("the export did not read as an error") }

    XCTAssertTrue(message.contains("larger than 300 bytes"), message)
    XCTAssertNil(reply["data"])
  }

  /// Catches a handle that outlives its run, and a read waiting on it that is left hanging. The
  /// run's end frees the handle and fails the read.
  func testAHandleEndsWhenItsGrantEnds() async throws {
    let gate = BuildGate()
    let canvas = harness { applet in
      applet.buildSVG = { _, _, _ in
        await gate.wait()

        return .success(Data("<svg/>".utf8))
      }
    }

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))
    let waiting = canvas.begin("read-result", ["handle": .string(handle)])

    canvas.applet.grantDidEnd(AppletCaller(grant: "driver 1"))

    guard case .failure(let error)? = waiting.result else {
      return XCTFail("the run's end left the read waiting")
    }

    XCTAssertTrue(error.message.contains("run ended"), error.message)
    XCTAssertEqual(canvas.applet.exports.results.count, 0, "the run's end kept the handle")
    XCTAssertFalse(canvas.applet.exports.isBuilding, "the run's end left the build running")

    await gate.open()
  }

  /// Catches a revoke that keeps a program's handles or leaves its waiting read. The read fails
  /// with the revoke's error, which is the program's one notice of it, so its next read runs and
  /// finds no handle.
  func testAHandleEndsWhenItsProgramIsRevoked() async throws {
    let gate = BuildGate()
    let canvas = harness { applet in
      applet.buildSVG = { _, _, _ in
        await gate.wait()

        return .success(Data("<svg/>".utf8))
      }
    }

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))
    let waiting = canvas.begin("read-result", ["handle": .string(handle)])

    canvas.applet.driverWasRevoked(AppletCaller(grant: "driver 1"))

    guard case .failure(let error)? = waiting.result else {
      return XCTFail("the revoke left the read waiting")
    }

    XCTAssertEqual(error.code, .refused)
    XCTAssertTrue(error.message.contains("revoked"), error.message)
    XCTAssertEqual(canvas.applet.exports.results.count, 0, "the revoke kept the handle")

    guard case .failure(let after) = read(canvas, handle) else {
      return XCTFail("the revoked handle still reads")
    }

    XCTAssertEqual(after.code, .notFound, "the revoke's notice came twice: \(after.message)")

    await gate.open()
  }

  /// Catches a revoke with no read waiting that keeps the handle, or that the program never hears.
  func testARevokeWithNoReadWaitingFreesTheHandleAndTellsTheProgramOnce() async throws {
    let canvas = harness()

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)
    canvas.applet.driverWasRevoked(AppletCaller(grant: "driver 1"))

    guard case .failure(let first) = read(canvas, handle),
      case .failure(let second) = read(canvas, handle)
    else { return XCTFail("the revoked handle still reads") }

    XCTAssertEqual(first.code, .refused)
    XCTAssertTrue(first.message.contains("revoked"), first.message)
    XCTAssertEqual(second.code, .notFound)
  }

  /// Catches a close that keeps handles, leaves a build running, or leaves a read waiting.
  func testHandlesEndWhenThePaneCloses() async throws {
    let gate = BuildGate()
    let canvas = harness { applet in
      applet.buildSVG = { _, _, _ in
        await gate.wait()

        return .success(Data("<svg/>".utf8))
      }
    }

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))
    let waiting = canvas.begin("read-result", ["handle": .string(handle)])

    canvas.applet.close()

    guard case .failure(let error)? = waiting.result else {
      return XCTFail("the close left the read waiting")
    }

    XCTAssertTrue(error.message.contains("pane closed"), error.message)
    XCTAssertEqual(canvas.applet.exports.results.count, 0)
    XCTAssertFalse(canvas.applet.exports.isBuilding)

    await gate.open()
  }

  /// Catches a program that holds handles without a bound. The pane holds 16, the next is refused
  /// as busy, and a discard frees one. A discarded handle no longer reads. Each export finishes
  /// before the next, since a build in flight holds the bound back from the run's budget.
  func testTheSeventeenthHandleIsBusyAndADiscardFreesOne() async throws {
    let canvas = harness()

    draw(canvas)

    var handles: [String] = []

    for _ in 0..<ResultLimits.live.handlesPerTab {
      guard let handle = export(canvas) else { break }

      handles.append(handle)
      await waitForBuilds(canvas)
    }

    XCTAssertEqual(handles.count, ResultLimits.live.handlesPerTab)

    guard case .failure(let busy) = canvas.send("export-svg") else {
      return XCTFail("a 17th handle was made")
    }

    XCTAssertEqual(busy.code, .busy)
    XCTAssertTrue(busy.message.contains("discard-result"), busy.message)

    canvas.ok("discard-result", ["handle": .string(handles[0])])

    XCTAssertNotNil(export(canvas), "a discard freed nothing")

    await waitForBuilds(canvas)

    guard case .failure(let gone) = read(canvas, handles[0]) else {
      return XCTFail("a discarded handle still reads")
    }

    XCTAssertEqual(gone.code, .notFound)
  }

  /// Catches a handle another grant can read or free, and one a script reads that a driver made,
  /// though each kind reads the form its wire carries.
  func testAnotherGrantsOrKindsHandleIsNotReadable() async throws {
    let canvas = harness()

    draw(canvas)

    let handle = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)

    guard case .failure(let otherKind) = read(canvas, handle, kind: .script),
      case .failure(let otherGrant) = read(canvas, handle, as: "driver 2"),
      case .failure(let otherDiscard) = canvas.send(
        "discard-result", ["handle": .string(handle)], as: "driver 2")
    else { return XCTFail("another program reached the handle") }

    XCTAssertEqual(otherKind.code, .refused)
    XCTAssertEqual(otherGrant.code, .notFound)
    XCTAssertEqual(otherDiscard.code, .notFound)
    XCTAssertEqual(canvas.applet.exports.results.count, 1)
  }

  /// Catches an export for a program that does not own the scene, which would hand it another
  /// program's drawing. It is refused with `not-owned`, before any handle is taken.
  func testAProgramThatDoesNotOwnTheSceneGetsNotOwned() {
    let canvas = harness()
    let before = canvas.failure("export-svg")

    draw(canvas)

    let other = canvas.failure("export-svg", as: "driver 2")

    for error in [before, other] {
      XCTAssertEqual(error.code, .notOwned)
      XCTAssertEqual(error.message, CanvasApplet.exportNotOwnedMessage)
    }

    XCTAssertEqual(canvas.applet.exports.results.count, 0, "a refused export took a handle")
  }

  /// Catches an export that does not hear the user's clear, or hears it twice. After the clear, the
  /// owner's export of the empty scene holds the background alone.
  func testTheExportHearsAClearOnceAndAnEmptySceneExportsItsBackground() async throws {
    let canvas = harness()

    draw(canvas)
    canvas.applet.clearCanvas()

    let refused = canvas.failure("export-svg")

    XCTAssertEqual(refused.code, .refused)
    XCTAssertTrue(refused.message.contains("cleared"), refused.message)

    let handle = try XCTUnwrap(export(canvas), "the clear's notice came twice")

    await waitForBuilds(canvas)

    let file = readAll(canvas, handle).data
    let record = SVGRecord()
    let parser = XMLParser(data: file)

    parser.delegate = record

    XCTAssertTrue(parser.parse())
    XCTAssertEqual(record.elements.map(\.name), ["svg", "rect", "svg"])
  }

  /// Catches a file built on the main thread, which would stall the pane on a large scene, for a
  /// program's export and for the user's.
  func testTheFileIsBuiltOffTheMainThread() async throws {
    let threads = ThreadRecord()
    let canvas = harness { applet in applet.onBuild = { threads.note() } }

    draw(canvas)

    _ = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)

    _ = try await usersExport(canvas)

    XCTAssertEqual(threads.onMain, [false, false])
  }

  /// Catches a finished export the owner's driver never hears of, an event that does not fit its
  /// own declared schema, which the exec channel would drop, and one a driver of another grant
  /// hears. A failed export says so.
  func testTheOwnersDriverHearsTheExportFinish() async throws {
    var limits = ResultLimits()

    // An empty scene's file fits 600 bytes. The drawing's does not.
    limits.bytesPerResult = 600

    let canvas = harness(limits: limits)
    let owner = RecordingSink(grant: AppletCaller(grant: "driver 1"))
    let declared = try XCTUnwrap(CanvasSchema.schema.event(named: "export-finished"))

    canvas.applet.events.connect(owner)
    canvas.ok("commit")

    let small = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)
    draw(canvas)

    let large = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)

    XCTAssertEqual(owner.events.map(\.name), ["export-finished", "export-finished"])

    for event in owner.events {
      guard case .object(let fields) = event.data else { return XCTFail("\(event.data)") }

      XCTAssertNoThrow(try declared.arguments.validate(fields, at: "the event"), "\(fields)")
    }

    guard case .success(let read) = self.read(canvas, small),
      case .string(let data)? = read["data"]
    else { return XCTFail("the small export does not read") }

    XCTAssertEqual(owner.events[0].data["handle"], .string(small))
    XCTAssertEqual(
      owner.events[0].data["size"], .number(Double(Data(base64Encoded: data)?.count ?? -1)))
    XCTAssertEqual(owner.events[0].data["error"], .bool(false))
    XCTAssertEqual(owner.events[1].data["handle"], .string(large))
    XCTAssertEqual(owner.events[1].data["error"], .bool(true), "a failed export said it worked")

    guard case .object(let example) = declared.example else { return XCTFail("no example") }

    XCTAssertNoThrow(try declared.arguments.validate(example, at: "the example"))

    let other = RecordingSink(grant: AppletCaller(grant: "driver 2"))

    canvas.applet.events.connect(other)
    _ = try XCTUnwrap(export(canvas))
    await waitForBuilds(canvas)

    XCTAssertTrue(other.events.isEmpty, "a driver of another grant heard the export")
  }

  /// Catches builds in flight that take the run's budget many times over. Each build holds the
  /// bound back until its file is done, so a second export the budget cannot take is refused as
  /// busy before its build starts. Once the first file is done, the store settles it to its size,
  /// and the second export goes.
  func testAReservationPastTheRunBudgetIsRefusedBusyBeforeAnyBuild() async throws {
    var limits = ResultLimits()

    limits.bytesPerResult = 600
    limits.bytesPerRun = 1000

    let gate = BuildGate()
    let builds = ThreadRecord()
    let canvas = harness(
      configure: { applet in
        applet.buildSVG = { _, _, _ in
          builds.note()
          await gate.wait()

          return .success(Data("<svg/>".utf8))
        }
      }, limits: limits)

    draw(canvas)

    _ = try XCTUnwrap(export(canvas))

    guard case .failure(let busy) = canvas.send("export-svg") else {
      return XCTFail("a second build took the run's budget twice over")
    }

    XCTAssertEqual(busy.code, .busy)
    XCTAssertTrue(busy.message.contains("1000"), busy.message)
    XCTAssertEqual(canvas.applet.exports.results.count, 1, "the refused export took a handle")

    await gate.open()
    await waitForBuilds(canvas)

    XCTAssertEqual(builds.onMain.count, 1, "the refused export started a build")
    XCTAssertNotNil(export(canvas), "the finished file kept the whole reservation")

    await waitForBuilds(canvas)
  }

  /// Catches a driver author's example the schema would refuse, a read that may not wait, one whose
  /// wait ends with a read grant, and a read the exec wire does not hold for room. It also pins the
  /// program's export bound to the most one result may keep.
  func testTheExportCommandsAreDeclaredWithExamplesThatFit() throws {
    for name in ["export-svg", "read-result", "discard-result"] {
      let declared = try XCTUnwrap(CanvasSchema.schema.command(named: name), name)

      guard case .object(let example) = declared.example else { return XCTFail(name) }

      XCTAssertNoThrow(try declared.arguments.validate(example, at: "the example"), name)
    }

    let read = try XCTUnwrap(CanvasSchema.schema.command(named: "read-result"))

    XCTAssertTrue(read.mayWait)
    XCTAssertTrue(read.replyNeedsNoReadGrant)
    XCTAssertFalse(try XCTUnwrap(CanvasSchema.schema.command(named: "export-svg")).mayWait)
    XCTAssertTrue(ExecProtocol.heldCommands.contains("read-result"))
    XCTAssertEqual(CanvasLimits.maxExportBytes, ResultLimits.live.bytesPerResult)
  }

  // MARK: The user's export

  /// Catches an Export as SVG missing from the Canvas menu or the palette, and a user's export of an
  /// empty scene that differs from a program's. It is on with nothing drawn, and writes the
  /// background alone, as a program's export of an empty scene does. A closed pane offers nothing.
  func testExportAsSVGIsInTheMenuAndPaletteAndAnEmptySceneExportsItsBackground() async throws {
    let canvas = harness()
    let command = try XCTUnwrap(
      CanvasApplet.commandSet.commands.first { $0.name == "export-svg" })

    XCTAssertEqual(CanvasApplet.commandSet.menuTitle, "Canvas")
    XCTAssertEqual(command.title, "Export as SVG\u{2026}")
    XCTAssertTrue(command.listedInPalette)

    guard case .applet = command.home else { return XCTFail("\(command.home)") }

    XCTAssertTrue(command.isAvailable(canvas.applet), "Export is off with nothing drawn")

    let record = SVGRecord()
    let parser = XMLParser(data: try await usersExport(canvas))

    parser.delegate = record

    XCTAssertTrue(parser.parse())
    XCTAssertEqual(record.elements.map(\.name), ["svg", "rect", "svg"])

    canvas.applet.close()

    XCTAssertFalse(command.isAvailable(canvas.applet), "Export is on in a closed pane")
  }

  /// Catches an export that writes the wrong name, type, or bytes, or tells the user nothing. The
  /// panel asks for Canvas.svg, the file is the scene's SVG, and the status bar names it.
  func testTheUsersExportAsksForCanvasSVGWritesTheFileAndSaysSo() async throws {
    let host = RecordingHost()
    let target = temporaryFile("drawing.svg")
    let asked = PanelRecord()
    let canvas = harness(picker: { request, window in
      asked.requests.append(request)
      asked.windows.append(window)

      return SavePanelChoice(url: target, contentType: .svg)
    })

    canvas.applet.host = host
    draw(canvas)

    await canvas.applet.exportSVG()

    XCTAssertEqual(asked.requests.map(\.suggestedName), ["Canvas.svg"])
    XCTAssertEqual(asked.requests.first?.contentTypes, [.svg])
    XCTAssertNotNil(asked.windows.first ?? nil, "the panel did not hang from the pane's window")

    let file = try Data(contentsOf: target)
    let parser = XMLParser(data: file)

    XCTAssertTrue(parser.parse(), "the written file is not XML")
    XCTAssertTrue(String(decoding: file, as: UTF8.self).contains("Hello &amp; &lt;world&gt;"))
    XCTAssertEqual(host.posts.last?.level, .info)
    XCTAssertEqual(
      host.posts.last?.text,
      "Exported the canvas as \u{201C}\(target.lastPathComponent)\u{201D}.")
    XCTAssertTrue(canvas.applet.canExport, "the export stayed in flight")
  }

  /// Catches a cancelled panel that builds or writes anyway, and a second export that starts while
  /// one runs. The file is built only after the panel answers, so a cancel builds nothing.
  func testACancelledPanelBuildsNothingAndExportIsOffWhileOneRuns() async throws {
    let host = RecordingHost()
    let panel = HeldPanel()
    let builds = ThreadRecord()
    let canvas = harness(
      configure: { applet in applet.onBuild = { builds.note() } },
      picker: { _, _ in await panel.hold() })

    canvas.applet.host = host
    draw(canvas)

    let running = Task { await canvas.applet.exportSVG() }

    await panel.waitUntilAsked()

    XCTAssertFalse(canvas.applet.canExport, "a second export could start during the first")

    panel.answer(nil)
    await running.value

    XCTAssertTrue(builds.onMain.isEmpty, "a cancelled panel built the file")
    XCTAssertTrue(host.posts.isEmpty, "a cancel told the user something: \(host.posts)")
    XCTAssertTrue(canvas.applet.canExport)
  }

  /// A committed scene whose file passes 16 MiB: 100 text shapes of 2,048 lines each. It is set on
  /// the board directly, since a program's commands could not stage it in one test's time.
  private func commitLargeScene(_ canvas: CanvasHarness) throws {
    let owner = AppletCaller(grant: "driver 1")
    let text = String(repeating: "x\n", count: 2048)

    try canvas.applet.board.stage(owner, bytes: 0) { scene in
      for index in 0..<100 {
        try scene.add(
          CanvasShape(
            id: "t\(index)",
            geometry: .text(
              anchor: CanvasPoint(x: 0, y: 20), string: text, font: CanvasFont(), align: .start)),
          toLayer: "n")
      }
    }

    _ = try canvas.applet.board.commit(owner)
  }

  /// Catches a user's export that is refused, cut, or held to a program's bound, though the user
  /// may export the whole scene. The file passes 16 MiB, is whole, and parses. A program's export
  /// of the same scene is refused by naming the bound, since it is kept in memory.
  func testAUsersExportPastTheProgramBoundWritesTheWholeFileAndAProgramsIsRefused() async throws {
    let host = RecordingHost()
    let canvas = harness()

    canvas.applet.host = host
    try commitLargeScene(canvas)

    let file = try await usersExport(canvas)
    let counter = ElementCounter()
    let parser = XMLParser(data: file)

    parser.delegate = counter

    XCTAssertGreaterThan(file.count, CanvasLimits.maxExportBytes)
    XCTAssertTrue(parser.parse(), "the large file does not parse")
    XCTAssertEqual(counter.counts["text"], 100 * 2048, "the file lost lines")
    XCTAssertEqual(host.posts.last?.level, .info)

    let handle = try XCTUnwrap(export(canvas))

    await waitForBuilds(canvas)

    guard case .success(let reply) = read(canvas, handle),
      case .string(let message)? = reply["error"]?["message"]
    else { return XCTFail("the program's export of a large scene did not read as an error") }

    XCTAssertTrue(message.contains("larger than \(CanvasLimits.maxExportBytes) bytes"), message)
  }

  /// Catches a stream that holds the whole file in memory. A file past 16 MiB streams while the
  /// stream never holds more than about one flush of it.
  func testTheUsersStreamHoldsLittleOfTheFileAtOnce() throws {
    let target = temporaryFile("stream.svg")
    var scene = CanvasScene()
    let text = String(repeating: "x\n", count: 2048)

    for index in 0..<100 {
      try scene.add(
        CanvasShape(
          id: "t\(index)",
          geometry: .text(
            anchor: CanvasPoint(x: 0, y: 20), string: text, font: CanvasFont(), align: .start)),
        toLayer: "n")
    }

    XCTAssertTrue(FileManager.default.createFile(atPath: target.path, contents: nil))

    let handle = try FileHandle(forWritingTo: target)

    defer { try? handle.close() }

    var output: any CanvasSVGOutput = CanvasSVGFileStream(handle: handle, stop: CanvasExportStop())

    try CanvasSVG.render(scene, appearance: .latte, measure: CanvasFixedMeasure(), into: &output)

    let stream = try XCTUnwrap(output as? CanvasSVGFileStream)

    XCTAssertGreaterThan(stream.written, CanvasLimits.maxExportBytes)
    XCTAssertLessThan(stream.peakPending, 1 << 20, "the stream held the file whole")
    XCTAssertTrue(stream.pending.isEmpty, "the stream kept bytes it never wrote")
  }

  /// Catches a close during the stream that leaves a cut file in place of the target, or a
  /// temporary file beside it. The stream is held on its first text layout, the pane closes, and
  /// the stream stops at its next element. The folder holds nothing afterward.
  func testCancellingMidStreamLeavesNoTargetAndNoTemporaryFile() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("canvas-cancel-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let target = folder.appendingPathComponent("Canvas.svg")
    let hold = LayoutHold()
    let host = RecordingHost()
    let canvas = harness(picker: { _, _ in SavePanelChoice(url: target, contentType: .svg) })

    canvas.applet.host = host
    canvas.applet.exporting.measure = { HeldMeasure(hold: hold) }
    draw(canvas)

    let running = Task { await canvas.applet.exportSVG() }
    let deadline = Date().addingTimeInterval(30)

    while !hold.arrived, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }

    XCTAssertTrue(hold.arrived, "the stream never reached its first text")

    canvas.applet.close()
    hold.release()
    await running.value

    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "a cut file was left")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    XCTAssertTrue(host.posts.isEmpty, "a cancelled export told the user something")
  }

  /// Catches a failed write that tells the user nothing, or claims the file was written. The target
  /// sits in a folder that does not exist.
  func testAFailedWriteSaysSo() async throws {
    let host = RecordingHost()
    let target = FileManager.default.temporaryDirectory
      .appendingPathComponent("canvas-missing-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("Canvas.svg")
    let canvas = harness(picker: { _, _ in SavePanelChoice(url: target, contentType: .svg) })

    canvas.applet.host = host
    draw(canvas)

    await canvas.applet.exportSVG()

    XCTAssertEqual(host.posts.last?.level, .error)
    XCTAssertTrue(
      host.posts.last?.text.hasPrefix(
        "\u{201C}\(target.lastPathComponent)\u{201D} could not be "
          + "exported:") == true, "\(host.posts)")
    XCTAssertTrue(
      host.posts.last?.text.hasSuffix("Any earlier file of that name is unchanged.") == true)
  }
}

/// Holds a stream's thread at its first text layout until the test releases it. The stream runs on
/// a dispatch queue, so blocking its thread holds no task of Swift's pool.
final class LayoutHold: @unchecked Sendable {
  private let lock = NSLock()
  private let gate = DispatchSemaphore(value: 0)
  private var didArrive = false

  var arrived: Bool { lock.withLock { didArrive } }

  func arrive() {
    let first = lock.withLock {
      defer { didArrive = true }
      return !didArrive
    }

    if first { gate.wait() }
  }

  func release() {
    gate.signal()
  }
}

/// Counts a file's elements by name, keeping nothing else, so a large file parses in little memory.
final class ElementCounter: NSObject, XMLParserDelegate {
  private(set) var counts: [String: Int] = [:]

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
  ) {
    counts[elementName, default: 0] += 1
  }
}

/// The fixed measure, held on its first layout by `hold`.
struct HeldMeasure: CanvasTextMeasuring {
  let hold: LayoutHold
  private let fixed = CanvasFixedMeasure()

  init(hold: LayoutHold) {
    self.hold = hold
  }

  func size(of string: String, font: CanvasFont) -> (width: Double, ascent: Double, descent: Double)
  {
    fixed.size(of: string, font: font)
  }

  func layout(of string: String, font: CanvasFont, wrapWidth: Double?) -> CanvasTextBlock {
    hold.arrive()

    return fixed.layout(of: string, font: font, wrapWidth: wrapWidth)
  }
}

/// Holds a build until the test opens it.
actor BuildGate {
  private var opened = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !opened else { return }

    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    opened = true

    for continuation in waiting { continuation.resume() }

    waiting = []
  }
}

/// Which threads a hook ran on, in order. The hook runs off the main actor, so the list is locked.
final class ThreadRecord: @unchecked Sendable {
  private let lock = NSLock()
  private var notes: [Bool] = []

  func note() {
    lock.withLock { notes.append(Thread.isMainThread) }
  }

  var onMain: [Bool] { lock.withLock { notes } }
}

/// The save panels an export asked for.
@MainActor
final class PanelRecord {
  var requests: [SavePanelRequest] = []
  var windows: [NSWindow?] = []
}

/// A save panel that waits until the test answers it.
@MainActor
final class HeldPanel {
  private var pending: CheckedContinuation<SavePanelChoice?, Never>?
  private var asked: CheckedContinuation<Void, Never>?
  private var wasAsked = false

  func hold() async -> SavePanelChoice? {
    wasAsked = true
    asked?.resume()
    asked = nil

    return await withCheckedContinuation { pending = $0 }
  }

  func waitUntilAsked() async {
    guard !wasAsked else { return }

    await withCheckedContinuation { asked = $0 }
  }

  func answer(_ choice: SavePanelChoice?) {
    pending?.resume(returning: choice)
    pending = nil
  }
}
