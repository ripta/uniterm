import CryptoKit
import Foundation
import ScriptWire

/// What the app knows of a package once it has the descriptor, the signature, and the table of
/// listed files, and before it takes a byte of any file.
///
/// The table holds each listed file's path and byte count, in path order. `controller.json`
/// declares no sizes, so the counts are the command's claim. The app enforces them. A count over
/// the file cap, a sum over the package cap, a table that does not name the listed files exactly,
/// and a file whose bytes run past or short of its count are all refused. A count is never trusted
/// as a size.
public struct PackageManifest: Sendable {
  public struct File: Sendable, Equatable {
    public let path: String
    public let count: Int

    /// The digest `controller.json` lists for the file. The app takes it from the descriptor and
    /// never from the command.
    public let digest: Data
  }

  /// The descriptor, with its signature verified when there is one.
  public let controller: VerifiedController

  /// The signature file's bytes, when the package had one.
  public let signatureBytes: Data?

  /// The listed files in path order, which is the order their bytes arrive in.
  public let files: [File]

  /// The sum of every file's count.
  let totalBytes: Int

  /// The most bytes the table may hold. Each entry costs its path, a two-byte length, and a
  /// four-byte count. A descriptor entry also holds a 71-byte digest, so a table for a descriptor
  /// that fits its cap always fits this one.
  public static let maxCountsBytes = 64 * 1024

  /// Refuses a begin whose announced sizes are over what the app reads, before any byte is read.
  public static func checkAnnounced(_ begin: ControllerBegin) throws {
    guard (1...ControllerDescriptor.maxBytes).contains(begin.descriptorBytes) else {
      throw ControllerPackageError.contents(
        "controller.json is \(begin.descriptorBytes) bytes, and a descriptor holds 1 to "
          + "\(ControllerDescriptor.maxBytes)")
    }

    if let signature = begin.signatureBytes, signature > ControllerSignature.maxBytes {
      throw ControllerPackageError.contents(
        "controller.sig is \(signature) bytes, over the \(ControllerSignature.maxBytes) a "
          + "signature may hold")
    }

    guard (1...maxCountsBytes).contains(begin.countsBytes) else {
      throw ControllerPackageError.contents(
        "the table of files is \(begin.countsBytes) bytes, and it holds 1 to \(maxCountsBytes)")
    }
  }

  /// Encodes the table for `descriptor`'s files, in path order. A file with no size here counts as
  /// empty, which the app then finds does not match its digest.
  public static func encodeCounts(for descriptor: ControllerDescriptor, sizes: [String: Int])
    -> Data
  {
    let paths = descriptor.files.keys.sorted()
    var table = Data()

    table.append(contentsOf: [UInt8(paths.count >> 8), UInt8(paths.count & 0xff)])

    for path in paths {
      let name = Data(path.utf8)
      let count = UInt32(clamping: sizes[path] ?? 0)

      table.append(contentsOf: [UInt8(name.count >> 8), UInt8(name.count & 0xff)])
      table.append(name)
      table.append(
        contentsOf: [
          UInt8(count >> 24), UInt8((count >> 16) & 0xff), UInt8((count >> 8) & 0xff),
          UInt8(count & 0xff),
        ])
    }

    return table
  }

  /// Reads the descriptor and signature, checks them against what the command asked to run, and
  /// reads the table against the listed files. The first thing wrong throws.
  public static func check(
    descriptor: Data, signature: Data?, counts: Data, entry: ControllerBegin.Entry,
    capabilities: [String]
  ) throws -> PackageManifest {
    let controller = try VerifiedController(descriptorBytes: descriptor, signatureBytes: signature)
    let listed = controller.descriptor
    let wanted: ControllerEntryKind = entry == .janet ? .janet : .native

    guard listed.role == .controller else {
      throw ControllerPackageError.contents(
        "This package is a driver. A pane starts it, and uniterm run does not. Declare it as an "
          + "exec driver's package.")
    }

    guard listed.entryKind == wanted else {
      throw ControllerPackageError.contents(
        wanted == .janet
          ? "This package's entry is native. Run it with uniterm controller run."
          : "This package's entry is Janet. Run it with uniterm run.")
    }

    if let undeclared = capabilities.first(where: { !listed.capabilities.contains($0) }) {
      throw ControllerPackageError.contents(
        "--allow \(undeclared) is not a capability the controller declares, so it cannot be "
          + "granted.")
    }

    return try measured(controller: controller, signature: signature, counts: counts)
  }

