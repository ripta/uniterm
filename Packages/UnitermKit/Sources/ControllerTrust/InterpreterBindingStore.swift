import AtomicFile
import ControllerPackage
import Darwin
import Foundation

/// What picks one binding: a package's ID, its interpreter command, and its signing key. An
/// unsigned package has no key, so only an entry with no key matches it. Two packages that share an
/// ID but differ in command or key never share a binding.
public struct InterpreterBindingKey: Hashable, Sendable {
  public let packageID: String
  public let command: String
  public let keyFingerprint: String?

  public init(packageID: String, command: String, keyFingerprint: String?) {
    self.packageID = packageID
    self.command = command
    self.keyFingerprint = keyFingerprint
  }
}

/// The interpreter a user chose for one package, as an absolute path. It grants no power.
public struct InterpreterBinding: Hashable, Sendable {
  public let key: InterpreterBindingKey
  public let path: String

  public init(key: InterpreterBindingKey, path: String) {
    self.key = key
    self.path = path
  }
}

/// What a read of the binding file found.
public struct InterpreterBindingState: Sendable, Equatable {
  /// The bindings this build reads in full.
  public let bindings: [InterpreterBinding]

  /// False when this build must not write the file: it cannot tell its entries apart, it is newer,
  /// it is over its bound, or it cannot be reached. A pick then applies to one run only.
  public let writable: Bool

  /// Why the file is not used in full, for the user. Nil when it was read.
  public let notice: String?

  /// How many entries the file holds that this build cannot read. Each is kept as written.
  public let unreadable: Int

  public init(
    bindings: [InterpreterBinding], writable: Bool, notice: String?, unreadable: Int = 0
  ) {
    self.bindings = bindings
    self.writable = writable
    self.notice = notice
    self.unreadable = unreadable
  }
}

public enum InterpreterBindingStoreError: Error, Equatable, Sendable, CustomStringConvertible {
  case readOnly(String)
  case io(String)

  public var description: String {
    switch self {
    case .readOnly(let text), .io(let text): return text
    }
  }
}

/// The interpreter bindings, `interpreters.json`, beside the policy file and apart from it. Keeping
/// the pick apart from approvals keeps it through Allow Once, which stores no approval, through each
/// new version, and through a revoked approval.
///
/// The file follows the same rules as the policy file for what it cannot read. It is lenient
/// between entries and strict within one. An entry this build cannot read is kept byte for byte,
/// written back unchanged, and counted. A file this build cannot tell entries apart in, a newer
/// format, a file over its bound, or one that is not a regular file is never moved aside, never
/// written, and grants nothing. The user then picks an interpreter for one run, and the launch
/// prompt says it will not be kept.
///
/// Every read and every change takes an exclusive lock on the file's own lock, and each change
/// reads the file again under it, so a pick only ever touches its own key.
///
/// Calls block on the lock and the disk, so they belong off the main actor.
public struct InterpreterBindingStore: Sendable {
  public static let format = 0
  public static let maxBytes = 1 << 20

  public let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  public var fileURL: URL { directory.appendingPathComponent("interpreters.json") }
  private var lockURL: URL { directory.appendingPathComponent("interpreters.lock") }

  public func read() -> InterpreterBindingState {
    do {
      return try locked { try load().state }
    } catch {
      return Self.unusable("uniterm cannot read its interpreter bindings: \(error)")
    }
  }

  /// Replaces the bindings with what `change` makes of them. The file is read again under the lock
  /// first, so a change another instance made is kept. Every entry this build cannot read is
  /// written back unchanged. Nothing is written when the file is not writable.
  @discardableResult
  public func update(
    _ change: @Sendable ([InterpreterBinding]) -> [InterpreterBinding]
  ) throws(InterpreterBindingStoreError) -> [InterpreterBinding] {
    do {
      return try locked {
        let loaded = try load()

        guard loaded.state.writable else {
          throw InterpreterBindingStoreError.readOnly(
            loaded.state.notice ?? "uniterm cannot write its interpreter bindings")
        }

        let bindings = change(loaded.state.bindings)
        let encoded = Self.encode(
          bindings, kept: loaded.kept, members: loaded.members)

        guard encoded.count <= Self.maxBytes else {
          throw InterpreterBindingStoreError.io(
            "uniterm did not save the interpreter. \(fileURL.path) would pass \(Self.maxBytes) "
              + "bytes, which real bindings never reach, so the file looks damaged.")
        }

        do {
          try AtomicFile.write(encoded, to: fileURL)
        } catch {
          throw InterpreterBindingStoreError.io("\(error)")
        }

        return bindings
      }
    } catch let error as InterpreterBindingStoreError {
      throw error
    } catch {
      throw .io("\(error)")
    }
  }

