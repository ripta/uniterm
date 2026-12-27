import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel
import SourceAccess

extension RoutedOpener {
  /// Adds a tab for each file the user dropped or picked for a viewer's own pane. The pane's applet
  /// takes each file whatever its type, so nothing is routed. Each is looked at and opened by a
  /// lookup helper first, as a routed file is, and one that takes long waits in the window's banner.
  ///
  /// Returns once every file has its tab or was given up.
  func openInPane(
    _ files: [URL], pane: NodeID, of controller: MainWindowController, again: Bool = false
  ) async {
    guard let applet = controller.paneArea.applet(for: pane) as? any TabAdding else { return }

    let anchor = RouteAnchor(controller: controller, pane: pane)
    let context = context(for: anchor, request: OpenRequest(isBatch: false))

    context.retry = RetryGroup(order: files) { [weak self, weak controller, weak applet] retried in
      Task {
        guard let self else { return }

        // The pane the files were for may have closed since. The press still asks for them.
        guard let controller, let applet, controller.paneArea.applet(for: pane) === applet else {
          _ = await self.openNearest(retried, from: nil, again: true)
          return
        }

        await self.openInPane(retried, pane: pane, of: controller, again: true)
      }
    }

    let looks = looks(at: files, again: again)

    await settle(looks)

    var adds: [Task<Void, Never>] = []
    var waiting: [PendingLook] = []

    let land: @MainActor (PendingLook, _ waited: Bool) -> Void = {
      [weak self, weak controller, weak applet] look, waited in
      // A pane the user closed takes nothing more.
      guard let self, let controller, let applet, windows.holds(controller),
        controller.paneArea.applet(for: pane) === applet
      else { return }

      if let add = add(look, to: applet, of: files.count, waited: waited, context: context) {
        adds.append(add)
      }
    }

    for look in looks {
      if look.result == nil { waiting.append(look) } else { land(look, false) }
    }

    showUnchecked(for: context)

    let held = hold(waiting, for: context)

    await follow(held, for: context) { [weak self] look in
      land(look, true)
      self?.showUnchecked(for: context)
    }?.value

    for add in adds { await add.value }
  }

  /// Adds the tab of one file that answered. A file the helper could not open still gets its tab,
  /// which says why, and one whose drive did not answer stays in the banner.
  private func add(
    _ look: PendingLook, to applet: any TabAdding, of total: Int, waited: Bool,
    context: OpenContext
  ) -> Task<Void, Never>? {
    let file = look.file
    let source: SourceFile
    let start: String

    switch look.handOver() {
    case nil:
      return nil

    case .unchecked(let reason):
      let message = couldNotCheck(file, reason: reason, for: context)
      summarizeLate([message], total: total, anchor: context.anchor, for: context)

      return nil

    case .refused(let refusal):
      source = SourceFile(file, without: RefusedSource(file: file, refusal: refusal))
      start = SourceStartDirectory.of(file, isFolder: false)

    case .found(let facts):
      source = self.source(for: file, facts: facts)
      start = SourceStartDirectory.of(file, isFolder: facts.kind == .folder)
    }

    // A file that waited takes the tab's selection only from a user who has not moved on.
    let focus = waited ? mayFocus(context) : mayFocusAtOnce(context)
    context.landed = true

    return applet.addTab(chosen: source, startDirectory: start, behind: !focus)
  }
}
