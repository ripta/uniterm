import CryptoKit
import Darwin
import Foundation
import ScriptWire

/// A package as the command read it, once, with the invoker's own access. The command sends these
/// bytes to the app and runs a Janet entry from them, so the bytes the app verifies are the bytes
/// that run.
public struct PackageContents: Sendable {
  public let descriptorBytes: Data
  public let signatureBytes: Data?
  public let descriptor: ControllerDescriptor

  /// Each listed file's bytes by its packaged path.
  public let files: [String: Data]

  /// The table of listed files and their byte counts, as it travels in the stream.
  public let counts: Data

  /// The SHA-256 of the descriptor's bytes, which the app must name as the version it admits.
  public var version: Data { Data(SHA256.hash(data: descriptorBytes)) }

  /// The begin for the stream, which names no path.
  public func begin(entry: ControllerBegin.Entry, capabilities: [String]) -> ControllerBegin {
    ControllerBegin(
      entry: entry, capabilities: capabilities, descriptorBytes: descriptorBytes.count,
      signatureBytes: signatureBytes?.count, countsBytes: counts.count)
  }

  /// What follows the begin, in the order the app reads it. Each entry is cut into chunks by
  /// itself, so no chunk spans two entries.
  public var segments: [Data] {
    var entries = [descriptorBytes]

    if let signatureBytes { entries.append(signatureBytes) }

    entries.append(counts)

    for path in descriptor.files.keys.sorted() { entries.append(files[path] ?? Data()) }

    return entries
  }
}

/// Reads a package folder for a run. It is the one reader of the folder the program named, and it
/// runs in the command, so a read that macOS guards is charged to the invoker.
public enum PackageSource {
  /// Reads the package at `path` through one opened directory descriptor. The tree walk and every
  /// file read use that descriptor, so a parent folder swapped for a link after the open changes
  /// nothing. No component is followed if it is a link. A link, a FIFO, or any special file
  /// anywhere in the package is refused, listed or not. A file the descriptor does not list is
  /// refused by name, before any file bytes are sent.
  public static func read(at path: String) throws -> PackageContents {
    let directory = try PackageFiles.openDirectory(path, what: "the package \(path)")

    defer { close(directory) }

    let descriptorBytes = try PackageFiles.readFile(
      ControllerDescriptor.fileName, in: directory, limit: ControllerDescriptor.maxBytes)
    let signatureBytes = try PackageFiles.readOptionalFile(
      ControllerSignature.fileName, in: directory, limit: ControllerSignature.maxBytes)
    let descriptor = try ControllerDescriptor.parse(descriptorBytes)

    try PackageFiles.checkTree(
      directory, matches: descriptor, signed: signatureBytes != nil, what: path)

    var files: [String: Data] = [:]
    var sizes: [String: Int] = [:]
    var total = 0

    for file in descriptor.files.keys.sorted() {
      let bytes = try PackageFiles.readFile(
        file, in: directory, limit: ControllerDescriptor.maxFileBytes)

      total += bytes.count

      guard total <= ControllerDescriptor.maxPackageBytes else {
        throw ControllerPackageError.contents(
          "the package holds more than \(ControllerDescriptor.maxPackageBytes) bytes")
      }

      files[file] = bytes
      sizes[file] = bytes.count
    }

    return PackageContents(
      descriptorBytes: descriptorBytes, signatureBytes: signatureBytes, descriptor: descriptor,
      files: files, counts: PackageManifest.encodeCounts(for: descriptor, sizes: sizes))
  }
}
