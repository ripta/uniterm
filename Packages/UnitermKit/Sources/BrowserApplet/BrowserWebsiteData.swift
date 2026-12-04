import BrowserInspector
import BrowserModel
import Foundation
import WebKit

/// The browser's own website data: one persistent store that every browser pane shares, and the
/// list of HTTPS-only hosts that sits beside it.
///
/// The store is never WebKit's app-wide default store. The text viewer and the canvas also use
/// WebKit, so they neither share the browser's logins nor lose their data when it is cleared. The
/// host builds one of these at launch and gives its `store` to every pane it creates.
@MainActor
public final class BrowserWebsiteData {
  /// The identifier of the browser's store.
  ///
  /// This value must never change. WebKit keeps each store's data under its identifier and cannot
  /// move data between identifiers, so a new value orphans every login and all site data. The
  /// bundle identifier scopes the store too, and it must stay put for the same reason.
  public static let storeIdentifier = UUID(uuidString: "6F1B8E3A-2D4C-4A97-B05E-7C93D1A84F26")!

  /// Why a clear did not finish. Each case says what is left, so the message can tell the user.
  public enum ClearError: Error, LocalizedError, Equatable {
    /// The list of HTTPS-only hosts could not be emptied on disk. Site data is already gone.
    case hostsListKept

    /// The browser's data does not exist, so nothing could be cleared.
    case unavailable

    public var errorDescription: String? {
      switch self {
      case .unavailable:
        return "Could not clear website data. The browser has not started."

      case .hostsListKept:
        return
          "Website data was partly cleared. Cookies and site data are removed, but the list of "
          + "HTTPS-only hosts could not be emptied."
      }
    }
  }

  /// How a cookie write at quit ended.
  public enum CookieWrite: Equatable, Sendable {
    /// WebKit reported the cookies written.
    case written

    /// The bound passed first. The quit goes on, and a cookie WebKit had not written is lost.
    case timedOut

    /// This macOS lacks the call, so nothing was asked.
    case unsupported

    /// The store keeps nothing on disk.
    case notPersistent
  }

  /// Asks WebKit to write a cookie store to disk. It returns false when it could not ask, and then
  /// never calls the completion.
  public typealias CookieFlush =
    @MainActor (WKHTTPCookieStore, @escaping @MainActor () -> Void) -> Bool

  /// How long a quit waits for the cookie write. A write takes milliseconds, so the bound covers a
  /// busy network process. A quit that stalls longer reads as a hang.
  public static let cookieWriteLimit: Duration = .seconds(2)

  /// The browser's website data store.
  public let store: WKWebsiteDataStore

  private let hsts: HSTSStore
  private let flushCookies: CookieFlush

  /// A browser's data over `store`, with `hsts` as its list of HTTPS-only hosts. A test passes a
  /// store of its own, and may pass its own `flushCookies`. The app uses `live`.
  public init(
    store: WKWebsiteDataStore, hsts: HSTSStore,
    flushCookies: @escaping CookieFlush = {
      PrivateWebKit.flushCookiesToDisk(of: $0, completion: $1)
    }
  ) {
    self.store = store
    self.hsts = hsts
    self.flushCookies = flushCookies
  }

  /// The browser's data in a running app. `identifier` is the browser's store unless a debug build
  /// names a throwaway one, and `inMemory` gives a store that keeps nothing, which a UI test uses
  /// so it never reaches the user's store.
  public static func live(
    services: BrowserServices, identifier: UUID = storeIdentifier, inMemory: Bool = false
  ) -> BrowserWebsiteData {
    BrowserWebsiteData(
      store: inMemory ? .nonPersistent() : WKWebsiteDataStore(forIdentifier: identifier),
      hsts: services.hsts)
  }

  /// Removes everything in the browser's store and empties the list of HTTPS-only hosts. No tab
  /// reloads, so an open page keeps its current session in memory until the user reloads or
  /// closes it.
  public func clear() async throws {
    await store.removeData(
      ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)

    guard hsts.removeAll() else { throw ClearError.hostsListKept }
  }

  /// Writes the store's cookies to disk, and returns once WebKit reports the write or `limit`
  /// passes. The app awaits it after the user confirms a quit. WebKit writes cookies on its own
  /// schedule, so a login set moments before the quit is otherwise lost with the network process.
  public func writeCookies<C: Clock>(within limit: Duration = cookieWriteLimit, clock: C)
    async -> CookieWrite where C.Duration == Duration
  {
    guard store.isPersistent else { return .notPersistent }

    let race = CookieWriteRace()

    return await withCheckedContinuation { continuation in
      race.continuation = continuation

      guard flushCookies(store.httpCookieStore, { race.finish(.written) }) else {
        race.finish(.unsupported)
        return
      }

      guard race.continuation != nil else { return }

      race.timer = Task { @MainActor in
        guard (try? await clock.sleep(for: limit)) != nil else { return }

        race.finish(.timedOut)
      }
    }
  }

  /// Writes the store's cookies to disk within `limit` of the real clock.
  public func writeCookies(within limit: Duration = cookieWriteLimit) async -> CookieWrite {
    await writeCookies(within: limit, clock: ContinuousClock())
  }
}

/// The first of the write and the bound to finish answers. The other finds the answer given and
/// does nothing, and a write that wins stops the timer.
@MainActor
private final class CookieWriteRace {
  var continuation: CheckedContinuation<BrowserWebsiteData.CookieWrite, Never>?
  var timer: Task<Void, Never>?

  func finish(_ outcome: BrowserWebsiteData.CookieWrite) {
    guard let continuation else { return }

    self.continuation = nil
    timer?.cancel()
    continuation.resume(returning: outcome)
  }
}
