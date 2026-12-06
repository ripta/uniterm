import CryptoKit
import Darwin
import Foundation

/// What a verified run was made from. A controller package, a driver package, and a script file are
/// different artifacts, and a remembered approval of one never covers another, whatever ID and key
/// they share.
public enum ControllerArtifact: String, Hashable, Sendable, CaseIterable {
  /// A controller package, started by `uniterm run`.
  case package
  case file

  /// A driver package, started by a pane.
  case driver
}

/// Who a verified controller or script file is. Version trust names the version digest. Identity
/// trust names the key fingerprint and the ID together, and only a signed artifact has a
/// fingerprint.
public struct ControllerIdentity: Hashable, Sendable {
  /// A package's ID. A file's declared ID, or its file name when it declares none, which is for
  /// display and matches nothing.
  public let controllerID: String

  /// SHA-256 over the descriptor's bytes, as lowercase hex.
  public let version: String

  /// SHA-256 over the signer's public key, as lowercase hex. Nil for an unsigned controller.
  public let keyFingerprint: String?

  public let artifact: ControllerArtifact

  public init(
    controllerID: String, version: String, keyFingerprint: String?,
    artifact: ControllerArtifact = .package
  ) {
    self.controllerID = controllerID
    self.version = version
    self.keyFingerprint = keyFingerprint
    self.artifact = artifact
  }
}

/// A descriptor that was read and, when signed, whose signature verified.
public struct VerifiedController: Equatable, Sendable {
  public let descriptor: ControllerDescriptor
  public let descriptorBytes: Data
  public let signature: ControllerSignature?

  /// A present signature file that does not verify throws, so it can never fall back to an
  /// unsigned controller with the same files.
  public init(descriptorBytes: Data, signatureBytes: Data?) throws {
    descriptor = try ControllerDescriptor.parse(descriptorBytes)
    self.descriptorBytes = descriptorBytes

    if let signatureBytes {
      let signature = try ControllerSignature.parse(signatureBytes)

      try signature.verify(descriptor: descriptorBytes)
      self.signature = signature
    } else {
      signature = nil
    }
  }

  public var identity: ControllerIdentity {
    ControllerIdentity(
      controllerID: descriptor.id, version: descriptor.versionHex,
      keyFingerprint: signature?.keyFingerprint)
  }
}

/// A private copy of a native controller package, made for one run and verified once it is
/// complete.
///
/// The app writes the copy from the bytes the command sent, as each arrives, through a
/// `SnapshotWriter`. It hashes each file against the digest the descriptor lists as it writes it.
/// The finished copy is then read back: the load check reads the entry and its libraries from it,
/// and a walk reads every file again. It must hold exactly the listed files, each with its listed
/// digest. Only then are its files and folders made read-only. The app opens no path in the
/// package's own folder, so nothing done to that folder can change what the run loads.
///
/// Read-only files that the user owns are no barrier to a process of the same user that means
/// harm. The snapshot keeps ordinary edits and updates out, and nothing more.
public struct ControllerSnapshot: Sendable {
  /// The run's private folder, which holds the copy at its top.
  public let directory: URL

  public let controller: VerifiedController

  init(directory: URL, controller: VerifiedController) {
    self.directory = directory
    self.controller = controller
  }

  /// The entry's path inside the snapshot.
  public var entryURL: URL { directory.appendingPathComponent(controller.descriptor.entryPath) }

  /// Reads a snapshot back for loading, and checks it again. The descriptor's digest must be
  /// `version`, the one the app verified, and every listed file must match its digest. Returns the
  /// descriptor and each listed file's bytes, which are what the loader runs.
  public static func load(at path: String, version: Data) throws -> (
    descriptor: ControllerDescriptor, files: [String: Data]
  ) {
    let directory = try PackageFiles.openDirectory(path, what: "the snapshot")

    defer { close(directory) }

    let descriptorBytes = try PackageFiles.readFile(
      ControllerDescriptor.fileName, in: directory, limit: ControllerDescriptor.maxBytes)

    guard Data(SHA256.hash(data: descriptorBytes)) == version else {
      throw ControllerPackageError.contents(
        "the snapshot's controller.json is not the version uniterm verified")
    }

    let descriptor = try ControllerDescriptor.parse(descriptorBytes)
    var files: [String: Data] = [:]

    for (file, digest) in descriptor.files {
      let bytes = try PackageFiles.readFile(
        file, in: directory, limit: ControllerDescriptor.maxFileBytes)

      guard Data(SHA256.hash(data: bytes)) == digest else {
        throw ControllerPackageError.contents("the snapshot's \(file) no longer matches its digest")
      }

      files[file] = bytes
    }

    return (descriptor, files)
  }

