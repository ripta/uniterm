import Darwin
import Foundation
import ScriptWire
import SourceAccess

/// What a script file declares in its first `(declare-permissions ...)` form, as the command
/// converts it for the app.
///
/// The text is JSON in the shape `{"header": {"id": ..., "name": ...}, "permissions": [...]}`, with
/// the header absent when the file names none. Each permission is spelled as a format 2
/// `controller.json` permission, and the shared permission reader reads the list. The command reads
/// the declaration with Janet's parser and checks it here before it sends it. The app reads it
/// again, since the app trusts nothing the command sends.
public struct FileDeclaration: Equatable, Sendable {
  /// The ID the header names, when the file is meant to be told apart from other files. It follows
  /// a controller ID's rules.
  public let id: String?

  /// The name the header gives. It proves nothing about who wrote the file.
  public let name: String?

  public let permissions: Set<ControllerPermission>

  public init(id: String?, name: String?, permissions: Set<ControllerPermission>) {
    self.id = id
    self.name = name
    self.permissions = permissions
  }

  /// The Janet capabilities the declaration lists.
  public var capabilities: Set<String> {
    Set(permissions.compactMap(\.capabilityName))
  }

  /// True when the declaration lists the kind that declares commands.
  public var declaresCommands: Bool {
    permissions.contains { $0.commandSet != nil }
  }

  /// True when the declaration marks the file as taking an input file.
  public var takesInputFile: Bool {
    permissions.contains { $0.kind == .inputFile }
  }

  /// The permissions a run requests: what the declaration lists, with the input-file mark replaced
  /// by the folder kind. A run takes its folder from the command, so the mark and the folder must
  /// arrive together, and the mark never enters a request. `folder` is the folder as written, and
  /// `canonical` is its real path. The folder records the protected locations `protected` lists
  /// inside either, and compares names as `comparison` says. Throws `declaration` when one comes
  /// without the other, or when a folder is not a plain absolute path.
  public func requested(
    inputFolder folder: String?, canonical: String? = nil,
    protected: ProtectedLocations = .current, comparison: PathComparison = .exact
  ) throws -> Set<ControllerPermission> {
    var result = permissions

    guard takesInputFile else {
      guard folder == nil else {
        throw ControllerPackageError.declaration(
          "the command sent an input folder for a file that does not declare input-file")
      }

      return result
    }

    guard let folder else {
      throw ControllerPackageError.declaration(
        "the file declares input-file, and the command sent no input folder")
    }

    try InputFolder.validate(folder)

    if let canonical { try InputFolder.validate(canonical) }

    result.remove(.inputFile)
    result.insert(
      .inputFolder(folder, protected: protected, comparison: comparison, canonical: canonical))

    return result
  }

  /// Reads a declaration. Every rule is checked before it returns, and the first broken one throws
  /// `ControllerPackageError.declaration` with text that names the problem.
  public static func parse(_ json: String) throws -> FileDeclaration {
    do {
      return try read(json)
    } catch ControllerPackageError.malformed(let text) {
      throw ControllerPackageError.declaration(text)
    } catch let error as StrictJSONError {
      throw ControllerPackageError.declaration(error.description)
    }
  }

  private static func read(_ json: String) throws -> FileDeclaration {
    let document = try StrictJSONReader.parse(
      Data(json.utf8), maxBytes: ScriptProtocol.maxDeclarationBytes)
    let fields = try document.members(
      of: "the declaration", required: ["permissions"], optional: ["header", "typos"])
    let typos = try readTypos(fields["typos"])

    var id: String?
    var name: String?

    if let header = fields["header"] {
      (id, name) = try readHeader(header, typo: typos[1])
    }

    let elements = try fields["permissions"]!.array("the permissions")

    for (index, element) in elements.enumerated() {
      guard case .object(let members) = element else {
        throw ControllerPackageError.malformed("a permission must be a struct")
      }

      guard members.contains(where: { $0.key == "kind" }) else {
        let place = fields["header"] == nil ? index + 1 : index + 2
        let hint = typos[place].map {
          " It has :\($0), which looks like a misspelled :kind."
        }

        throw ControllerPackageError.malformed(
          "permission \(index + 1) has no :kind." + (hint ?? ""))
      }
    }

    let permissions = try ControllerPermissionReader.read(
      fields["permissions"]!, allowsCapabilities: true, subject: .file)

    if permissions.contains(where: { $0.commandSet != nil }),
      !permissions.contains(where: { $0.kind == .paneControl })
    {
      throw ControllerPackageError.malformed(
        "controller-commands acts on the panes the file's layout opens, so it needs pane-control. "
          + "Add {:kind :pane-control} to the declaration")
    }

    return FileDeclaration(id: id, name: name, permissions: permissions)
  }

