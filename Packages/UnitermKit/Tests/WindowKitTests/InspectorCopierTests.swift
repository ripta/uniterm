import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// Holds a render until the test releases it, so the test decides the order renders finish in.
private actor Gate {
  private var open: Set<String> = []
  private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

  func wait(for key: String) async {
    if open.contains(key) { return }

    await withCheckedContinuation { waiting[key] = $0 }
  }

  func release(_ key: String) {
    open.insert(key)
    waiting.removeValue(forKey: key)?.resume()
  }
}

/// Records which thread encoded it.
private struct ThreadProbe: Equatable, Sendable, Encodable {
  static let encodedOnMain = LockedFlag()

  func encode(to encoder: any Encoder) throws {
    Self.encodedOnMain.set(Thread.isMainThread)

    var container = encoder.singleValueContainer()

    try container.encode("probe")
  }
}

private final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: Bool?

  func set(_ value: Bool) {
    lock.lock()
    defer { lock.unlock() }
    seen = value
  }

  var value: Bool? {
    lock.lock()
    defer { lock.unlock() }
    return seen
  }
}

@MainActor
final class InspectorCopierTests: XCTestCase {
  private var board: NSPasteboard!

  override func setUp() async throws {
    let board = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))

    self.board = board
    addTeardownBlock { board.releaseGlobally() }
  }

  private func copier(gate: Gate) -> InspectorCopier {
    InspectorCopier(
      pasteboard: board,
      render: { value in
        guard case .text(let key) = value else { return nil }

        await gate.wait(for: key)

        return "copied \(key)"
      })
  }

  /// Catches an older Copy that finishes after a newer one and writes over it. Two presses run, the
  /// second finishes first and writes, and the first finishing later writes nothing.
  func testOnlyTheLatestCopyWrites() async {
    let gate = Gate()
    let copier = copier(gate: gate)

    let first = copier.copy(.text("A"))
    let second = copier.copy(.text("B"))

    await gate.release("B")
    await second.value
    XCTAssertEqual(board.string(forType: .string), "copied B")

    await gate.release("A")
    await first.value

    XCTAssertEqual(board.string(forType: .string), "copied B")
    XCTAssertEqual(copier.written, 1)
    XCTAssertEqual(copier.dropped, 1)
  }

  /// Catches a Copy that overwrites what the user copied after pressing it. Something else writes
  /// the pasteboard while the encode runs, and the late Copy writes nothing.
  func testACopyThatFinishesAfterThePasteboardChangedWritesNothing() async {
    let gate = Gate()
    let copier = copier(gate: gate)

    let pending = copier.copy(.text("A"))

    board.clearContents()
    board.setString("the user's own copy", forType: .string)

    await gate.release("A")
    await pending.value

    XCTAssertEqual(board.string(forType: .string), "the user's own copy")
    XCTAssertEqual(copier.written, 0)
  }

  /// Catches a Copy that never writes after an earlier one did: each press reads the change count
  /// afresh, so a press made after another Copy's write still writes.
  func testASecondPressAfterAWriteStillWrites() async {
    let gate = Gate()
    let copier = copier(gate: gate)

    await gate.release("A")
    await gate.release("B")

    await copier.copy(.text("A")).value
    await copier.copy(.text("B")).value

    XCTAssertEqual(board.string(forType: .string), "copied B")
    XCTAssertEqual(copier.written, 2)
  }

  /// Catches an encode of the undo-only part on the main thread. The default render makes the
  /// text on a background task, and the part is the value's own encoding, whole and uncapped.
  func testTheDefaultRenderEncodesOffTheMainThread() async {
    let copier = InspectorCopier(pasteboard: board)
    let state = AppletUndoState(ThreadProbe())

    await copier.copy(.undo(state)).value

    XCTAssertEqual(board.string(forType: .string), "\"probe\"")
    XCTAssertEqual(ThreadProbe.encodedOnMain.value, false)
  }

  /// Catches a Copy that returns the drawn form. It is the full raw value, and it never reaches the
  /// general pasteboard in a test.
  func testTheCopiedTextIsTheRawValue() {
    XCTAssertEqual(InspectorCopier.text(of: .text("a\u{202E}\nb")), "a\u{202E}\nb")
    XCTAssertEqual(
      InspectorCopier.text(of: .json(.array([.string("x\ny")]))), "[\n  \"x\\ny\"\n]")
    XCTAssertEqual(InspectorCopier.text(of: .bytes(Data([0xFF, 0x41]))), "ff 41")
    XCTAssertEqual(InspectorCopier.text(of: .bytes(Data("hi".utf8))), "hi")
  }
}
