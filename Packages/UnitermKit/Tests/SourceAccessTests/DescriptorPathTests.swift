import Darwin
import XCTest

@testable import SourceAccess

/// The shared reader of a descriptor's real path. It catches a decode that drifts between the two
/// checks that use it. It cannot prove how either check judges the answer.
final class DescriptorPathTests: XCTestCase {
  func testAnOpenFileReportsItsRealPathThroughALink() throws {
    let scratch = try Scratch(self)

    try scratch.write("real.txt", "x")

    try FileManager.default.createSymbolicLink(
      atPath: scratch.url.appendingPathComponent("link.txt").path, withDestinationPath: "real.txt")

    let descriptor = open(scratch.url.appendingPathComponent("link.txt").path, O_RDONLY)

    XCTAssertGreaterThanOrEqual(descriptor, 0)
    defer { close(descriptor) }

    let expected = realpath(scratch.url.appendingPathComponent("real.txt").path, nil)

    defer { free(expected) }

    XCTAssertEqual(DescriptorPath.read(descriptor), String(cString: try XCTUnwrap(expected)))
    XCTAssertTrue(try XCTUnwrap(DescriptorPath.read(descriptor)).hasSuffix("/real.txt"))
  }

  func testAClosedDescriptorReportsNothing() {
    XCTAssertNil(DescriptorPath.read(-1))
  }

  /// Catches bytes that are not UTF-8 repaired into the path of another file, which a scope check
  /// would then judge and a viewer open. No volume a test can make holds such a name.
  func testAPathThatIsNotUTF8IsNoPath() {
    XCTAssertNil(DescriptorPath.decoded(Array("/s/a".utf8) + [0xFF, 0x2F, 0x62]))
    XCTAssertEqual(DescriptorPath.decoded(Array("/s/a\u{FFFD}".utf8)), "/s/a\u{FFFD}")
  }

  /// Catches a whole path's real path repaired on its way in, which would let another folder than the
  /// one it names be judged.
  func testARealPathThatIsNotUTF8IsSaidToBeSo() {
    let reading: RealPath.Reader = { _ in Array("/s/a".utf8) + [0xFF] }

    XCTAssertEqual(RealPath.of("/s/link", reading: reading), .notUTF8)
  }

  func testANonASCIIPathDecodes() throws {
    let scratch = try Scratch(self)

    try scratch.write("caf\u{E9} \u{1F600}.txt", "x")

    let descriptor = open(
      scratch.url.appendingPathComponent("caf\u{E9} \u{1F600}.txt").path, O_RDONLY)

    defer { close(descriptor) }

    XCTAssertTrue(DescriptorPath.read(descriptor)?.hasSuffix(".txt") == true)
    XCTAssertTrue(DescriptorPath.read(descriptor)?.contains("\u{1F600}") == true)
  }
}
