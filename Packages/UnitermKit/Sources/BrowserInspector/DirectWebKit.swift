import AppKit
import ObjectiveC
import WebKit

/// One resource load of a page, as the page's own web view reported it. It never holds headers or
/// a body. The frame is WebKit's frame number, which `DirectWebKit.frameIdentifier(of:gate:)` also
/// gives for a frame object, so the caller can match it to a frame it tracks.
public struct ResourceLoad {
  public let url: String
  public let method: String
  public let status: Int?
  public let mimeType: String?
  public let fromCache: Bool
  public let error: String?
  public let isMainFrame: Bool
  public let frameNumber: UInt64?
}

/// Watches the resource loads of one web view. WebKit keeps its delegate without a strong
/// reference, so the owner of this object keeps the observation alive, and `stop` ends it.
///
/// A load is reported when it completes, once, with its response metadata. Redirects, challenges,
/// and request starts are not reported, so nothing here sees a header or a body.
@MainActor
public final class ResourceLoadObservation: NSObject {
  private weak var view: WKWebView?
  private var onLoad: (@MainActor (ResourceLoad) -> Void)?

  fileprivate init(view: WKWebView, onLoad: @escaping @MainActor (ResourceLoad) -> Void) {
    self.view = view
    self.onLoad = onLoad
  }

  /// Ends the observation. Later loads report nothing.
  public func stop() {
    onLoad = nil

    if let view { try? PrivateWebKit.setResourceLoadDelegate(nil, on: view) }
  }

  public var isStopped: Bool { onLoad == nil }

  @objc(webView:resourceLoad:didCompleteWithError:response:)
  nonisolated func webView(
    _ webView: WKWebView, resourceLoad info: NSObject, didCompleteWithError error: NSError?,
    response: URLResponse?
  ) {
    let arrived = UncheckedBox((info, error, response))

    MainActor.assumeIsolated {
      let (info, error, response) = arrived.value

      guard let onLoad, let load = Self.load(from: info, error: error, response: response) else {
        return
      }

      onLoad(load)
    }
  }

  private static func load(from info: NSObject, error: NSError?, response: URLResponse?)
    -> ResourceLoad?
  {
    for selector in PrivateSelector.resourceLoadInfo {
      guard (try? PrivateWebKit.check(selector, on: info)) != nil else { return nil }
    }

    guard let url = (info.value(forKey: "originalURL") as? URL)?.absoluteString else { return nil }

    let http = response as? HTTPURLResponse
    let handle = info.value(forKey: "frame") as? NSObject
    let number: UInt64? =
      handle.flatMap { handle in
        guard (try? PrivateWebKit.check(.frameHandleID, on: handle)) != nil else { return nil }

        return (handle.value(forKey: "frameID") as? NSNumber)?.uint64Value
      }

    return ResourceLoad(
      url: url, method: (info.value(forKey: "originalHTTPMethod") as? String) ?? "GET",
      status: http?.statusCode, mimeType: response?.mimeType,
      fromCache: (info.value(forKey: "loadedFromCache") as? Bool) ?? false,
      error: error?.localizedDescription, isMainFrame: info.value(forKey: "parentFrame") == nil,
      frameNumber: number)
  }
}

extension PrivateWebKit {
  @MainActor
  static func setResourceLoadDelegate(_ delegate: AnyObject?, on view: WKWebView) throws {
    try check(.setResourceLoadDelegate, on: view)

    typealias Function = @convention(c) (AnyObject, Selector, AnyObject?) -> Void

    let sel = NSSelectorFromString(PrivateSelector.setResourceLoadDelegate.name)
    let imp = class_getMethodImplementation(object_getClass(view), sel)

    unsafeBitCast(imp, to: Function.self)(view, sel, delegate)
  }

  @MainActor
  static func setOverrideDeviceScaleFactor(_ factor: Double, on view: WKWebView) throws {
    try check(.setOverrideDeviceScaleFactor, on: view)

    typealias Function = @convention(c) (AnyObject, Selector, Double) -> Void

    let sel = NSSelectorFromString(PrivateSelector.setOverrideDeviceScaleFactor.name)
    let imp = class_getMethodImplementation(object_getClass(view), sel)

    unsafeBitCast(imp, to: Function.self)(view, sel, factor)
  }

  @MainActor
  static func evaluate(
    _ source: String, in world: WKContentWorld, frame: WKFrameInfo?, withUserGesture gesture: Bool,
    on view: WKWebView, completion: @escaping @MainActor (Result<Any?, any Error>) -> Void
  ) throws {
    try check(.evaluateWithUserGesture, on: view)

    typealias Function =
      @convention(c) (
        AnyObject, Selector, NSString, NSURL?, AnyObject?, WKContentWorld, Bool,
        @escaping @convention(block) (Any?, (any Error)?) -> Void
      ) -> Void

    let sel = NSSelectorFromString(PrivateSelector.evaluateWithUserGesture.name)
    let imp = class_getMethodImplementation(object_getClass(view), sel)

    unsafeBitCast(imp, to: Function.self)(
      view, sel, source as NSString, nil, frame, world, gesture
    ) {
      value, error in
      let crossing = UncheckedBox((value, error))

      MainActor.assumeIsolated {
        let (value, error) = crossing.value

        if let error { completion(.failure(error)) } else { completion(.success(value)) }
      }
    }
  }

