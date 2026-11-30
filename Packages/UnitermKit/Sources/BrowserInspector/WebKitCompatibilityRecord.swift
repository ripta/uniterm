import Foundation
import WebKit

/// The smoke-test record the app ships. Each entry names one macOS build, WebKit version, CPU
/// architecture, and adapter revision, with a result and the prerequisites it checked for each
/// capability. A capability is available only when an entry matches the running build exactly and
/// its result there is a pass.
///
/// The record is read at startup from a bundled file. The parser accepts nothing it does not know.
/// An unknown format, an unknown field, a value of the wrong type, or a file past the size cap fails
/// the whole record, and every private capability stays off.
struct WebKitCompatibilityRecord: Equatable, Sendable {
  static let format = 0

  /// The largest record the parser reads.
  static let maxBytes = 256 * 1024
  static let maxEntries = 64
  static let maxText = 512

  enum Outcome: String, Equatable, Sendable {
    /// The smoke driver ran against real web views and the capability behaved.
    case pass

    /// The smoke driver ran and the capability did not behave.
    case fail

    /// No driver has exercised the capability. A name probe alone never makes a pass.
    case unproven
  }

  struct CapabilityResult: Equatable, Sendable {
    var outcome: Outcome

    /// The items the driver verified, as `PrivateCapability.prerequisites` lists them.
    var prerequisites: [String]
    var detail: String
  }

  struct Entry: Equatable, Sendable {
    var macOSBuild: String
    var webKitVersion: String
    var architecture: String
    var adapterRevision: String
    var recorded: String
    var capabilities: [String: CapabilityResult]

    func matchesBuild(_ build: Tuple) -> Bool {
      macOSBuild == build.macOSBuild && webKitVersion == build.webKitVersion
        && architecture == build.architecture
    }
  }

  /// The running build, as an entry names it.
  struct Tuple: Equatable, Sendable {
    var macOSBuild: String
    var webKitVersion: String
    var architecture: String

    static func current() -> Tuple {
      let build = InspectorBuild.current()

      return Tuple(
        macOSBuild: build.macOSBuild, webKitVersion: build.webKitVersion,
        architecture: AdapterRevision.architecture)
    }
  }

  enum Failure: Error, Equatable, CustomStringConvertible {
    case missing
    case tooLarge(Int)
    case notJSON
    case unknownFormat(String)
    case unknownField(String)
    case invalid(String)

    var description: String {
      switch self {
      case .missing: return "the record is not in the app bundle"
      case .tooLarge(let bytes): return "the record is \(bytes) bytes, past \(maxBytes)"
      case .notJSON: return "the record is not a JSON object"
      case .unknownFormat(let found): return "the record's format is \(found), not \(format)"
      case .unknownField(let path): return "the record has an unknown field \(path)"
      case .invalid(let why): return "the record is invalid: \(why)"
      }
    }
  }

  var entries: [Entry]

  // MARK: Parsing

  static func parse(_ data: Data) throws -> WebKitCompatibilityRecord {
    guard data.count <= maxBytes else { throw Failure.tooLarge(data.count) }

    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Failure.notJSON
    }

    try onlyKeys(root, ["format", "entries"], at: "$")

    guard let format = root["format"] as? NSNumber, format.intValue == Self.format,
      CFGetTypeID(format) != CFBooleanGetTypeID()
    else { throw Failure.unknownFormat(String(describing: root["format"] ?? "none")) }

    guard let raw = root["entries"] as? [Any] else { throw Failure.invalid("entries") }

    guard raw.count <= maxEntries else { throw Failure.invalid("more than \(maxEntries) entries") }

    var entries: [Entry] = []

    for (index, item) in raw.enumerated() {
      entries.append(try parseEntry(item, at: "entries[\(index)]"))
    }

