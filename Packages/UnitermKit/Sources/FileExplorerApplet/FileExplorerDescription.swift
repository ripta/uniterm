import AppletKit
import DirectoryResolution
import Foundation

/// A File Explorer pane as its saved description holds it: payload version 1, the folder of each
/// tab and the selected tab, in `ViewerTabsPayload`'s envelope. Each entry is `{"folder": path}`.
///
/// Each entry keeps the tree it was read from, so a tab whose folder does not change saves exactly
/// what it was given. One entry that fails the checks refuses the whole payload, since dropping it
/// would lose a folder the user opened.
enum FileExplorerDescription {
  static let typeID = "file-explorer"
  static let currentVersion = 1

  /// What the restore step found. It reads no disk, so a folder that is gone is still here.
  struct Restore: Sendable, Equatable {
    var trees: [JSONValue]
    var selected: Int

    /// The folder of the selected tab.
    var folder: String
  }

  static func tree(folder: String) -> JSONValue {
    .object(["folder": .string(folder)])
  }

  static func description(trees: [JSONValue], selected: Int) -> AppletDescription {
    AppletDescription(
      type: typeID, version: currentVersion,
      payload: ViewerTabsPayload.encode(trees: trees, selected: selected))
  }

  static func restore(_ description: AppletDescription) throws -> Restore {
    guard description.type == typeID else {
      throw AppletRestoreError.wrongType(expected: typeID, found: description.type)
    }

    guard description.version <= currentVersion else {
      throw AppletRestoreError.newerVersion(
        found: description.version, supported: currentVersion)
    }

    guard description.version == currentVersion else {
      throw AppletRestoreError.corrupt(
        "file explorer description has version \(description.version)")
    }

    let envelope = try ViewerTabsPayload.decode(description.payload, viewer: "file explorer")
    let folders = try envelope.trees.map { try folder(of: $0) }

    return Restore(
      trees: envelope.trees, selected: envelope.selected, folder: folders[envelope.selected])
  }

  private static func folder(of tree: JSONValue) throws -> String {
    guard case .object(let fields) = tree, case .string(let folder)? = fields["folder"] else {
      throw AppletRestoreError.corrupt("file explorer description has a tab with no folder")
    }

    guard folder.utf8.first == UInt8(ascii: "/") else {
      throw AppletRestoreError.corrupt("file explorer description names a relative folder")
    }

    return folder
  }
}

extension FileExplorerApplet {
  public nonisolated static func restoration(
    directories: DirectoryResolver, realPaths: FolderRealPaths, lister: FolderLister
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: FileExplorerDescription.typeID,
      step: { try FileExplorerDescription.restore($0) },
      build: { restore in
        FileExplorerApplet(
          restoring: restore, directories: directories, realPaths: realPaths, lister: lister)
      })
  }
}