  /// A process pool built from a configuration that carries `zone`.
  ///
  /// The private call must live in this module, so the timezone smoke driver reaches it here. No
  /// app code path calls it. The driver records that this route fails, since a pop-up inherits its
  /// opener's zone, and the selector stays in the table so the record covers it.
  ///
  /// A view takes its pool when it is built, so the override can never reach a view that exists.
  /// WebKit deprecates the pool type, so the result is an opaque object that a configuration
  /// takes under its public `processPool` key.
  @MainActor
  static func processPool(timeZone zone: String) throws -> NSObject {
    guard
      let configurationClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type,
      let poolClass = NSClassFromString("WKProcessPool") as? NSObject.Type
    else { throw InspectorError.missingClass("_WKProcessPoolConfiguration") }

    let configuration = configurationClass.init()

    try check(.setTimeZoneOverride, on: configuration)
    try check(.timeZoneOverride, on: configuration)
    try check(.initPoolWithConfiguration, in: poolClass)

    typealias SetZone = @convention(c) (AnyObject, Selector, NSString?) -> Void

    let setSel = NSSelectorFromString(PrivateSelector.setTimeZoneOverride.name)
    let setImp = class_getMethodImplementation(object_getClass(configuration), setSel)

    unsafeBitCast(setImp, to: SetZone.self)(configuration, setSel, zone as NSString)

    typealias Make = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<NSObject>?

    let makeSel = NSSelectorFromString(PrivateSelector.initPoolWithConfiguration.name)
    let makeImp = class_getMethodImplementation(poolClass, makeSel)
    let allocated = poolClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()

    guard let allocated,
      let made = unsafeBitCast(makeImp, to: Make.self)(allocated, makeSel, configuration)
    else { throw InspectorError.missingClass("WKProcessPool") }

    return made.takeRetainedValue()
  }
}

private struct UncheckedBox<Value>: @unchecked Sendable {
  let value: Value

  init(_ value: Value) { self.value = value }
}

/// The browser's direct private calls. Each runs only when its capability is available in the
/// report the gate holds, and a recoverable failure comes back as an error that names the
/// capability. No call here takes a selector, a class, or a symbol from a caller.
@MainActor
public enum DirectWebKit {
  /// The most a device scale override may name. A value of zero clears the override.
  public nonisolated static let deviceScaleRange = 0.5...4.0

  /// Starts reporting the resource loads of `view`. The returned observation must stay alive while
  /// it should report.
  public static func observeResourceLoads(
    on view: WKWebView, gate: PrivateCapabilityGate,
    onLoad: @escaping @MainActor (ResourceLoad) -> Void
  ) throws -> ResourceLoadObservation {
    try gate.run(.resourceLoads) {
      let observation = ResourceLoadObservation(view: view, onLoad: onLoad)

      try PrivateWebKit.setResourceLoadDelegate(observation, on: view)

      return observation
    }
  }

  /// Evaluates `source`, which must be an expression, in `frame` of `view`, or in the main frame
  /// when `frame` is nil. With a program's `activation` the page sees a user's activation, and with
  /// none the page sees none. The activation's mark runs just before the script is sent. The result
  /// is the expression's value, so a promise is not awaited. The completion runs on the main actor,
  /// once.
  public static func evaluate(
    _ source: String, in world: WKContentWorld, frame: WKFrameInfo? = nil,
    activation: PageActivation, on view: WKWebView, gate: PrivateCapabilityGate,
    completion: @escaping @MainActor (Result<Any?, any Error>) -> Void
  ) throws {
    try gate.run(.userGestureScript) {
      // The check runs first so a refused call marks nothing.
      try PrivateWebKit.check(.evaluateWithUserGesture, on: view)

      activation.noteSent()

      try PrivateWebKit.evaluate(
        source, in: world, frame: frame, withUserGesture: activation.isForProgram, on: view,
        completion: completion)
    }
  }

  /// WebKit's number for the frame behind `frame`, which a resource load names its frame by.
  public static func frameIdentifier(of frame: WKFrameInfo, gate: PrivateCapabilityGate) throws
    -> UInt64?
  {
    try gate.run(.resourceLoads) {
      try PrivateWebKit.check(.frameInfoHandle, on: frame)

      guard let handle = frame.value(forKey: "_handle") as? NSObject else { return nil }

      try PrivateWebKit.check(.frameHandleID, on: handle)

      return (handle.value(forKey: "frameID") as? NSNumber)?.uint64Value
    }
  }

  /// Sets the device scale factor of `view`, or clears the override when `scale` is nil. It names
  /// one view. A pop-up the page opens is another view and keeps the native scale.
  public static func setDeviceScale(
    _ scale: Double?, on view: WKWebView, gate: PrivateCapabilityGate
  ) throws {
    if let scale, !deviceScaleRange.contains(scale) {
      throw PrivateCapabilityError(
        capability: .deviceScale,
        reason: "the scale must be between \(deviceScaleRange.lowerBound) and "
          + "\(deviceScaleRange.upperBound)")
    }

    try gate.run(.deviceScale) {
      try PrivateWebKit.setOverrideDeviceScaleFactor(scale ?? 0, on: view)
    }
  }
}
