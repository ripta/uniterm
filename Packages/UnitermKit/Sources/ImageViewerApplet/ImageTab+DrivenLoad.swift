import AppKit
import AppletKit
import ImageViewerModel

/// A program's load that has taken the tab, watched until it settles.
///
/// A driver's `show` takes the tab when it commits, and its `open` takes a new tab at once. From
/// then on the tab still reads for that driver: the source's first image decodes, and the folder
/// lists. When the driver's read grant ends first, that work stops. A read already running off the
/// main actor may finish, and nothing it finds reaches the tab. The listing keeps what it has
/// listed and stays partial. An image not decoded yet does not show, and the tab says why. A waiting
/// prefetch is dropped. The tab keeps what it already shows.
///
/// The load settles once its first image shows and its listing ends, or once it fails. That is the
/// boundary. What the user does in the tab afterwards, such as stepping or Reload, is the user's own
/// and goes on as for any source.
extension ImageTab {
  /// The pane's words when a driver's grant ended before what it asked for loaded.
  static let drivenGrantEndedText = "The driver's read grant ended before this image loaded."

  /// Watches the load the tab just took for a program's command, under `grant`. A nil grant is a
  /// caller whose access never ends while its run goes on, so nothing is watched.
  func watchDrivenLoad(_ grant: ReadGrantWatch?) {
    guard let grant else { return }

    drivenLoad = grant

    grant.onEnd { [weak self, weak grant] in
      guard let self, let grant, self.drivenLoad === grant else { return }

      self.stopDrivenLoad()
    }

    settleDrivenLoad()
  }

  /// Lets the watched load go once it has settled. It runs on every refresh.
  func settleDrivenLoad() {
    guard drivenLoad != nil else { return }

    if case .problem = phase {
      drivenLoad = nil
      return
    }

    guard phase == .showing, loading == nil, loadingName == nil, scanTask == nil,
      listing.isComplete
    else { return }

    drivenLoad = nil
  }

  /// Stops what the watched load still reads, because its grant ended.
  private func stopDrivenLoad() {
    guard !closed else { return }

    drivenLoad = nil

    let file = record.path.map { URL(fileURLWithPath: $0) }

    if let running = loading {
      running.cancel()
      loading = nil
      loadGeneration += 1
      landing = nil
      showGrantEnded(file)
      return
    }

    if scanTask != nil {
      scanTask?.cancel()
      scanTask = nil
      scanGeneration += 1
      reloadBuffer = nil
      scannedOrder = nil
    }

    prefetchTask?.cancel()
    prefetchTask = nil
    prefetch = nil

    if let name = loadingName {
      navTask?.cancel()
      navTask = nil
      navGeneration += 1
      droppedSource = client.displaySource
      client.dropDisplay()
      info = nil
      openFile = nil
      showGrantEnded(
        file.map { $0.lastPathComponent == name ? $0 : $0.appendingPathComponent(name) })
      return
    }

    notify(
      .warning,
      "The driver's read grant ended, so \u{201C}\(file?.lastPathComponent ?? "the folder")\u{201D} "
        + "was not listed to the end.", delivery: .message)
    refresh()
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