  /// Checks a package in place for signing: its descriptor reads, it holds exactly the listed
  /// files, and each matches its digest. A signature file it already holds is not checked, since
  /// signing replaces it. Returns the descriptor's exact bytes, which are what gets signed.
  public static func descriptorForSigning(at path: String) throws -> Data {
    let directory = try PackageFiles.openDirectory(path, what: "the package \(path)")

    defer { close(directory) }

    let bytes = try PackageFiles.readFile(
      ControllerDescriptor.fileName, in: directory, limit: ControllerDescriptor.maxBytes)
    let descriptor = try ControllerDescriptor.parse(bytes)
    let signed =
      try PackageFiles.readOptionalFile(
        ControllerSignature.fileName, in: directory, limit: ControllerSignature.maxBytes) != nil

    try PackageFiles.checkTree(directory, matches: descriptor, signed: signed, what: path)

    for (file, digest) in descriptor.files {
      let contents = try PackageFiles.readFile(
        file, in: directory, limit: ControllerDescriptor.maxFileBytes)

      guard Data(SHA256.hash(data: contents)) == digest else {
        throw ControllerPackageError.contents(
          "\(file) does not match the digest controller.json lists for it")
      }
    }

    return bytes
  }

  /// Removes the snapshot. Safe to call twice.
  public func remove() {
    Self.removeTree(directory)
  }

  /// Removes the snapshot folder at `directory`. Safe to call twice.
  public static func remove(directory: URL) {
    removeTree(directory)
  }

  /// The folder runs live in, private to this user. Made when missing.
  public static func prepareRunsRoot(_ root: URL) throws {
    if mkdir(root.path, 0o700) != 0, errno != EEXIST {
      throw ControllerPackageError.io(
        "cannot make the controller runs folder \(root.path): \(errnoText())")
    }

    var info = stat()

    guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
      info.st_uid == geteuid()
    else {
      throw ControllerPackageError.io(
        "the controller runs folder \(root.path) is not a folder that belongs to you")
    }

    if info.st_mode & 0o077 != 0, chmod(root.path, 0o700) != 0 {
      throw ControllerPackageError.io("cannot make \(root.path) private: \(errnoText())")
    }
  }

  /// Removes every run folder under `root`. The app calls it once at launch, when no run is live,
  /// so the snapshots of runs that a crash cut short do not pile up.
  public static func removeStale(in root: URL) {
    let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []

    for name in entries where name.hasPrefix(runPrefix) {
      removeTree(root.appendingPathComponent(name))
    }
  }

  static let runPrefix = "run."

  // MARK: Writing

  static func makeRunDirectory(in root: URL) throws -> URL {
    try prepareRunsRoot(root)

    var template = Array(root.appendingPathComponent(runPrefix + "XXXXXXXX").path.utf8CString)

    guard let made = mkdtemp(&template) else {
      throw ControllerPackageError.io("cannot make a snapshot folder: \(errnoText())")
    }

    return URL(fileURLWithPath: String(cString: made), isDirectory: true)
  }

  /// Walks the finished copy and reads it again, so what the run loads is checked as it sits.
  static func verifyCopy(
    _ root: Int32, descriptorBytes: Data, signatureBytes: Data?
  ) throws {
    guard
      try PackageFiles.readFile(
        ControllerDescriptor.fileName, in: root, limit: ControllerDescriptor.maxBytes)
        == descriptorBytes
    else { throw ControllerPackageError.contents("the snapshot's controller.json changed") }

    let descriptor = try ControllerDescriptor.parse(descriptorBytes)

    try PackageFiles.checkTree(
      root, matches: descriptor, signed: signatureBytes != nil, what: "the snapshot")

    for (path, digest) in descriptor.files {
      let bytes = try PackageFiles.readFile(
        path, in: root, limit: ControllerDescriptor.maxFileBytes)

      guard Data(SHA256.hash(data: bytes)) == digest else {
        throw ControllerPackageError.contents("the snapshot's \(path) does not match its digest")
      }
    }
  }

  /// Makes every folder of the snapshot read-only, the deepest first, and its top last.
  static func lockFolders(_ root: Int32) throws {
    let tree = try PackageFiles.listTree(root, what: "the snapshot")

    for folder in tree.folders.sorted(by: { $0.count > $1.count }) {
      guard fchmodat(root, folder, 0o500, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw ControllerPackageError.io("cannot lock the snapshot's \(folder): \(errnoText())")
      }
    }

    guard fchmod(root, 0o500) == 0 else {
      throw ControllerPackageError.io("cannot lock the snapshot: \(errnoText())")
    }
  }

  /// Gives the owner write access to every folder again, then removes the tree. A link is removed
  /// as a link and never followed.
  static func removeTree(_ url: URL) {
    guard let enumerator = FileManager.default.enumerator(atPath: url.path) else { return }

    _ = chmod(url.path, 0o700)

    while let relative = enumerator.nextObject() as? String {
      let path = url.appendingPathComponent(relative).path
      var info = stat()

      if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
        _ = chmod(path, 0o700)
      }
    }

    try? FileManager.default.removeItem(at: url)
  }
}
