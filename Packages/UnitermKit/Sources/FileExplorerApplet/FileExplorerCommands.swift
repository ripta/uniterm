import AppletKit

extension FileExplorerApplet {
  public nonisolated static let typeDeclaration = AppletTypeDeclaration(
    typeID: FileExplorerDescription.typeID, displayName: "File Explorer", symbolName: "folder",
    opens: [], controlSupport: [.disconnected, .remoteControlled])
}
