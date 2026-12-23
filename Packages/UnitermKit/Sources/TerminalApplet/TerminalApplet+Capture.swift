import AppKit
import AppletKit
import TerminalCapture
import TerminalSurface

/// The terminal captures through its session, which draws its current frame on libghostty's render
/// thread. The view capture would leave the terminal's area empty, since libghostty owns that layer.
///
/// The tab's content is the selected session's frame alone. The pane adds the tab bar, which shows
/// from two tabs, the gutter with its command stripes, the command details over the grid, and the
/// link preview that floats over the terminal.
///
/// The frame is drawn fresh each time, from cells brought up to date, so a tab that is not selected,
/// a pane in a background window, and a minimized window each give what the screen would show, and
/// never an earlier frame. A session with no size gives `no-content`.
extension TerminalApplet: PaneCapturing, TabScoping {
  public func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
    guard let identity = caller.identity else { return Set(tabs.map(\.id)) }

    var scope = Set(tabOwners.filter { $0.value == identity }.keys)

    if let source = caller.sourceTab, tabByID(source) != nil {
      scope.insert(source)
    }

    return scope
  }

  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    guard request.target != .fullPage else {
      completion(.failure(CaptureFailure(.unsupportedContent)))
      return
    }

    let tab: Tab

    if let named = request.tab {
      guard let found = tabByID(named) else {
        completion(.failure(CaptureFailure(.unknownTab)))
        return
      }

      tab = found
    } else {
      guard let selected = selectedTab else {
        completion(.failure(CaptureFailure(.noContent)))
        return
      }

      tab = selected
    }

    // A change still waiting for its frame would be missing from the image.
    commandRefresh.flushNow()

    let selected = tab === selectedTab

    if request.target == .pane, !selected {
      completion(.failure(CaptureFailure(.unselectedTab)))
      return
    }

    let shown = request.target == .pane && tabs.count > 1 ? tabs.map(\.id) : [tab.id]

    if let refusal = request.scopeRefusal(shown: shown, scope: tabScope(of: request.caller)) {
      completion(.failure(refusal))
      return
    }

    guard let session = tab.session else {
      guard selected else {
        completion(.failure(CaptureFailure(.noContent)))
        return
      }

      let region =
        request.target == .pane
        ? nil : contentFrame(showingBar: AppletTabList.barShows(forTabCount: tabs.count))
      let drawn = ViewCapture.image(of: view, in: region, scale: request.scale)

      completion(drawn.map { CapturedImage(image: $0, scale: request.scale) })
      return
    }

    TerminalSessionCapture.frame(
      of: session,
      isCurrent: { [weak self, weak tab] in
        guard self != nil, let tab else { return false }
        return tab.session === session
      },
      completion: { [weak self, weak tab] result in
        guard let self, let tab else {
          completion(.failure(CaptureFailure(.renderFailed)))
          return
        }

        switch result {
        case .failure(let failure):
          completion(.failure(failure))

        case .success(let frame):
          if request.target == .tab {
            completion(.success(CapturedImage(image: frame.image, scale: request.scale)))
            return
          }

          // The pane's tab bar is drawn now, and a tab may have opened while the frame was drawn. Its
          // title would show in the image, so the scope is asked again against the tabs as they are.
          if let refusal = request.scopeRefusal(
            shown: self.tabs.map(\.id), scope: self.tabScope(of: request.caller))
          {
            completion(.failure(refusal))
            return
          }

          guard tab === self.selectedTab else {
            completion(.failure(CaptureFailure(.renderFailed)))
            return
          }

          let drawn = ViewCapture.image(
            of: self.view, laying: frame.image, over: session.view,
            above: [self.commandDetails, self.linkPreview],
            scale: request.scale)

          completion(drawn.map { CapturedImage(image: $0, scale: request.scale) })
        }
      })
  }
}