  /// Sets the one binding for `binding`'s key and leaves every other key as it was.
  @discardableResult
  public func bind(_ binding: InterpreterBinding) throws(InterpreterBindingStoreError)
    -> [InterpreterBinding]
  {
    try update { bindings in
      bindings.filter { $0.key != binding.key } + [binding]
    }
  }

  /// Removes the one binding for `key` and leaves every other key as it was.
  @discardableResult
  public func remove(_ key: InterpreterBindingKey) throws(InterpreterBindingStoreError)
    -> [InterpreterBinding]
  {
    try update { bindings in bindings.filter { $0.key != key } }
  }

  // MARK: Reading

  private struct Loaded {
    var state: InterpreterBindingState
    var kept: [[UInt8]] = []
    var members: [(key: [UInt8], value: [UInt8])] = []
  }

  private static func unusable(_ notice: String) -> InterpreterBindingState {
    InterpreterBindingState(bindings: [], writable: false, notice: notice)
  }

  private func load() throws -> Loaded {
    let data: Data

    do {
      data = try readBounded()
    } catch CocoaError.fileReadNoSuchFile {
      return Loaded(state: InterpreterBindingState(bindings: [], writable: true, notice: nil))
    }

    guard data.count <= Self.maxBytes else {
      return Loaded(
        state: Self.unusable(
          "The interpreter binding file is over \(Self.maxBytes) bytes, so it looks damaged. It is "
            + "left as it is at \(fileURL.path), and an interpreter you pick applies to this run "
            + "only."))
    }

    let bytes = [UInt8](data)
    let members: [PolicyFileScanner.Member]

    do {
      members = try PolicyFileScanner.members(of: bytes)
    } catch {
      return Loaded(
        state: Self.unusable(
          "The interpreter binding file cannot be read (\(error)). It is left as it is at "
            + "\(fileURL.path), and an interpreter you pick applies to this run only."))
    }

    var named: [String: PolicyFileScanner.Member] = [:]
    var extra: [(key: [UInt8], value: [UInt8])] = []

    for member in members {
      guard
        case .string(let key)? = try? StrictJSONReader.parse(
          Data(bytes[member.key]), maxBytes: Self.maxBytes)
      else {
        return Loaded(state: Self.damaged(fileURL))
      }

      if key == "format" || key == "bindings" {
        guard named.updateValue(member, forKey: key) == nil else {
          return Loaded(state: Self.damaged(fileURL))
        }
      } else {
        extra.append((Array(bytes[member.key]), Array(bytes[member.value])))
      }
    }

    guard let formatMember = named["format"],
      case .integer(let number)? = try? StrictJSONReader.parse(
        Data(bytes[formatMember.value]), maxBytes: Self.maxBytes)
    else { return Loaded(state: Self.damaged(fileURL)) }

    guard number == Self.format else {
      return Loaded(
        state: Self.unusable(
          "A different uniterm wrote the interpreter binding file, in format \(number). This one "
            + "reads format \(Self.format) only. The file is left as it is, and an interpreter "
            + "you pick applies to this run only."))
    }

    guard let listMember = named["bindings"],
      let ranges = try? PolicyFileScanner.elements(of: listMember.value, in: bytes)
    else { return Loaded(state: Self.damaged(fileURL)) }

    var loaded = Loaded(state: InterpreterBindingState(bindings: [], writable: true, notice: nil))
    var bindings: [InterpreterBinding] = []
    var seen = Set<InterpreterBindingKey>()

    for range in ranges {
      let entry = Array(bytes[range])

      if let binding = try? Self.readBinding(entry), seen.insert(binding.key).inserted {
        bindings.append(binding)
      } else {
        loaded.kept.append(entry)
      }
    }

    loaded.members = extra
    loaded.state = InterpreterBindingState(
      bindings: bindings, writable: true,
      notice: loaded.kept.isEmpty
        ? nil
        : "The interpreter binding file holds \(loaded.kept.count) entries this uniterm cannot "
          + "read. They are kept as they are.",
      unreadable: loaded.kept.count)

    return loaded
  }

