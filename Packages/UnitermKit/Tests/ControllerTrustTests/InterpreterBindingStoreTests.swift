import ControllerPackage
import Foundation
import XCTest

@testable import ControllerTrust

/// The interpreter binding file: what picks a binding, and what the file does with what it cannot
/// read. A binding is the user's own choice and grants nothing, so the risks here are a pick that
/// lands on another package's key and a pick that costs the user a file this build cannot read.
final class InterpreterBindingStoreTests: XCTestCase {
  private var directory: URL!
  private var store: InterpreterBindingStore!

  private let fingerprint = String(repeating: "ab", count: 32)
  private let other = String(repeating: "cd", count: 32)

  override func setUpWithError() throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-bindings-\(UUID().uuidString.prefix(8))", isDirectory: true)
    store = InterpreterBindingStore(directory: directory)

    let folder = directory!

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  private func key(
    _ id: String = "dev.example.tool", command: String = "python3", key: String? = nil
  ) -> InterpreterBindingKey {
    InterpreterBindingKey(packageID: id, command: command, keyFingerprint: key)
  }

  private func write(_ text: String) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: store.fileURL)
  }

  private func bytes() throws -> Data {
    try Data(contentsOf: store.fileURL)
  }

  private func entry(
    _ id: String = "dev.example.tool", _ command: String = "python3", key: String? = nil,
    path: String = "/usr/bin/python3"
  ) -> String {
    let signer = key.map { #""\#($0)""# } ?? "null"

    return #"{"command":"\#(command)","id":"\#(id)","key":\#(signer),"path":"\#(path)"}"#
  }

  /// Catches a binding that is not saved, or one read back with another path.
  func testABindingReadsBackWhatWasSaved() throws {
    try store.bind(InterpreterBinding(key: key(), path: "/opt/homebrew/bin/python3"))

    let state = store.read()

    XCTAssertEqual(state.bindings.map(\.path), ["/opt/homebrew/bin/python3"])
    XCTAssertTrue(state.writable)
    XCTAssertNil(state.notice)
  }

  /// Catches a binding that answers for another package. The ID, the command, and the signing key
  /// each pick the binding, and an unsigned package matches only an entry with no key, so a version
  /// that changed `python3` to `node`, an unrelated package with one ID, and a differently signed
  /// one each ask again.
  func testTheIDTheCommandAndTheKeyEachPickTheBinding() throws {
    try store.bind(InterpreterBinding(key: key(), path: "/a/py"))
    try store.bind(InterpreterBinding(key: key(key: fingerprint), path: "/b/py"))
    try store.bind(InterpreterBinding(key: key(key: other), path: "/c/py"))
    try store.bind(InterpreterBinding(key: key(command: "node"), path: "/d/node"))
    try store.bind(InterpreterBinding(key: key("dev.example.other"), path: "/e/py"))

    let state = store.read()

    func path(_ wanted: InterpreterBindingKey) -> String? {
      state.bindings.first { $0.key == wanted }?.path
    }

    XCTAssertEqual(state.bindings.count, 5)
    XCTAssertEqual(path(key()), "/a/py")
    XCTAssertEqual(path(key(key: fingerprint)), "/b/py")
    XCTAssertEqual(path(key(key: other)), "/c/py")
    XCTAssertEqual(path(key(command: "node")), "/d/node")
    XCTAssertEqual(path(key("dev.example.other")), "/e/py")
    XCTAssertNil(path(key(command: "ruby")))
    XCTAssertNil(path(key(key: String(repeating: "ef", count: 32))))
  }

  /// Catches a pick that replaces more than its own key, and a removal that removes a neighbor.
  func testAPickAndARemovalTouchOneKeyAlone() throws {
    try store.bind(InterpreterBinding(key: key(), path: "/a/py"))
    try store.bind(InterpreterBinding(key: key(key: fingerprint), path: "/b/py"))
    try store.bind(InterpreterBinding(key: key(), path: "/a/new"))

    XCTAssertEqual(
      Set(store.read().bindings.map(\.path)), ["/a/new", "/b/py"], "the other key changed")

    try store.remove(key())

    XCTAssertEqual(store.read().bindings.map(\.path), ["/b/py"])
  }

  /// Catches an entry this build cannot read that is dropped, rewritten, or acted on when another
  /// package's binding is saved. It is kept byte for byte, counted, and grants nothing.
  func testAnEntryThisBuildCannotReadIsKeptByteForByte() throws {
    let future =
      #"{"command":"python3","id":"dev.example.new","interpreter":{"kind":"x"},"key":null,"path":"/x"}"#
    let spaced = "{ \"id\" :  \"dev.example.bad\" }"

    try write(
      """
      {"bindings":[\(entry()),\(future),\(spaced)],"format":0}
      """)

    var state = store.read()

    XCTAssertEqual(state.bindings.map(\.path), ["/usr/bin/python3"])
    XCTAssertEqual(state.unreadable, 2)
    XCTAssertNotNil(state.notice)
    XCTAssertTrue(state.writable)

    try store.bind(InterpreterBinding(key: key("dev.example.second"), path: "/s/py"))

    let text = try XCTUnwrap(String(data: bytes(), encoding: .utf8))

    XCTAssertTrue(text.contains(future), text)
    XCTAssertTrue(text.contains(spaced), text)

    state = store.read()

    XCTAssertEqual(state.bindings.count, 2)
    XCTAssertEqual(state.unreadable, 2)
  }

  /// Catches a damaged or newer file that is replaced, moved aside, or written over by a pick. The
  /// file stays as it is, grants nothing, and says so, and a pick is refused so the caller runs the
  /// one launch only.
  func testAFileThatCannotBeReadIsNeverWrittenOverOrMovedAside() throws {
    let files = [
      "not json at all", #"{"format":0,"bindings":[{"id":1}"#, #"{"format":1,"bindings":[]}"#,
      #"{"format":0}"#, #"{"bindings":[]}"#, #"{"format":0,"format":0,"bindings":[]}"#,
    ]

    for text in files {
      try? FileManager.default.removeItem(at: directory)
      try write(text)

      let state = store.read()

      XCTAssertFalse(state.writable, text)
      XCTAssertTrue(state.bindings.isEmpty, text)
      XCTAssertNotNil(state.notice, text)

      XCTAssertThrowsError(
        try store.bind(InterpreterBinding(key: key(), path: "/a/py")), text)

      XCTAssertEqual(try bytes(), Data(text.utf8), "the file changed: \(text)")

      let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()

      XCTAssertEqual(names, ["interpreters.json", "interpreters.lock"], "moved aside: \(text)")
    }
  }

  /// Catches a file over the bound that is read in full, or truncated by a write.
  func testAFileOverTheBoundIsLeftAsItIs() throws {
    let text = String(repeating: " ", count: InterpreterBindingStore.maxBytes + 1)

    try write(text)

    XCTAssertFalse(store.read().writable)
    XCTAssertThrowsError(try store.bind(InterpreterBinding(key: key(), path: "/a")))
    XCTAssertEqual(try bytes().count, text.utf8.count)
  }

  /// Catches an unknown top-level member that a pick drops.
  func testAnUnknownTopLevelMemberIsKept() throws {
    try write(#"{"bindings":[],"format":0,"later":{"a":[1,2]}}"#)
    try store.bind(InterpreterBinding(key: key(), path: "/a/py"))

    let text = try XCTUnwrap(String(data: bytes(), encoding: .utf8))

    XCTAssertTrue(text.contains(#""later": {"a":[1,2]}"#), text)
  }

  /// Catches a binding that lives in the policy file, which a revoke or a rewrite would take.
  func testABindingSurvivesWhatTheApprovalStoreDoes() throws {
    try store.bind(InterpreterBinding(key: key(), path: "/a/py"))

    let trust = ControllerTrustStore(directory: directory)

    _ = trust.read()

    try trust.update { _ throws(ControllerTrustStoreError) in [] }

    XCTAssertEqual(store.read().bindings.map(\.path), ["/a/py"])
  }

  /// Catches a stored path or key that is not plain, which a hand edit could use to name a relative
  /// interpreter. The entry is unreadable instead.
  func testAnEntryWithAnUnplainPathOrKeyIsUnreadable() throws {
    try write(
      """
      {"bindings":[\(entry(path: "python3")),\(entry(path: "/a/../b")),\(entry(key: "ZZ"))],"format":0}
      """)

    let state = store.read()

    XCTAssertTrue(state.bindings.isEmpty)
    XCTAssertEqual(state.unreadable, 3)
  }

  /// Catches a saved path that hides a `..` before a marked name being run. The entry is kept as
  /// written, and a new pick for the same package is saved before it and used.
  func testABindingWhosePathHidesADotDotIsKeptAndDoesNotBlockANewPick() throws {
    let hidden = entry(path: "/opt/../\u{301}python3")

    try write(#"{"bindings":[\#(hidden)],"format":0}"#)

    var state = store.read()

    XCTAssertEqual(state.bindings, [])
    XCTAssertEqual(state.unreadable, 1)
    XCTAssertTrue(state.writable)

    try store.bind(InterpreterBinding(key: key(), path: "/usr/bin/python3"))

    state = store.read()

    XCTAssertEqual(state.bindings.map(\.path), ["/usr/bin/python3"])
    XCTAssertEqual(state.unreadable, 1)

    let written = try bytes()
    let pick = try XCTUnwrap(written.range(of: Data("/usr/bin/python3".utf8)))
    let kept = try XCTUnwrap(written.range(of: Data(hidden.utf8)))

    XCTAssertLessThan(pick.lowerBound, kept.lowerBound)
  }
}
