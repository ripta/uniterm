import AppletKit
import Foundation
import ImageViewerModel
import SourceAccess
import Synchronization

/// A read of an image that came to nothing, in the words the pane shows.
struct ImageReadFailure: Error {
  var text: String
  var code: ImageRemoteFailure
  var offersRetry: Bool
}

/// Set once a copy has its turn and reads the file.
final class CopyStart: Sendable {
  private let started = Atomic(false)

  var hasHappened: Bool { started.load(ordering: .relaxed) }

  func happen() { started.store(true, ordering: .relaxed) }
}

/// The copy that a prefetch makes of an image before the helper may have it. It is a task of its
/// own, so a step to that image can wait for it rather than copy the image a second time.
final class PrefetchCopy: Sendable {
  let task: Task<OpenedImageFile, any Error>
  let start: CopyStart
  private let takenOver = Atomic(false)

  init(_ task: Task<OpenedImageFile, any Error>, start: CopyStart) {
    self.task = task
    self.start = start
  }

  /// The copy is a step's from here on, so ending the prefetch no longer ends it.
  func takeOver() { takenOver.store(true, ordering: .relaxed) }

  /// The prefetch no longer wants the copy.
  func withdraw() {
    if !takenOver.load(ordering: .relaxed) { task.cancel() }
  }
}

/// The reads that bring an image to the decoder.
///
/// The decoder maps the file it is handed, and then waits on the file's drive with no limit. So an
/// image of any other drive than the startup disk is copied to this Mac first, in a turn of its
/// drive, and the decoder gets the copy. uniterm reads nothing of an image on the startup disk, so
/// that one takes no turn.
///
/// Where the disk has no room for a copy, the turn ends with the file itself. The place is not held
/// while the decoder reads it, since the helper keeps an image's source for as long as it shows.
extension ImageTab {
  /// True where `file` must be read in a turn before the decoder may have it.
  func needsCopy(_ file: OpenedImageFile) -> Bool {
    guard !file.isLocalCopy, let reads = pane?.sources.reads else { return false }

    return !reads.isOnStartupDisk(device: file.device)
  }

  /// `file` as the decoder may have it. Cancelling the task takes the read out of its drive's line at
  /// once. A read that is under way lets go of what it has copied.
  ///
  /// With `saysWait`, a read that waits for its turn says so over the pane. `start` is told when the
  /// read has its turn.
  func readable(
    _ file: OpenedImageFile, as kind: ReadKind, saysWait: Bool = true, start: CopyStart? = nil
  ) async throws -> OpenedImageFile {
    guard needsCopy(file), let reads = pane?.sources.reads else { return file }

    let held = LocalCopy.Held()
    let copyImage = copyImage
    let name = "\u{201C}\(file.name)\u{201D}"
    let waiting: DriveWaiting = { [notice = content.readWait] drive in notice.waiting(for: drive) }

    do {
      return try await withTaskCancellationHandler {
        try await reads.run(
          onDriveOf: FileIdentity(device: file.device, inode: 0), as: kind,
          isSelected: { [weak self] in self?.isSelectedTab ?? false },
          waiting: saysWait ? waiting : nil
        ) { turn in
          start?.happen()

          return try copyImage(file, held, { turn.isCancelled })
        }
      } onCancel: {
        held.drop()
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch FileReadError.tooLarge {
      throw ImageReadFailure(
        text: "\(name) is larger than the decoder will map.", code: .limit, offersRetry: false)
    } catch let error as LocalCopyError {
      throw ImageReadFailure(
        text: error.message(for: name), code: .unreadable, offersRetry: true)
    } catch FileReadError.access(let error) {
      throw ImageReadFailure(
        text: error.localizedDescription, code: .unreadable, offersRetry: true)
    }
  }

  /// Copies `file` before it shows. The pane keeps its image meanwhile, and a step away, a close, or
  /// another source withdraws the read, as it withdraws an open.
  func readToShow(_ file: OpenedImageFile) {
    navTask?.cancel()
    navGeneration += 1

    let generation = navGeneration

    navTask = Task { [weak self] in
      let result: Result<OpenedImageFile, any Error>

      do {
        guard let copy = try await self?.readable(file, as: .view) else { return }

        result = .success(copy)
      } catch {
        result = .failure(error)
      }

      guard let self, generation == self.navGeneration, !self.closed else { return }

      self.navTask = nil
      self.showCopy(result, of: file.name)
    }
  }

  /// Makes a copy that the prefetch waits for and a step may take over.
  func startPrefetchCopy(of file: OpenedImageFile) -> PrefetchCopy {
    let start = CopyStart()
    let task = Task { [weak self] in
      guard let self else { throw CancellationError() }

      return try await self.readable(file, as: .prefetch, saysWait: false, start: start)
    }
    let copy = PrefetchCopy(task, start: start)

    prefetchCopy = copy

    return copy
  }

  /// Waits for a copy a step took over from the prefetch, and goes on as if the step had asked for
  /// it.
  func showTakenOver(_ copy: PrefetchCopy, of name: String) {
    let generation = navGeneration

    navTask = Task { [weak self] in
      let result = await withTaskCancellationHandler {
        await copy.task.result
      } onCancel: {
        copy.task.cancel()
      }

      guard let self, generation == self.navGeneration, !self.closed else { return }

      self.navTask = nil

      if case .success = result { self.relisted = false }

      self.showCopy(result, of: name)
    }
  }

  private func showCopy(_ result: Result<OpenedImageFile, any Error>, of name: String) {
    switch result {
    case .success(let copy):
      decode(copy)

    case .failure(let failure as ImageReadFailure):
      loadingName = nil
      holdImage(
        with: failure.text, selected: name, offersRetry: failure.offersRetry, code: failure.code)

    // The task was cancelled, and whoever cancelled it has said what the pane shows.
    case .failure:
      break
    }
  }
}
