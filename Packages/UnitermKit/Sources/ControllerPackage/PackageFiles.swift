import CryptoKit
import Darwin
import Foundation
import PathNames
import SourceAccess

/// Reads a package folder through one opened directory descriptor, a component at a time, without
/// following a link. The command reads a package it sends, the signer checks one in place, and a
/// finished snapshot is read back through the same code, so all of them refuse the same things.
enum PackageFiles {
  /// The most entries a package's folders may hold, files and folders together.
  static let maxEntries = 4096

  static func openDirectory(_ path: String, what: String) throws -> Int32 {
    let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

    guard descriptor >= 0 else {
      throw ControllerPackageError.io("cannot open \(what): \(errnoText())")
    }

    return descriptor
  }

  /// Opens a file by its packaged path, one component at a time, split at the slash byte. No
  /// component may be a link, and the file must be a plain file. A FIFO or a device never blocks
  /// the open.
  ///
  /// A path that holds no name is refused.
  static func openFile(_ path: String, in root: Int32) throws -> Int32 {
    var components = PathNames.droppingEmpty(path)

    guard let name = components.popLast() else {
      throw ControllerPackageError.contents("\"\(path)\" names no file")
    }

    var directory = root
    var opened: [Int32] = []

    defer { for descriptor in opened { close(descriptor) } }

    for component in components {
      let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

      guard next >= 0 else { throw refusal(path, errno) }

      opened.append(next)
      directory = next
    }

    let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

    guard file >= 0 else { throw refusal(path, errno) }

    var info = stat()

    guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      close(file)

      throw ControllerPackageError.contents("\(path) is not a plain file")
    }

    return file
  }

  static func refusal(_ path: String, _ code: Int32) -> ControllerPackageError {
    switch code {
    case ENOENT: return .contents("\(path) is listed in controller.json and is missing")
    case ELOOP, ENOTDIR:
      return .contents("\(path) passes through a link, which a package may not hold")
    default: return .io("cannot open \(path): \(String(cString: strerror(code)))")
    }
  }

  static func readFile(_ path: String, in root: Int32, limit: Int) throws -> Data {
    let file = try openFile(path, in: root)

    defer { close(file) }

    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while true {
      let count = Darwin.read(file, &buffer, buffer.count)

      guard count >= 0 else {
        throw ControllerPackageError.io("cannot read \(path): \(errnoText())")
      }

      if count == 0 { return bytes }

      bytes.append(contentsOf: buffer[..<count])

      guard bytes.count <= limit else {
        throw ControllerPackageError.contents("\(path) is over \(limit) bytes")
      }
    }
  }

  static func readOptionalFile(_ name: String, in root: Int32, limit: Int) throws -> Data? {
    var info = stat()

    guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
      guard errno == ENOENT else { throw refusal(name, errno) }

      return nil
    }

    return try readFile(name, in: root, limit: limit)
  }

  /// What a folder holds, as paths relative to it. A link or a special file anywhere throws.
  ///
  /// A folder whose name is in `skipping` is left out at any depth, with everything in it. Neither
  /// the folder nor its contents count toward the entry bound. Only a real folder is skipped. A
  /// link or a file with a skipped name is held to the same rules as any other. Names compare as
  /// the volume holding each folder compares them, so `__PyCache__` is `__pycache__` on a volume
  /// that ignores case, and a different spelling of one Unicode name is the same name.
  static func listTree(
    _ root: Int32, what: String, skipping: Set<String> = [],
    entryBytes: ([UInt8]) -> [UInt8] = { $0 }
  ) throws -> (files: Set<String>, folders: Set<String>) {
    var files = Set<String>()
    var folders = Set<String>()
    var count = 0

    func walk(_ directory: Int32, prefix: String, depth: Int) throws {
      guard depth <= ControllerDescriptor.maxPathDepth else {
        throw ControllerPackageError.contents("\(what) nests folders too deeply")
      }

      // A duplicate would share the folder's read offset, so a second listing of the same
      // folder would see nothing. A fresh open of "." gets an offset of its own.
      let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)

      guard copy >= 0, let stream = fdopendir(copy) else {
        if copy >= 0 { close(copy) }

        throw ControllerPackageError.io("cannot list \(what): \(errnoText())")
      }

      defer { closedir(stream) }

      let comparison = PathComparison.ofVolume(descriptor: directory)
      let skipKeys = Set(skipping.map(comparison.key))

      while let entry = readdir(stream) {
        let bytes = withUnsafeBytes(of: entry.pointee.d_name) {
          Array($0.prefix(Int(entry.pointee.d_namlen)))
        }
        let raw = entryBytes(bytes)

        guard let name = String(validating: raw, as: UTF8.self) else {
          let shown = String(decoding: raw, as: UTF8.self)
          let path = prefix.isEmpty ? shown : prefix + "/" + shown

          throw ControllerPackageError.contents(
            "\(what) holds \"\(path)\", whose name is not valid UTF-8. Rename or remove it.")
        }

        if name == "." || name == ".." { continue }

        let path = prefix.isEmpty ? name : prefix + "/" + name
        var info = stat()

        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
          throw ControllerPackageError.io("cannot read \(path): \(errnoText())")
        }

        if info.st_mode & S_IFMT == S_IFDIR, skipKeys.contains(comparison.key(name)) {
          continue
        }

        count += 1

        guard count <= maxEntries else {
          throw ControllerPackageError.contents("\(what) holds more than \(maxEntries) entries")
        }

        switch info.st_mode & S_IFMT {
        case S_IFREG:
          files.insert(path)

        case S_IFDIR:
          folders.insert(path)

          let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

          guard child >= 0 else { throw refusal(path, errno) }

          defer { close(child) }

          try walk(child, prefix: path, depth: depth + 1)

        case S_IFLNK:
          throw ControllerPackageError.contents("\(path) is a link, which a package may not hold")

        default:
          throw ControllerPackageError.contents("\(path) is not a plain file or a folder")
        }
      }
    }

    try walk(root, prefix: "", depth: 0)

    return (files, folders)
  }

  /// The folder must hold the descriptor, the signature when there is one, and the listed files,
  /// and no other file. A file that is not listed could be code the descriptor does not cover.
  static func checkTree(
    _ root: Int32, matches descriptor: ControllerDescriptor, signed: Bool, what: String
  ) throws {
    let tree = try listTree(root, what: what, skipping: Set(descriptor.skipFolders))
    var expected = Set(descriptor.files.keys)

    expected.insert(ControllerDescriptor.fileName)

    if signed { expected.insert(ControllerSignature.fileName) }

    if let unlisted = tree.files.subtracting(expected).sorted().first {
      throw ControllerPackageError.contents(
        "\(unlisted) is in the package and not listed in controller.json")
    }

    if let missing = expected.subtracting(tree.files).sorted().first {
      throw ControllerPackageError.contents(
        "\(missing) is listed in controller.json and is missing")
    }
  }
}
