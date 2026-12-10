import AppKit
import AppletKit
import ImageViewerModel
import SourceAccess

/// What the last `shown` event delivered. An event goes out when the image or the payload changes.
struct ShownEmission: Equatable {
  var name: String
  var payload: JSONValue
}

/// A tab's side of the remote results. Each tab holds its own handles, and each settles on what the
/// tab shows.
extension ImageTab {
  /// What the tab shows once its image has settled, or nil while it loads, steps, or shows none.
  /// A selection that moved ahead of the image on screen is a step still running.
  func currentReport() -> ShownReport? {
    guard phase == .showing, loadingName == nil, let held = shot, let path = held.realPath,
      let selected = listing.current, selected.name == held.name, let index = listing.index
    else { return nil }

    return ShownReport(
      name: held.name, path: path, source: record.path, index: index, count: listing.count,
      partial: !listing.isComplete)
  }

  /// True when `access` may be told about the tab's source and the image on screen.
  func mayTell(_ access: ReadAccess) -> Bool {
    access.mayShow(source: record.path)
      && shot?.realPath.map { access.mayShow(source: $0) } ?? false
  }

  /// Settles the commands waiting on what the tab shows now, and emits `shown` when the image
  /// changed, or when the payload a driver would get changed. It runs on every state change of the
  /// tab, so it does nothing while no command waits and no driver is attached.
  ///
  /// The payload is built with the access the driver holds now. A driver with no read grant is told
  /// only that the image is outside its scope. One whose grant covers the image is told its path,
  /// index, and count. A growing listing changes nothing in a payload that hides them, so it sends
  /// no event. A driver that attaches gets the current state once, through the outlet's attach
  /// hook.
  func observeRemote() {
    let events = pane?.events

    guard !closed, !remote.running.isEmpty || events?.isConnected == true else { return }

    let report = currentReport()

    if let report {
      for entry in remote.running where entry.kind.isNavigation && !entry.isHeld {
        if entry.wanted == nil || entry.wanted == report.name {
          remote.settle(entry.id, .shown(report))
        } else {
          remote.settle(entry.id, .superseded)
        }
      }
    }

    if let report, zoomIsSettled, let viewport = content.viewport {
      let done = ZoomReport(
        isFit: viewport.isFit, scale: viewport.scale / viewport.actualScale, source: report.source,
        path: report.path)
      let waiting = remote.running.filter { $0.kind == .zoom }

      for entry in waiting {
        remote.settle(entry.id, .zoomed(done))
      }

      // A tab off screen decoded that detail only to answer the zoom, so it goes back to the
      // backdrop.
      if isOffScreen, !waiting.isEmpty { releaseZoomOffScreen() }
    }

    guard let events, events.isConnected, let report else { return }

    let access = events.access
    var fields = report.fields(mayShow: { access.mayShow(source: $0) })

    fields["tab"] = .string(id.replyText)

    let payload = JSONValue.object(fields)
    let emission = ShownEmission(name: report.name, payload: payload)

    guard emission != lastEmitted else { return }

    lastEmitted = emission
    events.emit("shown", payload)
  }

  /// A zoom is done when the tab holds what it asked for: fit, or a zoomed image with at least
  /// one tile, or a zoomed animation holding its frames at the zoom's level.
  ///
  /// A tab off screen draws none of it. It still asks the helper for one tile, or one frame, so
  /// that a zoom the helper or a budget refuses fails with the zoom limit rather than reading done.
  private var zoomIsSettled: Bool {
    guard let viewport = content.viewport, !viewport.isFit else { return true }

    if plan.isAnimated { return zoomLevel == nil || zoomedFramesHeld }

    return !tiles.entries.isEmpty
  }

  /// True while a program waits on a zoom. Only then does a tab off screen ask for detail.
  var awaitsProgramZoom: Bool {
    remote.running.contains { $0.kind == .zoom }
  }

  /// The source or the image could not be shown. Every command waiting on it ends as failed.
  /// `path` is the real path of the image that failed. A caller whose scope does not hold it is
  /// told `unreadable`, and so is every caller when the path is not known.
  func failRemote(_ code: ImageRemoteFailure, path: String?) {
    for entry in remote.running where entry.kind.isNavigation && !entry.isHeld {
      remote.settle(entry.id, .failed(code, source: record.path, path: path))
    }
  }

  /// A zoom the helper or a budget refused ends the zoom commands waiting for it.
  func failRemoteZoom() {
    for entry in remote.running where entry.kind == .zoom {
      remote.settle(entry.id, .failed(.zoomLimit, source: record.path, path: shot?.realPath))
    }
  }
}
