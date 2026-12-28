import ControllerPackage
import Darwin
import Foundation
import ScriptWire
import SourceAccess

/// An open descriptor the command keeps for a PDF input. It closes with its last reference, so
/// every path out of the command closes it. The command never reads it.
final class InputDescriptor: Equatable, @unchecked Sendable {
  private(set) var raw: Int32

  init(_ raw: Int32) {
    self.raw = raw
  }

  deinit {
    close()
  }

  /// Closes the descriptor now. Closing twice does nothing.
  func close() {
    guard raw >= 0 else { return }

    Darwin.close(raw)
    raw = -1
  }

  static func == (lhs: InputDescriptor, rhs: InputDescriptor) -> Bool {
    lhs === rhs
  }
}

/// The input file of a declared script, opened once by the command with the invoker's own access.
///
/// A regular file whose canonical name ends in `.pdf`, in any letter case, is a PDF input. The
/// command reads none of its bytes. It keeps the open descriptor, and the app hands it to the
/// sandboxed document helper for the page count and the outline. A directory is a folder input,
/// listed here for its images. Every other regular file is text, read whole.
///
/// The text stays in the command and reaches the script through the `uniterm` module. Only the
/// folder goes to the app, canonical and as it was written, so the app never reads a file a
/// program chose. Every refusal comes before the declaration is sent, so nothing waits on the file
/// and no sheet names it.
struct InputFile: Equatable {
  /// What the input is, which the command decides from the open descriptor and the canonical name.
  enum Kind: Equatable {
    case text
    case pdf
    case folder

    /// The keyword `uniterm/input-kind` returns.
    var word: String {
      switch self {
      case .text: return "text"
      case .pdf: return "pdf"
      case .folder: return "folder"
      }
    }
  }

  let kind: Kind

  /// The file's bytes, which are valid UTF-8. Empty for a PDF or a folder.
  let text: Data

  /// The canonical path the open descriptor names.
  let path: String

  /// The folder the run asks to have granted: the parent of `path`, or `path` itself for a folder
  /// input.
  let folder: String

  /// The same folder as the user named it, absolute and with its links unresolved. An approval
  /// names it, so it follows a link that later leads elsewhere.
  var written: String

  /// The canonical base name, the last component of `path`.
  let name: String

  /// A folder input's image names, in natural order. Empty for another kind.
  let images: [String]

  /// What the command tells the user on stderr about the input, or nil.
  var warning: String?

