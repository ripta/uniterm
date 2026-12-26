import AppletKit
import Foundation
import SourceAccess

/// The explorer takes a routed folder as a tab of its own. It holds no source a program's content
/// or a panel's pick could replace, so it adopts nothing that would offer either.
extension FileExplorerApplet: TabAdding {
  /// A routed folder starts in itself, so nothing is looked up.
  public var sourceStartLookup: SourceStartLookup { { .directory($0.path) } }

  /// Adds a tab for the folder of `source` after the selected one, and selects it. A folder starts in
  /// itself, so `startDirectory` says nothing more. The folder is listed with no check before it,
  /// so one that is gone or cannot be read says so in its tab.
  @discardableResult
  public func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    let new = makeTab(
      folder: FileExplorerFolder(path: source.url.path, state: .shown), keepsMissingFolder: false)

    guard !closed else {
      new.close()
      return new.id
    }

    tabOwners[new.id] = caller
    insert([new], at: list.selectedPosition + 1, selecting: new, takingKeyboard: hasFocus)

    return new.id
  }
}

extension FileExplorerApplet {
  @discardableResult
  public func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
    let new = makeTab(
      folder: FileExplorerFolder(path: source.url.path, state: .shown), keepsMissingFolder: false)

    guard !closed else {
      new.close()
      return new.id
    }

    insert([new], at: publishedTabs.count, selecting: nil, takingKeyboard: false)

    return new.id
  }
}

extension FileExplorerApplet: GroupMarkedTabAdding {
  public func markTabOpenedByGroupOwner(_ tab: AppletTabID) {
    list.byID[tab]?.openedByGroupOwner = true
  }
}
