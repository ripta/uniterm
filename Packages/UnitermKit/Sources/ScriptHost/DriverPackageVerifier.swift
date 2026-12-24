import ControllerPackage
import Darwin
import Foundation
import SourceAccess

/// A driver package that uniterm read, copied into a private run folder, and verified. What runs is
/// the copy's entry, never the package's own folder.
public struct VerifiedDriverPackage: Sendable {
  public let controller: VerifiedController
  public let snapshot: ControllerSnapshot

  /// The package's own folder, with every link resolved. It names where uniterm read from, so a
  /// pane can say so.
  public let source: String

  public var descriptor: ControllerDescriptor { controller.descriptor }

  /// The hash of a native entry's code directory, as it was when the entry was admitted. An
  /// interpreter entry has none, since its script carries no code signature.
  let entryHash: Data?

  /// The entry's path inside the snapshot. For a native entry the app spawns it. For an
  /// interpreter entry it is the script, which the interpreter runs.
  public var entryPath: String { snapshot.entryURL.path }

  /// The argv the app spawns, before the declaration's arguments. A native entry is the copy's
  /// entry. An interpreter entry is the interpreter the user bound, the flags the descriptor fixes,
  /// and the copy's script. Nil when an interpreter entry has no bound path.
  public func command(interpreter: String?) -> [String]? {
    guard let entry = descriptor.interpreter else { return [entryPath] }

    guard let interpreter else { return nil }

    return [interpreter] + entry.flags + [entryPath]
  }

  /// True when the copy is still what was verified. A native entry keeps a valid signature and the
  /// code directory hash it had when it was admitted. An interpreter entry's copy still holds every
  /// listed file, each with its listed digest, since the interpreter loads any of them. It reads
  /// whole files, so it is not for the main thread.
  public func copyIsUnchanged() -> Bool {
    guard descriptor.entryKind == .native else {
      return
        (try? ControllerSnapshot.load(
          at: snapshot.directory.path, version: descriptor.versionDigest)) != nil
    }

    return CodeIdentity.ofFile(at: snapshot.entryURL)?.codeDirectoryHash == entryHash
  }
}

/// Reads a package for an exec driver, the way the app reads a package it receives for a
/// controller: copy it, check the copy, and admit a native entry's code signature. An interpreter
/// entry has no signature to admit, and the interpreter is never inspected. A package that
/// fails any step leaves no run folder behind.
public enum DriverPackageVerifier {
  /// Reads the package at `path` into a snapshot under `runsRoot`. It reads the disk and hashes
  /// every file, so it is not for the main thread.
  ///
  /// The package is read once, through one opened folder, so the bytes the digests are checked
  /// against are the bytes copied. A package folder that changes afterward changes nothing.
  public static func verify(
    at path: String, runsRoot: URL, reading: RealPath.Reader = RealPath.system
  ) throws -> VerifiedDriverPackage {
    let source: String

    switch RealPath.of(path, reading: reading) {
    case .path(let resolved):
      source = resolved

    case .notUTF8:
      throw ControllerPackageError.io(
        "\(path) leads to a path that is not valid UTF-8, so uniterm cannot name the package. "
          + "Rename the part of the path that is not.")

    case .failed:
      throw ControllerPackageError.io("cannot find the package \(path)")
    }
    let contents = try PackageSource.read(at: source)
    let manifest = try PackageManifest.checkDriver(
      descriptor: contents.descriptorBytes, signature: contents.signatureBytes,
      counts: contents.counts)
    let writer = try SnapshotWriter(
      manifest: manifest, descriptorBytes: contents.descriptorBytes, in: runsRoot)
    let snapshot: ControllerSnapshot

    do {
      let receiver = PackageReceiver(sink: writer)

      for file in manifest.files {
        try receiver.beginFile(file)
        try receiver.append(contents.files[file.path] ?? Data())
        try receiver.endFile()
      }

      snapshot = try writer.finish()
    } catch {
      writer.abort()

      throw error
    }

    guard manifest.controller.descriptor.entryKind == .native else {
      return VerifiedDriverPackage(
        controller: manifest.controller, snapshot: snapshot, source: source, entryHash: nil)
    }

    guard let identity = CodeIdentity.ofFile(at: snapshot.entryURL) else {
      snapshot.remove()

      throw ControllerPackageError.loadBoundary(
        "The native entry has no valid code signature, so uniterm cannot tell it runs.")
    }

    return VerifiedDriverPackage(
      controller: manifest.controller, snapshot: snapshot, source: source,
      entryHash: identity.codeDirectoryHash)
  }
}
