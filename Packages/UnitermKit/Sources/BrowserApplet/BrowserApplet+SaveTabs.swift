import AppKit
import AppletKit
import AtomicFile
import BrowserModel
import StatusKit
import UniformTypeIdentifiers

/// A program's save that waits for its folder.
@MainActor
struct TabSaveCheck {
  var caller: AppletCaller
  var lookup: Task<Void, Never>
  var reply: PendingReply
}

/// What Save Tabs As keeps for a pane: the save in flight, and the hooks a test replaces.
@MainActor
struct TabSaving {
  /// The save that runs now. The user's save holds it from the panel to the end of the write. A
  /// program's save holds it for the write only, and `programPanel` covers the panel. One runs at a
  /// time in a pane.
  var inFlight: Task<Void, Never>?

  /// Asks where the tabs go and in which format.
  var choose: SavePicker = SystemSavePanel.pick

  /// Writes the file beside its target and swaps it in, off the main thread.
  var write: @Sendable (Data, URL, FileReplacement.Expected) async -> Result<Void, any Error> = {
    await FileReplacement.write($0, to: $1, over: $2)
  }

  /// The largest file a save writes.
  var limit = TabSet.maximumFileBytes

  /// The handle of a program's save whose panel is up, so the pane runs one save at a time.
  var programPanel: String?

  /// A program's save whose folder is being looked up, before its panel.
  var checking: TabSaveCheck?

  /// Called where the tabs are encoded, so a test can see which thread that runs on.
  var onEncode: (@Sendable () -> Void)?
}

extension TabSetFormat {
  /// The type the save panel offers for the format. The app's `Info.plist` declares each one.
  var contentType: UTType {
    switch self {
    case .tabSet: return UTType(exportedAs: identifier, conformingTo: .json)
    case .uriList: return UTType(importedAs: identifier, conformingTo: .plainText)
    case .bookmarks: return UTType(exportedAs: identifier, conformingTo: .html)
    }
  }
}

extension BrowserApplet {
  /// False while a save runs or a program's panel is up. A second Save Tabs As from the user does
  /// nothing, and a program's second save is refused as busy.
  var canSaveTabs: Bool {
    !closed && tabSaving.inFlight == nil && tabSaving.programPanel == nil
      && tabSaving.checking == nil
  }

  /// Saves every tab of the pane to a file the user picks, in the format chosen in the panel.
  ///
  /// The tabs are read when the user clicks Save, from each tab's record. They are filtered,
  /// encoded, and written off the main thread, since a pane's tab count has no cap. A pane that
  /// closed while the panel was up writes nothing. One that closes during the write lets it finish.
  func saveTabsAs() async {
    guard canSaveTabs else { return }

    let task = Task { await performTabSave() }
    tabSaving.inFlight = task

    await task.value

    tabSaving.inFlight = nil
  }

  /// The panel's request. The tab-set format is first, so it is the default.
  static func tabSaveRequest(folder: String) -> SavePanelRequest {
    SavePanelRequest(
      suggestedName: TabSetFormat.tabSet.fileName(for: "Tabs"), folder: folder,
      message: "Save the tabs of this browser pane",
      contentTypes: TabSetFormat.allCases.map(\.contentType), showsContentTypes: true,
      typeNames: Dictionary(
        uniqueKeysWithValues: TabSetFormat.allCases.map { ($0.identifier, $0.displayName) }),
      fileName: { entered, type in
        let format = type.flatMap { TabSetFormat(identifier: $0.identifier) } ?? .tabSet

        return format.fileName(for: entered)
      })
  }

  /// The format the user chose. The panel names it by type. A choice that names no format of
  /// ours is read by the file's extension, and an unknown extension saves a tab set.
  static func format(of choice: SavePanelChoice) -> TabSetFormat {
    if let type = choice.contentType, let format = TabSetFormat(identifier: type.identifier) {
      return format
    }

    let ext = choice.url.pathExtension.lowercased()

    return TabSetFormat.allCases.first { $0.fileExtensions.contains(ext) } ?? .tabSet
  }

