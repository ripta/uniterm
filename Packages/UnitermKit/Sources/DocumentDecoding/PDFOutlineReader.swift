import CoreGraphics
import DocumentWire
import Foundation

/// Reads a PDF's page count and its outline titles with CoreGraphics alone.
///
/// The index holds the first outline title of each page, in the outline's pre-order. A title that
/// is too long is cut on a scalar boundary. The outline is the file's own data, so the walk is
/// bounded: past a depth or an entry count the read fails with a limit, never with a partial list.
///
/// The name tree is bounded differently. A destination past its bounds is left unresolved, so its
/// page lists by number and the deck still opens. Refusing the deck there would punish a PDF whose
/// outline is sound.
enum PDFOutlineReader {
  /// The deepest outline nesting the walk follows.
  static let maxDepth = 32

  /// The most outline entries the walk visits, which bounds a cyclic or enormous outline.
  static let maxNodes = 20_000

  /// The most name tree nodes the one name map visits.
  static let maxTreeNodes = 2_000

  /// The most name and destination pairs the one name map keeps.
  static let maxNameEntries = 20_000

  static func read(_ file: MappedDocument) throws -> PageIndex {
    try file.data.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress,
        let provider = CGDataProvider(
          dataInfo: nil, data: base, size: bytes.count, releaseData: { _, _, _ in }),
        let document = CGPDFDocument(provider)
      else { throw DocumentFailure(kind: .unreadable, text: "The file is not a PDF.") }

      guard !document.isEncrypted || document.isUnlocked else {
        throw DocumentFailure(kind: .unreadable, text: "The PDF is locked.")
      }

      return try index(of: document)
    }
  }

  static func index(of document: CGPDFDocument) throws -> PageIndex {
    let count = document.numberOfPages

    guard count >= 1 else {
      throw DocumentFailure(kind: .unreadable, text: "The PDF has no pages.")
    }

    guard count <= DocumentProtocol.maxIndexPages else {
      throw DocumentFailure(
        kind: .limit,
        text:
          "The PDF has \(count) pages, over the \(DocumentProtocol.maxIndexPages) pages a deck may hold."
      )
    }

    var pages: [Int: Int] = [:]

    for number in 1...count {
      if let dictionary = document.page(at: number)?.dictionary {
        pages[address(of: dictionary)] = number
      }
    }

    var titles: [Int: String] = [:]

    if let catalog = document.catalog {
      try walk(catalog: catalog, pages: pages, titles: &titles)
    }

    var budget = 0

    for title in titles.values {
      budget += title.utf8.count + DocumentProtocol.outlineEntryOverhead
    }

    guard budget <= DocumentProtocol.maxOutlineBytes else {
      throw DocumentFailure(
        kind: .limit,
        text:
          "The PDF outline titles hold more than the \(DocumentProtocol.maxOutlineBytes) bytes a deck may hold."
      )
    }

    return PageIndex(
      pageCount: count,
      titles: titles.keys.sorted().map { OutlineTitle(page: $0, title: titles[$0] ?? "") })
  }

  private static func walk(
    catalog: CGPDFDictionaryRef, pages: [Int: Int], titles: inout [Int: String]
  ) throws {
    var outlines: CGPDFDictionaryRef?

    guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &outlines), let root = outlines else {
      return
    }

    var first: CGPDFDictionaryRef?

    guard CGPDFDictionaryGetDictionary(root, "First", &first), let start = first else { return }

    let destinations = Destinations(catalog: catalog)
    var stack: [(node: CGPDFDictionaryRef, depth: Int)] = [(start, 1)]
    var visited = 0

    while let (node, depth) = stack.popLast() {
      visited += 1

      guard visited <= maxNodes else {
        throw DocumentFailure(
          kind: .limit, text: "The PDF outline has more than \(maxNodes) entries.")
      }

      guard depth <= maxDepth else {
        throw DocumentFailure(
          kind: .limit, text: "The PDF outline nests deeper than \(maxDepth) levels.")
      }

      if let title = title(of: node),
        let page = page(of: node, destinations: destinations, pages: pages), titles[page] == nil
      {
        titles[page] = title
      }

      var next: CGPDFDictionaryRef?

      if CGPDFDictionaryGetDictionary(node, "Next", &next), let sibling = next {
        stack.append((sibling, depth))
      }

      var child: CGPDFDictionaryRef?

      if CGPDFDictionaryGetDictionary(node, "First", &child), let inner = child {
        stack.append((inner, depth + 1))
      }
    }
  }

  private static func title(of node: CGPDFDictionaryRef) -> String? {
    var string: CGPDFStringRef?

    guard CGPDFDictionaryGetString(node, "Title", &string), let string,
      let text = CGPDFStringCopyTextString(string) as String?
    else { return nil }

    return cut(text)
  }

  /// The title as clean text: control characters become spaces, the ends are trimmed, and the
  /// bytes are cut at `maxOutlineTitleBytes` on a scalar boundary. An empty title is no title.
  static func cut(_ text: String) -> String? {
    var cleaned = String.UnicodeScalarView()

    for scalar in text.unicodeScalars {
      cleaned.append(scalar.properties.generalCategory == .control ? " " : scalar)
    }

    let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces)

    guard !trimmed.isEmpty else { return nil }

    var kept = String.UnicodeScalarView()
    var bytes = 0

    for scalar in trimmed.unicodeScalars {
      let size = String(scalar).utf8.count

      if bytes + size > DocumentProtocol.maxOutlineTitleBytes { break }

      kept.append(scalar)
      bytes += size
    }

    let result = String(kept).trimmingCharacters(in: .whitespaces)

    return result.isEmpty ? nil : result
  }

  private static func page(
    of node: CGPDFDictionaryRef, destinations: Destinations, pages: [Int: Int]
  ) -> Int? {
    var destination: CGPDFObjectRef?

    if CGPDFDictionaryGetObject(node, "Dest", &destination), let destination {
      return resolve(destination, destinations: destinations, pages: pages)
    }

    var action: CGPDFDictionaryRef?

    if CGPDFDictionaryGetDictionary(node, "A", &action), let action {
      var kind: UnsafePointer<CChar>?

      guard CGPDFDictionaryGetName(action, "S", &kind), let kind, String(cString: kind) == "GoTo"
      else { return nil }

      if CGPDFDictionaryGetObject(action, "D", &destination), let destination {
        return resolve(destination, destinations: destinations, pages: pages)
      }
    }

    return nil
  }

  private static func resolve(
    _ object: CGPDFObjectRef, destinations: Destinations, pages: [Int: Int], depth: Int = 0
  ) -> Int? {
    var array: CGPDFArrayRef?

    if CGPDFObjectGetValue(object, .array, &array), let array {
      return pageOf(array, pages: pages)
    }

    guard depth == 0 else { return nil }

    var key: [UInt8]?
    var name: UnsafePointer<CChar>?
    var string: CGPDFStringRef?

    if CGPDFObjectGetValue(object, .name, &name), let name {
      key = Array(String(cString: name).utf8)
    } else if CGPDFObjectGetValue(object, .string, &string), let string,
      let pointer = CGPDFStringGetBytePtr(string)
    {
      key = Array(UnsafeBufferPointer(start: pointer, count: CGPDFStringGetLength(string)))
    }

    guard let key else { return nil }

    guard let named = destinations.lookup(key) else { return nil }

    var dictionary: CGPDFDictionaryRef?

    if CGPDFObjectGetValue(named, .dictionary, &dictionary), let dictionary {
      var inner: CGPDFObjectRef?

      guard CGPDFDictionaryGetObject(dictionary, "D", &inner), let inner else { return nil }

      return resolve(inner, destinations: destinations, pages: pages, depth: depth + 1)
    }

    return resolve(named, destinations: destinations, pages: pages, depth: depth + 1)
  }

  private static func pageOf(_ array: CGPDFArrayRef, pages: [Int: Int]) -> Int? {
    var dictionary: CGPDFDictionaryRef?

    guard CGPDFArrayGetCount(array) >= 1, CGPDFArrayGetDictionary(array, 0, &dictionary),
      let dictionary
    else { return nil }

    return pages[address(of: dictionary)]
  }

  /// The address of a page dictionary. CoreGraphics hands back the same object for the same
  /// dictionary, so the address names the page.
  private static func address(of dictionary: CGPDFDictionaryRef) -> Int {
    unsafeBitCast(dictionary, to: Int.self)
  }
}

