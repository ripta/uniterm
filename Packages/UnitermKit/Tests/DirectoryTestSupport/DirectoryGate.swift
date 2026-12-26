@_exported import DirectoryResolution
import Foundation

/// A directory check that parks until the test opens it. It answers that every directory exists.
///
/// Each parked check waits for its own `open()`, so a test can hold one check after another. The
/// test learns that a check is waiting from `waitForCheck`, with no polling. Every wait has a
/// deadline, so a test whose code never reaches its check fails instead of hanging. A check
/// that is not parked answers at once and never signals.
///
/// A gate frees every check it parked when it goes away, so a test that fails early leaves no
/// thread waiting on a semaphore that dies with it.
public final class DirectoryGate: @unchecked Sendable {
  private let opened = DispatchSemaphore(value: 0)
  private let entered = DispatchSemaphore(value: 0)
  private let parked: @Sendable (String) -> Bool
  private let lock = NSLock()
  private var parkedCount = 0
  private var checked: [(path: String, onMain: Bool)] = []

  /// Parks every path.
  public init() {
    parked = { _ in true }
  }

  /// Parks only the paths that match. Every other path answers that it exists.
  public init(parking parked: @escaping @Sendable (String) -> Bool) {
    self.parked = parked
  }

  deinit {
    openAll()
  }

  public var check: @Sendable (String) -> Bool {
    { [self] path in
      lock.withLock { checked.append((path, Thread.isMainThread)) }

      guard parked(path) else { return true }

      lock.withLock { parkedCount += 1 }
      entered.signal()
      _ = opened.wait(timeout: .now() + 10)
      return true
    }
  }

  /// A resolver over this gate with a fixed home.
  public func resolver(home: String = "/synthetic/home") -> DirectoryResolver {
    DirectoryResolver.testing(home: home, exists: check)
  }

  /// Every path the gate was asked about, in the order the checks began.
  public var checkedPaths: [String] {
    lock.withLock { checked.map(\.path) }
  }

  /// True when any check ran on the main thread.
  public var checkedOnMainThread: Bool {
    lock.withLock { checked.contains { $0.onMain } }
  }

  /// Lets one waiting check, or the next one, through.
  public func open() { opened.signal() }

  /// Lets every check that waits now, and any later one, through.
  public func openAll() {
    for _ in 0..<64 { opened.signal() }
  }

  /// Waits until a check is waiting, and returns false once `timeout` seconds pass with none. The
  /// wait runs on a dispatch thread, so the main actor stays free to reach the check.
  public func waitForCheck(timeout: TimeInterval = 10) async -> Bool {
    let entered = self.entered

    return await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(returning: entered.wait(timeout: .now() + timeout) == .success)
      }
    }
  }
}

extension DirectoryResolver {
  /// A resolver whose directories exist when `exists` says so, with a fixed home. The closure may
  /// block, so it runs on a thread of its own.
  public static func testing(
    home: String = "/synthetic/home", exists: @escaping @Sendable (String) -> Bool = { _ in true }
  ) -> DirectoryResolver {
    DirectoryResolver(look: blocking(exists), home: home)
  }

  /// A resolver that looks at this Mac's own disk, for a test that makes real folders.
  public static func onThisDisk(home: String = "/synthetic/home") -> DirectoryResolver {
    testing(home: home) { path in
      var isDirectory: ObjCBool = false

      return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        && isDirectory.boolValue
    }
  }

  /// `exists` as a look.
  public static func blocking(_ exists: @escaping @Sendable (String) -> Bool) -> Look {
    { question in
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: exists(question.path) ? .folder : .notFolder)
        }
      }
    }
  }
}

extension ResolvedDirectory {
  /// A resolved directory for a test that starts a session in a folder it made, or that needs a
  /// value and no check. It comes from a resolver's home, the one place with no check to make.
  public static func testing(_ path: String) -> ResolvedDirectory {
    DirectoryResolver.testing(home: path).home
  }
}
