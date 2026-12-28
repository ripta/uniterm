import Darwin
import Foundation
import LookupWire
import XCTest

@testable import SourceAccess

final class CheckedFileTests: XCTestCase {
  private func checked() throws -> CheckedFile {
    let descriptor = Darwin.open("/dev/null", O_RDONLY)
    try XCTSkipIf(descriptor < 0)

    return CheckedFile(
      file: LookupFile(descriptor: descriptor, device: 1),
      identity: FileIdentity(device: 1, inode: 1))
  }

  /// Catches a budget that admits without a limit, or one whose places are never given back, which
  /// would leave every later file of a session to be looked at twice.
  func testAPlaceIsGivenBackOnceItsCheckedFileIsGone() throws {
    let budget = CheckedFileBudget(limit: 2)
    var first: CheckedFile? = budget.keep(try checked())
    let second = budget.keep(try checked())

    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertNil(budget.keep(try checked()))
    XCTAssertEqual(budget.held, 2)

    // A viewer that goes on reading keeps the file and gives up the place.
    let file = first?.file
    first = nil

    XCTAssertNotNil(file)
    XCTAssertEqual(budget.held, 1)
    XCTAssertNotNil(budget.keep(try checked()))
  }

  /// Catches a later read, such as a reload, that reads the file of the first one again.
  func testOnlyTheFirstReadTakesTheCheckedFile() async throws {
    let source = SourceFile(URL(fileURLWithPath: "/dev/null"), checked: try checked())

    XCTAssertTrue(source.isChecked)

    let first = try await source.take()
    let second = try await source.take()

    XCTAssertNotNil(first)
    XCTAssertNil(second)
    XCTAssertFalse(source.isChecked)
    XCTAssertEqual(source.identity, FileIdentity(device: 1, inode: 1))
  }

  /// Catches a limit raised until the files held, on top of what the app itself has open, reach
  /// the 256 descriptors a process starts with.
  func testTheStandardLimitStaysWellUnderTheDefaultLimitOnOpenFiles() {
    XCTAssertGreaterThan(CheckedFileBudget.standardLimit, 0)
    XCTAssertLessThanOrEqual(CheckedFileBudget.standardLimit, 256 / 4)
  }

  /// Counts the looks made, and says whether each was asked for again by the user.
  private final class Looks: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Bool] = []

    var value: [Bool] { lock.withLock { asked } }

    func add(_ again: Bool) { lock.withLock { asked.append(again) } }
  }

  /// Catches a look made ahead of a read that keeps a file open past the limit, or one that looks
  /// twice for a file it may keep.
  func testAFileLookedAtAheadOfItsReadIsKeptOnlyWithinTheBudget() async throws {
    for (limit, expected) in [(0, 2), (1, 1)] {
      let looks = Looks()
      let budget = CheckedFileBudget(limit: limit)
      let found = try checked()
      let source = SourceFile(URL(fileURLWithPath: "/dev/null"), budget: budget) { again in
        looks.add(again)
        return found
      }

      await source.lookAhead()
      XCTAssertEqual(budget.held, limit, "limit \(limit)")

      let taken = try await source.take()

      XCTAssertNotNil(taken)
      XCTAssertEqual(looks.value.count, expected, "limit \(limit)")
    }
  }

  /// Catches a failed look that is made again by the read, which waits for the drive twice, and a
  /// Try Again that does not say the user asked.
  func testALookThatGotNoAnswerIsNotMadeAgainUntilAsked() async throws {
    let looks = Looks()
    let url = URL(fileURLWithPath: "/dev/null")
    let source = SourceFile(url) { again in
      looks.add(again)
      throw SourceUncheckedError(file: url, reason: "No answer.")
    }

    XCTAssertNil(source.retried(atOnce: true))

    await source.lookAhead()

    XCTAssertTrue(source.isUnanswered)

    do {
      _ = try await source.take()
      XCTFail("the read has no file")
    } catch {}

    XCTAssertEqual(looks.value, [false])

    let retried = try XCTUnwrap(source.retried(atOnce: true))
    await retried.lookAhead()

    XCTAssertEqual(looks.value, [false, true])
    XCTAssertTrue(retried.isUnanswered)

    // Who asked last does not stick: a program waits after a user, and a user never waits.
    for atOnce in [false, true] {
      let next = try XCTUnwrap(retried.retried(atOnce: atOnce))
      await next.lookAhead()
    }

    XCTAssertEqual(looks.value, [false, true, false, true])
  }
}