/// The named destinations of one PDF. The catalog's `Dests` dictionary answers first. The `Names`
/// tree is read once, on the first lookup that needs it, into a map, so a deck with many named
/// entries costs one pass and not one pass for each of them. The pass keeps to
/// `maxTreeNodes` nodes and `maxNameEntries` pairs. A name past either bound maps to nothing.
private final class Destinations {
  private let catalog: CGPDFDictionaryRef
  private var names: [[UInt8]: CGPDFObjectRef]?

  init(catalog: CGPDFDictionaryRef) {
    self.catalog = catalog
  }

  func lookup(_ key: [UInt8]) -> CGPDFObjectRef? {
    var dests: CGPDFDictionaryRef?

    if CGPDFDictionaryGetDictionary(catalog, "Dests", &dests), let dests {
      var found: CGPDFObjectRef?

      if CGPDFDictionaryGetObject(dests, String(decoding: key, as: UTF8.self), &found),
        let found
      {
        return found
      }
    }

    if names == nil { names = readTree() }

    return names?[key]
  }

  private func readTree() -> [[UInt8]: CGPDFObjectRef] {
    var map: [[UInt8]: CGPDFObjectRef] = [:]
    var root: CGPDFDictionaryRef?
    var tree: CGPDFDictionaryRef?

    guard CGPDFDictionaryGetDictionary(catalog, "Names", &root), let root,
      CGPDFDictionaryGetDictionary(root, "Dests", &tree), let tree
    else { return map }

    var pending: [CGPDFDictionaryRef] = [tree]
    var visited = 0

    while let node = pending.popLast() {
      visited += 1

      guard visited <= PDFOutlineReader.maxTreeNodes else { break }

      var pairs: CGPDFArrayRef?

      if CGPDFDictionaryGetArray(node, "Names", &pairs), let pairs {
        var index = 0

        while index + 1 < CGPDFArrayGetCount(pairs) {
          guard map.count < PDFOutlineReader.maxNameEntries else { return map }

          var string: CGPDFStringRef?
          var value: CGPDFObjectRef?

          if CGPDFArrayGetString(pairs, index, &string), let string,
            let pointer = CGPDFStringGetBytePtr(string),
            CGPDFArrayGetObject(pairs, index + 1, &value), let value
          {
            let key = Array(
              UnsafeBufferPointer(start: pointer, count: CGPDFStringGetLength(string)))

            if map[key] == nil { map[key] = value }
          }

          index += 2
        }
      }

      var kids: CGPDFArrayRef?

      if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
        for position in 0..<CGPDFArrayGetCount(kids) {
          guard visited + pending.count < PDFOutlineReader.maxTreeNodes else { break }

          var kid: CGPDFDictionaryRef?

          if CGPDFArrayGetDictionary(kids, position, &kid), let kid { pending.append(kid) }
        }
      }
    }

    return map
  }
}
