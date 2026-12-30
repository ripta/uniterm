import Foundation
import PathNames

/// Checks where a native controller's code can come from, before it runs.
///
/// dyld loads what an executable's load commands name. Every library a packaged Mach-O names must
/// be a system library or a packaged file, and every packaged library it names is checked the same
/// way. A search path outside the package and the system, an embedded dyld environment, or another
/// dynamic linker would let code the descriptor does not cover load first, so each is refused. An
/// entry whose boundary cannot be read is refused too, and is never run with a weaker guarantee.
///
/// It reads the load commands only. Code that calls dlopen at run time can still load anything
/// its own privileges allow, and no check of the file can stop that.
public enum MachOLoadCheck {
  /// The folders whose libraries count as the system's, as names. They are on the read-only system
  /// volume.
  static let systemFolders = ["/usr/lib", "/System/Library"].map { PathNames.keepingEmpty($0) }

  static let maxCommands = 4096

  /// The deepest chain of packaged libraries followed.
  static let maxDepth = 32

  /// The packaged files a check may reach: every listed path, and a read of one file's bytes. The
  /// read may check the bytes against their digest, so a library is judged on what the run loads.
  struct Packaged {
    let listed: Set<String>
    let read: (String) throws -> Data
  }

  /// Throws unless the entry and every packaged library it reaches load only packaged files and
  /// system libraries. `files` holds every packaged file's bytes by its packaged path.
  static func check(entry: String, files: [String: Data]) throws {
    try check(
      entry: entry, packaged: Packaged(listed: Set(files.keys), read: { files[$0] ?? Data() }))
  }

  /// The same check over a package that sits on disk. `listed` is every path the descriptor
  /// lists, so a library beside a system candidate is found without being read. `read` returns one
  /// listed file's bytes, and a library is read only when the check reaches it.
  public static func check(
    entry: String, listed: Set<String>, read: @escaping (String) throws -> Data
  ) throws {
    try check(entry: entry, packaged: Packaged(listed: listed, read: read))
  }

  static func check(entry: String, packaged: Packaged) throws {
    guard packaged.listed.contains(entry) else {
      throw ControllerPackageError.loadBoundary("the native entry \(entry) is not packaged")
    }

    var checked = Set<String>()

    try check(
      image: entry, bytes: try packaged.read(entry), executableFolder: folder(of: entry),
      inheritedRpaths: [], files: packaged, checked: &checked, depth: 0)
  }

  private static func check(
    image: String, bytes: Data, executableFolder: String, inheritedRpaths: [String],
    files: Packaged, checked: inout Set<String>, depth: Int
  ) throws {
    guard depth <= maxDepth else {
      throw ControllerPackageError.loadBoundary("\(image) loads libraries too deeply nested")
    }

    let commands = try loadCommands(of: bytes, image: image)
    var rpaths = inheritedRpaths

    for rpath in commands.rpaths {
      guard let resolved = resolve(rpath, image: image, executableFolder: executableFolder) else {
        throw ControllerPackageError.loadBoundary(
          "\(image) searches \(rpath) for libraries, which is outside the package and the system")
      }

      rpaths.append(resolved)
    }

    for library in commands.libraries {
      let candidates: [String]

      if let rest = rest(of: library, after: "@rpath") {
        candidates = rpaths.map { join($0, rest) }
      } else if let resolved = resolve(library, image: image, executableFolder: executableFolder) {
        candidates = [resolved]
      } else {
        throw ControllerPackageError.loadBoundary(
          "\(image) loads \(library), which is outside the package and the system")
      }

      let packagedCandidates = candidates.compactMap(packaged).filter(files.listed.contains)

      guard candidates.contains(where: isSystem) || !packagedCandidates.isEmpty else {
        throw ControllerPackageError.loadBoundary(
          "\(image) loads \(library), which the package does not hold")
      }

      // dyld takes the first candidate that exists, and a system path may not exist on this Mac,
      // so every packaged candidate is one dyld could load and is checked.
      for path in packagedCandidates {
        guard checked.insert(path).inserted else { continue }

        let library = try files.read(path)

        try check(
          image: path, bytes: library, executableFolder: executableFolder, inheritedRpaths: rpaths,
          files: files, checked: &checked, depth: depth + 1)
      }
    }
  }

