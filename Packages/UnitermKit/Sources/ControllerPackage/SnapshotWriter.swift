import CryptoKit
import Darwin
import Foundation
import PathNames

/// Writes a native package's snapshot from the bytes the app receives, one file at a time, holding
/// no more than the chunk it is given. It owns the run folder from the moment it is made until
/// `finish` hands the folder to a `ControllerSnapshot`, and it removes the folder when it is
/// aborted or dropped unfinished.
///
/// The writer has no path to open in the package's own folder. It writes the descriptor and the
/// signature first, then each listed file as its bytes arrive.
public final class SnapshotWriter: PackageSink {
  public let directory: URL

  private let manifest: PackageManifest
  private var root: Int32
  private var file: Int32 = -1
  private var mode: mode_t = 0o400
  private var finished = false

  /// Makes the run folder under `runsRoot` and writes the descriptor and the signature into it.
  public init(manifest: PackageManifest, descriptorBytes: Data, in runsRoot: URL) throws {
    self.manifest = manifest
    directory = try ControllerSnapshot.makeRunDirectory(in: runsRoot)
    root = -1

    do {
      root = try PackageFiles.openDirectory(directory.path, what: "the snapshot")

      try writeWhole(ControllerDescriptor.fileName, descriptorBytes)

      if let signature = manifest.signatureBytes {
        try writeWhole(ControllerSignature.fileName, signature)
      }
    } catch {
      abort()

      throw error
    }
  }

  deinit {
    if !finished { abort() }
  }

  private func writeWhole(_ path: String, _ bytes: Data) throws {
    try begin(path: path)
    try write(bytes)
    try end()
  }

  public func begin(path: String) throws {
    var components = PathNames.droppingEmpty(path)

    guard let name = components.popLast() else {
      throw ControllerPackageError.io(
        "cannot write the snapshot's \"\(path)\", which names no file")
    }

    var parent = root
    var opened: [Int32] = []

    defer { for descriptor in opened { Darwin.close(descriptor) } }

    for component in components {
      if mkdirat(parent, component, 0o700) != 0, errno != EEXIST {
        throw ControllerPackageError.io("cannot make the snapshot's \(component): \(errnoText())")
      }

      let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

      guard next >= 0 else {
        throw ControllerPackageError.io("cannot open the snapshot's \(component): \(errnoText())")
      }

      opened.append(next)
      parent = next
    }

    file = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)

    guard file >= 0 else {
      throw ControllerPackageError.io("cannot write the snapshot's \(path): \(errnoText())")
    }

    let executable =
      manifest.controller.descriptor.entryKind == .native
      && path == manifest.controller.descriptor.entryPath

    mode = executable ? 0o500 : 0o400
  }

  public func write(_ bytes: Data) throws {
    var offset = 0

    try bytes.withUnsafeBytes { raw in
      while offset < raw.count {
        let written = Darwin.write(file, raw.baseAddress! + offset, raw.count - offset)

        guard written > 0 else {
          throw ControllerPackageError.io("cannot write the snapshot: \(errnoText())")
        }

        offset += written
      }
    }
  }

  public func end() throws {
    defer {
      Darwin.close(file)
      file = -1
    }

    guard fchmod(file, mode) == 0 else {
      throw ControllerPackageError.io("cannot lock a file of the snapshot: \(errnoText())")
    }
  }

  /// Checks the finished copy and locks it. The load check reads the entry and its libraries back
  /// from the copy, with every listed path known and each read checked against its listed digest.
  /// Then a walk reads every file again, and the folders are made read-only.
  public func finish() throws -> ControllerSnapshot {
    let descriptor = manifest.controller.descriptor
    let target = root

    if descriptor.entryKind == .native {
      try MachOLoadCheck.check(
        entry: descriptor.entryPath, listed: Set(descriptor.files.keys),
        read: { path in
          let bytes = try PackageFiles.readFile(
            path, in: target, limit: ControllerDescriptor.maxFileBytes)

          guard Data(SHA256.hash(data: bytes)) == descriptor.files[path] else {
            throw ControllerPackageError.contents(
              "the snapshot's \(path) does not match its digest")
          }

          return bytes
        })
    }

    try ControllerSnapshot.verifyCopy(
      root, descriptorBytes: manifest.controller.descriptorBytes,
      signatureBytes: manifest.signatureBytes)
    try ControllerSnapshot.lockFolders(root)

    finished = true
    Darwin.close(root)
    root = -1

    return ControllerSnapshot(directory: directory, controller: manifest.controller)
  }

  /// Removes the run folder. Safe to call twice.
  public func abort() {
    if file >= 0 {
      Darwin.close(file)
      file = -1
    }

    if root >= 0 {
      Darwin.close(root)
      root = -1
    }

    if !finished { ControllerSnapshot.remove(directory: directory) }
  }
}
