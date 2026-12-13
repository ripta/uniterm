import AppKit
import AppletKit
import CanvasModel
import Foundation

/// The canvas's restorable state.
///
/// Version 2 names the file beside the layout that keeps the committed scene, as
/// `{"sidecar": "<UUID>"}`, or holds nothing, as `{}`, for a canvas that has written none. The
/// scene itself is never part of a layout file, since a layout save would then encode it on the
/// main thread at every save. Version 1 held nothing, and still reads as a canvas with no file.
///
/// Undo carries the committed scene in the description's undo-only part, so a reopen brings it back
/// from memory, with no file read, in a second instance too.
public enum CanvasDescription {
  public static let typeID = CanvasSchema.typeID

  /// The newest version this build reads and writes.
  public static let currentVersion = 2

  /// The payload member that names the scene file.
  static let sidecarMember = "sidecar"

  /// What a saved description says about the scene file.
  enum SidecarName: Equatable, Sendable {
    /// The description names no file.
    case none

    /// The description names the file of this ID.
    case named(UUID)

    /// The description's version or payload is one this build cannot read, so it may name a file
    /// in a form this build does not know.
    case unknown
  }

  public static func description(sidecar: UUID?, undo: CanvasUndoState? = nil)
    -> AppletDescription
  {
    AppletDescription(
      type: typeID, version: currentVersion,
      payload: .object(sidecar.map { [sidecarMember: .string($0.uuidString)] } ?? [:]),
      undoState: undo.map(AppletUndoState.init))
  }

  /// Checks a description this build can restore, and returns the scene file it names. One of
  /// another type, a newer version, or a payload this build cannot read throws, so the window keeps
  /// its bytes as they are.
  public static func read(_ description: AppletDescription) throws -> UUID? {
    guard description.type == typeID else {
      throw AppletRestoreError.wrongType(expected: typeID, found: description.type)
    }

    switch sidecar(version: description.version, payload: description.payload) {
    case .none:
      return nil

    case .named(let id):
      return id

    case .unknown:
      guard description.version <= currentVersion else {
        throw AppletRestoreError.newerVersion(
          found: description.version, supported: currentVersion)
      }

      throw AppletRestoreError.corrupt(
        "the canvas's payload is neither {} nor an object that names its scene file")
    }
  }

  /// What a description of `version` with `payload` says about its scene file. A version 1 payload
  /// is any object, and names nothing. A version 2 payload is `{}`, or names one file by a UUID and
  /// holds nothing else.
  static func sidecar(version: Int, payload: JSONValue) -> SidecarName {
    guard version <= currentVersion, case .object(let fields) = payload else { return .unknown }

    guard version >= 2 else { return .none }

    guard !fields.isEmpty else { return .none }

    guard fields.count == 1, case .string(let text)? = fields[sidecarMember],
      let id = UUID(uuidString: text)
    else { return .unknown }

    return .named(id)
  }
}

/// The undo-only part of a canvas's description: the committed scene, held as the scene itself.
/// The Pane Inspector shows it as the scene file's JSON.
public struct CanvasUndoState: Sendable, Equatable, Encodable {
  let scene: CanvasScene

  public func encode(to encoder: any Encoder) throws {
    try CanvasSceneFile.value(of: scene).encode(to: encoder)
  }
}

/// What a canvas restores from: the scene file it names, and what its scene starts as.
struct CanvasRestore: Sendable {
  enum Content: Sendable {
    /// A canvas with no scene: a fresh one, or one whose description names no file.
    case empty

    /// The scene the undo part carried. It was read from memory, not from the file.
    case fromMemory(CanvasScene)

    /// The scene the file held.
    case fromFile(CanvasScene)

    /// The description names a file that is not there. The canvas starts empty, and says so.
    case missing

    /// The file is there, and this build cannot read it. The canvas keeps it unchanged and takes no
    /// drawing.
    case unreadable(String)
  }

  var sidecar: UUID?
  var content: Content

  static let fresh = CanvasRestore(sidecar: nil, content: .empty)

  /// The restore step's value. It reads only: the undo part when the description carries one, and
  /// the scene file otherwise. It writes nothing, so a launch a quit throws away leaves no trace.
  static func reading(_ description: AppletDescription, sidecars: CanvasSidecars) throws
    -> CanvasRestore
  {
    let sidecar = try CanvasDescription.read(description)

    if let undo = description.undoState?.value(as: CanvasUndoState.self) {
      return CanvasRestore(sidecar: sidecar, content: .fromMemory(undo.scene))
    }

    guard let sidecar else { return CanvasRestore(sidecar: nil, content: .empty) }

    switch sidecars.read(sidecar, measure: CanvasFonts()) {
    case .scene(let scene):
      return CanvasRestore(sidecar: sidecar, content: .fromFile(scene))

    case .missing:
      return CanvasRestore(sidecar: sidecar, content: .missing)

    case .unreadable(let reason):
      return CanvasRestore(sidecar: sidecar, content: .unreadable(reason))
    }
  }
}

extension CanvasApplet {
  /// The canvas's restore pair. The step checks the description and reads its scene off the main
  /// thread. The build makes a canvas that shows the scene as from an earlier run, and runs no
  /// program. Its Export as SVG asks through `savePicker`.
  public nonisolated static func restoration(
    sidecars: CanvasSidecars = .disabled,
    savePicker: @escaping SavePicker = { request, window in
      await SystemSavePanel.pick(request, over: window)
    }
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: CanvasDescription.typeID,
      step: { try CanvasRestore.reading($0, sidecars: sidecars) },
      build: { restore in
        CanvasApplet(
          waitScheduler: CanvasWaits.realScheduler, savePicker: savePicker,
          resultLimits: .live, sidecars: sidecars, restore: restore)
      })
  }
}
