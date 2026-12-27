import Darwin
import Foundation
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import LookupPool

/// What following a link costs, and where it stops, counted in the messages sent to real helpers.
final class LookupPoolLinkTests: XCTestCase {
  private var base = ""

  override func setUpWithError() throws {
    base = try scratchFolder(self)
  }

  /// A folder with a file, and a folder that stands for a read scope, with links out of it.
  private func makeScope() throws -> String {
    let manager = FileManager.default

    try manager.createDirectory(atPath: base + "/outside", withIntermediateDirectories: true)
    try manager.createDirectory(atPath: base + "/scope/inner", withIntermediateDirectories: true)
    XCTAssertTrue(manager.createFile(atPath: base + "/outside/secret", contents: Data("s".utf8)))
    XCTAssertTrue(manager.createFile(atPath: base + "/scope/inner/own", contents: Data("ok".utf8)))
    XCTAssertEqual(symlink("../outside", base + "/scope/out"), 0)
    XCTAssertEqual(symlink(base + "/outside/secret", base + "/scope/inner/secret"), 0)

    return base + "/scope"
  }

  /// What a lookup that follows no link was answered.
  private func answerToALinkLookup(_ lookup: Lookup, _ pool: LookupPool) async throws
    -> LookupAnswer?
  {
    let reported = expectation(description: "the lookup is reported")
    let answer = Mutex<LookupAnswer?>(nil)

    reported.assertForOverFulfill = false

    let ticket = pool.start(lookup, for: .pane, links: .report) { event in
      if case .finished(let found) = event {
        answer.withLock { $0 = found }
        reported.fulfill()
      }
    }

    await fulfillment(of: [reported], timeout: 30)
    ticket.withdraw()

    return answer.withLock { $0 }
  }

  /// Catches a lookup that follows no link sending a path past what was approved: a link's target,
  /// or anything else that is not the path asked about or a beginning of it.
  func testALookupThatFollowsNoLinkTellsOfItAndSendsNothingPastThePathAskedAbout() async throws {
    let scope = try makeScope()
    let cases:
      [(
        lookup: (LookupPath, LookupPool) -> Lookup, path: String, link: String, target: String
      )] = [
        ({ path, _ in .open(path) }, "/out/secret", "/out", "../outside"),
        ({ path, _ in .open(path) }, "/inner/secret", "/inner/secret", base + "/outside/secret"),
        (
          { path, _ in .info(path, followsLink: true) }, "/inner/secret", "/inner/secret",
          base + "/outside/secret"
        ),
        ({ path, _ in .info(path, followsLink: false) }, "/out/secret", "/out", "../outside"),
        ({ path, _ in .list(path, watch: nil) }, "/out", "/out", "../outside"),
        (
          { path, _ in .reach(in: path, names: [Data("secret".utf8)]) }, "/out", "/out",
          "../outside"
        ),
        (
          { path, pool in .watch(path, watch: pool.makeWatch { _ in }) }, "/out/secret", "/out",
          "../outside"
        ),
      ]

    for (lookup, path, link, target) in cases {
      let sent = SentMessages()
      let pool = liveLookupPool { sent.add($0) }
      let asked = scope + path
      let answer = try await answerToALinkLookup(
        lookup(try XCTUnwrap(LookupPath(asked)), pool), pool)

      guard case .yes(.link(let at, let found)) = answer else {
        XCTFail("\(String(describing: answer)) for \(asked)")
        continue
      }

      XCTAssertEqual(at.text, scope + link, path)
      XCTAssertEqual(String(decoding: found, as: UTF8.self), target, path)
      // A watch that was refused is also stopped, which names no path.
      XCTAssertEqual(sent.all.filter { !$0.path.isEmpty }.count, 1, path)

      for message in sent.all {
        XCTAssertTrue((asked + "/").hasPrefix(message.path + "/"), "\(message.path) for \(path)")
      }
    }
  }

