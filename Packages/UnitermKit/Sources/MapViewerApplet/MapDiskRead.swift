import AtomicFile
import Foundation
import GeoData
import SourceAccess

/// What a read of a map's file on disk found, for a save and for the checks of the file.
///
/// Nothing is concluded from `unchecked` or `withdrawn`. Neither says that the file is gone, cannot
/// be read, or is as it was.
enum MapOnDisk: Equatable, Sendable {
  /// The file's bytes, and where it is with its links followed, which is where a save writes.
  case bytes(Data, at: URL)

  /// The drive says that nothing is there.
  case missing

  /// Something is there, and the file system refuses to let it be read as a file.
  case unreadable

  /// Whether the file is there, or what it holds, could not be found out, for the reason given.
  case unchecked(reason: String)

  /// The read was taken back, as by a closed tab or a stopped save.
  case withdrawn
}

extension MapOnDisk {
  /// What the read of an open map file says of it. It runs on the drive's thread, since the links of
  /// `path` are followed here.
  ///
  /// The place comes from the path, not from the open file, since the system may name a file with
  /// several hard links by another of them, and a save would then write that one.
  init(_ read: Result<Data, FileReadError>, at path: String) {
    switch read {
    case .success(let bytes):
      self = .bytes(bytes, at: Self.writtenURL(for: path))

    // The file is open by now, so only a refusal says anything of it.
    case .failure(.access(let error)):
      switch error {
      case .permissionDenied, .notARegularFile:
        self = .unreadable

      case .unreadable(_, let reason):
        self = .unchecked(reason: Self.sentence(reason))

      case .unchecked(_, let reason):
        self = .unchecked(reason: reason)

      case .missing, .trashed:
        self = .unchecked(reason: error.localizedDescription)
      }

    // A read on disk stops at the size the file had when it was opened, so only growth passes it.
    case .failure(.tooLarge):
      self = .unchecked(reason: "It changed while it was being read.")
    }
  }

  /// Where a save of `path` writes: the file its links lead to, there or not, in that file's folder
  /// with the folder's links resolved. It asks the file system, which may never answer.
  ///
  /// The last name is never asked for, since a file being swapped can be reported under the staged
  /// file's name. So it keeps the letter case the path or the link gave it.
  static func writtenURL(for path: String) -> URL {
    let followed = AtomicFile.followingLinks(path) as NSString
    var folder = followed.deletingLastPathComponent

    // Foundation may drop a `..` as text, so the file system resolves the folder first. Foundation
    // then spells the result as it spells other paths, such as without a leading `/private`.
    if let real = realpath(folder, nil) {
      defer { free(real) }

      folder =
        URL(fileURLWithPath: String(cString: real), isDirectory: true)
        .resolvingSymlinksInPath().path
    }

    return URL(fileURLWithPath: folder, isDirectory: true)
      .appendingPathComponent(followed.lastPathComponent, isDirectory: false)
  }

  /// Reads an open map file whole, however large it is, since a save compares every byte. It stops
  /// at the size the file has now, so a file that keeps growing is not read without end.
  static func read(
    _ checked: CheckedFile, path: String, into held: ReadBytes, isCancelled: () -> Bool
  ) -> MapOnDisk {
    switch RegularFile.info(of: checked, path: path) {
    case .failure(let error):
      return MapOnDisk(.failure(.access(error)), at: path)

    case .success(let info):
      let read = RegularFile.readAll(
        checked, path: path, limit: info.size, into: held, isCancelled: isCancelled)

      return MapOnDisk(read, at: path)
    }
  }

  /// `reason` as a sentence of its own, since some come from the middle of a longer one. The app's
  /// name stays in lower case.
  static func sentence(_ reason: String) -> String {
    var sentence = reason

    if !sentence.hasPrefix("uniterm"), let first = sentence.first {
      sentence = first.uppercased() + sentence.dropFirst()
    }

    if let last = sentence.last, !".?!".contains(last) { sentence += "." }

    return sentence
  }

  /// What a read that opened no file says of it. A helper gives a refusal only for what a file
  /// system says of a path it really looked at, and calls everything else unchecked.
  init(noFile error: any Error) {
    guard let access = error as? SourceAccessError else {
      let reason = (error as? SourceUncheckedError)?.reason ?? error.localizedDescription

      self = .unchecked(reason: reason)

      return
    }

    switch access {
    case .missing:
      self = .missing

    case .permissionDenied, .notARegularFile, .unreadable:
      self = .unreadable

    case .unchecked(_, let reason):
      self = .unchecked(reason: reason)

    case .trashed:
      self = .unchecked(reason: access.localizedDescription)
    }
  }
}

/// Reads a map's file on disk. It gets the tab's own read to run, which a test holds back or
/// answers in its place.
typealias MapDiskReader =
  @Sendable (_ path: String, _ read: @Sendable () async -> MapOnDisk) async -> MapOnDisk

/// A file layer with the bytes it was parsed from, or why there is none.
typealias MapDocumentRead = Result<(layer: GeoFileLayer, bytes: Data), GeoJSONFileError>

/// Parses a map file whose bytes have been read. It gets the tab's own parse to run, which a test
/// holds back or answers in its place.
typealias MapDocumentParser =
  @Sendable (_ file: URL, _ limits: GeoJSONLimits, _ parse: @Sendable () async -> MapDocumentRead)
  async -> MapDocumentRead
