import AppletKit
import AtomicFile
import Foundation

/// Lists every saved description of one applet type across the layout folder: the current layout
/// file and every kept-aside copy, under either name a build has given them.
///
/// It serves a tidy that removes an applet's files beside the layout. Such a tidy must never
/// remove a file some layout on disk still names, so the scan answers incomplete whenever it cannot
/// be sure it saw every description of the type. That covers a file it cannot read, a file that is
/// not JSON, a file from a newer build, and a folder it cannot list. It also covers a window, a
/// node, or a description with a member this build does not know, since a reader keeps those as
/// bytes and a newer build may hold descriptions inside them. A node of a kind it does not know, a
/// pane with no readable type, and a top-level member it does not know count the same way.
///
/// It walks the files as raw JSON. It reads only each pane's type, and decodes the version and
/// payload of a description of the asked type alone, so another applet's payload, however large,
/// is never decoded. Each file is checked as JSON by the system parser first, as the layout codec
/// checks it, since the raw walk assumes valid JSON.
public enum LayoutDescriptionScan {
  #if DEBUG
    private static let state = NSLock()
    nonisolated(unsafe) private static var decoded = 0

    /// How many payloads the scan decoded since the last `resetPayloadDecodes`.
    package static var payloadDecodes: Int {
      state.lock()
      defer { state.unlock() }

      return decoded
    }

    package static func resetPayloadDecodes() {
      state.lock()
      decoded = 0
      state.unlock()
    }
  #endif

  private static func notePayloadDecode() {
    #if DEBUG
      state.lock()
      decoded += 1
      state.unlock()
    #endif
  }

  /// Why the scan stopped. It never leaves this type.
  private struct Stop: Error {
    let reason: String
  }

  /// How much a scan may read: its files and their bytes together.
  public struct Limit: Sendable, Equatable {
    public let maxFiles: Int
    public let maxBytes: Int

    public init(maxFiles: Int, maxBytes: Int) {
      self.maxFiles = maxFiles
      self.maxBytes = maxBytes
    }

    /// The bound a quit's scan keeps, since it runs on the main thread. Kept-aside copies are never
    /// deleted, so without it the quit would wait on a read that grows for good. Past it the quit
    /// reads nothing, and the launch's scan, off the main thread, does the full work.
    public static let quit = Limit(maxFiles: 64, maxBytes: 32 << 20)
  }

  /// Every description of `type` in the folder's layout files, or why they could not all be read.
  ///
  /// With a limit, the files' count and sizes are checked before any is read, and a folder past
  /// the limit answers incomplete having read none. `shouldStop` is asked before each file, and a
  /// stop answers incomplete.
  public static func scan(
    directory: URL, type: String, migrations: LayoutMigrations = .standard, limit: Limit? = nil,
    shouldStop: () -> Bool = { false }
  ) -> AppletDescriptionScan {
    let current = directory.appendingPathComponent("layout.json")
    var files: [URL] = []

    do {
      if FileManager.default.fileExists(atPath: current.path) { files.append(current) }

      files += try KeptCopies(directory: directory, base: "layout").allCopies()
    } catch {
      return .incomplete("the layout folder could not be listed: \(error.localizedDescription)")
    }

    if let limit, let reason = exceeds(limit, files) { return .incomplete(reason) }

    var found: [SavedDescriptionPayload] = []

    for file in files {
      guard !shouldStop() else { return .incomplete("the scan was stopped") }

      do {
        let data: Data

        do {
          data = try Data(contentsOf: file)
        } catch {
          throw Stop(reason: "could not be read: \(error.localizedDescription)")
        }

        found += try descriptions(in: data, type: type, migrations: migrations)
      } catch let stop as Stop {
        return .incomplete("\(file.lastPathComponent) \(stop.reason)")
      } catch {
        return .incomplete("\(file.lastPathComponent) could not be walked: \(error)")
      }
    }

    return .complete(found)
  }

  /// Why `files` pass `limit`, or nil when they fit. A file whose size cannot be read counts as
  /// past it.
  private static func exceeds(_ limit: Limit, _ files: [URL]) -> String? {
    guard files.count <= limit.maxFiles else {
      return
        "the folder holds \(files.count) layout files, past the \(limit.maxFiles) this scan reads"
    }

    var total = 0

    for file in files {
      guard
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size]
          as? Int
      else { return "the size of \(file.lastPathComponent) could not be read" }

      total += size

      guard total <= limit.maxBytes else {
        return "the layout files pass the \(limit.maxBytes) bytes this scan reads"
      }
    }

