import ControllerPackage
import ControllerTestSupport
import Darwin
import Foundation
import ScriptWire
import SourceAccess
import XCTest

@testable import ScriptRuntime

/// Real paths that are not valid UTF-8, where the command reads or writes beside them. The local
/// disk refuses such names, so each test injects the bytes, and puts a file or folder under the name
/// a repair would give.
final class NamesNotUTF8CommandTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = try ControllerFixtures.temporaryFolder()
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func invalidBytes(in folder: URL) -> [UInt8] {
    Array("\(folder.path)/a".utf8) + [0xFF]
  }

  /// Catches a declared file whose signature is read beside a repaired path.
  func testADeclaredFileAtSuchAPathIsRefused() throws {
    let twin = root.appendingPathComponent("a\u{FFFD}")

    try Data("twin".utf8).write(to: twin)

    let bytes = invalidBytes(in: root)
    let result = DeclaredFileCommands.prepare(
      script: twin.path, source: ScriptSource(bytes: Data(), isRegularFile: true),
      declaration: #"{"permissions":[]}"#, allowed: [], arguments: [], reading: { _ in bytes })

    guard case .failure(let failure) = result else { return XCTFail("the file was prepared") }

    XCTAssertEqual(failure.status, ScriptHelperMain.Exit.dataError)
    XCTAssertTrue(failure.text.contains("not valid UTF-8"), failure.text)
  }

  /// Catches a signature written beside the file a repaired path names.
  func testSigningAFileAtSuchAPathWritesNothing() throws {
    let twin = root.appendingPathComponent("a\u{FFFD}")

    try Data(#"(declare-permissions {:id "dev.example.twin"})"#.utf8).write(to: twin)

    let bytes = invalidBytes(in: root)
    let status = ControllerCommands.signFile(
      twin.path, keyName: "fixture",
      keys: InMemoryKeyStore(keys: ["fixture": try ControllerFixtures.signingKey()]),
      reading: { _ in bytes })

    XCTAssertEqual(status, ScriptHelperMain.Exit.dataError)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.path), ["a\u{FFFD}"])
  }

  /// Catches a package sent from the folder a repaired path names.
  func testAPackageAtSuchAPathIsNotSent() throws {
    let package = try ControllerFixtures.copy("janet-hello")
    let twin = root.appendingPathComponent("a\u{FFFD}")

    try FileManager.default.moveItem(at: package, to: twin)

    let bytes = invalidBytes(in: root)
    let status = ControllerCommands.runJanet(
      package: twin.path, allowed: [], denied: 0, arguments: [],
      address: ScriptHelperMain.Address(path: "\(root.path)/none.sock", source: .flag),
      environment: [:],
      reading: { _ in bytes })

    XCTAssertEqual(status, ScriptHelperMain.Exit.dataError)
  }

  /// Catches a native entry that inherits a repaired value, such as a folder of `PATH`, or that keeps
  /// a loader variable or the command's old address.
  func testANativeEntryGetsTheEnvironmentAsItsBytes() {
    let path = Array("PATH=/a".utf8) + [0xFF] + Array(":/bin".utf8)
    let entries = [
      path, Array("DYLD_LIBRARY_PATH=/x".utf8), Array("UNITERM_SOCKET=/old".utf8),
      Array("A=1=2".utf8),
    ]

    XCTAssertEqual(
      ControllerCommands.childEntries(from: entries, address: "/new"),
      [Array("A=1=2".utf8), path, Array("UNITERM_SOCKET=/new".utf8)])
  }
}
