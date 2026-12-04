import ControllerPackage
import Darwin
import Foundation

/// The input file of a declared script, read once by the command with the invoker's own access.
///
/// The text stays in the command and reaches the script through the `uniterm` module. Only the
/// canonical folder goes to the app, so the app never reads a path a program chose. Every refusal
/// comes before the declaration is sent, so nothing waits on the file and no sheet names it.
struct InputFile: Equatable {
  /// The file's bytes, which are valid UTF-8.
  let text: Data

  /// The canonical path the open descriptor names.
  let path: String

  /// The parent of `path`. It is the folder the run asks to have granted.
  let folder: String

  /// The most bytes an input file may hold. A deck is text, so the cap is far above any deck.
  static let maxBytes = 8 * 1024 * 1024

  /// The flags of the one open. The open never follows a link on the resolved path, never blocks on
  /// a FIFO or a device, and never makes a terminal the command's controlling terminal.
  static let openFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC

  struct Refusal: Error, Equatable {
    let text: String
    let status: Int32
  }

  /// Reads the input file `argument` names, or throws the refusal that says why not.
  ///
  /// The argument is resolved first, so a link or a hard link reaches the file it stands for. The
  /// resolved path is then opened, and the descriptor must be that path's own file and be named by
  /// it. The folder is the parent of the path the descriptor names.
  static func read(_ argument: String, limit: Int = maxBytes) throws -> InputFile {
    if argument.hasPrefix("-") {
      throw Refusal(
        text:
          "\(argument) is in the place of the input file, which comes first, before any option. "
          + "Name the input file right after the script's file. A file whose name starts with "
          + "- takes a path that does not, such as ./\(argument).",
        status: ScriptHelperMain.Exit.usage)
    }

    if isUnderDev(argument) { throw underDev(argument) }

    guard let resolved = resolve(argument) else {
      let code = errno

      throw Refusal(
        text: code == ENOENT
          ? "cannot find the input file \(argument)"
          : "cannot read the input file \(argument): \(String(cString: strerror(code)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    if isUnderDev(resolved) { throw underDev(argument) }

    let descriptor = open(resolved, openFlags)

    guard descriptor >= 0 else {
      let code = errno

      throw Refusal(
        text: code == ELOOP
          ? "\(argument) changed into a link while uniterm opened it"
          : "cannot open the input file \(argument): \(String(cString: strerror(code)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    defer { close(descriptor) }

    var info = stat()

    guard fstat(descriptor, &info) == 0 else {
      throw Refusal(
        text: "cannot read the input file \(argument): \(String(cString: strerror(errno)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    switch info.st_mode & S_IFMT {
    case S_IFREG:
      break

    case S_IFIFO:
      throw Refusal(
        text: "\(argument) is a FIFO, which has no end to read. Name a regular file.",
        status: ScriptHelperMain.Exit.dataError)

    case S_IFDIR:
      throw Refusal(
        text: "\(argument) is a folder. The input file must be a regular file.",
        status: ScriptHelperMain.Exit.dataError)

    default:
      throw Refusal(
        text: "\(argument) is not a regular file. A pipe or a device cannot be an input file.",
        status: ScriptHelperMain.Exit.dataError)
    }

    let path = try namedPath(of: descriptor, expected: resolved, info: info, argument: argument)

    guard info.st_size <= limit else {
      throw tooLarge(argument, limit: limit)
    }

    let text = try readAll(descriptor, argument: argument, limit: limit)

    guard String(validating: text, as: UTF8.self) != nil else {
      throw Refusal(
        text: "\(argument) is not UTF-8 text. The input file must be UTF-8.",
        status: ScriptHelperMain.Exit.dataError)
    }

    let folder = parent(of: path)

    do {
      try InputFolder.validate(folder)
    } catch {
      throw Refusal(
        text:
          "the folder of \(argument) cannot be granted: the path must be at most "
          + "\(InputFolder.maxBytes) bytes with no control character",
        status: ScriptHelperMain.Exit.dataError)
    }

    return InputFile(text: text, path: path, folder: folder)
  }

  /// The path with every link resolved, or nil with `errno` set.
  private static func resolve(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  /// A path under `/dev` names a device or a descriptor of this process. A descriptor of a regular
  /// file would pass the type check, and the folder the text came from would be no folder at all.
  private static func isUnderDev(_ path: String) -> Bool {
    path == "/dev" || path.hasPrefix("/dev/")
  }

  private static func underDev(_ argument: String) -> Refusal {
    Refusal(
      text:
        "\(argument) is under /dev, which names devices and descriptors and not a file in a "
        + "folder. Name a regular file.",
      status: ScriptHelperMain.Exit.dataError)
  }

  private static func tooLarge(_ argument: String, limit: Int) -> Refusal {
    Refusal(
      text: "\(argument) is over the \(limit) byte limit for an input file",
      status: ScriptHelperMain.Exit.dataError)
  }

  /// The path the kernel says the open descriptor names. It must be the file `expected` names, by
  /// device and inode, and the same name under APFS's comparison. A file swapped in between the
  /// resolve and the open fails one of the two.
  private static func namedPath(
    of descriptor: Int32, expected: String, info: stat, argument: String
  ) throws -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))

    guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else {
      throw Refusal(
        text: "cannot tell which file \(argument) opened: \(String(cString: strerror(errno)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    let named = String(
      decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    var current = stat()
    let now: FileIdentity? =
      lstat(expected, &current) == 0 ? FileIdentity(current.st_dev, current.st_ino) : nil

    guard
      descriptorMatches(
        named: named, expected: expected, opened: FileIdentity(info.st_dev, info.st_ino),
        current: now)
    else {
      throw Refusal(
        text:
          "the file uniterm opened for \(argument) is not the file \(expected) names. It may "
          + "have changed while uniterm opened it. Run the script again.",
        status: ScriptHelperMain.Exit.dataError)
    }

    return named
  }

  /// A file's device and inode.
  struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ device: dev_t, _ inode: ino_t) {
      self.device = device
      self.inode = inode
    }
  }

  /// True when the open descriptor is the file `expected` names: the same device and inode as
  /// `expected` has now, and the path the kernel gives the descriptor spells `expected` as APFS
  /// compares names. A nil `current` means `expected` is gone.
  static func descriptorMatches(
    named: String, expected: String, opened: FileIdentity, current: FileIdentity?
  ) -> Bool {
    current == opened
      && InputFolder.comparisonKey(named, using: .alwaysFolding)
        == InputFolder.comparisonKey(expected, using: .alwaysFolding)
  }

  private static func readAll(_ descriptor: Int32, argument: String, limit: Int) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)

      if count < 0, errno == EINTR { continue }

      guard count >= 0 else {
        throw Refusal(
          text: "cannot read the input file \(argument): \(String(cString: strerror(errno)))",
          status: ScriptHelperMain.Exit.noInput)
      }

      if count == 0 { return data }

      data.append(contentsOf: buffer[..<count])

      guard data.count <= limit else { throw tooLarge(argument, limit: limit) }
    }
  }

  private static func parent(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }

    return String(path[..<slash])
  }
}
