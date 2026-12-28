import Darwin
import FileWatching
import Foundation
import LookupServing
import LookupWire

/// Looks at and watches this Mac's own disk in the test process, with the helper's own code, for a
/// test that makes real files.
public struct DiskFileLooking: FileLooking {
  private let system = SystemLookups()

  public init() {}

  public func makeWatch(
    report: @escaping @Sendable (FileNameEvent) -> Void
  ) -> any FileWatchHandle {
    Handle(report: report)
  }

  public func watch(_ path: String, on handle: any FileWatchHandle, ask: FileAsk) async
    -> FileWatchAnswer
  {
    guard let handle = handle as? Handle, let asked = LookupPath(path) else {
      return .refused(EINVAL)
    }

    let system = system
    let failure = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: handle.arm(asked, with: system))
      }
    }

    switch failure {
    case nil:
      return .watching

    case .posix(ELOOP):
      guard let link = link(on: asked) else { return .unchecked }

      return .link(at: link.at, target: link.target)

    case .posix(let code):
      return .refused(code)

    case .notRegularFile, .otherFolder:
      return .unchecked
    }
  }

  public func look(_ path: String, ask: FileAsk) async -> FileLookAnswer {
    guard let asked = LookupPath(path) else { return .unchecked }

    switch system.info(asked) {
    case .success(let info):
      guard info.kind == .link else {
        return .found(
          FileSignature(
            device: info.device, inode: info.inode, size: info.size,
            seconds: info.modifiedSeconds, nanoseconds: info.modifiedNanoseconds, mode: info.mode,
            owner: info.ownerID, group: info.groupID))
      }

      guard let target = info.linkTarget.flatMap({ String(data: $0, encoding: .utf8) }) else {
        return .unchecked
      }

      return .link(target: target)

    case .failure(.posix(ELOOP)):
      guard let link = link(on: asked) else { return .unchecked }

      return .linkOnTheWay(at: link.at, target: link.target)

    case .failure(.posix(let code)):
      return code == ENOENT || code == ENOTDIR ? .missing : .unchecked

    case .failure:
      return .unchecked
    }
  }

  private func link(on path: LookupPath) -> (at: String, target: String)? {
    guard let link = system.link(on: path), let text = path.text,
      let target = String(data: link.target, encoding: .utf8)
    else { return nil }

    let names = text.split(separator: "/").prefix(link.name + 1)

    return ("/" + names.joined(separator: "/"), target)
  }

  private final class Handle: FileWatchHandle, @unchecked Sendable {
    private let lock = NSLock()
    private let report: @Sendable (FileNameEvent) -> Void
    private var watch: LookupNameWatch?
    private var isStopped = false

    init(report: @escaping @Sendable (FileNameEvent) -> Void) {
      self.report = report
    }

    deinit {
      watch?.stop()
    }

    func arm(_ path: LookupPath, with system: SystemLookups) -> LookupFailure? {
      let report = report
      let next = system.nameWatch(
        path, retire: { close in DispatchQueue.global().async(execute: close) },
        report: { event in report(event == .changed ? .changed : .lost(.unwatched)) })

      let previous: LookupNameWatch? = lock.withLock {
        guard !isStopped else { return next }

        defer { watch = next }

        return watch
      }

      previous?.stop()

      return next.arm()
    }

    func stop() {
      let ending: LookupNameWatch? = lock.withLock {
        isStopped = true

        defer { watch = nil }

        return watch
      }

      ending?.stop()
    }

    func renew() {}
  }
}

extension FileSignature {
  /// What a path holds now, with every link followed, as a watcher's delivery says it.
  public static func of(path: String) -> FileSignature {
    var info = stat()

    guard stat(path, &info) == 0 else { return .missing }

    return FileSignature(
      device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino,
      size: UInt64(clamping: info.st_size), seconds: Int64(info.st_mtimespec.tv_sec),
      nanoseconds: UInt32(clamping: info.st_mtimespec.tv_nsec), mode: UInt32(info.st_mode),
      owner: info.st_uid, group: info.st_gid)
  }
}
