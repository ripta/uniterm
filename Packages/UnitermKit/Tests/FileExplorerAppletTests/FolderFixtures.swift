import AppKit
import AppletKit
import DirectoryTestSupport
import Synchronization
import XCTest

@testable import FileExplorerApplet

extension FolderLister {
  /// A lister that finds every folder empty, at the real path `realPath` gives it.
  static func testing(realPath: @escaping @Sendable (String) -> String? = { $0 }) -> FolderLister {
    FolderLister(read: { path, _, report in
      report(.opened(realPath: realPath(path)))
      return 0
    })
  }
}

extension FolderEntry {
  static func file(_ name: String, modified: Double = 0, size: Int64 = 1) -> FolderEntry {
    FolderEntry(name: name, isFolder: false, modified: modified, size: size)
  }

  static func folder(_ name: String, modified: Double = 0) -> FolderEntry {
    FolderEntry(name: name, isFolder: true, modified: modified, size: nil)
  }
}

/// A read that parks until the test lets it go, as a dead mount or a permission prompt does.
final class ParkedRead: Sendable {
  private let released = DispatchSemaphore(value: 0)
  private let entered = DispatchSemaphore(value: 0)
  private let paths = Mutex<[String]>([])
  private let mainThread = Mutex(false)

  /// Every path a read began for, in order.
  var calls: [String] { paths.withLock { $0 } }

  var readOnMainThread: Bool { mainThread.withLock { $0 } }

  /// Parks a read of a path that `parks` accepts. Any other read finds an empty folder.
  func read(parking parks: @escaping @Sendable (String) -> Bool = { _ in true })
    -> FolderLister.Read
  {
    { [self] path, _, report in
      paths.withLock { $0.append(path) }
      if Thread.isMainThread { mainThread.withLock { $0 = true } }

      if parks(path) { park() }

      report(.opened(realPath: path))
      return 0
    }
  }

  /// Parks the calling thread, for a read of the test's own.
  func park() {
    entered.signal()
    _ = released.wait(timeout: .now() + 10)
  }

  func release() {
    for _ in 0..<8 { released.signal() }
  }

  func releaseOne() { released.signal() }

  /// Waits on a dispatch thread until a read is parked, so the main actor stays free. It returns
  /// false once `timeout` seconds pass with none.
  func waitUntilParked(timeout: TimeInterval = 10) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async { [self] in
        continuation.resume(returning: entered.wait(timeout: .now() + timeout) == .success)
      }
    }
  }
}

extension XCTestCase {
  /// A folder by the path `realpath` gives it, removed after the test. The temporary directory is
  /// itself reached through a link.
  func makeRealFolder() throws -> String {
    let folder = NSTemporaryDirectory() + "uniterm-explorer-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

    let pointer = try XCTUnwrap(realpath(folder, nil))
    defer { free(pointer) }

    let real = String(cString: pointer)
    addTeardownBlock { try? FileManager.default.removeItem(atPath: real) }

    return real
  }
}