  /// Where the panel starts: the downloads folder, or home when that folder is missing, could not
  /// be checked, or does not answer within a panel's bound. A panel given a missing folder falls
  /// back to the one AppKit remembers from its last run. `notice` is what to say of the last two.
  func tabSaveStart() async -> (folder: String, notice: String?) {
    guard let directories = services.directories else { return (NSHomeDirectory(), nil) }

    let downloads = services.downloadsDirectory()?.path

    switch await directories.panelStart(for: downloads, wait: services.panelWait) {
    case .folder(let found): return (found.path, nil)
    case .home(let home, let why): return (home.path, OpenPanelRequest.notice(for: why))
    }
  }

  private func performTabSave() async {
    let start = await tabSaveStart()

    guard !closed else { return }

    if let notice = start.notice { host?.applet(self, post: .info, text: notice) }

    guard
      let choice = await tabSaving.choose(
        Self.tabSaveRequest(folder: start.folder), content.window)
    else { return }

    guard !closed else { return }

    await writeTabs(to: choice)
  }

  /// Reads the tabs now, then filters, encodes, and writes them off the main thread to the file the
  /// user chose. The user hears the outcome as for their own save, and the caller gets it too.
  @discardableResult
  func writeTabs(to choice: SavePanelChoice) async -> TabSaveOutcome {
    let format = Self.format(of: choice)
    let records = tabs.map(\.record)
    let selected = selectedIndex
    let limit = tabSaving.limit
    let onEncode = tabSaving.onEncode
    let route = host?.outcomeRoute()

    // The panel has just closed, so what is there now is what its Replace question covered.
    let expected = await FileReplacement.seen(at: choice.url)

    let encoded = await Task.detached(priority: .userInitiated) {
      () -> Result<Data, TabSet.EncodeFailure> in
      onEncode?()

      do throws(TabSet.EncodeFailure) {
        return .success(
          try TabSet(storing: records, selected: selected).encoded(as: format, limit: limit))
      } catch {
        return .failure(error)
      }
    }.value

    let name = "\u{201C}\(choice.url.lastPathComponent)\u{201D}"

    switch encoded {
    case .failure(.nothingStorable(let format)):
      return refuseTabSave(
        route,
        "Nothing was saved. No tab holds a web address, and a \(format.displayName) lists "
          + "only addresses.")

    case .failure(.tooLarge(let limit)):
      return refuseTabSave(
        route,
        "Nothing was saved. The tabs make a file larger than \(TabSet.describe(limit: limit)), "
          + "the limit for a tab file.")

    case .success(let bytes):
      switch await tabSaving.write(bytes, choice.url, expected) {
      case .success:
        tellTabSave(route, .info, "Saved the tabs as \(name).")

        return .saved(choice.url.path)

      case .failure(let error):
        let text =
          error is FileReplacement.TargetChanged
          ? "\(name) was not saved. \(error.localizedDescription) Save again."
          : "\(name) could not be saved: \(error.localizedDescription) "
            + "Any earlier file of that name is unchanged."

        tellTabSave(route, .error, text)

        return .failed(text)
      }
    }
  }

  private func refuseTabSave(_ route: (any AppletOutcomeRoute)?, _ text: String)
    -> TabSaveOutcome
  {
    tellTabSave(route, .warning, text)

    return .failed(text)
  }

  /// Delivers a save's outcome even after the pane or its window closed during the write, through
  /// the route the save took when it began. The window takes the pane's host with it, so the host
  /// alone cannot carry an outcome that ends after the window.
  private func tellTabSave(
    _ route: (any AppletOutcomeRoute)?, _ level: StatusLevel, _ text: String
  ) {
    alerts.deliver(AppletNotice(level, text), through: route, from: self, to: host)
  }
}
