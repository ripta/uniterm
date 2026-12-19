import ControllerPackage
import ControllerTestSupport
import CryptoKit
import Darwin
import Foundation
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// The controller package stream, with raw peers that play the command. Each test names the
/// regression it catches. The end-to-end runs through the real command are in `ControllerRunTests`.
@MainActor
final class PackageProtocolTests: XCTestCase {
  private var directory: URL!
  private var work: URL!
  private var runs: URL!
  private var host: ScriptHost!

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    work = try ControllerFixtures.temporaryFolder()
    runs = work.appendingPathComponent("runs")
  }

  override func tearDown() async throws {
    host?.stop()
    try? FileManager.default.removeItem(at: directory)
    ControllerSnapshot.removeStale(in: runs)
    try? FileManager.default.removeItem(at: work)
  }

  /// Starts a host that takes any peer for the command. Each test starts one, since the host lets
  /// one process begin one session.
  private func startHost(helper: any ControllerHelperIdentity = AcceptingHelper()) throws {
    host?.stop()
    host = try ScriptFixtures.makeFileHost(directory: directory, work: work, helper: helper)
  }

  private func connect() async throws -> FramedSocket {
    try await ScriptFixtures.openPeer(host: host)
  }

  private func read(_ peer: FramedSocket) async throws -> ScriptAppMessage {
    try await ScriptFixtures.readMessage(peer)
  }

  private var runFolders: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
  }

  private func package(
    _ files: [String: Data] = ["main.janet": Data("(print :ok)\n".utf8)],
    entryKind: String = "janet", entry: String = "main.janet", permissions: [String] = [],
    fields: [String] = [], signedWith key: (any ControllerSigningKey)? = nil
  ) throws -> PackageContents {
    var builder = ControllerPackageBuilder(files: files)

    builder.extraFields = fields
    builder.entryKind = entryKind
    builder.entry = entry
    builder.permissions = permissions

    return try PackageSource.read(at: try builder.write(signedWith: key).path)
  }

  private var nativeFixture: Data {
    get throws {
      try Data(
        contentsOf: ScriptFixtures.helper().deletingLastPathComponent()
          .appendingPathComponent("ControllerNativeFixture"))
    }
  }

  private func nativePackage(extra: [String: Data] = [:]) throws -> PackageContents {
    try package(
      ["bin/fixture": try nativeFixture].merging(extra) { first, _ in first },
      entryKind: "native", entry: "bin/fixture")
  }

  /// Reads messages until the app refuses, and returns the text. A test that sends more after the
  /// package completed may see the admission first.
  private func refusal(_ peer: FramedSocket, afterAdmission: Bool = false) async throws -> String {
    while true {
      switch try await read(peer) {
      case .controllerRefused(let text): return text
      case .controllerReviewing: continue
      case .controllerAdmitted where afterAdmission: continue
      default: throw WireError.badValue("the app admitted a stream it should have refused")
      }
    }
  }

  private func hex(_ data: Data) -> String { data.hex }

  /// Sends the stream off the main actor, which the app needs free to answer. A send that fails
  /// because the app refused and closed is not the test's to report. The test reads the refusal.
  private func send(_ peer: FramedSocket, begin: ControllerBegin, segments: [Data]) async {
    await Task.detached { try? ScriptFixtures.sendPackage(peer, begin: begin, segments: segments) }
      .value
  }

  // MARK: Authentication

  /// Catches a stream that is read for a program that is not the bundle's command. The raw peer
  /// sends its begin and every chunk. The app refuses it before it reads one, so no chunk frame is
  /// taken off the socket and nothing is written under the runs root.
  func testAPeerThatIsNotTheBundleCommandIsRefusedWithItsChunksUnread() async throws {
    try startHost(helper: RejectingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    let contents = try package(["main.janet": Data(repeating: 0x23, count: 512 * 1024)])
    let sending = Task.detached {
      try? ScriptFixtures.sendPackage(
        peer, begin: contents.begin(entry: .janet, capabilities: []), segments: contents.segments)
    }

    let text = try await refusal(peer)

    XCTAssertEqual(text, "not the command")

    await sending.value

    XCTAssertEqual(host.listener.chunkFramesRead, 0, "a refused peer's chunk was read")
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), "a run folder was made")
  }

  // MARK: Admission

  /// Catches a Janet package that is admitted with a snapshot, or that writes under the runs root.
  /// The admission names no snapshot, and its version is the SHA-256 of the descriptor the peer
  /// sent. A package with no signature runs as unsigned.
  func testAJanetPackageIsAdmittedFromItsStreamAndTheAppWritesNothing() async throws {
    try startHost()

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    let contents = try package()

    await send(
      peer, begin: contents.begin(entry: .janet, capabilities: []), segments: contents.segments)

    guard case .controllerAdmitted(let snapshot, let version) = try await read(peer) else {
      return XCTFail("the package was not admitted")
    }

    XCTAssertNil(snapshot)
    XCTAssertEqual(version, contents.version)

    let run = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertNil(run.snapshot)
    XCTAssertNil(run.identity.keyFingerprint)
    XCTAssertEqual(run.identity.version, hex(contents.version))
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), "the app wrote a folder")
  }

  /// Catches a native package whose snapshot is not written from the bytes that arrived, or whose
  /// entry is not made executable. The admission names a folder under the runs root, which holds
  /// exactly the listed files and the descriptor, as the command sent them.
  func testANativePackageIsWrittenFromItsStreamAndNamedInTheAdmission() async throws {
    try startHost()

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    let contents = try nativePackage(extra: ["data/blob.bin": Data(repeating: 7, count: 100_000)])

    await send(
      peer, begin: contents.begin(entry: .native, capabilities: []), segments: contents.segments)

    guard case .controllerAdmitted(let snapshot?, let version) = try await read(peer) else {
      return XCTFail("the native package was not admitted with a snapshot")
    }

    XCTAssertEqual(version, contents.version)
    XCTAssertTrue(snapshot.hasPrefix(runs.path), snapshot)

    let folder = URL(fileURLWithPath: snapshot)

    XCTAssertEqual(
      try Data(contentsOf: folder.appendingPathComponent("controller.json")),
      contents.descriptorBytes)

    for (path, bytes) in contents.files {
      XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(path)), bytes, path)
    }

    XCTAssertTrue(
      FileManager.default.isExecutableFile(
        atPath: folder.appendingPathComponent("bin/fixture").path))
  }

  /// Catches a package whose signature is checked over bytes other than the ones the app
  /// received. A signed package carries its identity. A signature that is empty, or made over
  /// another descriptor, refuses the run before any file byte is read.
  func testASignatureIsVerifiedOverTheBytesReceivedAndABadOneRefuses() async throws {
    try startHost()

    var peer = try await connect()
    let key = try ControllerFixtures.signingKey()
    let signed = try package(signedWith: key)

    await send(
      peer, begin: signed.begin(entry: .janet, capabilities: []), segments: signed.segments)

    guard case .controllerAdmitted = try await read(peer) else {
      return XCTFail("a signed package was not admitted")
    }

    XCTAssertNotNil(host.allControllerRuns().first?.identity.keyFingerprint)
    peer.shutdownAndClose()

    let other = try ControllerSignature.sign(descriptor: Data("{}".utf8), with: key).encoded()

    for (name, bad) in [("empty", Data()), ("wrong descriptor", other)] {
      try startHost()
      peer = try await connect()

      let unsigned = try package()
      let segments =
        [unsigned.descriptorBytes, bad, unsigned.counts] + unsigned.segments.dropFirst(2)
      let begin = ControllerBegin(
        entry: .janet, descriptorBytes: unsigned.descriptorBytes.count, signatureBytes: bad.count,
        countsBytes: unsigned.counts.count)

      await send(peer, begin: begin, segments: Array(segments))

      let text = try await refusal(peer)

      XCTAssertTrue(text.contains("controller.sig"), "\(name): \(text)")
      peer.shutdownAndClose()
    }
  }

  /// Catches a package of the most files at the longest path that a descriptor of its size lists
  /// being refused, or its table of counts not fitting the stream. It passes whole.
  func testAPackageOfFiveHundredTwelveFilesAtTheLongestPathPasses() async throws {
    try startHost()

    let contents = try Self.largestListing()
    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    XCTAssertEqual(contents.descriptor.files.count, ControllerDescriptor.maxFiles)
    XCTAssertGreaterThan(contents.descriptorBytes.count, 60 * 1024)
    XCTAssertLessThanOrEqual(contents.descriptorBytes.count, ControllerDescriptor.maxBytes)
    XCTAssertLessThanOrEqual(contents.counts.count, PackageManifest.maxCountsBytes)

    await send(
      peer, begin: contents.begin(entry: .janet, capabilities: []), segments: contents.segments)

    guard case .controllerAdmitted(nil, let version) = try await read(peer) else {
      return XCTFail("the largest descriptor was not admitted")
    }

    XCTAssertEqual(version, contents.version)
  }

  /// A package of 512 files whose paths are as long as a 64 KiB descriptor can list, signed.
  static func largestListing() throws -> PackageContents {
    var length = 120

    while length > 8 {
      var files: [String: Data] = ["main.janet": Data("(print :ok)\n".utf8)]

      for index in 0..<(ControllerDescriptor.maxFiles - 1) {
        let stem = "d/\(String(format: "%03d", index))-"

        files[stem + String(repeating: "x", count: max(length - stem.count, 0))] = Data()
      }

      var builder = ControllerPackageBuilder(files: files)

      builder.permissions = []

      if builder.descriptorBytes().count <= ControllerDescriptor.maxBytes {
        return try PackageSource.read(
          at: try builder.write(signedWith: try ControllerFixtures.signingKey()).path)
      }

      length -= 1
    }

    throw CocoaError(.fileReadUnknown)
  }

  // MARK: Refusals before a file byte

  /// Sends the whole stream, files included, with the table given. The app must refuse from the
  /// descriptor or the table, so it takes no chunk of any file. The test counts the chunk frames the
  /// listener read, and they are exactly those of the descriptor, the signature, and the table.
  private func expectRefusalBeforeFiles(
    _ contents: PackageContents, counts: Data? = nil, entry: ControllerBegin.Entry = .janet,
    capabilities: [String] = [], saying fragment: String, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    try startHost()

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    let table = counts ?? contents.counts
    let head = [contents.descriptorBytes] + (contents.signatureBytes.map { [$0] } ?? []) + [table]
    let files = Array(contents.segments.dropFirst(head.count))
    let begin = ControllerBegin(
      entry: entry, capabilities: capabilities, descriptorBytes: contents.descriptorBytes.count,
      signatureBytes: contents.signatureBytes?.count, countsBytes: table.count)
    let frames = head.reduce(0) {
      $0 + ($1.count + ScriptProtocol.maxChunkBytes - 1) / ScriptProtocol.maxChunkBytes
    }

    await send(peer, begin: begin, segments: head + files)

    let text = try await refusal(peer)

    XCTAssertTrue(text.contains(fragment), text, file: file, line: line)
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), file: file, line: line)
    XCTAssertEqual(
      host.listener.chunkFramesRead, frames, "a file's chunk was read", file: file, line: line)
  }

  /// Catches an app that takes file bytes for a package whose entry kind is not the one the
  /// command was asked to run, or that names a capability the descriptor does not declare.
  func testAnEntryKindThatDoesNotMatchAndAnUndeclaredAllowAreRefusedOnTheDescriptor() async throws {
    try await expectRefusalBeforeFiles(
      try package(), entry: .native, saying: "This package's entry is Janet")
    try await expectRefusalBeforeFiles(
      try nativePackage(), entry: .janet, saying: "This package's entry is native")
    try await expectRefusalBeforeFiles(
      try package(), capabilities: ["net"], saying: "--allow net is not a capability")
  }

  /// Catches a driver package that `uniterm run` or `uniterm controller run` would start, which
  /// would give a pane's driver the powers of a controller. Both are refused by name, before any
  /// file is read, and the text says a pane starts it.
  func testADriverPackageIsRefusedByNameWhateverTheEntryKind() async throws {
    try await expectRefusalBeforeFiles(
      try package(
        ["bin/fixture": try nativeFixture], entryKind: "native", entry: "bin/fixture",
        fields: [#""role": "driver""#]),
      entry: .native, saying: "This package is a driver. A pane starts it")
    try await expectRefusalBeforeFiles(
      try package(
        ["bin/fixture": try nativeFixture], entryKind: "native", entry: "bin/fixture",
        fields: [#""role": "driver""#]),
      entry: .janet, saying: "This package is a driver. A pane starts it")
  }

  /// Catches a byte count over the per-file cap, or a sum over the package cap, that is believed.
  /// Both are refused from the table, before the app reads any file.
  func testACountOverTheFileCapOrAPackageSumOverItsCapIsRefusedBeforeAnyFile() async throws {
    let contents = try package()
    let huge = PackageManifest.encodeCounts(
      for: contents.descriptor, sizes: ["main.janet": ControllerDescriptor.maxFileBytes + 1])

    try await expectRefusalBeforeFiles(contents, counts: huge, saying: "a packaged file may hold")

    var files: [String: Data] = [:]

    for index in 0..<5 { files["f\(index).janet"] = Data("(print \(index))\n".utf8) }

    files["main.janet"] = Data("(print :main)\n".utf8)

    let many = try package(files)
    let sizes = Dictionary(
      uniqueKeysWithValues: many.descriptor.files.keys.map {
        ($0, ControllerDescriptor.maxFileBytes - 1)
      })

    try await expectRefusalBeforeFiles(
      many, counts: PackageManifest.encodeCounts(for: many.descriptor, sizes: sizes),
      saying: "the package holds more than")
  }

  /// Catches a table that names other files than the descriptor lists, or lists them out of
  /// order, being accepted. Each is refused by name.
  func testATableThatDoesNotMatchTheListedFilesIsRefused() async throws {
    let contents = try package(["main.janet": Data("(print 1)\n".utf8), "b.janet": Data()])
    let other = try package(["main.janet": Data("(print 1)\n".utf8), "c.janet": Data()])

    try await expectRefusalBeforeFiles(
      contents, counts: other.counts, saying: "c.janet, which controller.json does not list")

    var reversed = Data(contents.counts)

    reversed.replaceSubrange(
      2..<reversed.count,
      with: contents.counts.dropFirst(2).chunked(into: [2 + 7 + 4, 2 + 10 + 4]).reversed()
        .reduce(Data(), +))

    try await expectRefusalBeforeFiles(
      contents, counts: reversed, saying: "the table of files is not in path order")

    try await expectRefusalBeforeFiles(
      contents, counts: contents.counts.dropLast(), saying: "the table of files ends early")
  }

  // MARK: File bytes

  /// Catches a file whose bytes are taken without the digest the descriptor lists. A Janet file
  /// that changed is refused by name and writes nothing. A native package refuses on its second
  /// file, so the files already written go with the run folder.
  func testAFileThatFailsItsListedDigestRefusesTheRunAndLeavesNoFolder() async throws {
    try startHost()

    var peer = try await connect()
    let janet = try package()
    var segments = janet.segments

    segments[segments.count - 1] = Data("(print :xx)\n".utf8)

    await send(
      peer, begin: janet.begin(entry: .janet, capabilities: []), segments: segments)

    var text = try await refusal(peer)

    XCTAssertTrue(text.contains("main.janet does not match the digest"), text)
    peer.shutdownAndClose()

    try startHost()
    peer = try await connect()

    let native = try nativePackage(extra: [
      "lib/a.txt": Data("one".utf8), "lib/b.txt": Data("two".utf8),
    ])

    segments = native.segments
    segments[segments.count - 1] = Data("TWO".utf8)

    await send(
      peer, begin: native.begin(entry: .native, capabilities: []), segments: segments)

    text = try await refusal(peer)

    XCTAssertTrue(text.contains("does not match the digest"), text)
    expect(await waitUntil { self.runFolders.isEmpty }, "a refused run left its folder")
    peer.shutdownAndClose()
  }

  /// Catches a stream whose file runs short of its count, past its count, or that carries a chunk
  /// beyond the last file. Each is refused with what the app found.
  func testAFileShortOfItsCountPastItAndAChunkBeyondTheLastFileAreRefused() async throws {
    let contents = try package()
    let upTo = contents.segments.count - 1
    let prefix = Array(contents.segments.prefix(upTo))
    let begin = contents.begin(entry: .janet, capabilities: [])
    let main = contents.files["main.janet"]!

    try startHost()

    var peer = try await connect()

    await send(peer, begin: begin, segments: prefix + [main.prefix(4)])
    try peer.send(ScriptHelperMessage.pong(1).frame())

    var text = try await refusal(peer)

    XCTAssertTrue(text.contains("main.janet stopped after 4 of the \(main.count)"), text)
    peer.shutdownAndClose()

    try startHost()
    peer = try await connect()
    await send(peer, begin: begin, segments: prefix + [main + main])

    text = try await refusal(peer)

    XCTAssertTrue(text.contains("more bytes of main.janet"), text)
    peer.shutdownAndClose()

    try startHost()
    peer = try await connect()
    await send(peer, begin: begin, segments: contents.segments + [main])

    text = try await refusal(peer, afterAdmission: true)

    XCTAssertTrue(text.contains("no begin announced"), text)
    peer.shutdownAndClose()
  }

  /// Catches a partial run folder that outlives a stream that ends. A native package's first file
  /// is half written when the peer closes, and the folder goes with the connection.
  func testAConnectionThatClosesMidStreamRemovesTheRunFolder() async throws {
    try startHost()

    let peer = try await connect()
    let contents = try nativePackage(extra: ["data/blob.bin": Data(repeating: 1, count: 200_000)])
    let begin = contents.begin(entry: .native, capabilities: [])
    let blob = contents.files["data/blob.bin"]!

    XCTAssertEqual(contents.descriptor.files.keys.sorted(), ["bin/fixture", "data/blob.bin"])

    await send(
      peer, begin: begin, segments: Array(contents.segments.prefix(3)) + [blob.prefix(10_000)])

    expect(await waitUntil { self.runFolders.count == 1 }, "the app never started the folder")

    peer.shutdownAndClose()

    expect(await waitUntil { self.runFolders.isEmpty }, "a closed stream left its folder")
  }

  /// Catches a refusal that reaches the command before the run folder is gone. The command exits
  /// on the refusal, so a folder removed after it can outlive the run as the command sees it. The
  /// entry loads code from outside the package, so the load check refuses once every file is
  /// written. The 400 extra files make the removal take long enough that the peer, which looks at
  /// the runs root the moment it reads the refusal, sees a folder removed after the refusal.
  func testARefusedNativeRunsFolderIsGoneBeforeTheRefusalArrives() async throws {
    try startHost()

    var entry = try nativeFixture
    let original = "/usr/lib/libSystem.B.dylib"
    let replacement = "/opt/evil/libSystem.dylib\0"
    let range = try XCTUnwrap(entry.range(of: Data(original.utf8)))

    entry.replaceSubrange(range, with: Data(replacement.prefix(original.count).utf8))

    var files = ["bin/fixture": entry]

    for index in 0..<400 {
      files["data/\(index / 20)/\(index).txt"] = Data("file \(index)".utf8)
    }

    let contents = try package(files, entryKind: "native", entry: "bin/fixture")
    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    await send(
      peer, begin: contents.begin(entry: .native, capabilities: []), segments: contents.segments)

    let runs = self.runs.path
    let sent = ContinuousClock.now
    let (text, folders) = try await Task.detached { () throws -> (String, [String]) in
      while true {
        let frame: (type: UInt8, body: Data)

        // A failed read throws an error whose report leaves out its errno. The message adds it, and
        // the files left in the runs root tell a slow write or removal from a missing answer.
        do {
          frame = try peer.readFrame(limit: ScriptAppMessage.bodyLimit(type:))
        } catch {
          let left = FileManager.default.enumerator(atPath: runs)?.allObjects.count ?? 0

          XCTFail(
            "no refusal \(ContinuousClock.now - sent) after the send: \(error), "
              + "\(left) items in the runs root")
          throw error
        }

        let folders = (try? FileManager.default.contentsOfDirectory(atPath: runs)) ?? []

        switch try ScriptAppMessage.decode(type: frame.type, body: frame.body) {
        case .controllerRefused(let text): return (text, folders)
        case .controllerReviewing: continue
        default: throw WireError.badValue("the app admitted a stream it should have refused")
        }
      }
    }.value

    XCTAssertTrue(text.contains("outside the package"), text)
    XCTAssertEqual(folders, [], "the refusal arrived before the run folder was removed")
  }

  // MARK: The deadline

  /// Catches a stalled transfer that holds its connection and bytes for ever. The one deadline
  /// refuses the stream, and the partial run folder is dropped.
  func testAStalledTransferIsRefusedAfterTheDeadlineAndItsBytesAreDropped() async throws {
    try startHost()

    host.transferDeadline = 0.4

    let peer = try await connect()
    let contents = try nativePackage(extra: ["data/blob.bin": Data(repeating: 1, count: 200_000)])

    await send(
      peer, begin: contents.begin(entry: .native, capabilities: []),
      segments: Array(contents.segments.prefix(3)) + [Data(count: 5_000)])

    let text = try await refusal(peer)

    XCTAssertTrue(text.contains("did not send the package"), text)
    expect(await waitUntil { self.runFolders.isEmpty }, "a stalled stream left its folder")
    XCTAssertTrue(host.pendingPackages.isEmpty)
    XCTAssertTrue(host.controllerAdmissions.isEmpty)
    peer.shutdownAndClose()
  }

  /// Catches a deadline that also bounds the user's review. A package whose last file verified is
  /// left waiting for review past the deadline, and the run is neither refused nor dropped.
  func testAReviewLeftOpenPastTheDeadlineIsNotRefused() async throws {
    try startHost()

    host.transferDeadline = 0.3

    let peer = try await connect()
    let contents = try package(permissions: [#"{"kind": "pane-control"}"#])

    defer { peer.shutdownAndClose() }

    await send(
      peer, begin: contents.begin(entry: .janet, capabilities: []), segments: contents.segments)

    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "the review never started")

    try await Task.sleep(for: .seconds(1))

    XCTAssertEqual(host.controllerReviews.count, 1, "the deadline dropped the review")
    XCTAssertEqual(host.waitingAdmissions.count, 1)
    XCTAssertTrue(host.pendingPackages.isEmpty)
  }

  // MARK: Version skew

  /// Catches an older command's path-based begin being admitted, or being dropped without a word.
  /// Its tag is retired, and the app answers with a refusal that names the retired message.
  func testAnOlderCommandsPathBasedBeginGetsAnExplicitRefusalByName() async throws {
    try startHost()

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    var frame = ScriptHelperMessage.controllerBegin(
      ControllerBegin(entry: .janet, descriptorBytes: 1, countsBytes: 1)
    ).frame()

    frame[0] = 10

    try peer.send(frame)

    let text = try await refusal(peer)

    XCTAssertTrue(text.contains("controller begin that names a package path"), text)
    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }
}

extension Data {
  /// Cuts the bytes into consecutive pieces of the given sizes.
  fileprivate func chunked(into sizes: [Int]) -> [Data] {
    var offset = startIndex

    return sizes.map { size in
      defer { offset += size }

      return self[offset..<(offset + size)]
    }
  }
}