  /// The first name of a resolved path that lies inside the package.
  private static let packageName = "@package"

  /// What follows the first name of `path` and its slash, when that name is `first`. The path is
  /// cut at the slash byte, so a mark that starts the next name stays with that name.
  private static func rest(of path: String, after first: String) -> String? {
    let names = PathNames.keepingEmpty(path)

    guard names.count > 1, names[0] == first else { return nil }

    return names.dropFirst().joined(separator: "/")
  }

  /// A packaged path is kept with a leading `@package/` while it is resolved, so it can never be
  /// mistaken for a path on disk.
  private static func resolved(inPackage parts: some Sequence<String>) -> String {
    packageName + "/" + parts.joined(separator: "/")
  }

  /// The path inside the package that a resolved path stands for, or nil for one on disk.
  private static func packaged(_ path: String) -> String? {
    rest(of: path, after: packageName)
  }

  /// A path below a system folder, with no `.` or `..` among its names.
  private static func isSystem(_ path: String) -> Bool {
    let names = PathNames.keepingEmpty(path)

    return systemFolders.contains { names.count > $0.count && names.starts(with: $0) }
      && !names.contains { $0 == ".." || $0 == "." }
  }

  private static func folder(of path: String) -> String {
    resolved(inPackage: PathNames.droppingEmpty(path).dropLast())
  }

  /// Resolves a load path against the package. Nil for a path that is neither the system's nor
  /// inside the package.
  private static func resolve(_ path: String, image: String, executableFolder: String) -> String? {
    if PathNames.isAbsolute(path) { return isSystem(path) ? path : nil }

    let base: String
    let below: String

    if let inside = rest(of: path, after: "@executable_path") {
      base = executableFolder
      below = inside
    } else if path == "@executable_path" {
      return executableFolder
    } else if let inside = rest(of: path, after: "@loader_path") {
      base = folder(of: image)
      below = inside
    } else if path == "@loader_path" {
      return folder(of: image)
    } else {
      return nil
    }

    return normalized(join(base, below))
  }

  private static func join(_ base: String, _ rest: String) -> String {
    PathNames.keepingEmpty(base).last == "" ? base + rest : base + "/" + rest
  }

  /// Folds `.` and `..` inside the package. Nil when the path climbs out of it.
  private static func normalized(_ path: String) -> String? {
    guard let inside = packaged(path) else { return isSystem(path) ? path : nil }

    var parts: [String] = []

    for part in PathNames.droppingEmpty(inside) {
      switch part {
      case ".": continue
      case "..":
        guard !parts.isEmpty else { return nil }

        parts.removeLast()
      default: parts.append(part)
      }
    }

    return resolved(inPackage: parts)
  }

  struct Commands {
    var libraries: [String] = []
    var rpaths: [String] = []
  }

  private static let fatMagic: UInt32 = 0xcafe_babe
  private static let fatMagic64: UInt32 = 0xcafe_babf
  private static let magic64: UInt32 = 0xfeed_facf