  /// Catches an approved path with no link on it refused, or answered about another file.
  func testALookupThatFollowsNoLinkOpensAPathWithNone() async throws {
    let scope = try makeScope()
    let pool = liveLookupPool()
    let asked = scope + "/inner/own"
    let answer = await pool.answer(
      .open(try XCTUnwrap(LookupPath(asked))), for: .noPane, links: .report)

    guard case .yes(.opened(let opened, let at)) = answer else { return XCTFail("\(answer)") }

    XCTAssertEqual(at.text, asked)
    XCTAssertEqual(opened.realPath?.text, asked)
    XCTAssertEqual(opened.info.kind, .regularFile)
    XCTAssertEqual(opened.info.size, 2)
    XCTAssertEqual(try opened.file?.read(upTo: 8, at: 0), Data("ok".utf8))
  }

  /// Catches `..` taken lexically past a name nobody looked at, and a bookmark, whose calls follow.
  func testALookupThatFollowsNoLinkRefusesWhatItCouldNotKeepToThePath() async throws {
    let scope = try makeScope()
    let sent = SentMessages()
    let pool = liveLookupPool { sent.add($0) }
    let dotted = try XCTUnwrap(LookupPath(scope + "/out/../inner/own"))
    let plain = try XCTUnwrap(LookupPath(scope + "/inner/own"))

    for lookup: Lookup in [
      .open(dotted), .makeBookmark(plain), .resolveBookmark(Data([1]), hint: nil),
      .resolveBookmark(Data([1]), hint: plain),
    ] {
      let answer = await pool.answer(lookup, for: .pane, links: .report)

      guard case .unchecked(.failed(EINVAL)) = answer else {
        XCTFail("\(answer) for \(lookup)")
        continue
      }
    }

    XCTAssertEqual(sent.all, [])
  }

  /// Catches the steps of a walk, as under an automount or after a link that a helper could not
  /// place, followed past a link.
  func testAWalkThatFollowsNoLinkStopsAtOne() throws {
    let rig = Rig()
    let found = Recorder()

    rig.pool.start(
      .open(try XCTUnwrap(LookupPath("/a/b/c"))), for: .pane, links: .report
    ) { found.add($0) }

    let local = rig.greeted(0)

    for (sent, info) in [
      ("open /a/b/c", nil), ("info /a", LookupInfo.fake()),
      ("info /a/b", .fake(.link, target: "/elsewhere")),
    ] {
      let asked = rig.sent(local)
      let request = try XCTUnwrap(asked.first).request

      XCTAssertEqual(asked.map(\.summary), [sent])

      if let info {
        local.reply(.info(request: request, info: info))
      } else {
        local.reply(.failed(request: request, failure: .posix(ELOOP)))
      }
    }

    rig.pool.settle()

    XCTAssertEqual(rig.sent(local), [])
    XCTAssertEqual(found.all, ["yes link /a/b -> /elsewhere"])
  }

  /// Catches a link said to stand past the end of what was sent, which would name what nobody asked
  /// about.
  func testALinkThatNamesNothingSentEndsTheHelper() throws {
    let rig = Rig()
    let found = rig.info("/a/b")
    let local = rig.greeted(0)
    let request = rig.sent(local)[0].request

    local.reply(.linked(request: request, link: LookupLink(name: 2, target: Data("/c".utf8))))
    rig.pool.settle()

    XCTAssertTrue(local.isKilled)
    XCTAssertEqual(found.all, [])
  }

  /// Catches links that lead to one another followed without end, when each is told by its place.
  func testALoopOfLinksToldByTheirPlacesEnds() throws {
    var limits = LookupPoolLimits()
    limits.links = 2

    let rig = Rig(limits: limits)
    let found = rig.info("/a/b")
    let local = rig.greeted(0)

    for _ in 0...limits.links {
      let request = try XCTUnwrap(rig.sent(local).first).request

      local.reply(.linked(request: request, link: LookupLink(name: 0, target: Data("/a".utf8))))
      rig.pool.settle()
    }

    XCTAssertEqual(rig.sent(local), [])
    XCTAssertEqual(found.all, ["no \(ELOOP)"])
  }

