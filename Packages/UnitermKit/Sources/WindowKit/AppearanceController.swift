import AppKit
import OSLog
import Preferences
import Theme

/// Owns the current palette. It follows the appearance setting and the system appearance, and
/// tells observers when the palette changes so chrome can redraw without a relaunch.
@MainActor
public final class AppearanceController {
  public private(set) var palette: ThemePalette

  private let store: SettingsStore
  private let application: NSApplication
  private var storeObservation: SettingsObservation?
  private var systemObservation: NSKeyValueObservation?
  private var observers: [UUID: @MainActor (ThemePalette) -> Void] = [:]

  public init(store: SettingsStore, application: NSApplication = .shared) {
    self.store = store
    self.application = application
    self.palette = .latte

    store.watch(.appearance)
    storeObservation = store.addObserver { [weak self] in self?.applySetting() }
    systemObservation = application.observe(\.effectiveAppearance, options: [.new]) {
      [weak self] _, _ in
      Task { @MainActor in self?.updatePalette() }
    }

    applyApplicationAppearance()
    palette = resolvedPalette()
  }

  /// Adds a handler that runs with the new palette on every change. It also runs once immediately.
  public func addObserver(_ handler: @escaping @MainActor (ThemePalette) -> Void) -> UUID {
    let id = UUID()
    observers[id] = handler
    handler(palette)
    return id
  }

  public func removeObserver(_ id: UUID) {
    observers[id] = nil
  }

  private func applySetting() {
    applyApplicationAppearance()
    updatePalette()
  }

  /// Follows the app's effective appearance and never writes it. A controller that wrote its
  /// setting back here would undo any other controller's change, and the two would never stop.
  private func updatePalette() {
    let updated = resolvedPalette()
    guard updated != palette else { return }

    palette = updated
    for handler in observers.values {
      handler(updated)
    }
  }

  private func applyApplicationAppearance() {
    let wanted = Self.nsAppearance(for: store.value(of: .appearance))
    if application.appearance?.name != wanted?.name {
      application.appearance = wanted
    }
  }

  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "appearance")

  /// Each resolution is logged, so a window drawn in the wrong flavor shows whether the setting
  /// read back as something else. The effective appearance is the app's, after the setting
  /// applied, so it matches the system's only under the `system` setting.
  private func resolvedPalette() -> ThemePalette {
    let preference = store.value(of: .appearance)
    let systemIsDark = Self.isDark(application.effectiveAppearance)
    let flavor = AppearanceResolver.flavor(for: preference, systemIsDark: systemIsDark)

    Self.logger.log(
      "setting \(preference.rawValue, privacy: .public), effective dark \(systemIsDark, privacy: .public), flavor \(String(describing: flavor), privacy: .public)"
    )

    return ThemePalette(flavor: flavor)
  }

  private static func nsAppearance(for preference: AppearancePreference) -> NSAppearance? {
    switch preference {
    case .system: return nil
    case .light: return NSAppearance(named: .aqua)
    case .dark: return NSAppearance(named: .darkAqua)
    }
  }

  private static func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }
}