  /// The same for a package a pane starts as an exec driver. A controller package is refused by
  /// name. A driver's entry is native or an interpreter's, which the descriptor read already
  /// enforces.
  public static func checkDriver(descriptor: Data, signature: Data?, counts: Data) throws
    -> PackageManifest
  {
    let controller = try VerifiedController(descriptorBytes: descriptor, signatureBytes: signature)

    guard controller.descriptor.role == .driver else {
      throw ControllerPackageError.contents(
        "This package is a controller. Run it with uniterm run, or uniterm controller run for a "
          + "native entry. A pane starts a driver package only.")
    }

    return try measured(controller: controller, signature: signature, counts: counts)
  }

  private static func measured(
    controller: VerifiedController, signature: Data?, counts: Data
  ) throws -> PackageManifest {
    let listed = controller.descriptor
    let files = try readCounts(counts, against: listed)
    var total = 0

    for file in files {
      guard file.count <= ControllerDescriptor.maxFileBytes else {
        throw ControllerPackageError.contents(
          "\(file.path) is \(file.count) bytes, over the \(ControllerDescriptor.maxFileBytes) a "
            + "packaged file may hold")
      }

      total += file.count

      guard total <= ControllerDescriptor.maxPackageBytes else {
        throw ControllerPackageError.contents(
          "the package holds more than \(ControllerDescriptor.maxPackageBytes) bytes")
      }
    }

    return PackageManifest(
      controller: controller, signatureBytes: signature, files: files, totalBytes: total)
  }

  private static func readCounts(_ table: Data, against descriptor: ControllerDescriptor) throws
    -> [File]
  {
    var offset = table.startIndex

    func take(_ count: Int) throws -> Data {
      guard count >= 0, table.endIndex - offset >= count else {
        throw ControllerPackageError.contents("the table of files ends early")
      }

      defer { offset += count }

      return table[offset..<(offset + count)]
    }

    func number(_ bytes: Int) throws -> Int {
      try take(bytes).reduce(0) { $0 << 8 | Int($1) }
    }

    let count = try number(2)

    guard count == descriptor.files.count else {
      throw ControllerPackageError.contents(
        "the table names \(count) files, and controller.json lists \(descriptor.files.count)")
    }

    var named: [(path: String, count: Int)] = []

    for _ in 0..<count {
      let length = try number(2)

      guard let path = String(data: try take(length), encoding: .utf8) else {
        throw ControllerPackageError.contents("the table of files holds a name that is not UTF-8")
      }

      named.append((path, try number(4)))
    }

    guard offset == table.endIndex else {
      throw ControllerPackageError.contents("the table of files has bytes after its last entry")
    }

    let paths = descriptor.files.keys.sorted()

    for (index, path) in paths.enumerated() where named[index].path != path {
      let listed = Set(paths)
      let tabled = Set(named.map(\.path))

      if let extra = tabled.subtracting(listed).sorted().first {
        throw ControllerPackageError.contents(
          "the table names \(extra), which controller.json does not list")
      }

      if let missing = listed.subtracting(tabled).sorted().first {
        throw ControllerPackageError.contents(
          "\(missing) is listed in controller.json and is missing from the table")
      }

      throw ControllerPackageError.contents("the table of files is not in path order")
    }

    return named.map { File(path: $0.path, count: $0.count, digest: descriptor.files[$0.path]!) }
  }
}

/// Where a package's file bytes go as they arrive. A native entry's sink writes the snapshot. A
/// Janet entry has none, since the command runs the bytes it already holds.
public protocol PackageSink: AnyObject {
  func begin(path: String) throws
  func write(_ bytes: Data) throws
  func end() throws
}

/// Takes a package's files one at a time and checks each against the digest the descriptor lists.
///
/// Each chunk is hashed, and written for a sink, before the next is read, so no more than one chunk
/// of a file is ever held. A file that does not match its digest throws when it ends, and the
/// caller drops whatever the sink wrote.
public final class PackageReceiver {
  private let sink: (any PackageSink)?
  private var current: PackageManifest.File?
  private var hasher = SHA256()
  private var received = 0

  public init(sink: (any PackageSink)?) {
    self.sink = sink
  }

  public func beginFile(_ file: PackageManifest.File) throws {
    current = file
    hasher = SHA256()
    received = 0

    try sink?.begin(path: file.path)
  }

  public func append(_ bytes: Data) throws {
    hasher.update(data: bytes)
    received += bytes.count

    try sink?.write(bytes)
  }

  public func endFile() throws {
    guard let file = current else { return }

    current = nil

    guard received == file.count else {
      throw ControllerPackageError.contents(
        "\(file.path) held \(received) bytes, and the package announced \(file.count)")
    }

    guard Data(hasher.finalize()) == file.digest else {
      throw ControllerPackageError.contents(
        "\(file.path) does not match the digest controller.json lists for it")
    }

    try sink?.end()
  }
}