  /// `readdir`, which a test replaces to list a name the disk cannot hold.
  typealias NextEntry = (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>?

  /// A PDF input's open descriptor, or nil for another kind.
  let descriptor: InputDescriptor?

  /// A PDF input's page count and outline, once the app has answered with them.
  var pages: ScriptInputIndex?

  init(
    text: Data, path: String, folder: String, kind: Kind = .text, name: String? = nil,
    images: [String] = [], descriptor: InputDescriptor? = nil, pages: ScriptInputIndex? = nil
  ) {
    self.kind = kind
    self.text = text
    self.path = path
    self.folder = folder
    written = folder
    self.name = name ?? InputFile.lastComponent(of: path)
    self.images = images
    self.descriptor = descriptor
    self.pages = pages
  }

  /// The most bytes an input file may hold. A deck is text, so the cap is far above any deck.
  static let maxBytes = 8 * 1024 * 1024

  /// The most images a folder deck may list.
  static let maxImages = 5_000

  /// The most directory entries the listing looks at, which bounds a folder of any size.
  static let maxFolderEntries = 50_000

  /// The extensions of the files a folder deck lists, in lower case. The viewer must serve every
  /// one as a raster image, which a test proves against its own table. A name with any other
  /// extension is left out, and so is a `.pdf`, since a folder deck is images.
  static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp",
  ]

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
  /// it. The folder is the parent of the path the descriptor names, or the folder itself.
  static func read(
    _ argument: String, limit: Int = maxBytes, reading: RealPath.Reader = RealPath.system,
    nextEntry: NextEntry = { readdir($0) }
  ) throws -> InputFile {
    if argument.hasPrefix("-") {
      throw Refusal(
        text:
          "\(argument) is in the place of the input file, which comes first, before any option. "
          + "Name the input file right after the script's file. A file whose name starts with "
          + "- takes a path that does not, such as ./\(argument).",
        status: ScriptHelperMain.Exit.usage)
    }

    if isUnderDev(argument) { throw underDev(argument) }

    let resolved: String

    switch RealPath.of(argument, reading: reading) {
    case .path(let found):
      resolved = found

    case .notUTF8:
      throw notUTF8(argument)

    case .failed(let code):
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

    var keep = false

    defer { if !keep { close(descriptor) } }

    var info = stat()

    guard fstat(descriptor, &info) == 0 else {
      throw Refusal(
        text: "cannot read the input file \(argument): \(String(cString: strerror(errno)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    let isFolder: Bool

    switch info.st_mode & S_IFMT {
    case S_IFREG:
      isFolder = false

    case S_IFDIR:
      isFolder = true

    case S_IFIFO:
      throw Refusal(
        text: "\(argument) is a FIFO, which has no end to read. Name a regular file or a folder.",
        status: ScriptHelperMain.Exit.dataError)

    default:
      throw Refusal(
        text:
          "\(argument) is not a regular file or a folder. A pipe or a device cannot be an input "
          + "file.",
        status: ScriptHelperMain.Exit.dataError)
    }

    let path = try namedPath(of: descriptor, expected: resolved, info: info, argument: argument)
    let name = lastComponent(of: path)

    if isFolder {
      var input = try folderInput(
        descriptor: descriptor, path: path, name: name, argument: argument, nextEntry: nextEntry)

      input.written = writtenFolder(of: argument, canonical: input.folder, isFolder: true)

      return input
    }

    if isPDFName(name) {
      let folder = try grantedFolder(parent(of: path), argument: argument)

      keep = true

      var input = InputFile(
        text: Data(), path: path, folder: folder, kind: .pdf, name: name,
        descriptor: InputDescriptor(descriptor))

      input.written = writtenFolder(of: argument, canonical: folder, isFolder: false)

      return input
    }

    guard info.st_size <= limit else {
      throw tooLarge(argument, limit: limit)
    }

    let text = try readAll(descriptor, argument: argument, limit: limit)

    guard String(validating: text, as: UTF8.self) != nil else {
      throw Refusal(
        text: "\(argument) is not UTF-8 text. The input file must be UTF-8.",
        status: ScriptHelperMain.Exit.dataError)
    }

    var input = InputFile(
      text: text, path: path, folder: try grantedFolder(parent(of: path), argument: argument),
      kind: .text, name: name)

    input.written = writtenFolder(of: argument, canonical: input.folder, isFolder: false)

    return input
  }

  /// The folder `argument` names, as it is written. It stands for `canonical` only while it leads
  /// there, and otherwise `canonical` is named.
  static func writtenFolder(
    of argument: String, canonical: String, isFolder: Bool,
    heldName: (String) -> String? = InputFile.heldName
  ) -> String {
    guard let path = absolutePath(of: argument) else { return canonical }

    // A file that is itself a link names a file elsewhere, so the folder it was written in says
    // nothing of the folder granted. An approval then names where the file is, and uniterm asks
    // again once the link leads to another folder.
    if !isFolder, isLink(path) { return canonical }

    let written = isFolder ? path : parent(of: path)

    guard written != "/", (try? InputFolder.validate(written)) != nil,
      case .path(let real) = RealPath.of(written),
      InputFolder.comparisonKey(real, using: .alwaysFolding)
        == InputFolder.comparisonKey(canonical, using: .alwaysFolding)
    else { return canonical }

    // A respelled path that does not lead where the typed one does would name another folder, or
    // none, so the typed one stays.
    let spelled = spelledAsHeld(written, heldName: heldName)

    guard case .path(let other) = RealPath.of(spelled), other == real else { return written }

    return spelled
  }

  /// `path` with each name as its volume holds it. An approval records the links of a path by
  /// their spelling, so a volume that ignores case must not leave one folder with two of them. A
  /// link's own name is read, and it is not followed.
  private static func spelledAsHeld(_ path: String, heldName: (String) -> String?) -> String {
    var spelled = ""

    for name in path.split(separator: "/") {
      let typed = spelled + "/" + name

      // Only a name that the folding of case and composition takes for the typed one is used.
      if let held = heldName(typed),
        InputFolder.comparisonKey("/" + held, using: .alwaysFolding)
          == InputFolder.comparisonKey("/" + name, using: .alwaysFolding)
      {
        spelled += "/" + held
      } else {
        spelled = typed
      }
    }

    return spelled
  }

  static func heldName(at path: String) -> String? {
    var wanted = attrlist()
    wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    wanted.commonattr = attrgroup_t(ATTR_CMN_NAME)

    var answer = [UInt8](repeating: 0, count: 1024)
    let options = UInt32(FSOPT_NOFOLLOW)

    guard getattrlist(path, &wanted, &answer, answer.count, options) == 0 else { return nil }

    // The answer is its length, then where the name starts from the reference that says so, then
    // the name's length with its terminator.
    return answer.withUnsafeBytes { bytes in
      let reference = MemoryLayout<UInt32>.size
      let offset = Int(bytes.loadUnaligned(fromByteOffset: reference, as: Int32.self))
      let length = Int(bytes.loadUnaligned(fromByteOffset: reference + 4, as: UInt32.self))
      let start = reference + offset

      guard length > 1, offset > 0, start + length <= bytes.count else { return nil }

      return String(bytes: bytes[start..<(start + length - 1)], encoding: .utf8)
    }
  }

  /// `argument` made absolute, with no empty, `.`, or `..` component. A `..` goes up from where
  /// the path before it leads, as the kernel reads it, and never by its spelling.
  private static func absolutePath(of argument: String) -> String? {
    var names: [Substring] = []

    if !argument.hasPrefix("/") {
      guard let current = getcwd(nil, 0) else { return nil }

      defer { free(current) }

      guard let text = String(validatingCString: current) else { return nil }

      names = text.split(separator: "/")
    }

    for name in argument.split(separator: "/") where name != "." {
      guard name == ".." else {
        names.append(name)

        continue
      }

      guard case .path(let real) = RealPath.of("/" + names.joined(separator: "/")) else {
        return nil
      }

      names = real.split(separator: "/").dropLast()
    }

    return "/" + names.joined(separator: "/")
  }

  private static func isLink(_ path: String) -> Bool {
    var info = stat()

    return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
  }

  /// True when the name ends in `.pdf` in any letter case.
  static func isPDFName(_ name: String) -> Bool {
    name.lowercased().hasSuffix(".pdf")
  }

  /// True when a folder deck lists a file of this name: it does not start with a dot, and its last
  /// extension is in the table.
  static func isImageName(_ name: String) -> Bool {
    guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."), dot != name.startIndex else {
      return false
    }

    return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
  }

  private static func grantedFolder(_ folder: String, argument: String) throws -> String {
    do {
      try InputFolder.validate(folder)
    } catch {
      throw Refusal(
        text:
          "the folder of \(argument) cannot be granted: the path must be at most "
          + "\(InputFolder.maxBytes) bytes with no control character",
        status: ScriptHelperMain.Exit.dataError)
    }

    return folder
  }

  private static func folderInput(
    descriptor: Int32, path: String, name: String, argument: String, nextEntry: NextEntry
  ) throws -> InputFile {
    guard path != "/" else {
      throw Refusal(
        text: "\(argument) is the root folder, which cannot be a deck. Name a folder inside it.",
        status: ScriptHelperMain.Exit.dataError)
    }

    let folder = try grantedFolder(path, argument: argument)
    var unnamed = 0
    let images = try listImages(
      in: descriptor, folder: folder, argument: argument, nextEntry: nextEntry,
      unnamed: { unnamed += 1 })

    var input = InputFile(
      text: Data(), path: path, folder: folder, kind: .folder, name: name, images: images)

    if unnamed > 0 {
      let left =
        unnamed == 1
        ? "1 image whose name is not valid UTF-8. Rename it"
        : "\(unnamed) images whose names are not valid UTF-8. Rename them"

      input.warning = "warning: the deck folder \(argument) leaves out \(left) to include it."
    }

    return input
  }

  /// The image files of the folder `descriptor` holds, in natural name order.
  ///
  /// The listing goes through a duplicate of the descriptor, so the folder it names is the one the
  /// open checked. It skips names that start with a dot, such as AppleDouble files. Each candidate
  /// is opened with `openat`, which follows a link, and kept only when it is a regular file whose
  /// real path lies inside the folder and outside the protected places. That is the rule
  /// `ScopedOpen` applies, so a listed name opens under the grant. A FIFO is opened without
  /// blocking and then left out, as are a folder, a socket, a dangling link, and a name that is not
  /// UTF-8 or holds a control character. `unnamed` runs once for each image name left out for not
  /// being UTF-8.
  static func listImages(
    in descriptor: Int32, folder: String, argument: String, entryLimit: Int = maxFolderEntries,
    imageLimit: Int = maxImages, nextEntry: NextEntry = { readdir($0) }, unnamed: () -> Void = {}
  ) throws -> [String] {
    let copy = dup(descriptor)

    guard copy >= 0, let directory = fdopendir(copy) else {
      let code = errno

      if copy >= 0 { close(copy) }

      throw Refusal(
        text: "cannot list the folder \(argument): \(String(cString: strerror(code)))",
        status: ScriptHelperMain.Exit.noInput)
    }

    defer { closedir(directory) }

    rewinddir(directory)

    let folderNames = PathComparison.plainComponents(of: folder) ?? []
    let comparison = PathComparison.ofVolume(at: folder)
    let protected = ProtectedLocations.current.resolvingLinks()

    var scanned = 0
    var images: [String] = []

    while let entry = nextEntry(directory) {
      let raw = withUnsafePointer(to: &entry.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
      }

      if raw == "." || raw == ".." { continue }

      scanned += 1

      guard scanned <= entryLimit else {
        throw Refusal(
          text:
            "the folder \(argument) holds more than \(entryLimit) entries, over the limit "
            + "for a deck. Name a smaller folder.",
          status: ScriptHelperMain.Exit.dataError)
      }

      guard isImageName(raw) else { continue }

      guard String(validating: nameBytes(of: entry), as: UTF8.self) != nil else {
        unnamed()

        continue
      }

      guard isListable(rawName: entry, as: raw) else { continue }

      let file = openat(dirfd(directory), raw, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)

      guard file >= 0 else { continue }

      defer { close(file) }

      var info = stat()

      guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        let real = DescriptorPath.read(file), let names = PathComparison.plainComponents(of: real),
        names.count > folderNames.count, comparison.isInside(names, folderNames),
        protected.place(holding: names, strictlyInside: folderNames) == nil
      else { continue }

      images.append(raw)

      guard images.count <= imageLimit else {
        throw Refusal(
          text:
            "the folder \(argument) holds more than \(imageLimit) images, over the limit for a "
            + "deck. Name a smaller folder.",
          status: ScriptHelperMain.Exit.dataError)
      }
    }

    return images.sorted(by: naturalLess)
  }

  /// True when the entry's name is valid UTF-8 as it stands and holds no control character, so the
  /// name the script sees is the name the open used.
  private static func isListable(rawName entry: UnsafeMutablePointer<dirent>, as text: String)
    -> Bool
  {
    guard String(validating: nameBytes(of: entry), as: UTF8.self) == text else { return false }

    return !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }

  private static func nameBytes(of entry: UnsafeMutablePointer<dirent>) -> [UInt8] {
    withUnsafePointer(to: &entry.pointee.d_name) {
      $0.withMemoryRebound(to: UInt8.self, capacity: Int(NAME_MAX) + 1) { pointer in
        Array(UnsafeBufferPointer(start: pointer, count: Int(entry.pointee.d_namlen)))
      }
    }
  }

  /// Orders names the way a person counts: runs of digits by value, other text without regard to
  /// ASCII case. It reads bytes only, so no locale or collation table decides it, and a tie falls
  /// to the raw bytes. A name is never equal to a different one.
  static func naturalLess(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8)
    let right = Array(rhs.utf8)

    func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    func folded(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte }

    var i = 0
    var j = 0

    while i < left.count && j < right.count {
      if isDigit(left[i]) && isDigit(right[j]) {
        var iEnd = i
        var jEnd = j

        while iEnd < left.count && isDigit(left[iEnd]) { iEnd += 1 }
        while jEnd < right.count && isDigit(right[jEnd]) { jEnd += 1 }

        var iStart = i
        var jStart = j

        while iStart < iEnd - 1 && left[iStart] == 0x30 { iStart += 1 }
        while jStart < jEnd - 1 && right[jStart] == 0x30 { jStart += 1 }

        let iRun = left[iStart..<iEnd]
        let jRun = right[jStart..<jEnd]

        if iRun.count != jRun.count { return iRun.count < jRun.count }

        for (a, b) in zip(iRun, jRun) where a != b { return a < b }

        i = iEnd
        j = jEnd
        continue
      }

      let a = folded(left[i])
      let b = folded(right[j])

      if a != b { return a < b }

      i += 1
      j += 1
    }

    if left.count - i != right.count - j { return left.count - i < right.count - j }

    return left.lexicographicallyPrecedes(right)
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

  static func notUTF8(_ argument: String) -> Refusal {
    Refusal(
      text:
        "\(argument) leads to a path that is not valid UTF-8, so uniterm cannot name the file. "
        + "Rename the part of the path that is not.",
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
    let named: String

    switch DescriptorPath.lookUp(descriptor) {
    case .path(let found):
      named = found

    case .notUTF8:
      throw notUTF8(argument)

    case .failed(let code):
      throw Refusal(
        text: "cannot tell which file \(argument) opened: \(String(cString: strerror(code)))",
        status: ScriptHelperMain.Exit.noInput)
    }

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

  static func lastComponent(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }

    return String(path[path.index(after: slash)...])
  }
}
