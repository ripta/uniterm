import AppKit
import AppletKit
import ControllerPackage

extension KeyChord {
  /// The chord a controller's key names. A key chord folds its key as a controller key does, so the
  /// two compare as the same key.
  init(_ key: ControllerKey) {
    var flags: NSEvent.ModifierFlags = []

    if key.modifiers.contains(.command) { flags.insert(.command) }
    if key.modifiers.contains(.control) { flags.insert(.control) }
    if key.modifiers.contains(.option) { flags.insert(.option) }
    if key.modifiers.contains(.shift) { flags.insert(.shift) }

    self.init(key.base, flags)
  }
}
