import Foundation
import SourceAccess
import SourceTestSupport
import WindowKit
import os

/// Where folders lead on this disk, for a test of what rests on the answer. It is the app's own
/// resolver, over a helper that runs in the test process.
public let diskFolders: FolderResolving = { folder in
  await withInProcessLookups { pool in await LookupFolderResolver.tracing(over: pool)(folder) }
}

/// Folders read from this disk, but for those a test has lost, which answer as a drive that no
/// longer does.
public final class SwitchedFolders: Sendable {
  public static let reason = "The drive did not answer."

  private let lost = OSAllocatedUnfairLock(initialState: Set<String>())
  private let hung = OSAllocatedUnfairLock(initialState: Set<String>())

  public init() {}

  /// What stands behind `link` stops answering, while the link itself is still seen.
  public func hang(behind link: String) {
    hung.withLock { _ = $0.insert(link) }
  }

  public func answer(behind link: String) {
    hung.withLock { _ = $0.remove(link) }
  }

  public func lose(_ folder: String) {
    lost.withLock { _ = $0.insert(folder) }
  }

  public func find(_ folder: String) {
    lost.withLock { _ = $0.remove(folder) }
  }

  public var resolving: FolderResolving {
    { folder in
      if self.lost.withLock({ $0.contains(folder) }) { return .unchecked(Self.reason) }

      let found = await diskFolders(folder)
      let silent = self.hung.withLock { $0 }

      guard let links = found.links, let end = links.firstIndex(where: { silent.contains($0.path) })
      else { return found }

      return .unfollowed(
        Self.reason, links: links[..<end] + [LinkPart(path: links[end].path, target: nil)])
    }
  }
}

/// Folders read from this disk, but for those a test holds, whose lookups wait until the test
/// answers them or their caller withdraws.
public final class HeldFolders: Sendable {
  private struct State {
    var held: [String: Int] = [:]
    var waiting: [UInt64: (folder: String, answer: CheckedContinuation<FolderResolution?, Never>)] =
      [:]
    var withdrawn: [String] = []
    var lastID: UInt64 = 0
    var cancelled: Set<UInt64> = []
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())

  public init() {}

  /// Holds the folder's lookups, after letting `passing` of them through.
  public func hold(_ folder: String, after passing: Int = 0) {
    state.withLockUnchecked { $0.held[folder] = passing }
  }

  public var waiting: [String] {
    state.withLockUnchecked { $0.waiting.values.map(\.folder) }
  }

  public var withdrawn: [String] {
    state.withLockUnchecked { $0.withdrawn }
  }

  /// Stops holding the folder, and answers what waits on it with `resolution`, or from the disk.
  public func answer(_ folder: String, with resolution: FolderResolution? = nil) {
    let released = state.withLockUnchecked { state in
      state.held[folder] = nil

      let found = state.waiting.filter { $0.value.folder == folder }

      for id in found.keys { state.waiting[id] = nil }

      return found.values.map(\.answer)
    }

    for continuation in released { continuation.resume(returning: resolution) }
  }

  public var resolving: FolderResolving {
    { folder in await self.look(folder) }
  }

  private func look(_ folder: String) async -> FolderResolution {
    let id = state.withLockUnchecked { state -> UInt64? in
      guard let passing = state.held[folder] else { return nil }

      guard passing == 0 else {
        state.held[folder] = passing - 1

        return nil
      }

      state.lastID += 1

      return state.lastID
    }

    guard let id else { return await diskFolders(folder) }

    let resolution = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let gone = state.withLockUnchecked { state in
          if state.cancelled.remove(id) != nil {
            state.withdrawn.append(folder)

            return true
          }

          state.waiting[id] = (folder, continuation)

          return false
        }

        if gone { continuation.resume(returning: .unchecked(SwitchedFolders.reason)) }
      }
    } onCancel: {
      let continuation = state.withLockUnchecked {
        state -> CheckedContinuation<FolderResolution?, Never>? in
        guard let found = state.waiting.removeValue(forKey: id) else {
          state.cancelled.insert(id)

          return nil
        }

        state.withdrawn.append(found.folder)

        return found.answer
      }

      continuation?.resume(returning: .unchecked(SwitchedFolders.reason))
    }

    if let resolution { return resolution }

    return await diskFolders(folder)
  }
}
