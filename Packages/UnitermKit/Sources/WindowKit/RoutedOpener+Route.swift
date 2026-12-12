import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel

/// Where one link goes. The router only says. Delivery is the caller's.
public enum OpenRoute {
  /// The nearest pane that opens the link, in the origin's window.
  case pane(RouteAnchor)

  /// No pane opened the link, and the user let the system handle it.
  case handedToSystem(URL)

  /// The user cancelled a question, and nothing opens.
  case cancelled

  /// The target cannot open. The reason is already posted.
  case refused(String)
}

extension RoutedOpener {
  /// The addresses a link may be long before a question shows only the start of it.
  static let questionAddressLimit = 200

  /// Decides where one link goes by walking the origin's window. A link resolves by scheme rank
  /// alone. Only panes of the winning applet are candidates, and distance picks among them.
  ///
  /// A `file:` URL is refused before any path is looked at. A file reaches a pane through a file
  /// open, never as a link, so no scheme claims one and macOS is never handed one.
  ///
  /// The origin is checked again after every wait. For the user, a pane that closed in flight
  /// sends the open to the focused pane of the window that was key last. A program names its
  /// pane and never borrows the user's focus, so a program whose pane is gone is refused first.
  /// A program also never hands a link to macOS.
  ///
  /// A program's open never walks. It lands in the pane it names when that pane can take it, and
  /// is refused otherwise, so it never reaches a pane the user made by position.
  public func route(
    _ target: URL, from anchor: RouteAnchor?, caller: OpenCaller = .user,
    lifetime: LinkLifetime? = nil
  ) async -> OpenRoute {
    if lifetime?.hasEnded == true { return .cancelled }

    if caller == .program, OpenWalk.origin(for: anchor, in: windows, caller: caller) == nil {
      return refuse(Self.sourcePaneGone, anchor: anchor, caller: caller)
    }

    if target.isFileURL {
      return refuse(Self.fileLinkRefusal(target), anchor: anchor, caller: caller)
    }

    return await routeURL(target, from: anchor, caller: caller, lifetime: lifetime)
  }

  static let sourcePaneGone = "The pane that asked to open this is no longer open."

  static func fileLinkRefusal(_ file: URL) -> String {
    "uniterm did not open \(file.absoluteString). A file does not open as a link."
  }

  private func routeURL(
    _ url: URL, from anchor: RouteAnchor?, caller: OpenCaller, lifetime: LinkLifetime?
  ) async -> OpenRoute {
    guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
      return refuse(
        "uniterm cannot open an address with no scheme.", anchor: anchor, caller: caller)
    }

    let origin = OpenWalk.origin(for: anchor, in: windows, caller: caller)

    if let typeID = SchemeRouter.appletTypeID(forScheme: scheme, in: declarations),
      let origin,
      let pane = OpenWalk.destination(
        appletTypeID: typeID, kind: .url, from: origin, caller: caller)
    {
      return .pane(RouteAnchor(controller: origin.controller, pane: pane))
    }

    guard caller == .user else {
      return refuse("No pane opens \(scheme) links.", anchor: anchor, caller: caller)
    }

    return await handOff(url, scheme: scheme, anchor: anchor, lifetime: lifetime)
  }

  /// No pane opens the URL, and the user asked. A `mailto:` link opens the mail app without a
  /// question. Anything else names the app that would open it and asks once. The question hangs
  /// from the origin's window, takes its turn behind any other question on that window, and ends
  /// as a cancel when the origin's lifetime does. The lifetime is checked again before the app
  /// opens, so an answer never reaches an origin that is gone.
  private func handOff(
    _ url: URL, scheme: String, anchor: RouteAnchor?, lifetime: LinkLifetime?
  ) async -> OpenRoute {
    guard let app = handoff.applicationName(toOpen: url) else {
      return refuse("No app opens \(scheme) links.", anchor: anchor, caller: .user)
    }

    if scheme != "mailto" {
      let window = OpenWalk.origin(for: anchor, in: windows, caller: .user)?.controller.window
      let queue = handoffQueue(for: window)

      guard await queue.acquire(lifetime: lifetime) else { return .cancelled }

      defer { release(queue, for: window) }

      guard lifetime?.hasEnded != true else { return .cancelled }

      let question = CloseConfirmation(
        title: "Open this link in \(app)?",
        detail:
          "No pane in this window opens it. \(Self.shortened(url.absoluteString))",
        confirmTitle: "Open in \(app)", cancelTitle: "Cancel")

      guard await confirmHandoff(question, window, lifetime) else { return .cancelled }
    }

    guard lifetime?.hasEnded != true else { return .cancelled }

    guard handoff.open(url) else {
      return refuse("\(app) could not open the link.", anchor: anchor, caller: .user)
    }

    return .handedToSystem(url)
  }

  private func handoffQueue(for window: NSWindow?) -> HandoffQueue {
    guard let window else { return noWindowQueue }

    let key = ObjectIdentifier(window)

    if let queue = handoffQueues[key] { return queue }

    let queue = HandoffQueue()

    handoffQueues[key] = queue

    return queue
  }

  private func release(_ queue: HandoffQueue, for window: NSWindow?) {
    queue.release()

    if let window, queue.isIdle { handoffQueues[ObjectIdentifier(window)] = nil }
  }

  /// A message goes to the live anchor's window. Without one, the user's goes to the window that
  /// was key last and a program's goes to the window set, never to the user's focus.
  private func refuse(_ message: String, anchor: RouteAnchor?, caller: OpenCaller) -> OpenRoute {
    if let origin = OpenWalk.origin(for: anchor, in: windows, caller: caller) {
      origin.controller.statusCenter.post(level: .warning, text: message)
    } else {
      windows.post(level: .warning, text: message)
    }

    return .refused(message)
  }

  /// An address cut to `questionAddressLimit` Unicode scalars, with an ellipsis when it was cut.
  ///
  /// The cut counts scalars, not characters. One base letter can carry thousands of combining
  /// marks and still be one character. A string built from whole scalars is always valid text.
  static func shortened(_ address: String) -> String {
    let scalars = address.unicodeScalars

    guard scalars.count > questionAddressLimit else { return address }

    var cut = String.UnicodeScalarView()
    cut.append(contentsOf: scalars.prefix(questionAddressLimit))

    return String(cut) + "\u{2026}"
  }
}
