import AppKit
import Darwin
import DocumentTestSupport
import Foundation
import LookupWire
import SourceAccess
import XCTest

@testable import TextViewerApplet

final class CheckedDocumentFileTests: XCTestCase {
  /// Catches a document file that closes a checked descriptor itself, which closes it twice, the
  /// second time whatever has the number by then, and on the thread that drops the tab.
  func testDroppingACheckedDocumentLeavesItsCloseToTheCloser() throws {
    let descriptor = Darwin.open("/etc/hosts", O_RDONLY)
    let held = DispatchSemaphore(value: 0)
    let asked = expectation(description: "the closer is asked")

    // The closer is held, as a close on a dead mount would hold it.
    let closer = LookupFileCloser { descriptor in
      XCTAssertFalse(Thread.isMainThread)
      asked.fulfill()
      held.wait()
      Darwin.close(descriptor)
    }

    var checked: CheckedFile? = CheckedFile(
      file: LookupFile(descriptor: descriptor, device: 1, closer: closer),
      identity: FileIdentity(device: 1, inode: 1))
    var opened: OpenedDocumentFile? = try OpenedDocumentFile.adopting(
      XCTUnwrap(checked), path: "/etc/hosts"
    ).get()

    checked = nil
    XCTAssertNotNil(opened)

    opened = nil

    XCTAssertNotEqual(fcntl(descriptor, F_GETFD), -1, "the drop returned with the file still open")
    held.signal()
    wait(for: [asked], timeout: 10)
  }

  /// A source holding the file that is at `url` now, which then leaves the path. A tab that read
  /// its path would find nothing.
  /// Catches a tab that holds on to the file of the load another one replaced, and with it one of
  /// the few places for files that are held open.
  @MainActor
  func testAFileThatCommitsBesideAnUnreadOneGivesItsPlaceBack() async throws {
    let scratch = try Scratch(self)
    let first = try scratch.write("first.rtf", try DocumentFixtures.rtf(body: "first"))
    let second = try scratch.write("second.md", Data("# second\n".utf8))
    let budget = CheckedFileBudget()
    let applet = Harness.applet(startDirectory: scratch.url.path)
    defer { applet.close() }

    for _ in 0..<applet.loadGate.limit {
      applet.loadGate.request(isSelected: { false }, admitted: {})
    }

    let (waits, waiting) = AsyncStream.makeStream(of: Void.self)
    applet.loadGate.onWaiting = { waiting.yield() }

    applet.selected.replace(
      with: SourceFile(first, checked: try held(first, in: budget)),
      startDirectory: scratch.url.path)

    var queued = waits.makeAsyncIterator()
    await queued.next()

    XCTAssertEqual(budget.held, 1)

    try await applet.replaceSource(withSent: second, startDirectory: scratch.url.path).value

    for _ in 0..<applet.loadGate.limit { applet.loadGate.leave() }

    XCTAssertNil(applet.selected.currentSource)

    let given = await Harness.eventually { budget.held == 0 }

    XCTAssertTrue(given)
  }

  /// Catches a program's reload that ends a drive's restart wait, which is for a user who asks.
  @MainActor
  func testAProgramsReloadKeepsToTheRestartWait() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("notes.md", Data("# notes\n".utf8))
    let asked = Asked()
    let source = SourceFile(file) { again in
      asked.add(again)

      throw SourceUncheckedError(file: file, reason: "The drive did not answer.")
    }
    let rig = RemoteRig(applet: Harness.applet(startDirectory: scratch.url.path))
    defer { rig.applet.close() }

    rig.applet.selected.replace(with: source, startDirectory: scratch.url.path)

    let failed = await Harness.eventually { asked.all.count == 1 && !rig.applet.selected.isLoading }

    XCTAssertTrue(failed)

    _ = await rig.handle(rig.send("reload"))

    let program = await Harness.eventually {
      asked.all.count == 2 && !rig.applet.selected.isLoading
    }

