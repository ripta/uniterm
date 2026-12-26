import AppKit
import AppletKit
import DirectoryResolution
import SourceAccess

#if DEBUG
  /// A viewer that holds several files as tabs. No built-in viewer holds more than one tab yet, so
  /// this stands in for the shapes they take: a tab for every opened file, an owner for every tab,
  /// a record of each tab's notices, a send that fills the tab it names, and a capture that draws a
  /// tab bar.
  ///
  /// It is built from the shared pieces only, so what a test proves about it holds for any viewer
  /// that adopts them. Its tabs live in an `AppletTabStore`, and every change reaches the host as
  /// the store's own drained report, the pattern a viewer copies.
  @MainActor
  public final class TabbedViewerFixture: FixtureApplet, AppletCommandHandling, UserFileSourcing,
    ViewerTabOwning, TabOpenRefusing, TabAdding, SourceReplacing, PaneCapturing
  {
    public nonisolated static let typeID = "fixture-tabbed-viewer"

    public nonisolated static let schema = AppletCommandSchema(
      appletType: typeID, version: AppletSchemaVersion(0, 0),
      commands: [
        ViewerOpen.schema(opening: "a text file", example: "/Users/me/notes/a.txt"),
        AppletMessageSchema(
          name: "show", summary: "Shows a note in the tab the command names.",
          arguments: AppletObjectSchema(["note": .init(.string(maxBytes: 64))]),
          example: .object(["note": .string("hello")])),
        AppletMessageSchema(
          name: "wait", summary: "Answers with the file of the tab the command names.",
          example: .object([:])),
      ],
      events: [])

    private let store: AppletTabStore
    private let bar = AppletTabBar(
      frame: NSRect(x: 0, y: 0, width: 600, height: AppletTabBar.height))

    public private(set) var files: [AppletTabID: String] = [:]
    public private(set) var notes: [AppletTabID: String] = [:]
    public private(set) var owners = ViewerTabOwners()
    public private(set) var notices = TabNotices()

    /// The notices posted so far, oldest first, as the status bar would show them.
    public private(set) var posted: [(tab: AppletTabID, text: String)] = []

    /// The tabs closed, newest first, with the file each held.
    public private(set) var closed: [(id: AppletTabID, file: String)] = []

    /// The titles the tab bar drew the last time a capture rendered it.
    public private(set) var capturedTitles: [AppletTabID: String] = [:]

    public let sourceAdds = SourceAdds()
    public let sourceSwap = SourceSwap()
    public let directoryResolver = DirectoryResolver(
      look: { _ in .folder }, home: "/synthetic/home")
    public let openPicker: OpenPicker = { _, _ in [] }

    /// What each tab's last send was told, so a test sees which tab a send reached.
    public private(set) var sent: [(tab: AppletTabID, file: String)] = []

    public init() {
      let first = AppletTabEntry(id: .make(), title: "Tabbed viewer")

      store = AppletTabStore(entries: [first])

      super.init(typeID: Self.typeID, title: "Tabbed viewer", buttonTitle: "Go")

      publishedTabs = AppletTabList(following: store)
      view.frame = NSRect(x: 0, y: 0, width: 600, height: 240)
      view.addSubview(bar)
      bar.frame.origin.y = view.bounds.height - AppletTabBar.height
      bar.update(list: publishedTabs, canOpenTab: false)
    }

    public var commandSchema: AppletCommandSchema { Self.schema }

    public var shownSourceName: String? { files[publishedTabs.selected] }

    public var userFileSource: String? { files[publishedTabs.selected] }

    public func userFileSource(of tab: AppletTabID) -> String? { files[tab] }

    public var captureTabBar: AppletTabBar? { bar }

    // MARK: Tabs

    /// Gives a tab a file, as a pane restored with one.
    public func show(file: String, inTab tab: AppletTabID? = nil) {
      let id = tab ?? publishedTabs.selected

      files[id] = file
      retitle(id)
      report()
    }

    @discardableResult
    public func addTab(
      opening source: SourceFile, startDirectory: String, for caller: AppletCaller?
    )
      -> AppletTabID
    {
      let file = source.url
      let id = insertTab(file: file.path, id: .make())

      owners.set(caller, for: id)

      return id
    }

    public func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
      let file = source.url
      let selected = store.selected
      let id = insertTab(file: file.path, id: .make())

      store.selected = selected
      report()

      return id
    }

    @discardableResult
    private func insertTab(file: String, id: AppletTabID) -> AppletTabID {
      let entry = AppletTabEntry(id: id, title: (file as NSString).lastPathComponent)

      files[id] = file
      store.insert([entry], at: store.count)
      store.selected = id
      report()

      return id
    }

    public func closeTab(_ tab: AppletTabID) {
      guard store.count > 1, let file = files[tab], let entry = store.entry(for: tab) else {
        return
      }

      closed.insert((tab, file), at: 0)
      notices.forget(tab)
      files[tab] = nil

      if store.selected == tab {
        let neighbor = store.entries[entry.position == 0 ? 1 : entry.position - 1]

        store.selected = neighbor.id
      }

      store.remove(at: [entry.position])
      report()
    }

    /// Brings back the newest closed tab under its old ID. The shared owner record is what makes
    /// the tab the user's.
    @discardableResult
    public func reopenClosedTab() -> AppletTabID? {
      guard !closed.isEmpty else { return nil }

      let entry = closed.removeFirst()

      return insertTab(file: entry.file, id: entry.id)
    }

    /// Selects a tab, as the user's click would.
    public func select(_ tab: AppletTabID) {
      guard store.entry(for: tab) != nil else { return }

      store.selected = tab
      report()
    }

    private func retitle(_ tab: AppletTabID) {
      guard let file = files[tab] else { return }

      store.entry(for: tab)?.update(
        title: (file as NSString).lastPathComponent, markers: AppletMarkerSet())
    }

    /// Reports what the store journaled since the last report, by ID, and keeps the owner record to
    /// the tabs that remain.
    private func report() {
      owners.prune(keeping: publishedTabs)
      bar.update(list: publishedTabs, canOpenTab: false)
      host?.appletTabsDidChange(self, change: store.takeChange())
    }

    // MARK: Notices

    /// A load of `tab` ends with this warning. It posts once per load, and names the file when the
    /// tab is hidden.
    public func loadFailed(in tab: AppletTabID, _ text: String) {
      let fresh = notices.unposted(
        [AppletNotice(.warning, text)], for: tab,
        file: files[tab].map { ($0 as NSString).lastPathComponent },
        isSelected: tab == publishedTabs.selected)

      for notice in fresh { posted.append((tab, notice.text)) }
    }

    public func loadStarted(in tab: AppletTabID) {
      notices.reset(tab)
    }

    // MARK: Owners

    public func adoptFirstTab(for caller: AppletCaller) {
      owners.set(caller, for: publishedTabs.first.id)
    }

    public func handOverTabs(to caller: AppletCaller) {
      owners.handOver(publishedTabs.all.map(\.id), to: caller)
    }

    public func tabOwner(of tab: AppletTabID) -> AppletCaller? { owners.owner(of: tab) }

    public func grantDidEnd(_ caller: AppletCaller) {
      owners.grantEnded(caller)
    }

    public var programTabOpenRefusal: String {
      "The tabbed viewer opens tabs from files. Use open to add one."
    }

    // MARK: Commands

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      if command.name == ViewerOpen.name {
        guard let caller = command.caller else {
          throw AppletCommandError(.permissionMissing, "the open command needs a grant")
        }

        guard let opened = command.opened["path"],
          let path = DescriptorPath.read(opened.fileDescriptor)
        else { throw AppletCommandError(.failed, "nothing was opened") }

        var tab: AppletTabID?

        let took = try host?.applet(self, take: .opening, for: command.budget) {
          tab = addTab(opening: URL(fileURLWithPath: path), startDirectory: "/", for: caller)

          return true
        }

        guard took == true, let tab else { throw AppletCommandError(.failed, "no tab was added") }

        return .immediate(JSONValue.object([:]).naming(tab: tab))
      }

      let tab = try namedTab(of: command)

      switch command.name {
      case "show":
        guard case .string(let note)? = command.arguments["note"] else {
          throw AppletCommandError(.badArgument, "the note is missing")
        }

        notes[tab] = note

        return .immediate(JSONValue.object([:]).naming(tab: tab))

      case "wait":
        return .immediate(
          JSONValue.object(["file": .string(files[tab] ?? "")]).naming(tab: tab))

      default:
        throw AppletCommandError(.unknownCommand, "the fixture has no such command")
      }
    }

    // MARK: Sources

    public func replaceSource(with file: URL, startDirectory: String) throws {
      files[publishedTabs.selected] = file.path
      retitle(publishedTabs.selected)
      report()
    }

    public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
      files[publishedTabs.selected] = file.path
      retitle(publishedTabs.selected)
      report()

      return Task {}
    }

    /// Fills the named tab and leaves the selection where it was.
    public func replaceSource(
      withSent file: URL, startDirectory: String, intoTab tab: AppletTabID
    ) throws -> AsideLoad {
      guard publishedTabs.contains(tab) else { throw UnknownTabError() }

      files[tab] = file.path
      sent.append((tab, file.path))
      retitle(tab)
      report()

      return Task {}
    }

    public func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad {
      try replaceSource(
        withSent: file, startDirectory: startDirectory, intoTab: publishedTabs.selected)
    }

    // MARK: Capture

    public func capture(
      _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
    ) {
      if let refusal = request.refusal(tabs: publishedTabs) ?? readRefusal(for: request) {
        completion(.failure(refusal))
        return
      }

      view.layoutSubtreeIfNeeded()

      let rendered = renderingCapture(request) {
        capturedTitles = bar.drawnTitles

        return ViewCapture.image(of: view, scale: request.scale)
      }

      completion(rendered.map { CapturedImage(image: $0, scale: request.scale) })
    }
  }
#endif