    return nil
  }

  /// The descriptions of `type` in one layout document.
  static func descriptions(in data: Data, type: String, migrations: LayoutMigrations) throws
    -> [SavedDescriptionPayload]
  {
    do {
      _ = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
      throw Stop(reason: "is not JSON")
    }

    guard let version = try RawJSON(data).member("version")?.integer else {
      throw Stop(reason: "has no version")
    }

    guard version <= LayoutCodec.currentVersion else {
      throw Stop(reason: "comes from a newer build, at schema version \(version)")
    }

    guard version >= 1 else { throw Stop(reason: "has the schema version \(version)") }

    let upgraded: Data

    do {
      upgraded = try migrations.upgrade(data, from: version, to: LayoutCodec.currentVersion)
    } catch {
      throw Stop(reason: "could not be upgraded: \(error)")
    }

    let top = try members(of: RawJSON(upgraded), known: "file", what: "the file")

    guard let windows = top["windows"] else { throw Stop(reason: "has no windows list") }

    var found: [SavedDescriptionPayload] = []

    for window in try elements(of: windows, what: "the windows list") {
      let members = try members(of: window, known: "window", what: "a window")

      guard let tree = members["tree"] else { throw Stop(reason: "has a window with no tree") }

      try walk(tree, type: type, into: &found)
    }

    return found
  }

  private static func walk(
    _ node: RawJSON, type: String, into found: inout [SavedDescriptionPayload]
  )
    throws
  {
    let all = try rawMembers(of: node, what: "a node")

    guard let kind = all.last(where: { $0.key == "kind" })?.value.text else {
      throw Stop(reason: "has a node with no kind")
    }

    guard LayoutCodec.nodeKinds.contains(kind) else {
      throw Stop(reason: "has a node of the kind \"\(kind)\", which this build does not know")
    }

    let members = try checked(all, known: kind, what: "a \(kind)")

    switch kind {
    case "pane":
      guard let applet = members["applet"] else { throw Stop(reason: "has a pane with no applet") }

      if let payload = try description(applet, type: type) { found.append(payload) }

    case "group":
      guard let inner = members["node"] else { throw Stop(reason: "has a group with no node") }

      try walk(inner, type: type, into: &found)

    default:
      guard let children = members["children"] else {
        throw Stop(reason: "has a split with no children")
      }

      for child in try elements(of: children, what: "a split's children") {
        let entry = try self.members(of: child, known: "child", what: "a split's child")

        guard let inner = entry["node"] else { throw Stop(reason: "has a child with no node") }

        try walk(inner, type: type, into: &found)
      }
    }
  }

  /// A pane's description when it is of `type`, or nil for another type. Its payload is decoded
  /// only then.
  private static func description(_ raw: RawJSON, type: String) throws
    -> SavedDescriptionPayload?
  {
    let members = try members(of: raw, known: "description", what: "a description")

    guard let found = members["type"]?.text else {
      throw Stop(reason: "has a pane whose type cannot be read")
    }

    guard found == type else { return nil }

    guard let version = members["version"]?.integer else {
      throw Stop(reason: "has a \(type) description with no version")
    }

    guard let payloadBytes = members["payload"]?.bytes else {
      throw Stop(reason: "has a \(type) description with no payload")
    }

    notePayloadDecode()

    guard let payload = try? JSONDecoder().decode(JSONValue.self, from: payloadBytes) else {
      throw Stop(reason: "has a \(type) description whose payload cannot be read")
    }

    return SavedDescriptionPayload(version: version, payload: payload)
  }

  private static func rawMembers(of raw: RawJSON, what: String) throws
    -> [(key: String, value: RawJSON)]
  {
    do {
      return try raw.members()
    } catch {
      throw Stop(reason: "has \(what) that is not an object")
    }
  }

  private static func members(of raw: RawJSON, known object: String, what: String) throws
    -> [String: RawJSON]
  {
    try checked(rawMembers(of: raw, what: what), known: object, what: what)
  }

  /// The members of an object the version rule pins, the last of a repeated key winning. A member
  /// outside its list stops the scan, since a reader keeps such an object as bytes.
  private static func checked(
    _ members: [(key: String, value: RawJSON)], known object: String, what: String
  ) throws -> [String: RawJSON] {
    let known = LayoutCodec.knownMembers[object] ?? []

    if let unknown = members.first(where: { !known.contains($0.key) }) {
      throw Stop(
        reason: "has \(what) with the member \"\(unknown.key)\", which this build keeps unread")
    }

    return Dictionary(members.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
  }

  private static func elements(of raw: RawJSON, what: String) throws -> [RawJSON] {
    do {
      return try raw.elements()
    } catch {
      throw Stop(reason: "has \(what) that is not a list")
    }
  }
}
