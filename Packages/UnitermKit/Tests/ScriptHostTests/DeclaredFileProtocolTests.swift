import ControllerPackage
import ControllerTestSupport
import CryptoKit
import Darwin
import FileRouting
import Foundation
import ProcessInspection
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// The declared file protocol and the one-session rule, with raw peers that play the command and
/// a fake app that plays the app.
@MainActor
final class DeclaredFileProtocolTests: XCTestCase {
  private var directory: URL!
  private var work: URL!
  private var runs: URL!
  private var host: ScriptHost!
  private var refusals: [ScriptRefusal] = []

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

  private func startHost(helper: any ControllerHelperIdentity) throws {
    host = try ScriptFixtures.makeFileHost(
      directory: directory, work: work, helper: helper,
      onRefusal: { [weak self] in self?.refusals.append($0) })
  }

  private func connect() async throws -> FramedSocket {
    try await ScriptFixtures.openPeer(host: host)
  }

  private func read(_ peer: FramedSocket) async throws -> ScriptAppMessage {
    try await ScriptFixtures.readMessage(peer)
  }

  /// True when the next read finds the connection closed.
  private func isClosed(_ peer: FramedSocket) async -> Bool {
    do {
      _ = try await read(peer)

      return false
    } catch WireError.closed {
      return true
    } catch {
      return false
    }
  }

  private let script = Data("(declare-permissions {:kind :pane-control})\n(print :ran)\n".utf8)

