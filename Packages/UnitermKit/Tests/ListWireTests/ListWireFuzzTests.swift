import Foundation
import TableTestSupport
import XCTest

@testable import ListWire

/// A seeded mutation fuzzer for the list converter's wire codec. Each input is a valid frame with
/// bytes flipped, cut, or inserted, and goes through the decoders the app applies to helper bytes
/// and the helper applies to app bytes.
///
/// `make test-package` runs it at a small count. `make fuzz` runs it under the address sanitizer at
/// a large one, through `UNITERM_FUZZ_ITERATIONS`. `UNITERM_FUZZ_SEED` repeats a run. It proves no
/// mutated frame traps or reads out of bounds, and that a summary the decoder accepts re-encodes to
/// bytes that decode to itself. It cannot prove the helper behaves.
final class ListWireFuzzTests: XCTestCase {
  private var iterations: Int {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_ITERATIONS"].flatMap(Int.init) ?? 400
  }

  private var seed: UInt64 {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x11575
  }

  private func corpus() -> [Data] {
    var summary = ConversionSummary(
      converter: 3, filtersRead: 9, filtersConverted: 7, ruleCount: 5)

    summary.skipped = [ReasonEntry(reason: .regularExpression, count: 2, examples: ["/a+/"])]
    summary.unbounded = [ReasonEntry(reason: .unknownExceptionOption, count: 1, examples: ["@@x"])]

    return [
      ListHelperMessage.hello(version: 1, converter: 3).frame(),
      ListHelperMessage.report(request: 1, summary: summary).frame(),
      ListHelperMessage.converted(request: 1, ruleCount: 5, json: Data("[{}]".utf8)).frame(),
      ListHelperMessage.done(request: 1).frame(),
      ListHelperMessage.failure(request: 1, kind: .limit, text: "Past the limit.").frame(),
      ListHelperMessage.pong(nonce: 9).frame(),
      ListAppMessage.hello(version: 1, converter: 3).frame(),
      ListAppMessage.convert(request: 1, text: Data("! x\n||a^\n".utf8)).frame(),
      ListAppMessage.ping(nonce: 4).frame(),
    ]
  }

  func testMutatedFramesDecodeWithoutTrappingAndAcceptedSummariesRoundTrip() throws {
    var random = SplitMix64(seed: seed)
    let inputs = corpus()

    for iteration in 0..<iterations {
      var frame = [UInt8](inputs[Int(random.next() % UInt64(inputs.count))])

      for _ in 0..<Int(1 + random.next() % 4) { mutate(&frame, using: &random) }

      guard frame.count >= FrameHeader.size,
        let (type, length) = try? FrameHeader.parse(Data(frame.prefix(FrameHeader.size)))
      else { continue }

      let body = Data(frame.dropFirst(FrameHeader.size).prefix(max(length, 0)))

      _ = try? ListAppMessage.decode(type: type, body: body)

      guard let message = try? ListHelperMessage.decode(type: type, body: body) else { continue }

      if case .report(_, let summary) = message {
        XCTAssertEqual(
          try ConversionSummary.decode(summary.encoded()), summary,
          "seed \(seed), iteration \(iteration)")
      }
    }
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