  private static func damaged(_ url: URL) -> InterpreterBindingState {
    unusable(
      "The interpreter binding file cannot be read. It is left as it is at \(url.path), and an "
        + "interpreter you pick applies to this run only.")
  }

  private static func readBinding(_ bytes: [UInt8]) throws -> InterpreterBinding {
    let value = try StrictJSONReader.parse(Data(bytes), maxBytes: maxBytes)
    let fields = try value.members(
      of: "a binding", required: ["id", "command", "key", "path"])
    let id = try fields["id"]!.string("a binding's id")
    let command = try fields["command"]!.string("a binding's command")
    let path = try fields["path"]!.string("a binding's path")
    var fingerprint: String?

    switch fields["key"]! {
    case .null:
      fingerprint = nil

    case .string(let text):
      guard text.utf8.count == 64, Data(hex: text) != nil, text == text.lowercased() else {
        throw ControllerPackageError.malformed("a binding's key is not a fingerprint")
      }

      fingerprint = text

    default:
      throw ControllerPackageError.malformed("a binding's key must be a string or null")
    }

    guard ControllerDescriptor.isValidID(id), InterpreterEntry.isCommand(command),
      InterpreterEntry.isPath(path)
    else { throw ControllerPackageError.malformed("a binding names an id, command, or path") }

    return InterpreterBinding(
      key: InterpreterBindingKey(packageID: id, command: command, keyFingerprint: fingerprint),
      path: path)
  }

  // MARK: Writing

  private static func encode(
    _ bindings: [InterpreterBinding], kept: [[UInt8]],
    members: [(key: [UInt8], value: [UInt8])]
  ) -> Data {
    var entries: [[UInt8]] = []

    for binding in bindings.sorted(by: {
      ($0.key.packageID, $0.key.command, $0.key.keyFingerprint ?? "")
        < ($1.key.packageID, $1.key.command, $1.key.keyFingerprint ?? "")
    }) {
      var object: [String: Any] = [
        "id": binding.key.packageID, "command": binding.key.command, "path": binding.path,
        "key": NSNull(),
      ]

      if let fingerprint = binding.key.keyFingerprint { object["key"] = fingerprint }

      let data =
        (try? JSONSerialization.data(
          withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()

      entries.append([UInt8](data))
    }

    entries.append(contentsOf: kept)

    var out: [UInt8] = Array("{\n  \"bindings\": [".utf8)

    for (index, entry) in entries.enumerated() {
      out.append(contentsOf: Array((index == 0 ? "\n    " : ",\n    ").utf8))
      out.append(contentsOf: entry)
    }

    out.append(contentsOf: Array((entries.isEmpty ? "]" : "\n  ]").utf8))

    for member in members {
      out.append(contentsOf: Array(",\n  ".utf8))
      out.append(contentsOf: member.key)
      out.append(contentsOf: Array(": ".utf8))
      out.append(contentsOf: member.value)
    }

    out.append(contentsOf: Array(",\n  \"format\": \(format)\n}\n".utf8))

    return Data(out)
  }

  /// Reads at most one byte past the bound, so a huge file is refused without reading it all. Only
  /// a regular file is read, and the open never waits.
  private func readBounded() throws -> Data {
    let descriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)

    guard descriptor >= 0 else {
      if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }

      throw InterpreterBindingStoreError.io(
        "cannot open \(fileURL.path): \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw InterpreterBindingStoreError.io("\(fileURL.path) is not a regular file")
    }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while data.count <= Self.maxBytes {
      let count = Darwin.read(descriptor, &buffer, buffer.count)

      if count < 0, errno == EINTR { continue }

      guard count >= 0 else {
        throw InterpreterBindingStoreError.io(
          "cannot read \(fileURL.path): \(String(cString: strerror(errno)))")
      }

      if count == 0 { break }

      data.append(contentsOf: buffer[0..<count])
    }

    return data
  }

  // MARK: Lock

  private func locked<T>(_ body: () throws -> T) throws -> T {
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      throw InterpreterBindingStoreError.io("cannot make \(directory.path): \(error)")
    }

    let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)

    guard descriptor >= 0 else {
      throw InterpreterBindingStoreError.io(
        "cannot open \(lockURL.path): \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    while flock(descriptor, LOCK_EX) != 0 {
      guard errno == EINTR else {
        throw InterpreterBindingStoreError.io(
          "cannot lock \(lockURL.path): \(String(cString: strerror(errno)))")
      }
    }

    defer { flock(descriptor, LOCK_UN) }

    return try body()
  }
}
