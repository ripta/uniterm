import Darwin
import Foundation
import SourceAccess
import SourceTestSupport

@testable import ImageViewerModel

extension SourceOpener {
  /// Opens a fixture as a test needs it, with no lookup helper.
  static func open(path: String) -> Result<OpenedSource, SourceAccessError> {
    let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)

    guard descriptor >= 0 else { return .failure(.posix(errno, path: path)) }

    var info = stat()

    guard fstat(descriptor, &info) == 0 else {
      let code = errno
      Darwin.close(descriptor)

      return .failure(.posix(code, path: path))
    }

    guard info.st_mode & S_IFMT == S_IFDIR else {
      return regularFile(descriptor: descriptor, path: path).map { .file($0) }
    }

    Darwin.close(descriptor)

    let folder = SourceFolder(path: path, identity: FileIdentity(info))

    return .success(.folder(OpenedFolder(folder, access: .testing())))
  }
}
