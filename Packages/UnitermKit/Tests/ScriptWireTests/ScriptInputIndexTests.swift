import Foundation
import XCTest

@testable import ScriptWire

/// The input descriptor message and the app's index reply. The command passes a PDF's descriptor
/// and reads back a page count and titles, so the reply is the one thing the command takes from the
/// app about a file it never read.
final class ScriptInputIndexTests: XCTestCase {
  private func parts(_ frame: Data) throws -> (type: UInt8, body: Data) {
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    return (type, Data(frame.dropFirst(FrameHeader.size).prefix(length)))
  }

  private func title(_ page: Int, _ text: String = "T") -> ScriptInputIndex.Title {
    ScriptInputIndex.Title(page: page, title: text)
  }

  /// Catches the descriptor message carrying a body, which would let it smuggle data, or sharing a
  /// tag with another message.
  func testTheDescriptorMessageHasItsOwnTagAndNoBody() throws {
    let (type, body) = try parts(ScriptHelperMessage.inputDescriptor.frame())

    XCTAssertEqual(type, 22)
    XCTAssertTrue(body.isEmpty)
    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 22, body: Data()), .inputDescriptor)
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 22, body: Data([0])))
    XCTAssertFalse(ScriptHelperMessage.inputDescriptor.declaresRole)
  }

  /// Catches an index that does not survive its codec, with multibyte text.
  func testTheIndexReplyRoundTrips() throws {
    let index = try ScriptInputIndex(
      pageCount: 12, titles: [title(1, "Caf\u{E9}"), title(4, ""), title(12)])
    let (type, body) = try parts(ScriptAppMessage.inputIndex(index).frame())

    XCTAssertEqual(type, 17)
    XCTAssertEqual(try ScriptAppMessage.decode(type: type, body: body), .inputIndex(index))
  }

  /// Catches an index the command takes whole. Each limit holds at its edge and refuses past it, at
  /// the constructor and at the decoder.
  func testTheIndexHoldsAtEachEdgeAndRefusesPastIt() throws {
    XCTAssertNoThrow(try ScriptInputIndex(pageCount: 1, titles: []))
    XCTAssertNoThrow(
      try ScriptInputIndex(pageCount: ScriptProtocol.maxInputPages, titles: [title(5_000)]))

    let longest = String(repeating: "x", count: ScriptProtocol.maxInputTitleBytes)

    XCTAssertNoThrow(try ScriptInputIndex(pageCount: 3, titles: [title(1, longest)]))

    let refused: [(String, Int, [ScriptInputIndex.Title])] = [
      ("zero pages", 0, []),
      ("too many pages", ScriptProtocol.maxInputPages + 1, []),
      ("more titles than pages", 1, [title(1), title(2)]),
      ("page zero", 3, [title(0)]),
      ("past the count", 3, [title(4)]),
      ("descending", 3, [title(2), title(1)]),
      ("repeated", 3, [title(2), title(2)]),
      ("a long title", 3, [title(1, longest + "x")]),
    ]

    for (name, count, titles) in refused {
      XCTAssertThrowsError(try ScriptInputIndex(pageCount: count, titles: titles), name)
    }

    let each = ScriptProtocol.maxInputOutlineBytes / 250 - ScriptProtocol.inputTitleOverhead
    let full = (1...250).map { title($0, String(repeating: "x", count: each)) }

    XCTAssertNoThrow(try ScriptInputIndex(pageCount: 250, titles: full))

    var over = full

    over[0] = title(1, String(repeating: "x", count: each + 1))

    XCTAssertThrowsError(try ScriptInputIndex(pageCount: 250, titles: over))
  }

  /// Catches a decoder that is looser than the constructor, or that reads bytes it was not sent.
  func testTheDecoderRefusesWhatTheConstructorRefuses() throws {
    func body(count: UInt32, entries: [(UInt32, String)]) -> Data {
      var data = Data()

      for value in [count, UInt32(entries.count)] {
        data.append(contentsOf: withUnsafeBytes(of: value.bigEndian) { Array($0) })
      }

      for (page, text) in entries {
        data.append(contentsOf: withUnsafeBytes(of: page.bigEndian) { Array($0) })

        let bytes = Data(text.utf8)

        data.append(contentsOf: withUnsafeBytes(of: UInt16(bytes.count).bigEndian) { Array($0) })
        data.append(bytes)
      }

      return data
    }

    XCTAssertNoThrow(
      try ScriptAppMessage.decode(type: 17, body: body(count: 3, entries: [(1, "A")])))

    for bad in [
      body(count: 0, entries: []), body(count: 3, entries: [(4, "A")]),
      body(count: 3, entries: [(2, "A"), (1, "B")]),
      body(count: UInt32(ScriptProtocol.maxInputPages + 1), entries: []),
      body(count: 3, entries: [(1, "A")]) + Data([0]),
      body(count: 3, entries: [(1, "A")]).dropLast(),
    ] {
      XCTAssertThrowsError(try ScriptAppMessage.decode(type: 17, body: Data(bad)))
    }
  }

  /// Catches no mutation of a valid reply crashing the decoder.
  func testEveryPrefixAndByteFlipDecodesOrThrows() throws {
    let index = try ScriptInputIndex(pageCount: 6, titles: [title(1, "Intro"), title(3, "End")])
    let (_, body) = try parts(ScriptAppMessage.inputIndex(index).frame())

    for length in 0..<body.count {
      _ = try? ScriptAppMessage.decode(type: 17, body: body.prefix(length))
    }

    for position in 0..<body.count {
      var mutated = body

      mutated[position] ^= 0xFF
      _ = try? ScriptAppMessage.decode(type: 17, body: mutated)
    }
  }

  /// Catches the new call names missing from the shared name table, which the lint reads to decide
  /// that a script uses its input file.
  func testTheInputFunctionsNameEveryInputCall() {
    XCTAssertEqual(
      Set(ScriptInputFunctions.names),
      ["input-text", "input-folder", "input-kind", "input-name", "input-pages", "input-images"])
  }
}
