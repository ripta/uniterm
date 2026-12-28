import Darwin
import Foundation
import SourceAccess
import SourceTestSupport
import Synchronization

@testable import ImageViewerModel

extension OpenedFolder {
  /// The listing, for a test that has no reason to be asynchronous. The scan runs on another thread.
  func listNow(supporting types: SupportedImageTypes, sort: ImageSort) -> Result<
    [ListedImage], FolderFailure
  > {
    let done = DispatchSemaphore(value: 0)
    let listed = Mutex<Result<[ListedImage], FolderFailure>>(.success([]))

    Task.detached {
      let result = await self.list(supporting: types, sort: sort)

      listed.withLock { $0 = result }
      done.signal()
    }

    done.wait()

    return listed.withLock { $0 }
  }
}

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
