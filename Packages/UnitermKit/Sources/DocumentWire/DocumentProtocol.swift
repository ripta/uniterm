import Foundation
@_exported import HelperWire

/// What the protocol version and its sizes mean for both sides. A mismatch is refused before any
/// document moves.
public enum DocumentProtocol {
  /// The app's own pairing with the helper in its bundle, and no program's contract. The page
  /// request moved it from 1 to 2, and the page-index request from 2 to 3, so a helper left over
  /// from an older build reads as a mismatch and not as a crash on a message it does not know.
  public static let version: UInt16 = 3

  /// The descriptor the helper finds its end of the socketpair on.
  public static let socketDescriptor: Int32 = HelperChannel.socketDescriptor

  /// What the pane tells the user when the two sides disagree.
  public static let mismatchText =
    "The document reader and uniterm come from different versions. Relaunch uniterm."

  /// The largest body a message other than the archive and an image may carry.
  public static let maxControlBody = 64 * 1024

  /// The most bytes the archived attributed string may declare. The app checks this before it
  /// allocates the body.
  public static let maxArchiveBytes = 32 << 20

  /// The most pixels one image may carry. Every image crosses as raw pixels in one fixed format:
  /// four bytes each, red, green, blue, and alpha, with alpha premultiplied, in sRGB.
  public static let maxImagePixels = 16_000_000
  public static let bytesPerPixel = 4

  /// The most pixels all of one reply's images may carry together.
  public static let maxTotalPixels = 64_000_000

  /// The most images one reply may carry.
  public static let maxImages = 64

  public static let maxMessageBytes = 512

  /// The most pages a request may name. A page number is a count from 1.
  public static let maxPage = 1_000_000

  /// The most pages a page index may report. A PDF past it is refused by name, since a title for
  /// each page must fit one frame of this wire and of ScriptWire.
  public static let maxIndexPages = 5_000

  /// The longest outline title the helper reports, in UTF-8 bytes. A longer one is cut on a
  /// scalar boundary, never refused.
  public static let maxOutlineTitleBytes = 240

  /// The most bytes the titles of one index may hold, counted as 6 bytes of framing and the
  /// title's bytes for each. It leaves room in a 64 KiB frame for the index's own header, on this
  /// wire and on ScriptWire.
  public static let maxOutlineBytes = 60_000

  /// What one title costs against `maxOutlineBytes`, beyond its own bytes.
  public static let outlineEntryOverhead = 6
}

/// The reader to use. The app picks it from the file type, and the helper never guesses it from
/// the bytes, so a file is never read as HTML.
public enum DocumentKind: UInt8, Sendable, Equatable, CaseIterable {
  case rtf = 1
  case word97 = 2
  case wordXML = 3
}

/// Why a decode did not produce a document.
public enum DocumentFailureKind: UInt8, Sendable, Equatable {
  /// The file is damaged or the reader could not make a document of it.
  case unreadable = 1

  /// The document is past a limit the helper keeps.
  case limit = 2

  /// The helper has no descriptor for the request.
  case noSource = 3
}

/// A request from the app. Each case is one framed message.
public enum DocumentAppMessage: Equatable, Sendable {
  case hello(version: UInt16)

  /// Reads the file whose descriptor travels beside this message in the same send.
  case decode(request: UInt32, kind: DocumentKind)

  case ping(nonce: UInt32)

  /// Draws one page of the PDF whose descriptor travels beside this message in the same send. The
  /// page counts from 1. The reply is one image that fits inside `width` by `height` pixels.
  case drawPage(request: UInt32, page: UInt32, width: UInt32, height: UInt32)

  /// Reads the page count and the outline titles of the PDF whose descriptor travels beside this
  /// message in the same send. The helper never reads the file's pages as pixels for it.
  case pageIndex(request: UInt32)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .decode: return 2
    case .ping: return 3
    case .drawPage: return 4
    case .pageIndex: return 5
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version): body.put(version)

    case .decode(let request, let kind):
      body.put(request)
      body.put(kind.rawValue)

    case .ping(let nonce): body.put(nonce)

    case .drawPage(let request, let page, let width, let height):
      body.put(request)
      body.put(page)
      body.put(width)
      body.put(height)

    case .pageIndex(let request): body.put(request)
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  public static func decode(type: UInt8, body: Data) throws -> DocumentAppMessage {
    var reader = ByteReader(body)
    let message: DocumentAppMessage

    switch type {
    case 1: message = .hello(version: try reader.u16())

    case 2:
      let request = try reader.u32()

      guard let kind = DocumentKind(rawValue: try reader.u8()) else {
        throw WireError.badValue("an unknown document kind")
      }

      message = .decode(request: request, kind: kind)

    case 3: message = .ping(nonce: try reader.u32())

    case 4:
      let request = try reader.u32()
      let page = try reader.u32()
      let width = try reader.u32()
      let height = try reader.u32()

      guard page >= 1, Int(page) <= DocumentProtocol.maxPage else {
        throw WireError.badValue("a page that does not count from 1")
      }

      guard width > 0, height > 0,
        UInt64(width) * UInt64(height) <= UInt64(DocumentProtocol.maxImagePixels)
      else { throw WireError.badValue("a page box with impossible dimensions") }

      message = .drawPage(request: request, page: page, width: width, height: height)

    case 5: message = .pageIndex(request: try reader.u32())

    default: throw WireError.unknownType(type)
    }

    try reader.finished()

    return message
  }
}

/// A message from the helper. The app validates each one and trusts none of them.
public enum DocumentHelperMessage: Equatable, Sendable {
  case hello(version: UInt16)

