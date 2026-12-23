import Foundation

/// Writes a file a person chose, so a crash or a failed write leaves the old file whole.
///
/// This differs from `AtomicFile.write`, which makes a private file for the app's own state. A
/// person's file keeps its permissions and other metadata when it is replaced, and a new file gets
/// the default permissions. The temporary file has a name of its own for every call, so two writes
/// to one path never share one. The name holds no part of the target's, so a target name at the file
/// system's limit still saves.
public enum FileReplacement {
  /// A write whose caller's check said it may not replace the file. The old file stays as it was.
  public struct Declined: Error, LocalizedError, Sendable {
    public var errorDescription: String? { "The file was not replaced." }
  }

  /// Writes beside `url`, then swaps the new file in. A failure removes the temporary file and
  /// leaves the old file as it was.
  ///
  /// Two writes to one path at once each succeed or fail on their own. When neither found a file
  /// there, the one that loses the race to create it replaces the winner's file, so both report a
  /// write, and the later swap is the file that remains.
  public static func writeSynchronously(_ bytes: Data, to url: URL) -> Result<
    Void, any Error
  > {
    writeSynchronously(to: url) { handle in try handle.write(contentsOf: bytes) }
  }

  /// Writes beside `url` through `fill`, which writes the file's bytes to the handle in as many
  /// pieces as it likes, then swaps the new file in. A file too large to hold in memory streams
  /// this way. When `fill` throws, as when its work is cancelled, the temporary file is removed and
  /// the old file stays as it was.
  public static func writeSynchronously(
    to url: URL, _ fill: (FileHandle) throws -> Void
  ) -> Result<Void, any Error> {
    writeSynchronously(to: url, replacingIf: { true }, fill)
  }

  private static func writeSynchronously(
    to url: URL, replacingIf mayReplace: () -> Bool, _ fill: (FileHandle) throws -> Void
  ) -> Result<Void, any Error> {
    let manager = FileManager.default
    let temporary = url.deletingLastPathComponent().appendingPathComponent(
      ".uniterm-\(UUID().uuidString)")

    do {
      try Data().write(to: temporary, options: .withoutOverwriting)

      let handle = try FileHandle(forWritingTo: temporary)

      do {
        try fill(handle)
        try handle.close()
      } catch {
        try? handle.close()
        throw error
      }

      guard mayReplace() else { throw Declined() }

      if manager.fileExists(atPath: url.path) {
        _ = try manager.replaceItemAt(url, withItemAt: temporary)
      } else {
        do {
          try manager.moveItem(at: temporary, to: url)
        } catch  where manager.fileExists(atPath: url.path) {
          _ = try manager.replaceItemAt(url, withItemAt: temporary)
        }
      }

      return .success(())
    } catch {
      try? manager.removeItem(at: temporary)
      return .failure(error)
    }
  }

  /// Runs `writeSynchronously` on a dispatch queue, not on Swift's cooperative pool. A write
  /// parked on a network mount that never answers then holds no pool thread.
  public static func write(_ bytes: Data, to url: URL) async -> Result<Void, any Error> {
    await write(bytes, to: url, replacingIf: { true })
  }

  /// Writes as `write(_:to:)` does, and asks `mayReplace` once the new file is complete, just
  /// before it takes the old one's place. A false answer removes the temporary file, leaves the old
  /// file as it was, and fails with `Declined`.
  ///
  /// `mayReplace` runs on the writing thread. A true answer is the last point at which the caller
  /// can tell the write from one that did not happen.
  public static func write(
    _ bytes: Data, to url: URL, replacingIf mayReplace: @escaping @Sendable () -> Bool
  ) async -> Result<Void, any Error> {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          returning: writeSynchronously(to: url, replacingIf: mayReplace) { handle in
            try handle.write(contentsOf: bytes)
          })
      }
    }
  }
}
