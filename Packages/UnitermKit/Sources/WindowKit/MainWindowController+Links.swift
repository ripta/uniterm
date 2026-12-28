import AppKit
import AppletKit
import PaneModel

extension MainWindowController {
  /// A file a pane lists, which the user asked to open. The act is the user's own, so it walks from
  /// that pane to the nearest pane that opens the file, as File > Open does, and that pane takes
  /// focus. A folder for the terminal opens in a new terminal pane beside it.
  func applet(_ applet: any Applet, in pane: NodeID, open file: URL) {
    guard let routedOpener else {
      statusCenter.post(level: .warning, text: "uniterm cannot open files from this pane.")
      return
    }

    let anchor = RouteAnchor(controller: self, pane: pane)

    Task { @MainActor in
      _ = await routedOpener.openNearest([file], from: anchor)
    }
  }

  /// A click on a path in a pane's text, which walks as a listed file does, once checked.
  func applet(_ applet: any Applet, in pane: NodeID, openShown shown: ShownPath) async {
    guard let routedOpener else {
      statusCenter.post(level: .warning, text: "uniterm cannot open files from this pane.")
      return
    }

    await routedOpener.openShown(shown, from: RouteAnchor(controller: self, pane: pane))
  }

  /// Files the user dropped on a pane. The drop is the user's own act and one batch, as a drop on
  /// the Dock icon is: each file walks from the pane it landed on, and a large batch asks first.
  /// The task is returned so a test can wait for the open to settle.
  @discardableResult
  func applet(
    _ applet: any Applet, in pane: NodeID, openFiles files: [URL]
  ) -> Task<Void, Never>? {
    guard let routedOpener else {
      statusCenter.post(level: .warning, text: "uniterm cannot open files from this pane.")
      return nil
    }

    let anchor = RouteAnchor(controller: self, pane: pane)

    return Task { @MainActor in
      _ = await routedOpener.openNearest(files, from: anchor)
    }
  }

  /// Files the user dropped or picked for a viewer's own pane, which adds a tab for each. Nil with
  /// no router, and the pane then adds the tabs itself.
  func openInPane(_ files: [URL], of pane: NodeID) -> Task<Void, Never>? {
    guard let routedOpener else { return nil }

    return Task { @MainActor in
      await routedOpener.openInPane(files, pane: pane, of: self)
    }
  }

  /// A link a pane asks to open. The open walks outward from that pane, and the pane that takes
  /// the link takes focus, as a routed file's pane does. The pane already applied its own filter,
  /// so the walk never widens what a source may open.
  ///
  /// A user's click or typed address may end in another app. A program's open, such as a
  /// controller's navigate, never does, and the router refuses it when no pane opens it.
  func applet(
    _ applet: any Applet, in pane: NodeID, openLink request: LinkRequest
  ) async -> LinkOpenOutcome {
    let link = request.url

    guard let routedOpener else {
      statusCenter.post(level: .warning, text: "uniterm cannot open links from this pane.")
      return .refused
    }

    let caller: OpenCaller = request.caller == .user ? .user : .program

    let route = await routedOpener.route(
      link, from: RouteAnchor(controller: self, pane: pane), caller: caller,
      lifetime: request.lifetime)

    switch route {
    case .pane(let destination):
      return destination.controller.deliver(link, to: destination.pane)

    case .handedToSystem:
      return .opened

    case .cancelled:
      return .cancelled

    case .refused:
      return .refused
    }
  }

  /// Gives `link` to the pane the walk chose, and moves focus there. A pane that closed since the
  /// walk, or whose applet cannot take a link, refuses with a message.
  private func deliver(_ link: URL, to pane: NodeID) -> LinkOpenOutcome {
    guard contains(pane: pane),
      let receiver = paneArea.applet(for: pane) as? any URLTabOpening
    else {
      statusCenter.post(level: .warning, text: "No pane could take the link.")
      return .refused
    }

    guard receiver.openLink(link) else { return .refused }

    paneArea.focus(pane, keyboard: !isPaletteVisible)

    return .opened
  }
}
