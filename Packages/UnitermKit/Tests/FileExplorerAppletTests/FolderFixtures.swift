import AppKit
import AppletKit
import DirectoryTestSupport
import FileWatching
import LookupPool
import LookupTestSupport
import LookupWire
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// What a fake read of one folder reports.
enum FakeRead: Sendable {
  case opened(realPath: String?)
  case entries([FolderEntry])

  /// The helper dies here.
  case crash
}

extension FolderEntry {
  /// What a helper would send for this entry.
  var looked: LookupEntry {
    // A directory with no size that is not a folder stands for a package.
    let isPackage = kind == .file && size == nil && modified != nil
    let found: LookupKind =
      kind == .link ? .link : kind == .folder || isPackage ? .folder : .regularFile
    let details = modified.map {
      LookupEntryDetails(
        size: UInt64(clamping: size ?? linkSize ?? 0), modifiedSeconds: Int64($0.rounded(.down)),
        modifiedNanoseconds: UInt32(($0 - $0.rounded(.down)) * 1_000_000_000))
    }

    return LookupEntry(
      name: Data(nameBytes), kind: found, details: details,
      contentType: isPackage ? "com.apple.application-bundle" : nil)
  }
}

extension FolderLister {
  typealias Read =
    @Sendable (
      _ path: String, _ isCancelled: @escaping @Sendable () -> Bool, _ report: (FakeRead) -> Void
    ) -> Int32

  /// A lister whose helper reads with `read`. With `maximumInFlight`, its drive takes only that many
  /// calls at once.
  convenience init(
    read: @escaping Read, info: FakeInfo? = nil, maximumInFlight: Int = 8,
    settingApplies: SettingApplies? = nil, watching: FolderWatching? = nil,
    dragPatience: TimeInterval = FolderLister.defaultDragPatience,
    schedule: @escaping LookupSchedule = LookupPool.systemSchedule,
    placing: @escaping FolderPlacing = FolderLister.placeInBackground
  ) {
    let list: FakeListing = { path, isCancelled, report in
      read(path, isCancelled) { event in
        switch event {
        case .opened(let realPath): report(.opened(realPath: realPath))
        case .entries(let entries): report(.entries(entries.map(\.looked)))
        case .crash: report(.crash)
        }
      }
    }
    let helper =
      info.map { FakeLookups(list: list, info: $0, watching: watching) }
      ?? FakeLookups(list: list, watching: watching)

    self.init(
      looking: LookupPool.fake(helper, calls: maximumInFlight), settingApplies: settingApplies,
      dragPatience: dragPatience, schedule: schedule, placing: placing)
  }

  /// A lister that finds every folder empty, at the real path `realPath` gives it.
  static func testing(
    realPath: @escaping @Sendable (String) -> String? = { $0 }, info: FakeInfo? = nil,
    maximumInFlight: Int = 8
  ) -> FolderLister {
    FolderLister(
      read: { path, _, report in
        report(.opened(realPath: realPath(path)))
        return 0
      }, info: info, maximumInFlight: maximumInFlight)
  }

}

extension XCTestCase {
  /// A lister over real helpers, which watches as the app's does.
  func liveLister() -> FolderLister {
    FolderLister(looking: liveLookupPool())
  }
}

/// A check that finds nothing at the paths `exists` refuses.
func fakeInfo(exists: @escaping @Sendable (String) -> Bool) -> FakeInfo {
  { path, _ in
    exists(path) ? .success(FakeLookups.folder(path)) : .failure(.posix(ENOENT))
  }
}

extension DirectoryGate {
  /// A check that parks as this gate's directory checks do.
  var info: FakeInfo {
    { [self] path, _ in
      _ = check(path)
      return .success(FakeLookups.folder(path))
    }
  }
}

/// The home folder of an explorer in a test.
let testHome = ResolvedDirectory.testing("/synthetic/home")

extension FolderEntry {
  static func file(_ name: String, modified: Double = 0, size: Int64 = 1) -> FolderEntry {
    FolderEntry(name: name, isFolder: false, modified: modified, size: size)
  }

  static func folder(_ name: String, modified: Double = 0) -> FolderEntry {
    FolderEntry(name: name, isFolder: true, modified: modified, size: nil)
  }

  /// This entry as a listing gives a name that is not UTF-8: `byte` stands where the name shows
  /// U+FFFD.
  func repaired(_ byte: UInt8 = 0xFF) -> FolderEntry {
    var entry = self
    let parts = name.components(separatedBy: "\u{FFFD}").map { Array($0.utf8) }

    precondition(parts.count > 1, "a repaired name shows U+FFFD")
    entry.nameBytes = Array(parts.joined(separator: [byte]))
    entry.hasExactName = false

    return entry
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
