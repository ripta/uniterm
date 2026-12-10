import Foundation
import ListWire

/// What the catalog keeps about the filter text an EasyList-style source came from. The source's
/// own hash, byte count, and rule count describe the converted rules, which are the accepted
/// version. This record names the text those rules came from.
///
/// `problem` is set when a newer text was refused or could not be converted. The accepted rules
/// then stay in force, and the manager says why the update did not take.
public struct ContentBlockingConversion: Equatable, Sendable {
  /// The kind of an entry that holds an EasyList import.
  public static let importKind = "easylist"

  /// The kind of an entry that holds an EasyList subscription.
  public static let subscriptionKind = "easylist-subscription"

  /// The SHA-256 of the accepted text, in lowercase hexadecimal.
  public var textHash: String
  public var textBytes: Int

  /// The converter revision that made the accepted rules from the text.
  public var converter: Int

  /// When a conversion last ran for this source, in seconds since 1970.
  public var attempted: Int

  public var problem: String?

  public init(
    textHash: String, textBytes: Int, converter: Int, attempted: Int, problem: String? = nil
  ) {
    self.textHash = textHash
    self.textBytes = textBytes
    self.converter = converter
    self.attempted = attempted
    self.problem = problem
  }

  static let keys: Set<String> = ["attempted", "converter", "problem", "textBytes", "textHash"]

  var dictionary: [String: Any] {
    [
      "attempted": attempted, "converter": converter, "problem": problem ?? NSNull(),
      "textBytes": textBytes, "textHash": textHash,
    ]
  }

  /// Reads the record. A field outside its bound refuses the whole entry.
  init?(entry: Any?) {
    guard let entry = entry as? [String: Any], Set(entry.keys) == Self.keys,
      let hash = entry["textHash"] as? String, hash.count == 64,
      hash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
      let bytes = entry["textBytes"] as? Int,
      (1...ContentBlockingBounds.maxListBytes).contains(bytes),
      let converter = entry["converter"] as? Int, (0...Int(UInt16.max)).contains(converter),
      let attempted = entry["attempted"] as? Int, attempted >= 0,
      let problem = entry["problem"]
    else { return nil }

    let message: String?

    if problem is NSNull {
      message = nil
    } else if let found = problem as? String, found.count <= ContentBlockingBounds.maxErrorLength {
      message = found
    } else {
      return nil
    }

    self.init(
      textHash: hash, textBytes: bytes, converter: converter, attempted: attempted,
      problem: message)
  }
}

/// What the browser takes a body to be before it reads it as a list.
public enum ContentBlockingFormat: Equatable, Sendable {
  /// A WebKit rule list.
  case webKitJSON

  /// An EasyList-style filter list.
  case filterText

  /// How many bytes at the start of a body the checks look at for a binary file.
  static let binaryProbeBytes = 4096

  /// How many lines at the start of a text a subscription searches for a sign of a filter list.
  static let signLines = 64

  /// Tells which format `data` is, or why it is neither. A byte order mark is ignored. A `[`
  /// followed by a letter opens text, since a filter list may start with a `[Adblock Plus 2.0]`
  /// header. Any other `[` opens JSON, so a malformed JSON list gets the JSON checks' own message.
  /// A subscription must also show a sign of a filter list, so a server's error page that happens
  /// to be text never converts.
  public static func detect(
    _ data: Data, forSubscription: Bool
  ) throws(ContentBlockingError) -> ContentBlockingFormat {
    guard !data.isEmpty else { throw .empty }

    guard data.count <= ContentBlockingBounds.maxListBytes else {
      throw .tooLarge(bytes: data.count)
    }

    var bytes = [UInt8](data.prefix(Self.binaryProbeBytes + 3))

    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }

    guard !bytes.prefix(Self.binaryProbeBytes).contains(0) else {
      throw .notAFilterList("This is a binary file, not a list.")
    }

    let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
    let significant = bytes.filter { !space.contains($0) }

    guard let first = significant.first else { return .webKitJSON }

    if first == UInt8(ascii: "<") {
      throw .notAFilterList("This is a web page, not a list.")
    }

    if first == UInt8(ascii: "[") {
      let second = significant.dropFirst().first

      if second.map({ ($0 | 0x20) >= UInt8(ascii: "a") && ($0 | 0x20) <= UInt8(ascii: "z") })
        != true
      {
        return .webKitJSON
      }
    } else if first == UInt8(ascii: "{") {
      return .webKitJSON
    }

    if forSubscription, !showsSignOfFilterList(data) {
      throw .notAFilterList(
        "The text has no [Adblock header and no ! comment line, so it is not a filter list.")
    }

    return .filterText
  }

  private static func showsSignOfFilterList(_ data: Data) -> Bool {
    var text = String(decoding: data.prefix(64 * 1024), as: UTF8.self)

    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

    for line in text.split(
      omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }
    ).prefix(signLines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if trimmed.hasPrefix("!") || trimmed.lowercased().hasPrefix("[adblock") { return true }
    }

    return false
  }
}

/// A list converted to WebKit rules, and what the conversion left out.
public struct ContentBlockingConverted: Sendable {
  public let json: Data
  public let summary: ConversionSummary

  public init(json: Data, summary: ConversionSummary) {
    self.json = json
    self.summary = summary
  }
}

/// Why a conversion gave no rules. `summary` is there when the converter got far enough to count
/// what it read, and the manager shows its lines beside the text.
public struct ContentBlockingConversionFailure: Error, Equatable, Sendable {
  public let message: String
  public let summary: ConversionSummary?

  public init(message: String, summary: ConversionSummary? = nil) {
    self.message = message
    self.summary = summary
  }
}

/// Converts filter text to WebKit rules. The live one runs a sandboxed helper. A test supplies its
/// own.
public protocol ContentBlockingConverting: Sendable {
  func convert(_ text: Data) async throws(ContentBlockingConversionFailure)
    -> ContentBlockingConverted
}
