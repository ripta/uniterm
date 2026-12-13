import AppKit
import AppletKit

/// The canvas's restorable state.
///
/// Version 1 holds nothing. The scene is never part of a layout file, since a layout save would
/// then encode it on the main thread at every save. A restored or reopened canvas starts empty and
/// runs no program. A later version names a file of its own beside the layout that keeps the
/// committed scene, and bumps the version, since this build could not round-trip it.
public enum CanvasDescription {
  public static let typeID = CanvasSchema.typeID

  /// The newest version this build reads and writes.
  public static let currentVersion = 1

  public static func description() -> AppletDescription {
    AppletDescription(type: typeID, version: currentVersion, payload: .object([:]))
  }

  /// Checks a description this build can restore. One of another type, a newer version, or a
  /// payload that is not an object throws, so the window keeps its bytes as they are.
  public static func read(_ description: AppletDescription) throws {
    guard description.type == typeID else {
      throw AppletRestoreError.wrongType(expected: typeID, found: description.type)
    }

    guard description.version <= currentVersion else {
      throw AppletRestoreError.newerVersion(found: description.version, supported: currentVersion)
    }

    guard case .object = description.payload else {
      throw AppletRestoreError.corrupt("the canvas's payload is not an object")
    }
  }
}

extension CanvasApplet {
  /// The canvas's restore pair. The step checks the description off the main thread, and the
  /// build makes an empty canvas whose Export as SVG asks through `savePicker`.
  public nonisolated static func restoration(
    savePicker: @escaping SavePicker = { request, window in
      await SystemSavePanel.pick(request, over: window)
    }
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: CanvasDescription.typeID, step: { try CanvasDescription.read($0) },
      build: { _ in CanvasApplet(savePicker: savePicker) })
  }
}