  /// The archived attributed string, and how many images follow it. Each image replaces one
  /// attachment, in the order the attachments appear in the text.
  case archive(request: UInt32, imageCount: UInt16, bytes: Data)

  /// Raw pixels in the fixed format. The count must be `width * height * 4`.
  case image(request: UInt32, index: UInt16, width: UInt32, height: UInt32, pixels: Data)

  /// The last message of a successful reply.
  case done(request: UInt32)

  case failure(request: UInt32, kind: DocumentFailureKind, text: String)
  case pong(nonce: UInt32)

  /// The page count of a PDF and the first outline title of each page that has one, in page
  /// order. The last message of a successful reply is `done`.
  case pageIndex(request: UInt32, pageCount: UInt32, titles: [OutlineTitle])

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .archive: return 2
    case .image: return 3
    case .done: return 4
    case .failure: return 5
    case .pong: return 6
    case .pageIndex: return 7
    }
  }

  public func frame() -> Data {
    FrameHeader.frame(type: wireType, body: body())
  }

  private func body() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version): body.put(version)

    case .archive(let request, let count, let bytes):
      body.put(request)
      body.put(count)
      body.put(raw: bytes)

    case .image(let request, let index, let width, let height, let pixels):
      body.put(request)
      body.put(index)
      body.put(width)
      body.put(height)
      body.put(raw: pixels)

    case .done(let request): body.put(request)

    case .failure(let request, let kind, let text):
      body.put(request)
      body.put(kind.rawValue)
      body.put(string: text, limit: DocumentProtocol.maxMessageBytes)

    case .pong(let nonce): body.put(nonce)

    case .pageIndex(let request, let count, let titles):
      body.put(request)
      body.put(count)
      body.put(UInt32(titles.count))

      for entry in titles {
        body.put(UInt32(clamping: entry.page))
        body.put(string: entry.title, limit: DocumentProtocol.maxOutlineTitleBytes)
      }
    }

    return body.bytes
  }

  /// A reply with a big payload as a prefix and the payload, for a sender that writes them without
  /// joining them. The frame's length covers both parts.
  public func parts() -> (prefix: Data, trailer: Data)? {
    switch self {
    case .archive(let request, let count, let bytes):
      return Self.split(
        type: wireType,
        fields: {
          $0.put(request)
          $0.put(count)
        }, trailer: bytes)

    case .image(let request, let index, let width, let height, let pixels):
      return Self.split(
        type: wireType,
        fields: {
          $0.put(request)
          $0.put(index)
          $0.put(width)
          $0.put(height)
        }, trailer: pixels)

    default:
      return nil
    }
  }

  private static func split(
    type: UInt8, fields: (inout ByteWriter) -> Void, trailer: Data
  ) -> (Data, Data) {
    var head = ByteWriter()
    fields(&head)

    var length = ByteWriter()
    length.put(UInt32(truncatingIfNeeded: head.bytes.count + trailer.count))

    var prefix = Data([type])
    prefix.append(length.bytes)
    prefix.append(head.bytes)

    return (prefix, trailer)
  }

  /// The most body bytes a message of `type` may declare. The reader checks this before it
  /// allocates the body.
  public static func bodyLimit(type: UInt8) -> Int {
    switch type {
    case 2: return DocumentProtocol.maxArchiveBytes + 64
    case 3: return DocumentProtocol.maxImagePixels * DocumentProtocol.bytesPerPixel + 64
    default: return DocumentProtocol.maxControlBody
    }
  }

  public static func decode(type: UInt8, body: Data) throws -> DocumentHelperMessage {
    var reader = ByteReader(body)

    switch type {
    case 1:
      let version = try reader.u16()
      try reader.finished()

      return .hello(version: version)

    case 2:
      let request = try reader.u32()
      let count = try reader.u16()

      return .archive(request: request, imageCount: count, bytes: reader.rest())

    case 3:
      let request = try reader.u32()
      let index = try reader.u16()
      let width = try reader.u32()
      let height = try reader.u32()

      return .image(
        request: request, index: index, width: width, height: height, pixels: reader.rest())

    case 4:
      let request = try reader.u32()
      try reader.finished()

      return .done(request: request)

    case 5:
      let request = try reader.u32()

      guard let kind = DocumentFailureKind(rawValue: try reader.u8()) else {
        throw WireError.badValue("an unknown failure kind")
      }

      let text = try reader.string(limit: DocumentProtocol.maxMessageBytes)
      try reader.finished()

      return .failure(request: request, kind: kind, text: text)

    case 6:
      let nonce = try reader.u32()
      try reader.finished()

      return .pong(nonce: nonce)

    case 7:
      let request = try reader.u32()
      let pageCount = try reader.u32()
      let count = Int(try reader.u32())

      guard count <= DocumentProtocol.maxIndexPages else {
        throw WireError.tooLong(declared: count, limit: DocumentProtocol.maxIndexPages)
      }

      var titles: [OutlineTitle] = []

      for _ in 0..<count {
        let page = Int(try reader.u32())
        let title = try reader.string(limit: DocumentProtocol.maxOutlineTitleBytes)

        titles.append(OutlineTitle(page: page, title: title))
      }

      try reader.finished()

      return .pageIndex(request: request, pageCount: pageCount, titles: titles)

    default:
      throw WireError.unknownType(type)
    }
  }

  /// What the app checks of the helper's hello.
  public static func validateHello(_ message: DocumentHelperMessage) throws {
    guard case .hello(let version) = message else {
      throw WireError.badValue("the helper did not start with a hello")
    }

    guard version == DocumentProtocol.version else {
      throw WireError.versionMismatch(found: version, expected: DocumentProtocol.version)
    }
  }
}
