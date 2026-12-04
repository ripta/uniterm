import ControllerPackage
import Darwin
import Foundation

/// A driver package that uniterm read, copied into a private run folder, and verified. What runs is
/// the copy's entry, never the package's own folder.
public struct VerifiedDriverPackage: Sendable {
  public let controller: VerifiedController
  public let snapshot: ControllerSnapshot

  /// The package's own folder, with every link resolved. It names where uniterm read from, so a
  /// pane can say so.
  public let source: String

  public var descriptor: ControllerDescriptor { controller.descriptor }

  /// The hash of the entry's code directory, as it was when the entry was admitted.
  let entryHash: Data

  /// The entry's path inside the snapshot, which is what the app spawns.
  public var entryPath: String { snapshot.entryURL.path }

  /// True when the entry in the copy still has a valid signature and the code directory hash it
  /// had when it was admitted. It reads the whole entry, so it is not for the main thread.
  public func entryIsUnchanged() -> Bool {
    CodeIdentity.ofFile(at: snapshot.entryURL)?.codeDirectoryHash == entryHash
  }
}

/// Reads a package for an exec driver, the way the app reads a package it receives for a
/// controller: copy it, check the copy, and admit the native entry's code signature. A package that
/// fails any step leaves no run folder behind.
public enum DriverPackageVerifier {
  /// Reads the package at `path` into a snapshot under `runsRoot`. It reads the disk and hashes
  /// every file, so it is not for the main thread.
  ///
  /// The package is read once, through one opened folder, so the bytes the digests are checked
  /// against are the bytes copied. A package folder that changes afterward changes nothing.
  public static func verify(at path: String, runsRoot: URL) throws -> VerifiedDriverPackage {
    guard let resolved = realpath(path, nil) else {
      throw ControllerPackageError.io("cannot find the package \(path)")
    }

    defer { free(resolved) }

    let source = String(cString: resolved)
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
