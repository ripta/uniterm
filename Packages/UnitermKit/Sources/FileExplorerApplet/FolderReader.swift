import Darwin
import Foundation
import SourceAccess
import UniformTypeIdentifiers

/// What a read of a folder reports as it goes.
enum FolderReadEvent: Sendable {
  /// The folder is open. The path is the real path of the descriptor the entries are read from, so
  /// it and the entries describe one folder. Nil when the system gives none.
  case opened(realPath: String?)

  /// The next entries, in the order the disk gives them.
  case entries([FolderEntry])
}

/// Reads one folder through one descriptor. Every call here can block, so none runs on the main
/// thread.
///
/// Every entry is read, hidden ones included. An entry that cannot be read is still listed, with no
/// time and no size. So a folder that can be listed but not searched never looks empty.
enum FolderReader {
  /// `readdir`, which a test replaces to fail or to stall part way.
  typealias NextEntry = @Sendable (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>?

  /// `fstatat`, which a test replaces to answer for a name the disk cannot hold.
  typealias Status =
    @Sendable (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32)
    -> Int32

  static let batchSize = 512

  /// Returns 0 once every entry was delivered, and the `errno` of the failure otherwise. A read
  /// that `isCancelled` ends returns `ECANCELED`, since what it delivered is not the folder.
  static func read(
    _ path: String, batchSize: Int = batchSize, nextEntry: NextEntry = { readdir($0) },
    status: Status = { fstatat($0, $1, $2, $3) }, isCancelled: () -> Bool,
    report: (FolderReadEvent) -> Void
  ) -> Int32 {
    let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)

    guard descriptor >= 0 else { return errno }

    guard let stream = fdopendir(descriptor) else {
      let code = errno
      Darwin.close(descriptor)

      return code
    }

    defer { closedir(stream) }

    let realPath = DescriptorPath.read(descriptor)
    report(.opened(realPath: realPath))

    var batch: [FolderEntry] = []

    while true {
      if isCancelled() { return ECANCELED }

      errno = 0

      guard let next = nextEntry(stream) else {
        let failure = errno

        if failure != 0 { return failure }

        break
      }

      guard let entry = entry(next, in: descriptor, folder: realPath ?? path, status: status)
      else { continue }

      batch.append(entry)

      if batch.count >= batchSize {
        report(.entries(batch))
        batch = []
      }
    }

    if !batch.isEmpty { report(.entries(batch)) }

    return 0
  }

  /// A name as text, and whether the text is the name's own bytes. A name that is not valid UTF-8
  /// is repaired, so it can still be shown.
  static func name(_ raw: UnsafePointer<CChar>) -> (text: String, isExact: Bool) {
    if let exact = String(validatingCString: raw) { return (exact, true) }

    return (String(cString: raw), false)
  }

  /// The entry as `lstat` sees it. It is nil for `.` and `..`, and for an entry removed since the
  /// folder named it. A link is resolved for its kind only.
  private static func entry(
    _ next: UnsafeMutablePointer<dirent>, in descriptor: Int32, folder: String, status: Status
  ) -> FolderEntry? {
    let length = Int(next.pointee.d_namlen)
    let type = Int32(next.pointee.d_type)

    return withUnsafePointer(to: &next.pointee.d_name) { tuple in
      tuple.withMemoryRebound(to: CChar.self, capacity: length + 1) { raw -> FolderEntry? in
        let (name, isExact) = Self.name(raw)

        guard name != ".", name != ".." else { return nil }

        let repairedFrom =
          isExact ? nil : UnsafeRawBufferPointer(start: raw, count: length).map { $0 }

        var info = stat()

        guard status(descriptor, raw, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
          guard errno != ENOENT else { return nil }

          return FolderEntry(
            name: name, isFolder: type == DT_DIR, modified: nil, size: nil, hasExactName: isExact,
            repairedFrom: repairedFrom)
        }

        let mode = info.st_mode & S_IFMT
        var isDirectory = mode == S_IFDIR

        if mode == S_IFLNK {
          var target = stat()

          isDirectory =
            status(descriptor, raw, &target, 0) == 0 && target.st_mode & S_IFMT == S_IFDIR
        }

        let time = info.st_mtimespec

        // A repaired name can be another entry's own, so nothing is asked by it, and the directory
        // stays a folder as one whose type cannot be read does.
        let isFolder =
          isDirectory
          && (!isExact || isFolderType((folder as NSString).appendingPathComponent(name)))

        return FolderEntry(
          name: name,
          isFolder: isFolder,
          modified: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000,
          size: isDirectory ? nil : Int64(info.st_size),
          hasExactName: isExact, repairedFrom: repairedFrom)
      }
    }
  }

  /// True when the directory at `path`, or the one a link there leads to, is a folder to the
  /// catalog and not a package. A directory whose type cannot be read counts as a folder.
  private static func isFolderType(_ path: String) -> Bool {
    let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType

    return type?.conforms(to: .folder) ?? true
  }
}