    return WebKitCompatibilityRecord(entries: entries)
  }

  private static func parseEntry(_ item: Any, at path: String) throws -> Entry {
    guard let object = item as? [String: Any] else { throw Failure.invalid(path) }

    try onlyKeys(
      object,
      [
        "macOSBuild", "webKitVersion", "architecture", "adapterRevision", "recorded",
        "capabilities",
      ], at: path)

    guard let results = object["capabilities"] as? [String: Any] else {
      throw Failure.invalid("\(path).capabilities")
    }

    let known = Set(PrivateCapability.allCases.map(\.capabilityName))
    var capabilities: [String: CapabilityResult] = [:]

    for (name, value) in results {
      guard known.contains(name) else { throw Failure.unknownField("\(path).capabilities.\(name)") }

      capabilities[name] = try parseResult(value, at: "\(path).capabilities.\(name)")
    }

    return Entry(
      macOSBuild: try text(object, "macOSBuild", at: path),
      webKitVersion: try text(object, "webKitVersion", at: path),
      architecture: try text(object, "architecture", at: path),
      adapterRevision: try text(object, "adapterRevision", at: path),
      recorded: try text(object, "recorded", at: path), capabilities: capabilities)
  }

  private static func parseResult(_ value: Any, at path: String) throws -> CapabilityResult {
    guard let object = value as? [String: Any] else { throw Failure.invalid(path) }

    try onlyKeys(object, ["result", "prerequisites", "detail"], at: path)

    guard let outcome = Outcome(rawValue: try text(object, "result", at: path)) else {
      throw Failure.invalid("\(path).result")
    }

    guard let items = object["prerequisites"] as? [Any] else {
      throw Failure.invalid("\(path).prerequisites")
    }

    guard items.count <= 64 else { throw Failure.invalid("\(path).prerequisites is long") }

    let prerequisites = try items.map { item -> String in
      guard let text = item as? String, text.utf8.count <= maxText else {
        throw Failure.invalid("\(path).prerequisites")
      }

      return text
    }

    return CapabilityResult(
      outcome: outcome, prerequisites: prerequisites, detail: try text(object, "detail", at: path))
  }

  private static func onlyKeys(_ object: [String: Any], _ allowed: Set<String>, at path: String)
    throws
  {
    for key in object.keys where !allowed.contains(key) {
      throw Failure.unknownField("\(path).\(key)")
    }
  }

  private static func text(_ object: [String: Any], _ key: String, at path: String) throws
    -> String
  {
    guard let value = object[key] as? String, !(object[key] is NSNumber),
      value.utf8.count <= maxText
    else { throw Failure.invalid("\(path).\(key)") }

    return value
  }

  // MARK: Writing

  /// The file's text, with a fixed key order so a rerun that changes nothing changes no byte.
  func encoded() throws -> Data {
    var entries: [[String: Any]] = []

    for entry in self.entries {
      var capabilities: [String: Any] = [:]

      for (name, result) in entry.capabilities {
        capabilities[name] = [
          "result": result.outcome.rawValue, "prerequisites": result.prerequisites,
          "detail": result.detail,
        ]
      }

      entries.append([
        "macOSBuild": entry.macOSBuild, "webKitVersion": entry.webKitVersion,
        "architecture": entry.architecture, "adapterRevision": entry.adapterRevision,
        "recorded": entry.recorded, "capabilities": capabilities,
      ])
    }

    let object: [String: Any] = ["format": Self.format, "entries": entries]
    var data = try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

    data.append(0x0A)

    return data
  }

  /// Replaces the entry for the same build and revision, drops entries for an older adapter
  /// revision, and returns the revisions it dropped.
  @discardableResult
  mutating func record(_ entry: Entry, current revision: String) -> [String] {
    var dropped: [String] = []

    entries.removeAll { existing in
      if existing.adapterRevision != revision {
        dropped.append(
          "\(existing.macOSBuild) \(existing.architecture) \(existing.adapterRevision)")

        return true
      }

      return existing.macOSBuild == entry.macOSBuild
        && existing.webKitVersion == entry.webKitVersion
        && existing.architecture == entry.architecture
    }

    entries.append(entry)
    entries.sort { ($0.macOSBuild, $0.architecture) < ($1.macOSBuild, $1.architecture) }

    return dropped
  }

  // MARK: Loading

  static let resourceName = "webkit-compatibility.json"

  /// Reads the bundled record. A missing bundle, a missing file, and a bad file are each a
  /// `Failure`, never a trap, so a broken package turns the capabilities off instead of the app.
  static func bundled(searching directories: [URL] = BundledResource.searchDirectories()) -> Result<
    WebKitCompatibilityRecord, Failure
  > {
    switch BundledResource.read(resourceName, maxBytes: maxBytes, searching: directories) {
    case .failure(.missing): return .failure(.missing)
    case .failure(.tooLarge(let size)): return .failure(.tooLarge(size))
    case .failure(.unreadable): return .failure(.invalid("the record cannot be read"))

    case .success(let data):
      do { return .success(try parse(data)) } catch let failure as Failure {
        return .failure(failure)
      } catch { return .failure(.notJSON) }
    }
  }
}
