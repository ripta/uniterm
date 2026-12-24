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

  /// Catches a real path that is repaired on its way into a read scope's directories, which would
  /// let the scope judge and open another folder than the one it names.
  func testAScopeDirectoryWhoseRealPathIsNotUTF8IsDropped() throws {
    let reading: RealPath.Reader = { path in
      path == "/s/link" ? Array("/s/a".utf8) + [0xFF] : Array(path.utf8)
    }
    let scope = try ReadScope(directories: ["/s/link", "/s/plain"])

    XCTAssertEqual(ReadScope.resolve(scope.directories, reading: reading), ["/s/plain": "/s/plain"])
    XCTAssertEqual(
      ScopedOpen.roots(of: scope, reading: reading).map(\.resolvedPath), ["/s/plain"])
    XCTAssertEqual(RealPath.of("/s/link", reading: reading), .notUTF8)
  }

  /// Catches a folder's member whose name is repaired into another member's name.
  func testAMemberNameThatIsNotUTF8IsNoName() {
    func name(_ bytes: [UInt8]) -> String? {
      var entry = dirent()
      entry.d_namlen = UInt16(bytes.count)
      withUnsafeMutableBytes(of: &entry.d_name) { $0.copyBytes(from: bytes) }

      return OpenedPath.memberName(&entry)
    }

    XCTAssertNil(name([0x61, 0xFF]))
    XCTAssertEqual(name(Array("a\u{FFFD}".utf8)), "a\u{FFFD}")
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
