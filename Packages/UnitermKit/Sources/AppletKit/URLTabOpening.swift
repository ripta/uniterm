import Foundation

/// An applet that opens a web address as a new tab when the window sends it one. The browser
/// adopts it. The window finds the destination through the applet's declared schemes and never
/// switches on a concrete applet type.
@MainActor
public protocol URLTabOpening: Applet {
  /// Opens `url` as a new tab after the selected one and selects it. The address meets the
  /// applet's own scheme rule first, and the answer is false when it was refused or the applet is
  /// closed. A refusal is already posted.
  @discardableResult
  func openLink(_ url: URL) -> Bool
}

/// What became of a link the user clicked in a pane.
public enum LinkOpenOutcome: Sendable, Equatable {
  /// A pane took the link, or the system opened it.
  case opened

  /// The user answered a question with no, and nothing opened.
  case cancelled

  /// The link could not open. The reason is already posted.
  case refused
}

/// Who a link open acts for. A user's own click or typed address may end in another app. A
/// program's open never does, since launching another app is a power of its own.
public enum LinkCaller: Sendable, Equatable {
  case user
  case program
}

/// How long the origin of a link open stays good. The applet that asked ends it when what the open
/// was for goes away: the tab stops, closes, or loads another page, the pane closes, or the
/// document changes. A question the window is asking for the open ends as a cancel, and an open
/// that has not asked yet never does.
@MainActor
public final class LinkLifetime {
  public private(set) var hasEnded = false

  private var handlers: [UUID: @MainActor () -> Void] = [:]

  public init() {}

  /// Ends the lifetime and runs every handler once. A second call does nothing.
  public func end() {
    guard !hasEnded else { return }

    hasEnded = true

    let pending = handlers.values

    handlers = [:]

    for handler in pending { handler() }
  }

  /// Runs `handler` when the lifetime ends, or at once when it already has. The result stops the
  /// handler from running, for a waiter that stopped waiting.
  @discardableResult
  public func onEnd(_ handler: @escaping @MainActor () -> Void) -> UUID? {
    guard !hasEnded else {
      handler()
      return nil
    }

    let id = UUID()

    handlers[id] = handler

    return id
  }

  public func removeHandler(_ id: UUID?) {
    guard let id else { return }

    handlers[id] = nil
  }
}

/// A link the user clicked or an address a pane was told to open, with the facts the window needs
/// to open it safely.
public struct LinkRequest {
  public let url: URL
  public let caller: LinkCaller
  public let lifetime: LinkLifetime

  public init(url: URL, caller: LinkCaller = .user, lifetime: LinkLifetime) {
    self.url = url
    self.caller = caller
    self.lifetime = lifetime
  }
}