  /// Catches an opened file with no facts, a folder with a file, and a file that did not arrive.
  func testAnOpenedReplyThatDoesNotFitItsKindEndsTheHelper() throws {
    let rig = Rig()
    let found = rig.ask(.open(try XCTUnwrap(LookupPath("/a"))))
    let local = rig.greeted(0)
    let request = rig.sent(local)[0].request

    local.reply(
      .opened(
        request: request, facts: LookupOpenedFacts(info: .fake(.regularFile), realPath: nil)))
    rig.pool.settle()

    XCTAssertTrue(local.isKilled)
    XCTAssertEqual(found.all, [])
  }

  /// Catches a file let go unchecked that ends the helper, or is taken for a file that opened.
  func testAFileLetGoUncheckedSaysTheDriveIsNotAnswering() throws {
    let rig = Rig()
    let found = rig.ask(.open(try XCTUnwrap(LookupPath("/a"))))
    let local = rig.greeted(0)
    let request = rig.sent(local)[0].request

    let opened = LookupHelperMessage.opened(
      request: request, facts: LookupOpenedFacts(info: .fake(.regularFile), realPath: nil))
    local.emit(.message(LookupIncoming(message: opened, isUnchecked: true)))
    rig.pool.settle()

    XCTAssertFalse(local.isKilled)
    XCTAssertEqual(found.all, ["unchecked driveNotAnswering"])
  }

  /// Catches the fake helper that other targets test with losing a file, or its facts.
  func testAFakeHelperOpensAFile() async throws {
    let path = base + "/notes"
    XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("hi".utf8)))

    let pool = LookupPool.fake(
      FakeLookups(
        list: { _, _, _ in 0 },
        open: { _ in FakeOpened.file(path, contentType: "public.plain-text") }))
    let answer = await pool.answer(.open(try XCTUnwrap(LookupPath("/x"))), for: .noPane)

    guard case .yes(.opened(let opened, _)) = answer else { return XCTFail("\(answer)") }

    XCTAssertEqual(opened.info.contentType, "public.plain-text")
    XCTAssertEqual(opened.realPath?.text, path)
    XCTAssertEqual(try opened.file?.read(upTo: 8, at: 0), Data("hi".utf8))
    pool.endAll()
  }

  /// Makes `count` folders one inside another under `folder`, and returns the innermost.
  private func deepen(_ folder: String, _ count: Int) throws -> String {
    var deep = folder

    for _ in 0..<count {
      deep += "/d"
      try FileManager.default.createDirectory(atPath: deep, withIntermediateDirectories: true)
    }

    return deep
  }

  /// A file `below` names under a folder that a link stands for, with the link `above` names deep.
  private func linked(above: Int, below: Int) throws -> (through: String, real: String) {
    let name = "\(above)-\(below)"
    let real = base + "/real-" + name
    try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)

    let file = try deepen(real, below) + "/file"
    XCTAssertTrue(FileManager.default.createFile(atPath: file, contents: nil))

    let alias = try deepen(base + "/above-" + name, above) + "/alias"
    XCTAssertEqual(symlink(real, alias), 0)

    return (alias + file.dropFirst(real.count), file)
  }

  /// How many messages the pool sends to answer one lookup.
  private func calls(for path: String, reaching real: String) async throws -> Int {
    let sent = SentMessages()
    let pool = liveLookupPool { sent.add($0) }
    let answer = await pool.answer(
      .info(try XCTUnwrap(LookupPath(path)), followsLink: true), for: .pane)

    guard case .yes(.info(let info, let at)) = answer else {
      XCTFail("\(answer) for \(path)")
      return 0
    }

    XCTAssertEqual(info.kind, .regularFile)
    XCTAssertEqual(at.text, real)

    return sent.all.count
  }

  /// Catches a link on the way to a link's target found by a lookup for each name before it. A drag
  /// waits half a second, and may carry hundreds of such links.
  func testALinkOnTheWayOfATargetCostsNoMoreCallsForADeeperOne() async throws {
    var counts: [Int] = []

    for (above, below) in [(1, 2), (1, 12), (12, 2), (12, 12)] {
      let target = try linked(above: above, below: below)
      let link = base + "/link-\(above)-\(below)"
      XCTAssertEqual(symlink(target.through, link), 0)

      counts.append(try await calls(for: link, reaching: target.real))
    }

    XCTAssertEqual(counts, [3, 3, 3, 3], "the link, its target, and where the other link leads")
  }

  /// Catches a link in a path asked about found by a lookup for each name before it.
  func testALinkDeepInAPathCostsNoMoreCallsThanOneNearTheTop() async throws {
    var counts: [Int] = []

    for (above, below) in [(1, 2), (12, 12)] {
      let target = try linked(above: above, below: below)

      counts.append(try await calls(for: target.through, reaching: target.real))
    }

    XCTAssertEqual(counts, [2, 2], "the path, and where its link leads")
  }
}

