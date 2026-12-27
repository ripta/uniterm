import AppKit
import AppletKit
import ImageViewerModel

/// A program's load that has taken the tab, watched until it settles.
///
/// A driver's `show` takes the tab when it commits, and its `open` takes a new tab at once. From
/// then on the tab still reads for that driver in two ways: the source's first image loads, and the
/// folder lists. When the driver's read grant ends first, only that work stops. A read already
/// running off the main actor may finish, and nothing it finds reaches the tab.
///
/// An image not shown yet does not load, and the tab says why. A listing that still runs ends with
/// what it has listed, as a folder that could not be listed to its end does, and a status bar
/// segment says so until a Reload lists the folder again. A waiting prefetch is dropped.
///
/// The first image is the driver's until it shows or fails. A step taken while it loads only moves
/// the selection, so the load in flight then is still the driver's. Once it has shown, a step by
/// anyone and a Reload are not the driver's, and they go on. The listing is the driver's only while
/// the scan its load started runs, so a Reload that replaced that scan is left alone.
extension ImageTab {
  /// The pane's words when a driver's grant ended before what it asked for loaded.
  static let drivenGrantEndedText = "The driver's read grant ended before this image loaded."

  /// Watches the load the tab just took for a program's command, under `grant`. A nil grant is a
  /// caller whose access never ends while its run goes on, so nothing is watched.
  ///
  /// An `open` is watched before its source loads. Its listing starts in `adopt`, which notes it.
  func watchDrivenLoad(_ grant: ReadGrantWatch?) {
    guard let grant else { return }

    drivenLoad = grant
    drivenScan = scanTask == nil ? nil : scanGeneration

    grant.onEnd { [weak self, weak grant] in
      guard let self, let grant, self.drivenLoad === grant else { return }

      self.stopDrivenLoad()
    }

    settleDrivenLoad()
  }

  /// True while the watched load's first image has neither shown nor failed. A load that failed
  /// before it chose an image has nothing left to show.
  private var drivenImagePending: Bool {
    if loading != nil { return true }

    if case .problem = phase { return false }

    return committedName == nil
  }

  /// True while the scan the watched load started still runs.
  private var drivenScanRunning: Bool {
    scanTask != nil && drivenScan == scanGeneration
  }

  /// Lets the watched load go once its first image has shown or failed and its listing has ended.
  /// It runs on every refresh and whenever a scan ends.
  func settleDrivenLoad() {
    guard drivenLoad != nil, !drivenImagePending, !drivenScanRunning else { return }

    drivenLoad = nil
    drivenScan = nil
  }

  /// Lets the watched load go without stopping it, so a later end of its grant reaches nothing.
  func releaseDrivenLoad() {
    drivenLoad = nil
    drivenScan = nil
  }

  /// Stops what the watched load still reads, because its grant ended.
  private func stopDrivenLoad() {
    guard !closed else { return }

    let imagePending = drivenImagePending
    let scanRunning = drivenScanRunning

    drivenLoad = nil
    drivenScan = nil

    guard imagePending || scanRunning else { return }

    if scanRunning { endDrivenScan() }

    if let job = prefetch, !job.promoted {
      prefetchTask?.cancel()
      prefetchTask = nil
      prefetch = nil
    }

    let file = record.path.map { URL(fileURLWithPath: $0, isDirectory: record.kind == .folder) }

    guard imagePending else {
      notify(
        .warning,
        "The driver's read grant ended, so \u{201C}\(file?.lastPathComponent ?? "the folder")\u{201D} "
          + "was not listed to the end.", delivery: .message)
      refresh()
      return
    }

    if let running = loading {
      running.cancel()
      loading = nil
      loadGeneration += 1
      landing = nil
    }

    let name = loadingName

    if name != nil {
      navTask?.cancel()
      navTask = nil
      navGeneration += 1

      if client.displaySource != 0 { droppedSource = client.displaySource }

      client.dropDisplay()
      info = nil
      openFile = nil
    }

    showGrantEnded(
      name.flatMap { name in
        file.map {
          $0.lastPathComponent == name ? $0 : $0.appendingPathComponent(name, isDirectory: false)
        }
      } ?? file)
  }

  /// Ends the watched load's listing with what it has listed. The scan's thread stops at its next
  /// entry, and nothing it lists afterwards reaches the tab. A listing with no image in it has
  /// nothing to step through, so it says nothing, as a folder that failed to list does.
  private func endDrivenScan() {
    scanTask?.cancel()
    scanTask = nil
    scanGeneration += 1
    scannedOrder = nil
    listing.finish()
    listingStopped = listing.count > 0
  }

  /// Shows that the load stopped with the grant, fails what waits on it, and tells the user.
  private func showGrantEnded(_ file: URL?) {
    if let loadingName { committedName = loadingName }

    loadingName = nil
    phase = .problem(
      PaneMessage(text: Self.drivenGrantEndedText, offersOpen: true, offersRetry: false))
    failRemote(.unreadable, path: nil)

    if let file { pane?.warnThatLoadFailed(file, AsideFailure.endedWithGrant) }

    refresh()
  }
}