  private var runFolders: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
  }

  /// Sends the file as the command does, in a task of its own. A refused peer's writes fail once
  /// the app closes, and the test reads the refusal meanwhile.
  private func sendInBackground(
    _ peer: FramedSocket, bytes: Data, path: String = "/synthetic/script.janet",
    count: Int? = nil
  ) -> Task<Void, Never> {
    Task.detached {
      try? peer.send(
        ScriptHelperMessage.fileBegin(
          FileBegin(
            path: path, name: "script.janet", byteCount: count ?? bytes.count)
        ).frame())

      var offset = 0

      while offset < bytes.count {
        let end = min(offset + ScriptProtocol.maxChunkBytes, bytes.count)

        guard
          (try? peer.send(ScriptHelperMessage.chunk(Data(bytes[offset..<end])).frame())) != nil
        else { return }

        offset = end
      }
    }
  }

  // MARK: Authentication

  /// Catches a stream that is read for a program that is not the bundle's command. A raw peer sends
  /// its begin and all its chunks. The app refuses it before it reads one, so no chunk frame is
  /// taken off the socket and nothing is written under the runs root.
  func testAPeerThatIsNotTheBundleCommandIsRefusedWithItsChunksUnread() async throws {
    try startHost(helper: BundleHelperIdentity(helperURL: try HardenedHelper.url()))

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    let sending = sendInBackground(peer, bytes: Data(repeating: 0x23, count: 512 * 1024))

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a raw peer was answered with something other than a refusal")
    }

    XCTAssertTrue(text.contains("Only the uniterm command"), text)

    await sending.value

    XCTAssertEqual(host.listener.chunkFramesRead, 0, "a refused peer's chunk was read")
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), "a run folder was made")
  }

  /// Catches an app that opens the path the begin names. The begin names a path that does not
  /// exist, and the run is admitted all the same, so the app never touched it. The bytes the
  /// command sent are what the version is the hash of.
  func testTheAppOpensNoPathTheBeginNames() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(peer, path: "/nonexistent/dir/script.janet", bytes: script)
    try peer.send(
      ScriptHelperMessage.fileDeclaration(#"{"permissions":[]}"#, inputFolder: nil).frame())

    guard case .fileRunAdmitted = try await read(peer) else {
      return XCTFail("the file was not admitted")
    }

    let run = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertEqual(run.identity.version, Data(SHA256.hash(data: script)).hex)
    XCTAssertNil(run.snapshot)
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), "a run folder was made")
  }

  /// Catches an app that reads the path a begin names, which a program can point anywhere by
  /// swapping a parent folder for a link after the command's read. The claimed path runs through
  /// a link to a decoy that holds other bytes. The run is admitted with the version of the bytes
  /// the command sent, so nothing was read from the path. Against an app that opens the path, the
  /// version is the decoy's.
  func testAClaimedPathThroughASwappedLinkIsNeverRead() async throws {
    try startHost(helper: AcceptingHelper())

    let decoy = work.appendingPathComponent("decoy", isDirectory: true)
    let swapped = work.appendingPathComponent("swapped", isDirectory: true)

    try FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
    try Data("(declare-permissions)\n(print :decoy)\n".utf8)
      .write(to: decoy.appendingPathComponent("tidy.janet"))
    try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: decoy)

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(
      peer, path: swapped.appendingPathComponent("tidy.janet").path, bytes: script)
    try peer.send(
      ScriptHelperMessage.fileDeclaration(#"{"permissions":[]}"#, inputFolder: nil).frame())

    guard case .fileRunAdmitted = try await read(peer) else {
      return XCTFail("the file was not admitted")
    }

    let run = try XCTUnwrap(host.allControllerRuns().first)

    XCTAssertEqual(run.identity.version, Data(SHA256.hash(data: script)).hex)
    XCTAssertNotEqual(
      run.identity.version,
      Data(SHA256.hash(data: Data("(declare-permissions)\n(print :decoy)\n".utf8))).hex)
  }

  // MARK: The byte count

  /// Catches a count that is taken on trust. A count over the cap, and a count of nothing, are
  /// refused from the begin alone, with no chunk read, so the app holds no memory for them.
  func testACountOverTheCapOrOfNothingIsRefusedFromTheBeginAlone() async throws {
    try startHost(helper: AcceptingHelper())

    let cases: [(count: Int, fragment: String)] = [
      (DeclaredFileBytes.maxBytes + 1, "over the"),
      (Int(UInt32.max), "over the"),
      (0, "holds no bytes"),
    ]

    for (count, fragment) in cases {
      host.processSessions = [:]

      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      try peer.send(
        ScriptHelperMessage.fileBegin(
          FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: count)
        ).frame())

      guard case .controllerRefused(let text) = try await read(peer) else {
        return XCTFail("a count of \(count) was not refused")
      }

      XCTAssertTrue(text.contains(fragment), "\(count): \(text)")
    }

    XCTAssertEqual(host.listener.chunkFramesRead, 0)
    XCTAssertTrue(host.pendingDeclarations.isEmpty)
  }

  /// Catches a stream longer than its begin said, in each shape: a last chunk that runs past the
  /// count, and a chunk after the count is met. Each is refused by name, and the run is not
  /// admitted.
  func testAStreamLongerThanItsBeginAnnouncedIsRefused() async throws {
    try startHost(helper: AcceptingHelper())

    let cases: [[Data]] = [
      [Data(repeating: 1, count: 6), Data(repeating: 1, count: 6)],
      [Data(repeating: 1, count: 10), Data(repeating: 1, count: 1)],
    ]

    for chunks in cases {
      host.processSessions = [:]

      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      try peer.send(
        ScriptHelperMessage.fileBegin(
          FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: 10)
        ).frame())

      for chunk in chunks { try peer.send(ScriptHelperMessage.chunk(chunk).frame()) }

      guard case .controllerRefused(let text) = try await read(peer) else {
        return XCTFail("a stream of \(chunks.map(\.count)) was not refused")
      }

      XCTAssertTrue(text.contains("more bytes"), text)
    }

    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  /// Catches a stream shorter than its begin said. The declaration arrives before the count is
  /// met, and the app refuses it by name instead of waiting for the rest.
  func testAStreamShorterThanItsBeginAnnouncedIsRefused() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try peer.send(
      ScriptHelperMessage.fileBegin(
        FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: 10)
      ).frame())
    try peer.send(ScriptHelperMessage.chunk(Data(repeating: 1, count: 4)).frame())
    try peer.send(
      ScriptHelperMessage.fileDeclaration(#"{"permissions":[]}"#, inputFolder: nil).frame())

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a short stream was not refused")
    }

    XCTAssertTrue(text.contains("stopped after 4 of the 10"), text)
    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  /// Catches a stream that stalls holding the connection and its bytes for ever. One deadline runs
  /// from the begin, so a stall in the middle of the chunks is refused after the bound and what
  /// was received is dropped.
  func testAStreamThatStallsBetweenTheBeginAndTheDeclarationIsRefusedAfterABound() async throws {
    try startHost(helper: AcceptingHelper())

    host.transferDeadline = 0.3

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try peer.send(
      ScriptHelperMessage.fileBegin(
        FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: 10)
      ).frame())
    try peer.send(ScriptHelperMessage.chunk(Data(repeating: 1, count: 4)).frame())

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a stalled stream was not refused")
    }

    XCTAssertTrue(text.contains("did not send"), text)
    XCTAssertTrue(host.pendingDeclarations.isEmpty)
    XCTAssertTrue(host.controllerAdmissions.isEmpty)
  }

  /// Catches a begin whose bytes and declaration never come holding the connection for ever. The
  /// bound runs from the begin, so even a peer that sends nothing after it is refused.
  func testABeginWhoseBytesNeverComeIsRefusedAfterABound() async throws {
    try startHost(helper: AcceptingHelper())

    host.transferDeadline = 0.3

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try peer.send(
      ScriptHelperMessage.fileBegin(
        FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: 10)
      ).frame())

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a begin with no bytes was not refused")
    }

    XCTAssertTrue(text.contains("did not send"), text)
    XCTAssertTrue(host.pendingDeclarations.isEmpty)
  }

  // MARK: The declaration

  /// Catches a stream whose declaration never comes holding the connection for ever. After the
  /// bound the run is refused.
  func testAStreamWhoseDeclarationNeverArrivesIsRefusedAfterABound() async throws {
    try startHost(helper: AcceptingHelper())

    host.transferDeadline = 0.3

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(peer, bytes: script)

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a missing declaration was not refused")
    }

    XCTAssertTrue(text.contains("did not send"), text)
    XCTAssertTrue(host.pendingDeclarations.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: runs.path), "a run folder was made")
  }

  /// Catches a call that is answered before the run is admitted, while the bytes wait for their
  /// declaration.
  func testACallBeforeAdmissionIsRefused() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(peer, bytes: script)
    try peer.send(
      ScriptHelperMessage.request(id: 1, call: .postStatus(level: .info, text: "early")).frame())

    guard case .reply(1, .failure(.refused, let text)) = try await read(peer) else {
      return XCTFail("an early call was not refused")
    }

    XCTAssertTrue(text.contains("has not admitted this script yet"), text)
  }

  /// Catches a file open that runs before the run is admitted. The call's power is checked at the
  /// read, not at the boundary, so admission is the only gate before it, and it must still hold.
  func testAFileOpenBeforeAdmissionIsRefused() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(peer, bytes: script)
    try peer.send(
      ScriptHelperMessage.request(id: 1, call: .openFile(path: "/synthetic/a.txt", pane: nil))
        .frame())

    guard case .reply(1, .failure(.refused, let text)) = try await read(peer) else {
      return XCTFail("an early file open was not refused")
    }

    XCTAssertTrue(text.contains("has not admitted this script yet"), text)
  }

  /// Catches a second declaration on one connection being believed, and a declaration from a
  /// connection that began no file. Either ends the connection.
  func testASecondOrUnsolicitedDeclarationEndsTheConnection() async throws {
    try startHost(helper: AcceptingHelper())

    let json = #"{"permissions":[]}"#
    let stray = try await connect()

    defer { stray.shutdownAndClose() }

    try stray.send(ScriptHelperMessage.fileDeclaration(json, inputFolder: nil).frame())
    expect(await isClosed(stray), "a stray declaration was accepted")

    host.processSessions = [:]

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try ScriptFixtures.sendFile(peer, bytes: script)
    try peer.send(ScriptHelperMessage.fileDeclaration(json, inputFolder: nil).frame())

    guard case .fileRunAdmitted = try await read(peer) else {
      return XCTFail("an empty declaration was not admitted")
    }

    try peer.send(ScriptHelperMessage.fileDeclaration(json, inputFolder: nil).frame())
    expect(await isClosed(peer), "a second declaration was accepted")
  }

  /// Catches an app that believes a declaration it cannot read: a repeated kind, an unknown
  /// field, and text that is not JSON are each refused by the app itself, whatever the command
  /// checked.
  func testTheAppReadsTheDeclarationItself() async throws {
    try startHost(helper: AcceptingHelper())

    let bad = [
      (
        #"{"permissions":[{"kind":"pane-control"},{"kind":"pane-control"}]}"#,
        "pane-control is listed twice"
      ),
      (#"{"permissions":[],"extra":1}"#, "unknown field"),
      ("not json", "declaration"),
    ]

    for (json, fragment) in bad {
      host.processSessions = [:]

      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      try ScriptFixtures.sendFile(peer, bytes: script)
      try peer.send(ScriptHelperMessage.fileDeclaration(json, inputFolder: nil).frame())

      guard case .controllerRefused(let text) = try await read(peer) else {
        return XCTFail("\(json) was not refused")
      }

      XCTAssertTrue(text.contains(fragment), "\(json): \(text)")
    }

    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  /// Catches an app that believes the command about the input file. A declaration that marks one
  /// and arrives with no folder, a folder that arrives with no mark, and a folder that is not a
  /// plain absolute path are each refused by the app. A marked declaration with a plain folder is
  /// admitted into review.
  func testTheAppRefusesAnInputFolderThatDoesNotPairWithTheMark() async throws {
    try startHost(helper: AcceptingHelper())

    let marked = #"{"permissions":[{"kind":"input-file"}]}"#
    let plain = #"{"permissions":[{"kind":"pane-control"}]}"#
    let cases: [(json: String, folder: String?, fragment: String)] = [
      (marked, nil, "sent no input folder"),
      (plain, "/Users/synthetic/talks", "does not declare input-file"),
      (marked, "", "must be an absolute path"),
      (marked, "talks", "must be an absolute path"),
      (marked, "/Users/synthetic/../talks", "must be an absolute path"),
      (marked, "/Users/synthetic/talks/", "must be an absolute path"),
      (marked, "/Users/synthetic/ta\nlks", "must be an absolute path"),
      (
        #"{"permissions":[{"kind":"input-folder"}]}"#, "/Users/synthetic",
        "not a kind a declaration"
      ),
    ]

    for (json, folder, fragment) in cases {
      host.processSessions = [:]

      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      try ScriptFixtures.sendFile(peer, bytes: script)
      try peer.send(
        ScriptHelperMessage.fileDeclaration(
          json, inputFolder: folder.map { SentInputFolder(written: $0, canonical: $0) }
        ).frame())

      guard case .controllerRefused(let text) = try await read(peer) else {
        return XCTFail("\(json) with \(folder ?? "no folder") was not refused")
      }

      XCTAssertTrue(text.contains(fragment), "\(json) with \(folder ?? "no folder"): \(text)")
    }

    XCTAssertTrue(host.allControllerRuns().isEmpty)
  }

  // MARK: The signature

  /// Catches a signature that is believed without a check over the bytes the app received, and a
  /// present signature that falls back to unsigned. A good one marks the identity signed, a
  /// signature over other bytes and a `.sig` of no bytes refuse the run, and a signed file whose
  /// declaration names no ID is refused.
  func testTheAppVerifiesTheSignatureOverTheBytesItReceived() async throws {
    try startHost(helper: AcceptingHelper())

    let named = Data(
      "(declare-permissions {:id \"dev.example.signed\"})\n(print :ran)\n".utf8)
    let other = Data(
      "(declare-permissions {:id \"dev.example.signed\"})\n(print :other)\n".utf8)
    let key = try ControllerFixtures.signingKey()
    let good = try ControllerSignature.sign(named, as: .scriptFile, with: key).encoded()
    let wrong = try ControllerSignature.sign(other, as: .scriptFile, with: key).encoded()
    let withID = #"{"header":{"id":"dev.example.signed"},"permissions":[]}"#
    let noID = #"{"permissions":[]}"#

    let cases: [(signature: Data, json: String, fragment: String?)] = [
      (good, withID, nil),
      (wrong, withID, "the file was changed after it was signed"),
      (Data(), withID, "the file's .sig"),
      (good, noID, "must name an :id"),
    ]

    for (signature, json, fragment) in cases {
      host.processSessions = [:]

      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      try ScriptFixtures.sendFile(peer, bytes: named, signature: signature)
      try peer.send(ScriptHelperMessage.fileDeclaration(json, inputFolder: nil).frame())

      switch try await read(peer) {
      case .fileRunAdmitted:
        XCTAssertNil(fragment, "a bad signature was admitted")

        let run = try XCTUnwrap(host.allControllerRuns().last)

        XCTAssertEqual(run.identity.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)

      case .controllerRefused(let text):
        XCTAssertTrue(text.contains(try XCTUnwrap(fragment)), text)

      default:
        XCTFail("the declaration was answered with something else")
      }
    }
  }

  // MARK: One session per command process

  /// Catches a second begin from a process that already has a session, for each way to begin one.
  /// The raw peers here share this process, so they stand for script code that opens a second
  /// connection from a command process.
  func testASecondBeginFromOneProcessIsRefusedForEveryKindOfSession() async throws {
    try startHost(helper: AcceptingHelper())

    let first = try await connect()

    defer { first.shutdownAndClose() }

    try first.send(ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "first")).frame())

    guard case .controllerRefused(let strictText) = try await read(first) else {
      return XCTFail("the first begin was not answered")
    }

    XCTAssertTrue(strictText.contains("strict mode"), strictText)

    let plain = try await connect()

    defer { plain.shutdownAndClose() }

    try plain.send(ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "second")).frame())

    guard case .controllerRefused(let plainText) = try await read(plain) else {
      return XCTFail("a second undeclared begin was not refused")
    }

    XCTAssertEqual(plainText, ScriptHost.secondSessionText)

    let controller = try await connect()

    defer { controller.shutdownAndClose() }

    try controller.send(
      ScriptHelperMessage.controllerBegin(
        ControllerBegin(entry: .janet, descriptorBytes: 1, countsBytes: 1)
      ).frame())

    guard case .controllerRefused(let controllerText) = try await read(controller) else {
      return XCTFail("a second controller begin was not refused")
    }

    XCTAssertEqual(controllerText, ScriptHost.secondSessionText)

    let file = try await connect()

    defer { file.shutdownAndClose() }

    try file.send(
      ScriptHelperMessage.fileBegin(ScriptFixtures.fileBegin(bytes: script)).frame())

    guard case .controllerRefused(let fileText) = try await read(file) else {
      return XCTFail("a second file begin was not refused")
    }

    XCTAssertEqual(fileText, ScriptHost.secondSessionText)

    let repl = try await connect()

    defer { repl.shutdownAndClose() }

    let channel = openTestRepl(host: host, history: [])
    let token = try XCTUnwrap(ReplEnvironmentHex.decode(channel.launch.token))

    try repl.send(ScriptHelperMessage.attach(token: token).frame())

    guard case .attachRefused(let replText) = try await read(repl) else {
      return XCTFail("a second attach was not refused")
    }

    XCTAssertEqual(replText, ScriptHost.secondSessionText)
    XCTAssertTrue(runFolders.isEmpty)
    XCTAssertEqual(refusals.filter { $0 == .secondSession }.count, 4)
  }

  /// Catches a refused or finished session being forgotten. A process whose run was refused, and
  /// one whose connection has closed, still cannot begin another.
  func testTheTableOutlivesTheConnectionAndCountsRefusedSessions() async throws {
    try startHost(helper: AcceptingHelper())

    let refused = try await connect()

    try refused.send(
      ScriptHelperMessage.fileBegin(
        FileBegin(path: "/synthetic/none.janet", name: "none.janet", byteCount: 0)
      ).frame())

    guard case .controllerRefused = try await read(refused) else {
      return XCTFail("an empty file was not refused")
    }

    refused.shutdownAndClose()

    let again = try await connect()

    defer { again.shutdownAndClose() }

    try again.send(ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "later")).frame())

    guard case .controllerRefused(let text) = try await read(again) else {
      return XCTFail("a refused session freed its process")
    }

    XCTAssertEqual(text, ScriptHost.secondSessionText)
  }

  /// Catches the rule being applied to a program that is not the command. A generic peer keeps
  /// the admission any program on the socket gets and may open as many plain sessions as it likes.
  func testAGenericPeerKeepsItsPlainSessions() async throws {
    try startHost(helper: RejectingHelper())

    var peers: [FramedSocket] = []

    defer {
      for peer in peers { peer.shutdownAndClose() }
    }

    for index in 0..<3 {
      let peer = try await connect()

      peers.append(peer)
      try peer.send(ScriptHelperMessage.begin(name: "generic-\(index)").frame())
      try peer.send(
        ScriptHelperMessage.request(id: 1, call: .postStatus(level: .info, text: "hi")).frame())

      guard case .reply(1, .ok) = try await read(peer) else {
        return XCTFail("generic session \(index) was not served")
      }
    }

    XCTAssertTrue(refusals.isEmpty, "\(refusals)")
  }

  /// Catches a table that never prunes, or that prunes a process that still runs. It holds 1024
  /// entries, 600 of them for processes that have exited. A new begin drops exactly those.
  func testTheTableIsBoundedAndPrunesOnlyDeadProcesses() async throws {
    try startHost(helper: AcceptingHelper())

    let dead = 600
    let first = 1_000_000

    for index in 0..<ScriptHost.maxProcessSessions {
      host.processSessions[
        ProcessSessionKey(pid: pid_t(first + index), started: index, version: 1)
      ] = 0
    }

    host.processIsLive = { pid, _ in Int(pid) >= first + dead }

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try peer.send(ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "late")).frame())

    let expected = ScriptHost.maxProcessSessions - dead + 1

    expect(
      await waitUntil { self.host.processSessions.count == expected },
      "pruning left \(host.processSessions.count) entries, not \(expected)")
    XCTAssertFalse(refusals.contains(.secondSession), "dead entries were not dropped")
    XCTAssertTrue(
      host.processSessions.keys.allSatisfy { Int($0.pid) >= first + dead || $0.pid == getpid() })
  }

  /// Catches a table full of live processes taking one more. A begin that finds no room is
  /// refused, and the table does not grow.
  func testATableFullOfLiveProcessesRefusesANewBegin() async throws {
    try startHost(helper: AcceptingHelper())

    for index in 0..<ScriptHost.maxProcessSessions {
      host.processSessions[
        ProcessSessionKey(pid: pid_t(1_000_000 + index), started: index, version: 1)
      ] = 0
    }

    host.processIsLive = { _, _ in true }

    let plain = try await connect()

    defer { plain.shutdownAndClose() }

    try plain.send(ScriptHelperMessage.undeclaredBegin(UndeclaredBegin(name: "late")).frame())

    guard case .controllerRefused(let plainText) = try await read(plain) else {
      return XCTFail("a begin was taken with no room")
    }

    XCTAssertEqual(plainText, ScriptHost.secondSessionText)

    let file = try await connect()

    defer { file.shutdownAndClose() }

    try file.send(
      ScriptHelperMessage.fileBegin(ScriptFixtures.fileBegin(bytes: script)).frame())

    guard case .controllerRefused(let text) = try await read(file) else {
      return XCTFail("a file begin was taken with no room")
    }

    XCTAssertEqual(text, ScriptHost.secondSessionText)
    XCTAssertEqual(host.processSessions.count, ScriptHost.maxProcessSessions)
    XCTAssertTrue(runFolders.isEmpty)
  }

  /// Catches a program that is not the bundled command taking a place in the table. Its begins are
  /// refused by the admission, and the table stays empty, so such a peer cannot lock the command
  /// out by filling it.
  func testAPeerThatIsNotTheCommandTakesNoPlaceInTheTable() async throws {
    try startHost(helper: RejectingHelper())

    for index in 0..<5 {
      let peer = try await connect()

      defer { peer.shutdownAndClose() }

      if index.isMultiple(of: 2) {
        try peer.send(
          ScriptHelperMessage.fileBegin(ScriptFixtures.fileBegin(bytes: script)).frame())
      } else {
        try peer.send(
          ScriptHelperMessage.controllerBegin(
            ControllerBegin(entry: .janet, descriptorBytes: 1, countsBytes: 1)
          ).frame())
      }

      guard case .controllerRefused(let text) = try await read(peer) else {
        return XCTFail("a begin from a program that is not the command was not refused")
      }

      XCTAssertEqual(text, "not the command")
    }

    XCTAssertTrue(host.processSessions.isEmpty, "\(host.processSessions)")
    XCTAssertTrue(runFolders.isEmpty)
  }

  // MARK: What the command sends

  /// What a fake app saw of one run of the command.
  private struct Seen {
    var begin: FileBegin?
    var bytes = Data()
    var declaration: String?
    var inputFolder: String?
  }

  private final class Sighting: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = Seen()

    func update(_ change: (inout Seen) -> Void) {
      lock.lock()
      change(&seen)
      lock.unlock()
    }

    var value: Seen {
      lock.lock()
      defer { lock.unlock() }

      return seen
    }
  }

  /// Runs the command on `file` against a fake app. The fake app reads the begin, every chunk, and
  /// the declaration, and records them. It then answers `afterDeclaring`, which may change the file
  /// on disk first. It never connects the run to a real host, so what it records is what the
  /// command put on the wire.
  private func runAgainstFakeApp(
    file: URL, input: HelperInput = .null, answer: Bool = true,
    afterDeclaring: (@Sendable () -> Void)? = nil
  ) async throws -> (result: HelperRun, seen: Seen) {
    let socketPath = directory.appendingPathComponent("fake-\(UUID().uuidString.prefix(4)).sock")
      .path
    let listening = try ScriptSocketFiles.bindListening(path: socketPath)
    let sighting = Sighting()
    let server = Thread {
      let accepted = accept(listening, nil, nil)

      guard accepted >= 0 else { return }

      let peer = FramedSocket(descriptor: accepted)

      defer { peer.shutdownAndClose() }

      do {
        _ = try peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))
        try peer.send(ScriptAppMessage.hello(version: ScriptProtocol.version).frame())

        while true {
          let frame = try peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))

          switch try ScriptHelperMessage.decode(type: frame.type, body: frame.body) {
          case .fileBegin(let begin): sighting.update { $0.begin = begin }

          case .chunk(let bytes): sighting.update { $0.bytes.append(bytes) }

          case .fileDeclaration(let json, let folder):
            sighting.update {
              $0.declaration = json
              $0.inputFolder = folder?.canonical
            }
            afterDeclaring?()

            try peer.send(
              (answer
                ? ScriptAppMessage.fileRunAdmitted
                : ScriptAppMessage.controllerRefused("fake app stop"))
                .frame())

          default: continue
          }
        }
      } catch {}
    }

    server.start()

    defer {
      shutdown(listening, SHUT_RDWR)
      close(listening)
    }

    let run = try await ScriptFixtures.finish(
      try HelperHandle.spawn(
        executable: try HardenedHelper.url(),
        arguments: ["run", "--socket", socketPath, file.path],
        environment: ProcessInfo.processInfo.environment.filter {
          !$0.key.hasPrefix("DYLD_") && $0.key != "UNITERM_SOCKET"
        },
        standardInput: input,
        deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)]))

    return (run, sighting.value)
  }

  /// The path with every link resolved, as the command's own resolve gives it.
  private func resolved(_ url: URL) -> String {
    guard let path = realpath(url.path, nil) else { return url.path }

    defer { free(path) }

    return String(cString: path)
  }

  private func declaredFile(_ body: String = "(print :ran)") throws -> URL {
    let file = work.appendingPathComponent("f-\(UUID().uuidString.prefix(6)).janet")

    try Data("(declare-permissions {:kind :pane-control})\n\(body)\n".utf8).write(to: file)

    return file
  }

  /// Catches a command that runs bytes it did not send, or sends bytes it did not read. The fake
  /// app overwrites the file once the declaration arrives and then admits the run, so a command that
  /// read the path a second time would run the swapped text. The begin names the resolved path, the
  /// file's name, and the count of the bytes that follow.
  func testTheCommandSendsAndRunsTheOneReadItMade() async throws {
    let file = try declaredFile("(print :hashed)")
    let original = try Data(contentsOf: file)
    let swapped = Data("(declare-permissions)\n(print :swapped)\n".utf8)

    let outcome = try await runAgainstFakeApp(
      file: file, afterDeclaring: { try? swapped.write(to: file) })

    XCTAssertEqual(outcome.result.status, 0, outcome.result.standardError)
    XCTAssertEqual(outcome.result.standardOutput, "hashed\n")
    XCTAssertEqual(outcome.seen.bytes, original)

    let begin = try XCTUnwrap(outcome.seen.begin)

    XCTAssertEqual(begin.path, resolved(file))
    XCTAssertEqual(begin.name, file.lastPathComponent)
    XCTAssertEqual(begin.byteCount, original.count)
    XCTAssertNil(begin.signature)
    XCTAssertEqual(outcome.seen.declaration.map { $0.contains("pane-control") }, true)
  }

  /// Catches a file larger than one chunk arriving cut or reordered. The bytes the fake app joins
  /// are the file's, to the byte.
  func testAFileOfManyChunksArrivesWhole() async throws {
    let filler = String(repeating: "# a comment line of the script\n", count: 20_000)
    let file = try declaredFile(filler + "(print :done)")
    let original = try Data(contentsOf: file)

    XCTAssertGreaterThan(original.count, ScriptProtocol.maxChunkBytes * 10)

    let outcome = try await runAgainstFakeApp(file: file)

    XCTAssertEqual(outcome.result.standardOutput, "done\n", outcome.result.standardError)
    XCTAssertEqual(outcome.seen.bytes, original)
  }

  /// Catches a signed file run through a link verifying against nothing. The `.sig` is read beside
  /// the link's target, where signing writes it, and its bytes ride in the begin. A file with no
  /// `.sig` sends none.
  func testTheCommandSendsTheSignatureBesideTheLinksTarget() async throws {
    let real = work.appendingPathComponent("real", isDirectory: true)
    let links = work.appendingPathComponent("links", isDirectory: true)

    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)

    let file = real.appendingPathComponent("tidy.janet")
    let text = Data(
      "(declare-permissions {:id \"dev.example.tidy\"})\n(print :ran)\n".utf8)

    try text.write(to: file)

    let signature = try ControllerSignature.sign(
      text, as: .scriptFile, with: try ControllerFixtures.signingKey()
    ).encoded()

    try signature.write(to: URL(fileURLWithPath: file.path + ".sig"))

    let link = links.appendingPathComponent("tidy.janet")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    let signed = try await runAgainstFakeApp(file: link)

    XCTAssertEqual(signed.result.status, 0, signed.result.standardError)
    XCTAssertEqual(signed.seen.begin?.signature, signature)
    XCTAssertEqual(signed.seen.begin?.name, "tidy.janet")
    XCTAssertEqual(signed.seen.begin?.path, resolved(file))

    let unsigned = try await runAgainstFakeApp(file: try declaredFile())

    XCTAssertEqual(unsigned.seen.begin?.signature, nil)
  }

  /// Catches a `.sig` the command cannot read being dropped, so the file runs as unsigned. A folder
  /// where the `.sig` belongs refuses the run in the command, and nothing is sent.
  func testASignatureThatCannotBeReadRefusesTheRunBeforeAnythingIsSent() async throws {
    let file = try declaredFile()

    try FileManager.default.createDirectory(
      at: URL(fileURLWithPath: file.path + ".sig"), withIntermediateDirectories: false)

    let outcome = try await runAgainstFakeApp(file: file)

    XCTAssertNotEqual(outcome.result.status, 0)
    XCTAssertEqual(outcome.result.standardOutput, "")
    XCTAssertTrue(
      outcome.result.standardError.contains("is not a regular file"), outcome.result.standardError)
    XCTAssertNil(outcome.seen.begin)
  }

  /// Catches a declaration the command cannot read reaching the app. The command names the problem
  /// and sends nothing.
  func testAnInvalidDeclarationIsRefusedByTheCommandItself() async throws {
    let file = work.appendingPathComponent("bad.janet")

    try Data("(declare-permissions {:kind :pane-control :kind :pane-control})\n".utf8).write(
      to: file)

    let outcome = try await runAgainstFakeApp(file: file)

    XCTAssertNotEqual(outcome.result.status, 0)
    XCTAssertTrue(
      outcome.result.standardError.contains("repeats a key"), outcome.result.standardError)
    XCTAssertNil(outcome.seen.begin)
  }

  /// Catches a declared file that is not a regular file being sent. A FIFO is read by routing, and
  /// the command then refuses it, since its bytes came from no file a later run could name. A
  /// writer thread plays the program that feeds the pipe.
  func testADeclaredFileFromAPipeIsRefusedBeforeAnythingIsSent() async throws {
    let fifo = work.appendingPathComponent("declared.fifo")

    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)

    let text = Data("(declare-permissions {:kind :pane-control})\n(print :ran)\n".utf8)

    Thread {
      let descriptor = open(fifo.path, O_WRONLY)

      guard descriptor >= 0 else { return }

      _ = text.withUnsafeBytes { write(descriptor, $0.baseAddress, text.count) }
      close(descriptor)
    }.start()

    let outcome = try await runAgainstFakeApp(file: fifo)

    XCTAssertNotEqual(outcome.result.status, 0)
    XCTAssertEqual(outcome.result.standardOutput, "")
    XCTAssertTrue(
      outcome.result.standardError.contains("is not a regular file"), outcome.result.standardError)
    XCTAssertNil(outcome.seen.begin)
  }

  /// Catches a declared file named through `/dev` being sent. `/dev/stdin` names a regular file
  /// here, since the test hands the command one as its input, and a path under `/dev` names a
  /// descriptor of whichever process opens it, so it is refused whatever it holds.
  func testADeclaredFileNamedUnderDevIsRefusedEvenWhenItIsARegularFile() async throws {
    let file = try declaredFile()
    let input = try FileHandle(forReadingFrom: file)

    defer { try? input.close() }

    let outcome = try await runAgainstFakeApp(
      file: URL(fileURLWithPath: "/dev/stdin"), input: .file(input))

    XCTAssertNotEqual(outcome.result.status, 0)
    XCTAssertTrue(
      outcome.result.standardError.contains("is under /dev"), outcome.result.standardError)
    XCTAssertNil(outcome.seen.begin)
  }

  /// Catches the cap being checked once. A file past it is refused on the routing read, whether it
  /// declares anything or not, before the command connects.
  func testAFileOverTheCapIsRefusedOnTheRoutingRead() async throws {
    let big = work.appendingPathComponent("big.janet")

    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))

    let handle = try FileHandle(forWritingTo: big)

    try handle.write(contentsOf: Data("(declare-permissions)\n".utf8))
    try handle.truncate(atOffset: UInt64(DeclaredFileBytes.maxBytes) + 1)
    try handle.close()

    let outcome = try await runAgainstFakeApp(file: big)

    XCTAssertNotEqual(outcome.result.status, 0)
    XCTAssertTrue(
      outcome.result.standardError.contains("larger than \(DeclaredFileBytes.maxBytes) bytes"),
      outcome.result.standardError)
    XCTAssertNil(outcome.seen.begin)
  }

  /// Catches a command left blocked or misreporting when the app refuses at the begin while a large
  /// file is still going out. The file is several times a socket's buffer, the host refuses the peer
  /// at once, and the command ends with the app's text and its refusal status, never a closed
  /// connection or a broken pipe.
  func testARefusalWhileTheCommandIsStillSendingIsReportedAsTheAppsText() async throws {
    try startHost(helper: RejectingHelper())

    let filler = String(repeating: "# a comment line of the script\n", count: 200_000)
    let file = try declaredFile(filler)
    let size = try Data(contentsOf: file).count

    XCTAssertGreaterThan(size, 4 * 1024 * 1024)

    let run = try await ScriptFixtures.finish(
      try HelperHandle.spawn(
        executable: try HardenedHelper.url(),
        arguments: ["run", "--socket", host.instanceAddress, file.path],
        environment: ProcessInfo.processInfo.environment.filter {
          !$0.key.hasPrefix("DYLD_") && $0.key != "UNITERM_SOCKET"
        },
        deadlines: [HelperDeadline(after: .seconds(60), signal: SIGKILL)]))

    XCTAssertEqual(run.status, 77, run.standardError)
    XCTAssertTrue(run.standardError.contains("not the command"), run.standardError)
    XCTAssertFalse(run.standardError.contains("closed the connection"), run.standardError)
    XCTAssertEqual(run.standardOutput, "")
  }

  /// Catches an older command and a newer app that go on to talk. Version 9 knows no file begin,
  /// so the app answers its hello and refuses it before any effect.
  func testACommandOfAnotherVersionIsRefusedAtTheHello() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try ScriptFixtures.connectPeer(path: host.instanceAddress)

    defer { peer.shutdownAndClose() }

    try peer.send(ScriptHelperMessage.hello(version: ScriptProtocol.version + 1).frame())

    guard case .hello(let version) = try await read(peer) else {
      return XCTFail("the app did not answer the hello")
    }

    XCTAssertEqual(version, ScriptProtocol.version)
    expect(await isClosed(peer), "the app went on after a version mismatch")
    expect(
      await waitUntil {
        self.refusals.contains(.versionMismatch(found: ScriptProtocol.version + 1))
      },
      "the mismatch was not reported")
  }

  /// Catches a script file in `/` whose name starts with a combining mark refused as not absolute.
  /// The empty byte count is the next thing the app refuses, so its refusal shows the path passed.
  func testAScriptFileNamedByAMarkedNameInTheRootIsAbsolute() async throws {
    try startHost(helper: AcceptingHelper())

    let peer = try await connect()

    defer { peer.shutdownAndClose() }

    try peer.send(
      ScriptHelperMessage.fileBegin(
        FileBegin(path: "/\u{301}a.janet", name: "a.janet", byteCount: 0)
      ).frame())

    guard case .controllerRefused(let text) = try await read(peer) else {
      return XCTFail("a count of 0 was not refused")
    }

    XCTAssertTrue(text.contains("holds no bytes"), text)
  }
}

private final class DeclarationFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }

    return value
  }
}
