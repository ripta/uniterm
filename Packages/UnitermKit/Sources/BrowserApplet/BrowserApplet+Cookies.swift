import AppletKit
import Foundation
import WebKit

/// Cookie reads and writes for a controller, through the browser's own cookie store.
///
/// The store is the one every browser pane shares, so a cookie written here is the user's own
/// cookie from then on. It stays after the run ends, as a cookie a page sets during the run does.
///
/// A call reaches only an origin that one of the caller's own tabs has loaded. The store itself
/// holds every site's cookies and filters nothing, so the check and the filter are the app's. A
/// call finishes in WebKit later, so it replies at once with a handle and a cookies-finished event
/// names the handle when its result is ready.
extension BrowserApplet {
  // MARK: Read

  func getCookies(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    let origin = try loadedOrigin(of: command)
    let handle = try reserveCookieHandle(for: command, on: owned)
    let kind = command.callerKind
    let limit = results.limits.bytesPerResult

    dataStore.httpCookieStore.getAllCookies { [weak self] cookies in
      guard let self else { return }

      let seen = cookies.filter { CookieRules.applies($0, to: origin) }
        .sorted { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }

      do {
        let data = try ResultText.write(
          .array(seen.map(Self.value(of:))), as: kind, maxBytes: limit)

        finishCookies(handle, on: owned.id, command: "get-cookies", data: data)
      } catch {
        finishCookies(
          handle, on: owned.id, command: "get-cookies",
          failure: Self.cookieError("failed", "the cookies are more than one result may keep"))
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  // MARK: Write

  func setCookie(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    let origin = try loadedOrigin(of: command)
    let cookie = try cookie(from: command, at: origin)
    let handle = try reserveCookieHandle(for: command, on: owned)
    let kind = command.callerKind
    let limit = results.limits.bytesPerResult

    dataStore.httpCookieStore.setCookie(cookie) { [weak self] in
      guard let self else { return }

      do {
        let data = try ResultText.write(Self.value(of: cookie), as: kind, maxBytes: limit)

        finishCookies(handle, on: owned.id, command: "set-cookie", data: data)
      } catch {
        finishCookies(
          handle, on: owned.id, command: "set-cookie",
          failure: Self.cookieError("failed", "the result could not be written"))
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  private func cookie(from command: ValidatedAppletCommand, at origin: CookieOrigin)
    throws(AppletCommandError) -> HTTPCookie
  {
    var draft = CookieDraft(name: "", value: "")

    if case .string(let name)? = command.arguments["name"] { draft.name = name }

    if case .string(let value)? = command.arguments["value"] { draft.value = value }

    if case .string(let domain)? = command.arguments["domain"] { draft.domain = domain }

    if case .string(let path)? = command.arguments["path"] { draft.path = path }

    if case .bool(let flag)? = command.arguments["secure"] { draft.secure = flag }

    if case .bool(let flag)? = command.arguments["http-only"] { draft.httpOnly = flag }

    if case .string(let policy)? = command.arguments["same-site"] { draft.sameSite = policy }

    if case .number(let seconds)? = command.arguments["expires"] {
      draft.expires = Date(timeIntervalSince1970: seconds)
    }

    do {
      return try CookieRules.cookie(for: draft, at: origin)
    } catch {
      throw AppletCommandError(.badArgument, error.message)
    }
  }

  // MARK: Origins

  /// The origin the command names, once one of the caller's own tabs has loaded it. Whatever else
  /// the store holds is out of reach, so an origin no tab of the caller shows is refused before
  /// the store is asked.
  private func loadedOrigin(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> CookieOrigin
  {
    guard case .string(let text)? = command.arguments["origin"],
      let origin = CookieOrigin(text: text)
    else {
      throw AppletCommandError(
        .badArgument, "the origin must be an http or https address, such as https://example.com")
    }

    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the \(command.name) command needs a grant")
    }

    guard loadedOrigins(of: caller).contains(origin) else {
      throw AppletCommandError(
        .notOwned,
        "none of this controller's tabs has loaded \(origin.scheme)://\(origin.host):\(origin.port), "
          + "so its cookies are out of reach")
    }

    return origin
  }

  /// The origins of the pages that the caller's own tabs last committed.
  func loadedOrigins(of caller: AppletCaller) -> Set<CookieOrigin> {
    var origins: Set<CookieOrigin> = []

    for tab in ownedTabs(of: caller).compactMap({ tabByID[$0] }) {
      if let url = tab.committedURL, let origin = CookieOrigin(url) { origins.insert(origin) }
    }

    return origins
  }

  // MARK: Handles

  private func reserveCookieHandle(for command: ValidatedAppletCommand, on tab: BrowserTab)
    throws(AppletCommandError) -> String
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the \(command.name) command needs a grant")
    }

    let handle = try results.reserve(owner: caller, tab: tab.id, kind: command.callerKind)

    resultPowers[handle] = .browserCookies

    return handle
  }

  private func finishCookies(
    _ handle: String, on tab: AppletTabID, command: String, data: Data
  ) {
    guard !closed, results.holds(handle) else { return }

    let size = results.complete(handle, with: data)

    recordCookies(handle, on: tab, command: command, size: size)
  }

  private func finishCookies(
    _ handle: String, on tab: AppletTabID, command: String, failure: JSONValue
  ) {
    guard !closed, results.holds(handle) else { return }

    results.fail(handle, with: failure)
    recordCookies(handle, on: tab, command: command, size: nil)
  }

  private func recordCookies(_ handle: String, on tab: AppletTabID, command: String, size: Int?) {
    eventHub.record(
      .cookiesFinished,
      [
        "handle": .string(handle), "command": .string(command),
        "size": .number(Double(size ?? 0)), "error": .bool(size == nil),
      ], on: tab)
  }

  private nonisolated static func cookieError(_ kind: String, _ message: String) -> JSONValue {
    .object(["kind": .string(kind), "message": .string(message)])
  }

  // MARK: Result form

  /// A cookie as a script or a driver reads it. A session cookie has a null expiry. A cookie with
  /// no same-site policy has a null one.
  nonisolated static func value(of cookie: HTTPCookie) -> ResultValue {
    var sameSite = ResultValue.null

    if let policy = cookie.sameSitePolicy {
      sameSite = .string(policy == .sameSiteStrict ? "strict" : "lax")
    }

    return .object([
      "name": .string(cookie.name), "value": .string(cookie.value),
      "domain": .string(cookie.domain), "host-only": .bool(!cookie.domain.hasPrefix(".")),
      "path": .string(cookie.path), "secure": .bool(cookie.isSecure),
      "http-only": .bool(cookie.isHTTPOnly), "same-site": sameSite,
      "expires": cookie.expiresDate.map { .number($0.timeIntervalSince1970.rounded()) } ?? .null,
    ])
  }
}
