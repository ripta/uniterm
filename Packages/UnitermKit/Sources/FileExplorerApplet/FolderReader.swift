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

  static let batchSize = 512

  /// Opens a folder for its entries, or returns -1 with `errno` set.
  private static func openFolder(_ path: String) -> Int32 {
    Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
  }

  /// The real path a read of `path` would report now, or nil when the folder cannot be opened.
  ///
  /// A listing and a later check of the same folder must spell it alike, so both open it the same way
  /// and ask the descriptor. `realpath` keeps names such as `/System/Volumes/Data/Users` that a
  /// descriptor reports as `/Users`, and it answers for a folder that cannot be opened.
  static func realPath(of path: String) -> String? {
    let descriptor = openFolder(path)

    guard descriptor >= 0 else { return nil }

    defer { Darwin.close(descriptor) }

    return DescriptorPath.read(descriptor)
  }

  /// Returns 0 once every entry was delivered, and the `errno` of the failure otherwise. A read
  /// that `isCancelled` ends returns `ECANCELED`, since what it delivered is not the folder.
  static func read(
    _ path: String, batchSize: Int = batchSize, nextEntry: NextEntry = { readdir($0) },
    isCancelled: () -> Bool, report: (FolderReadEvent) -> Void
  ) -> Int32 {
    let descriptor = openFolder(path)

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

      guard let entry = entry(next, in: descriptor, folder: realPath ?? path) else { continue }

      batch.append(entry)

      if batch.count >= batchSize {
        report(.entries(batch))
        batch = []
      }
    }

    if !batch.isEmpty { report(.entries(batch)) }

    return 0
  }

  /// The entry as `lstat` sees it. It is nil for `.` and `..`, and for an entry removed since the
  /// folder named it. A link is resolved for its kind only.
  private static func entry(
    _ next: UnsafeMutablePointer<dirent>, in descriptor: Int32, folder: String
  ) -> FolderEntry? {
    let length = Int(next.pointee.d_namlen)
    let type = Int32(next.pointee.d_type)

    return withUnsafePointer(to: &next.pointee.d_name) { tuple in
      tuple.withMemoryRebound(to: CChar.self, capacity: length + 1) { raw -> FolderEntry? in
        let name = String(cString: raw)

        guard name != ".", name != ".." else { return nil }

        var info = stat()

        guard fstatat(descriptor, raw, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
          guard errno != ENOENT else { return nil }

          return FolderEntry(name: name, isFolder: type == DT_DIR, modified: nil, size: nil)
        }

        let mode = info.st_mode & S_IFMT
        var isDirectory = mode == S_IFDIR

        if mode == S_IFLNK {
          var target = stat()

          isDirectory =
            fstatat(descriptor, raw, &target, 0) == 0 && target.st_mode & S_IFMT == S_IFDIR
        }

        let time = info.st_mtimespec

        let isFolder =
          isDirectory && isFolderType((folder as NSString).appendingPathComponent(name))

        return FolderEntry(
          name: name,
          isFolder: isFolder,
          modified: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000,
          size: isDirectory ? nil : Int64(info.st_size))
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