    XCTAssertTrue(program)
    XCTAssertEqual(asked.all, [false, false])

    rig.applet.reload()

    let user = await Harness.eventually { asked.all.count == 3 && !rig.applet.selected.isLoading }

    XCTAssertTrue(user)
    XCTAssertEqual(asked.all, [false, false, true])
  }

  private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []

    var all: [Bool] { lock.withLock { flags } }

    func add(_ flag: Bool) { lock.withLock { flags.append(flag) } }
  }

  private func held(_ url: URL, in budget: CheckedFileBudget) throws -> CheckedFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)
    var info = stat()
    try XCTSkipIf(fstat(descriptor, &info) != 0)

    let identity = FileIdentity(info)
    let file = LookupFile(descriptor: descriptor, device: identity.device)

    return try XCTUnwrap(budget.keep(CheckedFile(file: file, identity: identity)))
  }

  private func checked(_ url: URL) throws -> SourceFile {
    let descriptor = Darwin.open(url.path, O_RDONLY)
    var info = stat()
    try XCTSkipIf(fstat(descriptor, &info) != 0)

    let identity = FileIdentity(info)
    let file = CheckedFile(
      file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
    try FileManager.default.removeItem(at: url)

    return SourceFile(url, checked: file)
  }

  /// Catches an RTF or Word tab that reads its path again instead of the checked file.
  @MainActor
  func testADocumentTabReadsTheCheckedFile() async throws {
    let scratch = try Scratch(self)
    let url = try scratch.write("letter.rtf", DocumentFixtures.rtf(body: "Checked words."))
    let source = try checked(url)
    let applet = Harness.applet(startDirectory: scratch.url.path)
    addTeardownBlock { @MainActor in applet.close() }

    applet.addTab(opening: source, startDirectory: scratch.url.path, for: nil)

    let shown = await Harness.eventually { !applet.content.textView.string.isEmpty }

    XCTAssertTrue(shown)
    XCTAssertTrue(applet.content.textView.string.contains("Checked words."))
  }

  /// The same for a Markdown tab.
  @MainActor
  func testAMarkdownTabReadsTheCheckedFile() async throws {
    let scratch = try Scratch(self)
    let url = try scratch.write("notes.md", Data("# Checked heading".utf8))
    let source = try checked(url)
    let applet = Harness.applet(startDirectory: scratch.url.path)
    addTeardownBlock { @MainActor in applet.close() }

    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.content
    addTeardownBlock { @MainActor in window.close() }

    applet.addTab(opening: source, startDirectory: scratch.url.path, for: nil)

    let rendered = await Harness.eventually { applet.content.markdownView?.isRendered == true }
    XCTAssertTrue(rendered)

    let text =
      await applet.content.markdownView?.run("return document.body.innerText") as? String ?? ""

    XCTAssertTrue(text.contains("Checked heading"), text)
  }

  /// Catches second looks that run inside the pane's load queue, where four that never answer keep
  /// every document of a healthy drive from loading.
  @MainActor
  func testAStuckSecondLookHoldsNoPlaceInTheLoadQueue() async throws {
    let scratch = try Scratch(self)
    let applet = Harness.applet(startDirectory: scratch.url.path)
    addTeardownBlock { @MainActor in applet.close() }

    for index in 0..<4 {
      let url = try scratch.write("stuck\(index).rtf", DocumentFixtures.rtf(body: "Never."))
      let source = SourceFile(url) { _ in
        try await Task.sleep(for: .seconds(3600))
        return nil
      }

      applet.addTab(opening: source, startDirectory: scratch.url.path, for: nil)
    }

    let healthy = try scratch.write("healthy.rtf", DocumentFixtures.rtf(body: "Healthy words."))
    applet.addTab(opening: SourceFile(healthy), startDirectory: scratch.url.path, for: nil)

    let shown = await Harness.eventually {
      applet.content.textView.string.contains("Healthy words.")
    }

    XCTAssertTrue(shown)
  }
}
