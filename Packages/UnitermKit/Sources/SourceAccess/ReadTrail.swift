import Synchronization

/// The real paths of the files a tab's reads opened, by the path each was read as.
///
/// A tab follows its path, so the file it read there need not be the one the path names: a link left
/// at the path leads anywhere. A program is so judged by every file the tab read there, and not only
/// by the last, since a result or a listing made from an earlier read can still be asked for. A read
/// notes its file from the drive's thread.
public final class ReadTrail: Sendable {
  private let files = Mutex<[String: Set<String>]>([:])

  public init() {}

  /// Records the file a read of `sources` opened. A file the system names no path for is recorded
  /// as the empty path, which no read scope holds.
  public func note(_ file: CheckedFile, for sources: [String]) {
    insert(
      file.facts?.realPath ?? file.file.withDescriptor { DescriptorPath.read($0) }, for: sources)
  }

  /// Records the file open as `descriptor`, as `note(_:for:)` does.
  public func note(descriptor: Int32, for sources: [String]) {
    insert(DescriptorPath.read(descriptor), for: sources)
  }

  private func insert(_ realPath: String?, for sources: [String]) {
    let real = realPath ?? ""

    files.withLock { files in
      for source in sources { files[source, default: []].insert(real) }
    }
  }

  /// The real paths of every file read as `source`, or none for no source.
  public func realPaths(of source: String?) -> [String] {
    guard let source else { return [] }

    return files.withLock { Array($0[source] ?? []) }
  }
}
