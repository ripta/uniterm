import WebKit

/// Which world a controller's script runs in. The choice has exactly two values, so a call can
/// never name uniterm's own worlds, such as the unsent-input tracker's.
enum ScriptWorld: String, CaseIterable, Sendable {
  /// The isolated controller world. The page cannot see or change what lives there.
  case isolated

  /// The page's own world, for a script that needs the page's JavaScript state.
  case page

  @MainActor
  var contentWorld: WKContentWorld {
    switch self {
    case .isolated: return ControllerWorld.world
    case .page: return .page
    }
  }
}

/// One script a controller asked to add to a tab's later loads.
struct ControllerInjection: Equatable {
  let id: String
  let source: String
  let atStart: Bool
  let mainFrameOnly: Bool
  let world: ScriptWorld
}

/// The one owner of a tab's user-script list.
///
/// WebKit removes a user script only together with every other one. So nothing else adds or
/// removes one. Every change goes through here, which rebuilds the list in a fixed order: uniterm's
/// media-capture, fullscreen-touch, unsent-input, fullscreen-error, frame-reporting, and
/// result-copier scripts first, then the controller's injections in the order they were added. The
/// frame reporter therefore runs ahead of every injection, and removing the injections leaves the
/// rest in place.
///
/// Message handlers are not scripts. Each of their owners adds and removes its own.
@MainActor
final class TabUserScripts {
  /// The most injections one tab holds. A policy value with no setting.
  static let injectionLimit = 16

  /// The name the page-world copier is defined under in every document of this tab's web views. It
  /// is random, and never reaches a page except as that property's name.
  let copierName = "__uniterm_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

  private weak var controller: WKUserContentController?

  private(set) var injections: [ControllerInjection] = []

  private var wantsUnsentInput = false
  private var wantsFrameReporter = false
  private var wantsFullscreenError = false
  private var serial = 0

  /// Points the owner at a web view's controller and installs the list. The media-capture script
  /// is always in it.
  func attach(to controller: WKUserContentController) {
    self.controller = controller

    rebuild()
  }

  func detach() {
    controller = nil
  }

  func setUnsentInput(_ wanted: Bool) {
    guard wantsUnsentInput != wanted else { return }

    wantsUnsentInput = wanted
    rebuild()
  }

  func setFullscreenError(_ wanted: Bool) {
    guard wantsFullscreenError != wanted else { return }

    wantsFullscreenError = wanted
    rebuild()
  }

  func setFrameReporter(_ wanted: Bool) {
    guard wantsFrameReporter != wanted else { return }

    wantsFrameReporter = wanted
    rebuild()
  }

  /// Adds an injection, applied to loads that start after this call. Returns its ID, or nil when
  /// the tab holds its most.
  func add(
    source: String, atStart: Bool, mainFrameOnly: Bool, world: ScriptWorld
  ) -> ControllerInjection? {
    guard injections.count < Self.injectionLimit else { return nil }

    serial += 1

    let injection = ControllerInjection(
      id: "i\(serial)", source: source, atStart: atStart, mainFrameOnly: mainFrameOnly,
      world: world)

    injections.append(injection)
    rebuild()

    return injection
  }

  /// Removes one injection. False when the tab holds none by that ID.
  @discardableResult
  func remove(_ id: String) -> Bool {
    guard injections.contains(where: { $0.id == id }) else { return false }

    injections.removeAll { $0.id == id }
    rebuild()

    return true
  }

  /// Removes every injection, as at run end and on revocation.
  func removeInjections() {
    guard !injections.isEmpty else { return }

    injections = []
    rebuild()
  }

  /// The sources now installed, in the order WebKit runs them. A test reads it.
  var installedSources: [String] { controller?.userScripts.map(\.source) ?? [] }

  private func rebuild() {
    guard let controller else { return }

    controller.removeAllUserScripts()
    controller.addUserScript(
      WKUserScript(
        source: MediaCaptureScript.source, injectionTime: .atDocumentStart,
        forMainFrameOnly: false))
    controller.addUserScript(
      WKUserScript(
        source: FullscreenErrorTracker.touchSource, injectionTime: .atDocumentStart,
        forMainFrameOnly: false, in: .page))

    if wantsUnsentInput {
      controller.addUserScript(
        WKUserScript(
          source: UnsentInputScript.source, injectionTime: .atDocumentStart,
          forMainFrameOnly: false, in: UnsentInputTracker.world))
    }

    if wantsFullscreenError {
      controller.addUserScript(
        WKUserScript(
          source: FullscreenErrorTracker.source, injectionTime: .atDocumentStart,
          forMainFrameOnly: false, in: FullscreenErrorTracker.world))
    }

    if wantsFrameReporter {
      controller.addUserScript(
        WKUserScript(
          source: FrameReporter.source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
          in: ControllerWorld.world))
      controller.addUserScript(
        WKUserScript(
          source: ScriptWrapper.definition(named: copierName), injectionTime: .atDocumentStart,
          forMainFrameOnly: false, in: .page))
    }

    for injection in injections {
      controller.addUserScript(
        WKUserScript(
          source: injection.source,
          injectionTime: injection.atStart ? .atDocumentStart : .atDocumentEnd,
          forMainFrameOnly: injection.mainFrameOnly, in: injection.world.contentWorld))
    }
  }
}
