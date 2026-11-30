import AppKit
import ObjectiveC
import WebKit

/// One private selector this module calls, with the type encoding it was tested against. A call
/// goes through only when the receiver's class implements the selector with exactly that encoding.
/// A missing or changed selector turns the capability off. It never reaches an unchecked call.
struct PrivateSelector: Equatable, Sendable {
  let owner: String
  let name: String
  let encoding: String

  static let inspector = PrivateSelector(
    owner: "WKWebView", name: "_inspector", encoding: "@16@0:8")
  static let processIdentifier = PrivateSelector(
    owner: "WKWebView", name: "_webProcessIdentifier", encoding: "i16@0:8")
  static let setDeveloperExtras = PrivateSelector(
    owner: "WKPreferences", name: "_setDeveloperExtrasEnabled:", encoding: "v20@0:8B16")
  static let developerExtras = PrivateSelector(
    owner: "WKPreferences", name: "_developerExtrasEnabled", encoding: "B16@0:8")
  static let connect = PrivateSelector(owner: "_WKInspector", name: "connect", encoding: "v16@0:8")
  static let show = PrivateSelector(owner: "_WKInspector", name: "show", encoding: "v16@0:8")
  static let hide = PrivateSelector(owner: "_WKInspector", name: "hide", encoding: "v16@0:8")
  static let close = PrivateSelector(owner: "_WKInspector", name: "close", encoding: "v16@0:8")
  static let isConnected = PrivateSelector(
    owner: "_WKInspector", name: "isConnected", encoding: "B16@0:8")
  static let isVisible = PrivateSelector(
    owner: "_WKInspector", name: "isVisible", encoding: "B16@0:8")
  static let frontendView = PrivateSelector(
    owner: "_WKInspector", name: "inspectorWebView", encoding: "@16@0:8")
  static let inspectedView = PrivateSelector(
    owner: "_WKInspector", name: "webView", encoding: "@16@0:8")

  static let inspectorSurface: [PrivateSelector] = [
    .connect, .show, .hide, .close, .isConnected, .isVisible, .frontendView, .inspectedView,
  ]
}

/// Every private WebKit call this package makes. No other module names a private selector.
enum PrivateWebKit {
  /// Confirms `selector` exists on `target`'s class with the tested encoding.
  static func check(_ selector: PrivateSelector, on target: AnyObject) throws {
    guard let cls = object_getClass(target) else {
      throw InspectorError.missingClass(selector.owner)
    }

    try check(selector, in: cls)
  }

  static func check(_ selector: PrivateSelector, in cls: AnyClass) throws {
    guard let method = class_getInstanceMethod(cls, NSSelectorFromString(selector.name)) else {
      throw InspectorError.missingSelector(owner: selector.owner, selector: selector.name)
    }

    guard let raw = method_getTypeEncoding(method) else {
      throw InspectorError.missingSelector(owner: selector.owner, selector: selector.name)
    }

    let actual = String(cString: raw)

    guard actual == selector.encoding else {
      throw InspectorError.incompatibleSelector(
        owner: selector.owner, selector: selector.name, expected: selector.encoding, actual: actual)
    }
  }

  static func callVoid(_ selector: PrivateSelector, on target: NSObject) throws {
    try check(selector, on: target)

    typealias Function = @convention(c) (AnyObject, Selector) -> Void

    let sel = NSSelectorFromString(selector.name)
    let imp = class_getMethodImplementation(object_getClass(target), sel)

    unsafeBitCast(imp, to: Function.self)(target, sel)
  }

  static func callBool(_ selector: PrivateSelector, on target: NSObject) throws -> Bool {
    try check(selector, on: target)

    typealias Function = @convention(c) (AnyObject, Selector) -> Bool

    let sel = NSSelectorFromString(selector.name)
    let imp = class_getMethodImplementation(object_getClass(target), sel)

    return unsafeBitCast(imp, to: Function.self)(target, sel)
  }