  /// The structs the command's reader marked as holding a misspelled `:kind`, by their place among
  /// the declaration's structs, counted from 1. The command's reader owns the judgment of what
  /// looks misspelled, and this only words the message from it.
  private static func readTypos(_ value: StrictJSON?) throws -> [Int: String] {
    guard let value else { return [:] }

    var found: [Int: String] = [:]

    for element in try value.array("the typos") {
      let fields = try element.members(of: "a typo", required: ["struct", "key"])

      found[try fields["struct"]!.integer("a typo's struct")] = try fields["key"]!.string(
        "a typo's key")
    }

    return found
  }

  private static func readHeader(
    _ header: StrictJSON, typo: String?
  ) throws -> (id: String?, name: String?) {
    let members = try header.object("the header")

    let unknown = members.map(\.key).filter { $0 != "id" && $0 != "name" }.sorted()

    if !unknown.isEmpty, let typo {
      throw ControllerPackageError.malformed(
        "the first struct has no :kind, so it is read as the declaration's header. It has "
          + ":\(typo), which looks like a misspelled :kind. Spell it :kind if this is a "
          + "permission. A header takes only :id and :name.")
    }

    if let other = unknown.first {
      throw ControllerPackageError.malformed(
        "the header takes only :id and :name, and it has :\(other)")
    }

    var id: String?
    var name: String?

    for member in members {
      let text = try member.value.string("the header's :\(member.key)")

      if member.key == "id" {
        try ControllerDescriptor.checkID(text)
        id = text
      } else {
        try ControllerDescriptor.checkName(text)
        name = text
      }
    }

    return (id, name)
  }
}

/// The byte-level rules of a declared script file: its size cap, its sidecar signature, and the
/// read that signing makes.
///
/// The command reads the file and its `.sig` once, with the invoker's own access, and sends the
/// bytes. The app opens no path for a declared file. It hashes the bytes it receives, and verifies
/// the signature over them, so a signature that covers other bytes never marks a file as signed.
public enum DeclaredFileBytes {
  /// The most bytes a declared file may hold. It is a packaged file's cap.
  public static let maxBytes = ControllerDescriptor.maxFileBytes

  /// Reads the `.sig` beside `source`, which the caller has resolved. A file with none gives nil,
  /// so it runs as unsigned. The file is opened as the script was: no link followed, a regular
  /// file, and the signature's own size cap.
  ///
  /// A signature that is there and does not read throws a file-signature error, whatever the
  /// reason. A signature that cannot be read never leaves a file to run as an unsigned one. The
  /// bytes are not parsed here. The app verifies them over the bytes it received.
  public static func readSignature(besides source: String) throws -> Data? {
    let path = source + ControllerSignature.fileSuffix
    var info = stat()

    guard lstat(path, &info) == 0 else {
      guard errno == ENOENT else {
        throw ControllerPackageError.fileSignature("cannot read \(path): \(errnoText())")
      }

      return nil
    }

    do {
      return try readFile(
        at: path, what: "the signature \(path)", limit: ControllerSignature.maxBytes)
    } catch ControllerPackageError.contents(let text) {
      throw ControllerPackageError.fileSignature(text)
    } catch ControllerPackageError.io(let text) {
      throw ControllerPackageError.fileSignature(text)
    }
  }

  /// Parses a signature the command sent and verifies it over the file bytes the app received. A
  /// signature that does not parse or verify throws a file-signature error.
  public static func verify(signature bytes: Data, over file: Data) throws -> ControllerSignature {
    do {
      let signature = try ControllerSignature.parse(bytes)

      try signature.verify(file, as: .scriptFile)

      return signature
    } catch ControllerPackageError.signature(let text) {
      throw ControllerPackageError.fileSignature(text)
    } catch ControllerPackageError.contents(let text) {
      throw ControllerPackageError.fileSignature(text)
    }
  }

  /// Reads a script file in place, for signing: a regular file within the size cap, opened without
  /// following a link. The caller resolves the path first.
  public static func bytesForSigning(at path: String) throws -> Data {
    try readFile(at: path, what: "the file \(path)", limit: maxBytes)
  }

  private static func openRegularFile(_ path: String, what: String, limit: Int) throws -> Int32 {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)

    guard descriptor >= 0 else {
      switch errno {
      case ENOENT: throw ControllerPackageError.contents("\(path) does not exist")
      case ELOOP:
        throw ControllerPackageError.contents("\(path) is a link, which uniterm will not follow")
      default: throw ControllerPackageError.io("cannot open \(what): \(errnoText())")
      }
    }

    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      close(descriptor)

      throw ControllerPackageError.contents(
        "\(path) is not a regular file. A pipe or a device cannot be declared.")
    }

    guard info.st_size <= limit else {
      close(descriptor)

      throw ControllerPackageError.contents("\(path) is over \(limit) bytes")
    }

    return descriptor
  }

  private static func readFile(at path: String, what: String, limit: Int) throws -> Data {
    let descriptor = try openRegularFile(path, what: what, limit: limit)

    defer { close(descriptor) }

    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)

      if count < 0, errno == EINTR { continue }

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
}
