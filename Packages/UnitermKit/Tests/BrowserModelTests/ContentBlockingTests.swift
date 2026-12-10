import XCTest

@testable import BrowserModel

/// The rules a list must meet before WebKit sees it, and the catalog file's readers. The file
/// follows the stores' rule that data a build cannot read is kept exactly as written.
final class ContentBlockingTests: XCTestCase {
  private let validList = Data(
    #"[{"trigger":{"url-filter":"/blocked/"},"action":{"type":"block"}}]"#.utf8)

  private func source(
    _ id: UUID = UUID(), name: String = "List", bytes: Int = 10, rules: Int = 1
  ) -> ContentBlockingSource {
    ContentBlockingSource(
      id: id, name: name, hash: String(repeating: "a", count: 64), byteCount: bytes,
      ruleCount: rules, added: 1_700_000_000)
  }

  private func entryText(_ source: ContentBlockingSource) -> String {
    let data = try! JSONSerialization.data(
      withJSONObject: source.dictionary, options: [.sortedKeys, .withoutEscapingSlashes])

    return String(decoding: data, as: UTF8.self)
  }

  private func file(_ entries: [String], version: Int = 1) -> Data {
    Data("{\"version\":\(version),\"entries\":[\(entries.joined(separator: ","))]}".utf8)
  }

  // MARK: Rule lists

  func testAValidListIsAdmittedWithItsCountsAndDigest() throws {
    let checked = try ContentBlockingRules.validate(validList)

    XCTAssertEqual(checked.ruleCount, 1)
    XCTAssertEqual(checked.byteCount, validList.count)
    XCTAssertEqual(checked.hash, ContentBlockingRules.hexDigest(of: validList))
    XCTAssertEqual(checked.hash.count, 64)
  }

  func testADigestMatchesAKnownSHA256() {
    XCTAssertEqual(
      ContentBlockingRules.hexDigest(of: Data("abc".utf8)),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  func testEachKindOfBadListIsRefusedWithItsOwnError() {
    func refusal(_ data: Data) -> ContentBlockingError? {
      do {
        _ = try ContentBlockingRules.validate(data)
        return nil
      } catch {
        return error
      }
    }

    XCTAssertEqual(refusal(Data()), .empty)
    XCTAssertEqual(refusal(Data([0xFF, 0xFE, 0x00])), .notUTF8)

    if case .invalidJSON? = refusal(Data("[{".utf8)) {} else { XCTFail("broken JSON is refused") }

    if case .notARuleList? = refusal(Data("{}".utf8)) {} else { XCTFail("an object is no list") }

    if case .notARuleList? = refusal(Data("[]".utf8)) {
    } else {
      XCTFail("an empty list is refused")
    }

    if case .notARuleList? = refusal(Data(#"[{"trigger":{},"action":{"type":"block"}}]"#.utf8)) {
    } else {
      XCTFail("a rule with no url-filter is refused")
    }

    let big = Data(repeating: 0x20, count: ContentBlockingBounds.maxListBytes + 1)

    XCTAssertEqual(refusal(big), .tooLarge(bytes: big.count))
  }

  func testAListNamesTheRuleThatBrokeIt() {
    let data = Data(
      #"[{"trigger":{"url-filter":"a"},"action":{"type":"block"}},{"trigger":{"url-filter":"b"}}]"#
        .utf8)

    XCTAssertThrowsError(try ContentBlockingRules.validate(data)) { error in
      XCTAssertTrue((error as? ContentBlockingError)?.errorDescription?.contains("rule 2") == true)
    }
  }

  func testAFileNameBecomesABoundedPlainName() {
    XCTAssertEqual(ContentBlockingRules.displayName(fromFile: "my list.json"), "my list")
    XCTAssertEqual(ContentBlockingRules.displayName(fromFile: ""), "Imported list")
    XCTAssertEqual(ContentBlockingRules.displayName(fromFile: "..."), "Imported list")
    XCTAssertEqual(ContentBlockingRules.displayName(fromFile: ".hidden.json"), "hidden")
    XCTAssertEqual(ContentBlockingRules.displayName(fromFile: "a\u{0007}b.json"), "ab")
    XCTAssertEqual(
      ContentBlockingRules.displayName(fromFile: String(repeating: "x", count: 500) + ".json")
        .count,
      ContentBlockingBounds.maxNameLength)
  }

  // MARK: The catalog file

  func testASourceSurvivesAWriteAndARead() throws {
    let first = source(name: "One")
    let second = source(name: "Two")
    let document = ContentBlockingCatalogDocument(items: [.source(first), .source(second)])

    guard case .document(let read) = ContentBlockingCatalogDocument.parse(document.encoded())
    else { return XCTFail("the file reads back") }

    XCTAssertEqual(read, document)
    XCTAssertEqual(read.sources.map(\.name), ["One", "Two"])
    XCTAssertEqual(read.unreadableCount, 0)
  }

  func testAnEntryTheBuildCannotReadIsKeptAsExactBytesBesideTheOnesItCan() throws {
    let good = source(name: "Good")

    let futureKind =
      #"{"kind":"easylist","id":"11111111-1111-1111-1111-111111111111","name":"Odd } , ] {"}"#
    let extraKey = entryText(good).dropLast() + #","future":["a", {"b": 1}]}"#
    let spaced = "{  \"kind\" :  \"webkit-json\" , \"id\":\"not-a-uuid\"  }"
    let data = file([entryText(source(name: "First")), futureKind, String(extraKey), spaced])

    guard case .document(let read) = ContentBlockingCatalogDocument.parse(data)
    else { return XCTFail("the file reads") }

    XCTAssertEqual(read.sources.map(\.name), ["First"], "one unreadable entry costs no other")
    XCTAssertEqual(read.unreadableCount, 3)

    let again = read.encoded()

    XCTAssertEqual(
      again, data, "a round trip writes every unreadable entry back with the bytes it had")
  }

  func testAnEntryWithAnUnknownKeyIsNotReadAtAll() {
    let extra = entryText(source()).dropLast() + #","extra":1}"#

    guard case .document(let read) = ContentBlockingCatalogDocument.parse(file([String(extra)]))
    else { return XCTFail("the file reads") }

    XCTAssertTrue(read.sources.isEmpty, "a part the build does not know makes the entry unread")
    XCTAssertEqual(read.unreadableCount, 1)
  }

  func testASecondEntryWithTheSameIDIsKeptUnread() {
    let one = source(name: "One")
    let twin = source(one.id, name: "Twin")

    guard
      case .document(let read) = ContentBlockingCatalogDocument.parse(
        file([entryText(one), entryText(twin)]))
    else { return XCTFail("the file reads") }

    XCTAssertEqual(read.sources.map(\.name), ["One"], "one entry per source")
    XCTAssertEqual(read.unreadableCount, 1)
  }

  func testANewerVersionIsNamedAndNotRead() {
    XCTAssertEqual(
      ContentBlockingCatalogDocument.parse(file([entryText(source())], version: 2)),
      .newer(version: 2))
  }

  func testAFileThatIsNotACatalogIsUnreadable() {
    XCTAssertEqual(ContentBlockingCatalogDocument.parse(Data("nope".utf8)), .unreadable)
    XCTAssertEqual(ContentBlockingCatalogDocument.parse(Data("[]".utf8)), .unreadable)
    XCTAssertEqual(ContentBlockingCatalogDocument.parse(Data(#"{"version":1}"#.utf8)), .unreadable)
    XCTAssertEqual(ContentBlockingCatalogDocument.parse(file([], version: 0)), .unreadable)

    let huge = Data(repeating: 0x20, count: ContentBlockingBounds.maxCatalogBytes + 1)

    XCTAssertEqual(ContentBlockingCatalogDocument.parse(huge), .unreadable)
  }

  func testACompiledIdentifierFollowsTheContentSoNewBytesNeverReuseAnOldList() {
    let id = UUID()

    let one = ContentBlockingSource(
      id: id, name: "x", hash: String(repeating: "a", count: 64), byteCount: 1, ruleCount: 1,
      added: 0)

    let two = ContentBlockingSource(
      id: id, name: "x", hash: String(repeating: "b", count: 64), byteCount: 1, ruleCount: 1,
      added: 0)

    XCTAssertNotEqual(one.compiledIdentifier, two.compiledIdentifier)
    XCTAssertEqual(one.compiledIdentifier, one.compiledIdentifier)
  }

  /// Foundation keeps the last of two equal keys and another reader may keep the first, so an entry
  /// that repeats a key is kept as bytes instead of being read as one of its two meanings.
  func testAnEntryThatRepeatsAKeyIsKeptUnreadAsWritten() {
    let id = UUID().uuidString.lowercased()
    let entry =
      #"{"added":1,"bytes":1,"hash":"\#(String(repeating: "a", count: 64))","id":"\#(id)","id":"\#(UUID().uuidString.lowercased())","kind":"webkit-json","name":"X","rules":1}"#

    let data = file([entry])

    guard case .document(let read) = ContentBlockingCatalogDocument.parse(data)
    else { return XCTFail("the file reads") }

    XCTAssertTrue(read.sources.isEmpty)
    XCTAssertEqual(read.unreadableCount, 1)
    XCTAssertEqual(read.encoded(), data)
  }

  func testRoomIsCountedOverEveryEntryTheFileHolds() {
    var document = ContentBlockingCatalogDocument(
      items: (0..<(ContentBlockingBounds.maxSources - 1)).map { _ in .unreadable(Data("{}".utf8)) })

    XCTAssertNoThrow(try document.checkRoom(adding: 1))

    document.items.append(.source(source()))

    XCTAssertThrowsError(try document.checkRoom(adding: 1))
  }

  /// The starter list takes a source and its bytes from the room a user's lists have.
  func testTheReserveTakesASourceAndItsBytesFromTheRoom() {
    let document = ContentBlockingCatalogDocument(
      items: (0..<(ContentBlockingBounds.maxSources - 1)).map { _ in .unreadable(Data("{}".utf8)) })

    XCTAssertNoThrow(try document.checkRoom(adding: 1))
    XCTAssertThrowsError(
      try document.checkRoom(adding: 1, reserve: .init(items: 1, bytes: 0)))

    let empty = ContentBlockingCatalogDocument()
    let total = ContentBlockingBounds.maxTotalBytes

    XCTAssertNoThrow(try empty.checkRoom(adding: total))
    XCTAssertThrowsError(try empty.checkRoom(adding: total, reserve: .init(items: 1, bytes: 1)))
    XCTAssertNoThrow(try empty.checkRoom(adding: total - 5, reserve: .init(items: 1, bytes: 5)))
  }

  func testTheBuiltInErrorSaysTheListIsPartOfTheApp() {
    XCTAssertEqual(
      ContentBlockingError.builtInList.errorDescription,
      "The starter list is part of uniterm. It cannot be removed.")
  }

  /// A document nested far past Foundation's own limit fails the shape check, so it never reaches
  /// WebKit's compiler.
  func testADeeplyNestedListFailsTheCheckBeforeWebKitSeesIt() {
    let depth = 600
    let nest = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    let text =
      #"[{"trigger":{"url-filter":"a","x":"#
      + nest + #"},"action":{"type":"block"}}]"#

    XCTAssertThrowsError(try ContentBlockingRules.validate(Data(text.utf8)))
  }
}