  static func callObject(_ selector: PrivateSelector, on target: NSObject) throws -> NSObject? {
    try check(selector, on: target)

    typealias Function = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>?

    let sel = NSSelectorFromString(selector.name)
    let imp = class_getMethodImplementation(object_getClass(target), sel)

    return unsafeBitCast(imp, to: Function.self)(target, sel)?.takeUnretainedValue()
  }

  static func callSetBool(_ selector: PrivateSelector, on target: NSObject, _ value: Bool) throws {
    try check(selector, on: target)

    typealias Function = @convention(c) (AnyObject, Selector, Bool) -> Void

    let sel = NSSelectorFromString(selector.name)
    let imp = class_getMethodImplementation(object_getClass(target), sel)

    unsafeBitCast(imp, to: Function.self)(target, sel, value)
  }

  /// The content process behind `view`, or an error when this macOS does not report it.
  @MainActor
  static func processIdentifier(of view: WKWebView) throws -> pid_t {
    try check(.processIdentifier, on: view)

    typealias Function = @convention(c) (AnyObject, Selector) -> Int32

    let sel = NSSelectorFromString(PrivateSelector.processIdentifier.name)
    let imp = class_getMethodImplementation(object_getClass(view), sel)

    return unsafeBitCast(imp, to: Function.self)(view, sel)
  }
}

/// The `_WKInspector` of one web view. Building one verifies the whole selector surface first, so
/// a later call cannot hit a missing method.
@MainActor
struct PrivateInspector {
  let object: NSObject

  /// Turns developer extras on for the view, which the inspector needs before it connects, then
  /// reads the view's inspector. The page stays non-inspectable to Safari's Develop menu. The
  /// caller gets the preference's earlier value back, to restore when it lets go.
  ///
  /// Developer extras also add Inspect Element to the page's context menu. That is the user's own
  /// route to the inspector, which the handoff covers.
  static func attach(to view: WKWebView) throws -> (
    inspector: PrivateInspector, previousDeveloperExtras: Bool
  ) {
    try PrivateWebKit.check(.inspector, on: view)

    let preferences = view.configuration.preferences
    let previous = try PrivateWebKit.callBool(.developerExtras, on: preferences)

    try PrivateWebKit.callSetBool(.setDeveloperExtras, on: preferences, true)

    do {
      guard let object = try PrivateWebKit.callObject(.inspector, on: view) else {
        throw InspectorError.missingClass("_WKInspector")
      }

      for selector in PrivateSelector.inspectorSurface {
        try PrivateWebKit.check(selector, on: object)
      }

      let inspector = PrivateInspector(object: object)

      guard try inspector.inspectedView() === view else { throw InspectorError.notInspectedView }

      return (inspector, previous)
    } catch {
      try? PrivateWebKit.callSetBool(.setDeveloperExtras, on: preferences, previous)

      throw error
    }
  }

  static func restoreDeveloperExtras(_ value: Bool, on view: WKWebView) {
    try? PrivateWebKit.callSetBool(.setDeveloperExtras, on: view.configuration.preferences, value)
  }

  func connect() throws { try PrivateWebKit.callVoid(.connect, on: object) }

  func show() throws { try PrivateWebKit.callVoid(.show, on: object) }

  func hide() throws { try PrivateWebKit.callVoid(.hide, on: object) }

  func close() throws { try PrivateWebKit.callVoid(.close, on: object) }

  func isConnected() throws -> Bool { try PrivateWebKit.callBool(.isConnected, on: object) }

  func isVisible() throws -> Bool { try PrivateWebKit.callBool(.isVisible, on: object) }

  func frontendView() throws -> WKWebView? {
    try PrivateWebKit.callObject(.frontendView, on: object) as? WKWebView
  }

  func inspectedView() throws -> WKWebView? {
    try PrivateWebKit.callObject(.inspectedView, on: object) as? WKWebView
  }
}