  /// The libraries and search paths of every slice. A fat file's slices are each read, since dyld
  /// may pick any of them.
  static func loadCommands(of bytes: Data, image: String) throws -> Commands {
    guard bytes.count >= 8 else { throw notMachO(image) }

    let magic = bytes.readBigEndian(at: 0)

    guard magic == fatMagic || magic == fatMagic64 else {
      return try thinCommands(bytes, image: image)
    }

    let count = Int(bytes.readBigEndian(at: 4))
    let entrySize = magic == fatMagic ? 20 : 32

    guard count > 0, count <= 16, 8 + count * entrySize <= bytes.count else {
      throw notMachO(image)
    }

    var all = Commands()

    for index in 0..<count {
      let entry = 8 + index * entrySize
      let offset: Int
      let size: Int

      if magic == fatMagic {
        offset = Int(bytes.readBigEndian(at: entry + 8))
        size = Int(bytes.readBigEndian(at: entry + 12))
      } else {
        offset = Int(bytes.readBigEndian64(at: entry + 8))
        size = Int(bytes.readBigEndian64(at: entry + 16))
      }

      guard offset >= 0, size > 0, offset <= bytes.count, size <= bytes.count - offset else {
        throw notMachO(image)
      }

      let slice = try thinCommands(bytes.subdata(in: offset..<offset + size), image: image)

      all.libraries += slice.libraries
      all.rpaths += slice.rpaths
    }

    return all
  }

  private static func thinCommands(_ bytes: Data, image: String) throws -> Commands {
    let headerSize = 32

    guard bytes.count >= headerSize, bytes.readLittleEndian(at: 0) == magic64 else {
      throw ControllerPackageError.loadBoundary(
        "\(image) is not a 64-bit Mach-O file, so what it loads cannot be checked")
    }

    let count = Int(bytes.readLittleEndian(at: 16))
    let size = Int(bytes.readLittleEndian(at: 20))

    guard count <= maxCommands, size <= bytes.count - headerSize else { throw notMachO(image) }

    var commands = Commands()
    var offset = headerSize
    let end = headerSize + size

    for _ in 0..<count {
      guard offset + 8 <= end else { throw notMachO(image) }

      let command = bytes.readLittleEndian(at: offset)
      let commandSize = Int(bytes.readLittleEndian(at: offset + 4))

      guard commandSize >= 8, commandSize <= end - offset else { throw notMachO(image) }

      let body = bytes.subdata(in: offset..<offset + commandSize)

      switch command {
      case 0xc, 0x8000_0018, 0x8000_001f, 0x20, 0x8000_0023:
        commands.libraries.append(try string(in: body, image: image))

      case 0x8000_001c:
        commands.rpaths.append(try string(in: body, image: image))

      case 0xe:
        let linker = try string(in: body, image: image)

        guard linker == "/usr/lib/dyld" else {
          throw ControllerPackageError.loadBoundary(
            "\(image) names the dynamic linker \(linker), not the system's")
        }

      case 0x27:
        throw ControllerPackageError.loadBoundary(
          "\(image) sets dyld environment variables of its own")

      default:
        break
      }

      offset += commandSize
    }

    return commands
  }

  /// The string a load command points at with the offset in its third word.
  private static func string(in body: Data, image: String) throws -> String {
    guard body.count >= 12 else { throw notMachO(image) }

    let offset = Int(body.readLittleEndian(at: 8))

    guard offset >= 12, offset < body.count else { throw notMachO(image) }

    let bytes = body[body.startIndex + offset..<body.endIndex].prefix { $0 != 0 }

    guard let text = String(validating: bytes, as: UTF8.self), !text.isEmpty else {
      throw notMachO(image)
    }

    return text
  }

  private static func notMachO(_ image: String) -> ControllerPackageError {
    .loadBoundary(
      "\(image) is not a Mach-O file uniterm can read, so what it loads cannot be checked")
  }
}

extension Data {
  fileprivate func readLittleEndian(at offset: Int) -> UInt32 {
    guard offset >= 0, offset + 4 <= count else { return 0 }

    return withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
      .littleEndian
  }

  fileprivate func readBigEndian(at offset: Int) -> UInt32 {
    guard offset >= 0, offset + 4 <= count else { return 0 }

    return UInt32(
      bigEndian: withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
  }

  fileprivate func readBigEndian64(at offset: Int) -> UInt64 {
    guard offset >= 0, offset + 8 <= count else { return 0 }

    return UInt64(
      bigEndian: withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) })
  }
}