extension LookupAppMessage {
  /// The path a request names, or nothing for one that names none.
  fileprivate var path: String {
    switch self {
    case .info(_, let path), .list(_, _, let path, _), .watch(_, _, let path), .open(_, let path),
      .openHeld(_, let path), .openMember(_, let path, _), .makeBookmark(_, let path),
      .reach(_, let path, _):
      return String(decoding: path.bytes, as: UTF8.self)

    case .hello, .stop, .resolveBookmark, .withdraw:
      return ""
    }
  }
}

/// Every message the pool sent, the greetings left out.
private final class SentMessages: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [LookupAppMessage] = []

  var all: [LookupAppMessage] { lock.withLock { messages } }

  func add(_ message: LookupAppMessage) {
    if case .hello = message { return }

    lock.withLock { messages.append(message) }
  }
}

/// The folder a request names, on the way through links, sent to real helpers.
final class LookupPoolFolderTests: XCTestCase {
  private var base = ""

  override func setUpWithError() throws {
    base = try scratchFolder(self)

    let manager = FileManager.default

    for name in ["/listed", "/elsewhere"] {
      try manager.createDirectory(atPath: base + name, withIntermediateDirectories: true)
    }

    XCTAssertTrue(manager.createFile(atPath: base + "/listed/own", contents: Data("o".utf8)))
    XCTAssertTrue(manager.createFile(atPath: base + "/elsewhere/kept", contents: Data("k".utf8)))
    XCTAssertEqual(symlink("../elsewhere/kept", base + "/listed/link"), 0)
    XCTAssertEqual(symlink("listed", base + "/alias"), 0)
  }

  private func identity(_ path: String, _ pool: LookupPool) async throws -> LookupFolderID {
    let answer = await pool.answer(.info(LookupPath(path)!, followsLink: true), for: .pane)

    guard case .yes(.info(let info, _)) = answer else {
      throw XCTSkip("\(path) was not found")
    }

    return LookupFolderID(device: info.device, inode: info.inode)
  }

  private func opens(_ path: String, in folder: LookupFolderID, _ pool: LookupPool) async -> String
  {
    let answer = await pool.answer(.openHeld(LookupPath(path)!), for: .pane, folder: folder)

    switch answer {
    case .yes(.opened): return "opened"
    case .no(.otherFolder): return "other folder"
    default: return "\(answer)"
    }
  }

  /// Catches the folder lost on the way through a link above it, which would open a name in any
  /// folder the link leads to, and a listed link refused because its file is in another folder.
  func testTheFolderHoldsThroughALinkAboveItAndNotPastAListedLink() async throws {
    let pool = liveLookupPool()
    let listed = try await identity(base + "/listed", pool)
    let elsewhere = try await identity(base + "/elsewhere", pool)

    let member = await opens(base + "/alias/own", in: listed, pool)
    let wrong = await opens(base + "/alias/own", in: elsewhere, pool)
    let link = await opens(base + "/listed/link", in: listed, pool)
    let wrongLink = await opens(base + "/listed/link", in: elsewhere, pool)

    XCTAssertEqual(member, "opened")
    XCTAssertEqual(wrong, "other folder")
    XCTAssertEqual(link, "opened")
    XCTAssertEqual(wrongLink, "other folder")
  }
}
