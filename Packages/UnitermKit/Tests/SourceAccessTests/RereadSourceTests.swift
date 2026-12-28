import Darwin
import Foundation
import LookupPool
import LookupWire
import SourceTestSupport
import Synchronization
import XCTest

@testable import SourceAccess

/// A value that several threads read and change.
private final class Box<Value: Sendable>: Sendable {
  private let held: Mutex<Value>

  init(_ value: Value) { held = Mutex(value) }

  var value: Value { held.withLock { $0 } }

  @discardableResult
  func change<Result: Sendable>(_ change: (inout Value) -> Result) -> Result {
    held.withLock { change(&$0) }
  }
}

extension FolderAccess {
  /// Holds one of its opens at `gate`, and answers a withdrawn one as the pool does.
  static func withdrawing(at gate: LookupGate, call held: Int) -> FolderAccess {
    var folders = FolderAccess.testing()
    let open = folders.open
    let calls = Box(0)

    folders.open = { path, ask in
      let number = calls.change {
        $0 += 1
        return $0
      }

      if number == held { await gate.wait() }

      if Task.isCancelled {
        return .failure(.unchecked(path: path, reason: LookupUnchecked.withdrawn.message))
      }

      return await open(path, ask)
    }

    return folders
  }
}

/// A source that reads a file again, which asks the helper and never opens it by the path.
final class RereadSourceTests: XCTestCase {
  private let url = URL(fileURLWithPath: "/nowhere/file.txt", isDirectory: false)

  /// Catches a later read that opens by the path, or that loses what the helper read of the file.
  func testALaterReadTakesWhatTheHelperOpensWithItsFacts() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("file.txt", "four")
    let source = SourceFile(file, rereading: .testing())

    let checked = try await source.take()
    let found = try XCTUnwrap(checked)
    let facts = try XCTUnwrap(found.facts)

    XCTAssertEqual(facts.size, 4)
    XCTAssertEqual(facts.realPath, realPath(file.path))
    XCTAssertEqual(try found.file.read(upTo: 8, at: 0), Data("four".utf8))
    XCTAssertEqual(found.identity, FileIdentity.at(path: file.path))

    // The budget's copy keeps them too.
    XCTAssertEqual(CheckedFileBudget().keep(found)?.facts?.size, 4)
  }

  /// Catches a refusal that is read as "open it by the path", which `take()` giving nil would be.
  func testAFileTheHelperDoesNotOpenIsAnErrorAndNotNil() async throws {
    let scratch = try Scratch(self)

    for (path, expected) in [
      (scratch.url.appendingPathComponent("gone"), "missing"),
      (scratch.url, "folder"),
    ] {
      do {
        _ = try await SourceFile(path, rereading: .testing()).take()
        XCTFail("\(expected): no error")
      } catch let error as SourceAccessError {
        switch (expected, error) {
        case ("missing", .missing), ("folder", .notARegularFile): break
        default: XCTFail("\(expected): \(error)")
        }
      }
    }
  }

  /// Catches a lookup that got no answer and offers no Try Again, or one that does not say the
  /// user asked.
  func testALookThatGotNoAnswerCanBeAskedAgain() async throws {
    let asked = Box<[Bool]>([])
    var folders = FolderAccess.testing()

    folders.open = { [url] _, ask in
      asked.change { $0.append(ask.again) }

      return .failure(.unchecked(path: url.path, reason: "Away."))
    }

    let source = SourceFile(url, rereading: folders)

    await assertAway(source)
    await assertAway(try XCTUnwrap(source.retried(atOnce: true)))

    XCTAssertEqual(asked.value, [false, true])
  }

  /// Catches a source that gives nothing the second time, which a viewer takes as "read it by the
  /// path".
  func testASecondTakeLooksAgain() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("file.txt", "four")
    let opens = Box(0)
    let source = SourceFile(file, rereading: counting(opens))

    let first = try await source.take()
    let second = try await source.take()

    XCTAssertNotNil(first)
    XCTAssertEqual(try second?.file.read(upTo: 8, at: 0), Data("four".utf8))
    XCTAssertEqual(opens.value, 2)
  }

  /// Catches a file opened ahead of the read, dropped for want of a budget, and opened again while
  /// the read holds a place on the drive.
  func testALookAheadWithNoBudgetMakesOneOpen() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("file.txt", "four")
    let opens = Box(0)
    let source = SourceFile(file, rereading: counting(opens))

    await source.lookAhead()
    let taken = try await source.take()

    XCTAssertNotNil(taken)
    XCTAssertEqual(opens.value, 1)

    // The next read starts over, with a look ahead of its own.
    XCTAssertTrue(source.needsLook)
    await source.lookAhead()
    _ = try await source.take()
    XCTAssertEqual(opens.value, 2)
  }

  /// Catches a withdrawn lookup, which the pool answers as one that could not be checked, being
  /// shown as a drive that does not answer.
  func testACancelledLookIsNotUnanswered() async throws {
    let scratch = try Scratch(self)
    let file = try scratch.write("file.txt", "four")

    for ahead in [true, false] {
      let gate = LookupGate()
      let source = SourceFile(file, rereading: .withdrawing(at: gate, call: 1))
      let read = Task {
        if ahead { await source.lookAhead() }
        try Task.checkCancellation()
        _ = try await source.take()
      }

      let held = await reached(gate)
      XCTAssertTrue(held)
      read.cancel()

      do {
        try await read.value
        XCTFail("the read was not cancelled")
      } catch {
        XCTAssertTrue(error is CancellationError, "\(error)")
      }

      XCTAssertFalse(source.isUnanswered)

      let next = try await source.take()
      XCTAssertNotNil(next, "the source was not left to be read again")
    }
  }

  private func counting(_ opens: Box<Int>) -> FolderAccess {
    var folders = FolderAccess.testing()
    let open = folders.open

    folders.open = { path, ask in
      opens.change { $0 += 1 }

      return await open(path, ask)
    }

    return folders
  }

  /// As the system names it, with the link macOS puts at /var followed.
  private func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }

    defer { free(resolved) }

    return String(cString: resolved)
  }

  private func assertAway(_ source: SourceFile) async {
    do {
      _ = try await source.take()
      XCTFail("no error")
    } catch {
      XCTAssertEqual((error as? SourceUncheckedError)?.reason, "Away.")
    }
  }
}
