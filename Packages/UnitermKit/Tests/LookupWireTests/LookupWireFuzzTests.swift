import Foundation
import TableTestSupport
import XCTest

@testable import LookupWire

/// A seeded mutation fuzzer for the lookup helper's wire codec. Each input is a valid frame with
/// bytes flipped, cut, or inserted, and goes through the decoders uniterm applies to helper bytes
/// and the helper applies to uniterm's.
///
/// `make test-package` runs it at a small count. `make fuzz` runs it under the address sanitizer at
/// a large one, through `UNITERM_FUZZ_ITERATIONS`. `UNITERM_FUZZ_SEED` repeats a run. It proves no
/// mutated frame traps or reads out of bounds, and that a message a decoder accepts re-encodes to
/// bytes that decode to itself. It cannot prove the helper behaves.
final class LookupWireFuzzTests: XCTestCase {
  private var iterations: Int {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_ITERATIONS"].flatMap(Int.init) ?? 400
  }

  private var seed: UInt64 {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x100C
  }

  private func corpus() throws -> [Data] {
    let path = try XCTUnwrap(LookupPath("/tmp/a"))
    let info = LookupInfo(
      kind: .folder, linkTarget: nil, size: 3, device: 1, inode: 2, modifiedSeconds: 4,
      modifiedNanoseconds: 5, contentType: "public.folder")

    return [
      LookupAppMessage.hello(version: LookupProtocol.version).frame(),
      LookupAppMessage.info(request: 1, path: path).frame(),
      LookupAppMessage.watch(request: 2, watch: 3, path: path).frame(),
      LookupAppMessage.stop(watch: 2).frame(),
      LookupHelperMessage.unwatched(watch: 3).frame(),
      LookupAppMessage.withdraw(request: 2).frame(),
      LookupAppMessage.list(request: 2, watch: 3, path: path).frame(),
      LookupHelperMessage.folder(request: 2, realPath: path, isWatched: true).frame(),
      LookupHelperMessage.folder(request: 2, realPath: nil, isWatched: false).frame(),
      LookupAppMessage.resolveBookmark(request: 3, bookmark: Data([1, 2, 3])).frame(),
      LookupHelperMessage.hello(version: LookupProtocol.version).frame(),
      LookupHelperMessage.refused(text: "no").frame(),
      LookupHelperMessage.info(request: 1, info: info).frame(),
      LookupHelperMessage.entries(
        request: 2,
        entries: [
          LookupEntry(
            name: Data("a".utf8), kind: .folder,
            details: LookupEntryDetails(size: 7, modifiedSeconds: 1, modifiedNanoseconds: 2),
            contentType: "public.folder"),
          LookupEntry(name: Data([0xFF, 0x41]), kind: .link),
        ]
      ).frame(),
      LookupHelperMessage.resolved(request: 3, path: path, isStale: false, isInTrash: true).frame(),
      LookupHelperMessage.failed(request: 4, failure: .posix(2)).frame(),
      LookupHelperMessage.withdrawn(request: 5).frame(),
      LookupAppMessage.open(request: 7, path: path).frame(),
      LookupAppMessage.openHeld(request: 7, path: path).frame(),
      LookupAppMessage.openMember(
        request: 7, path: path, of: LookupFolderID(device: 1, inode: 2)
      ).frame(),
      LookupAppMessage.list(
        request: 7, watch: 0, path: path, of: LookupFolderID(device: 1, inode: 2)
      ).frame(),
      LookupHelperMessage.opened(
        request: 7, facts: LookupOpenedFacts(info: info, realPath: path)
      ).frame(),
      LookupHelperMessage.linked(
        request: 8, link: LookupLink(name: 2, target: Data("../a".utf8))
      ).frame(),
      LookupAppMessage.reach(request: 6, folder: path, names: [Data("a".utf8), Data([0xFF])])
        .frame(),
      LookupHelperMessage.reached(request: 6, elsewhere: [1, 3]).frame(),
      LookupHelperMessage.unreached(request: 6, row: 3, failure: .posix(EIO)).frame(),
    ]
  }

  func testMutatedFramesDecodeWithoutTrappingAndAcceptedMessagesRoundTrip() throws {
    var random = SplitMix64(seed: seed)
    let inputs = try corpus()

    for iteration in 0..<iterations {
      var frame = [UInt8](inputs[Int(random.next() % UInt64(inputs.count))])

      for _ in 0..<Int(1 + random.next() % 4) { mutate(&frame, using: &random) }

      guard frame.count >= FrameHeader.size,
        let (type, length) = try? FrameHeader.parse(Data(frame.prefix(FrameHeader.size)))
      else { continue }

      let body = Data(frame.dropFirst(FrameHeader.size).prefix(max(length, 0)))
      let note = "seed \(seed), iteration \(iteration)"

      if let message = try? LookupAppMessage.decode(type: type, body: body),
        message != .hello(version: 0), !isForeignHello(message)
      {
        let again = message.frame()

        XCTAssertEqual(
          try LookupAppMessage.decode(
            type: again[0], body: Data(again.dropFirst(FrameHeader.size))), message, note)
      }

      if let message = try? LookupHelperMessage.decode(type: type, body: body) {
        let again = message.frame()

        // A refusal's text past its bound is cut when it is written again, so only its type is
        // held to.
        if case .refused = message { continue }

        XCTAssertEqual(
          try LookupHelperMessage.decode(
            type: again[0], body: Data(again.dropFirst(FrameHeader.size))), message, note)
      }
    }
  }

  private func isForeignHello(_ message: LookupAppMessage) -> Bool {
    if case .hello(let version) = message { return version != LookupProtocol.version }

    return false
  }

  private func mutate(_ bytes: inout [UInt8], using random: inout SplitMix64) {
    guard !bytes.isEmpty else { return }

    let at = Int(random.next() % UInt64(bytes.count))

    switch random.next() % 5 {
    case 0: bytes[at] ^= UInt8(truncatingIfNeeded: random.next())
    case 1: bytes[at] = [0, 0xFF, 0x7F, 0x80][Int(random.next() % 4)]
    case 2: bytes.removeSubrange(at..<min(bytes.count, at + 1 + Int(random.next() % 8)))
    case 3: bytes.insert(UInt8(truncatingIfNeeded: random.next()), at: at)
    default: bytes.append(contentsOf: [UInt8](repeating: 0xAB, count: Int(random.next() % 16)))
    }
  }
}
