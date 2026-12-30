import AppKit
import AppletKit
import PDFKit
import SourceAccess
import TextViewerModel

/// The viewer's side of the applet command hook. Shared dispatch has already checked the
/// controller's authority, the schema version, and every argument by the time `perform` runs.
///
/// Every command but `open` names a tab, and acts on that tab whatever the user has selected. No
/// command selects a tab.
extension TextViewerApplet: AppletCommandHandling {
  public var commandSchema: AppletCommandSchema { Self.remoteSchema }

  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    if command.name == ViewerOpen.name { return try open(command) }

    let id = try namedTab(of: command)

    guard let tab = tabByID[id] else { throw AppletCommandError(.notFound, "the tab is not open") }

    switch command.name {
    case "show-markdown":
      guard case .string(let text)? = command.arguments["text"] else {
        throw AppletCommandError(.badArgument, "the text is missing")
      }

      let isSlide = command.arguments["style"] == .string(TextViewerRemote.slideStyle)

      // Without the style, where an image's size lands in a scroll or a find could tell which
      // images the folder holds.
      if command.arguments["base-folder"] != nil, !isSlide {
        throw AppletCommandError(.badArgument, "a base folder needs the slide style")
      }

      let slide = isSlide ? SlideContent(images: command.imageFolder) : nil

      try requireRoom(in: tab)

      return .immediate(
        tab.handleReply(try tab.beginInlineAside(text, slide: slide)))

    case "reload":
      guard tab.record.path != nil else {
        throw AppletCommandError(.refused, "the tab shows no file to read again")
      }

      try requireRoom(in: tab)
      tab.reloadForProgram()

      return try tab.started(.load)

    case "scroll":
      try tab.requireNoSlide()

      let anchor = try RemoteAnchor(json: command.arguments["anchor"] ?? .null)

      try tab.requireSettledDocument()
      try requireRoom(in: tab)

      do {
        return try tab.scroll(to: anchor)
      } catch  where error.code == .badArgument && !mayShow(command.access, tab: id) {
        // An anchor past the end of a file the caller may not see would tell it how long the file
        // is. The command answers as it does for a fit, and moves nothing.
        let handle = try tab.begin(.scroll)

        remote.settle(handle, .done(RemoteLanding()))

        return .immediate(tab.handleReply(handle))
      }

    case "find":
      guard case .string(let query)? = command.arguments["query"],
        FindMatching.prepared(query) != nil
      else { throw AppletCommandError(.badArgument, "the query is empty") }

      try tab.requireNoSlide()

      var backward = false

      if case .bool(let flag)? = command.arguments["backward"] { backward = flag }

      try tab.requireSettledDocument()
      try requireRoom(in: tab)

      return try tab.find(query, backward: backward)

    case "wait":
      guard case .string(let text)? = command.arguments["handle"] else {
        throw AppletCommandError(.badArgument, "the handle is missing")
      }

      guard let number = HandleText.serial(text) else {
        throw AppletCommandError(.notFound, "there is no result under that handle")
      }

      var milliseconds = TextViewerRemote.defaultWait

      if case .number(let given)? = command.arguments["timeout-ms"] { milliseconds = Int(given) }

      let access = command.access

      // A handle belongs to the tab it was made for. A wait that names another tab with it is told
      // there is no such result, in either direction, so a tab's handle is never read through
      // another tab's grant.
      guard remote.tab(of: number) == id else {
        throw AppletCommandError(.notFound, "there is no result under that handle")
      }

      return try remote.wait(
        for: number, milliseconds: milliseconds,
        mayShow: { [weak self] madeFrom in
          madeFrom.allSatisfy { access.mayShow(source: $0) }
            && self?.mayShow(access, tab: id) ?? false
        })

    default:
      throw AppletCommandError(.unknownCommand, "the viewer has no such command")
    }
  }

  // MARK: Open

  /// Opens a file as a new tab beside the ones the pane holds, selects it, and answers with the
  /// tab's identity. The opener owns the tab. A pane that holds no file gives its empty tab to the
  /// file, with a new ID.
  private func open(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the open command needs a grant to act under")
    }

    guard let opened = command.opened["path"], let real = DescriptorPath.read(opened.fileDescriptor)
    else { throw AppletCommandError(.failed, "the host opened nothing to open") }

    var made: AppletTabID?

    let took = try host?.applet(self, take: .opening, for: command.budget) {
      let file = URL(fileURLWithPath: real, isDirectory: false)

      made = addTab(
        opening: file, startDirectory: SourceStartDirectory.of(file, isFolder: false), for: caller)

      return true
    }

    guard took == true, let made, let tab = tabByID[made] else {
      throw AppletCommandError(.failed, "the pane could not open the file")
    }

    return try tab.started(.load)
  }

  /// A command with an effect refuses before it starts when the tab can keep no more results.
  private func requireRoom(in tab: TextTab) throws(AppletCommandError) {
    guard remote.hasRoom(for: tab.id) else {
      throw AppletCommandError(
        .busy, "the tab keeps results for too many commands still running. Wait on one first")
    }
  }
}

extension TextTab {
  /// The effect has happened, so the reply cannot fail. `requireRoom` checked a moment ago on the
  /// same turn of the main actor, so a handle is always there.
  func started(_ kind: RemoteHandleTable.Kind) throws(AppletCommandError) -> AppletCommandReply {
    guard let handle = remote.begin(kind, tab: id) else {
      throw AppletCommandError(.failed, "the pane could not keep a result for the command")
    }

    return .immediate(handleReply(handle))
  }

  /// A reply names the tab it filled, and the host turns the ID into the tab's identity.
  func handleReply(_ handle: Int) -> JSONValue {
    JSONValue.object(["handle": .string(HandleText.text(handle))]).naming(tab: id)
  }

  /// A slide shrinks to fit and a loaded image can change its height, so where a scroll or a find
  /// lands could tell the controller which images the user's grant holds. Both are refused before
  /// they start.
  func requireNoSlide() throws(AppletCommandError) {
    if showsSlide {
      throw AppletCommandError(
        .refused, "the tab shows a slide, which is not scrolled or searched")
    }
  }

  /// Scroll and find act on a document that has settled. While a load runs, the answer is busy and
  /// names the load's handle when a command started it. Nothing happens either way. A tab that
  /// has no view of a document, such as a restored tab not yet read, is refused.
  func requireSettledDocument() throws(AppletCommandError) {
    if loadInFlight {
      var message = "a load is running"

      if let handle = remote.activeLoad(for: id) {
        message += ". Wait on handle \(HandleText.text(handle)) first"
      } else {
        message += ". Try again once it ends"
      }

      throw AppletCommandError(.busy, message)
    }

    if case .message = content.body {
      throw AppletCommandError(.refused, "the tab shows no document")
    }
  }

  func begin(_ kind: RemoteHandleTable.Kind) throws(AppletCommandError) -> Int {
    guard let handle = remote.begin(kind, tab: id) else {
      throw AppletCommandError(.busy, "the tab keeps results for too many commands still running")
    }

    return handle
  }

  // MARK: Scroll

  func scroll(to anchor: RemoteAnchor) throws(AppletCommandError) -> AppletCommandReply {
    switch (anchor, content.body) {
    case (.page(let index, let x, let y), .pdf):
      guard let document = content.pdfView.document, index < document.pageCount else {
        throw AppletCommandError(.badArgument, "the page is past the end of the document")
      }

      return placed(TextViewerAnchor(page: index, x: x, y: y), handle: try begin(.scroll))

    case (.character(let index), .text):
      guard index < max(1, textLength ?? 0) else {
        throw AppletCommandError(.badArgument, "the character is past the end of the document")
      }

      return placed(.text(characterIndex: index), handle: try begin(.scroll))

    case (.line(let line, let fraction), .markdown):
      guard let view = content.markdownView else {
        throw AppletCommandError(.refused, "the tab shows no document")
      }

      let handle = try begin(.scroll)

      landing(handle, view) {
        await view.scroll(to: MarkdownAnchor(line: line, fraction: fraction))
      }

      return .immediate(handleReply(handle))

    case (.heading(let index), _):
      guard contents.entries.indices.contains(index) else {
        throw AppletCommandError(
          .badArgument,
          "the contents list has \(contents.entries.count) entries, and heading \(index) is past its end"
        )
      }

      let entry = contents.entries[index]

      guard case .markdown(let heading) = entry.target else {
        let handle = try begin(.scroll)

        remote.settle(handle, .done(RemoteLanding(anchor: scroll(toEntry: entry))))

        return .immediate(handleReply(handle))
      }

      guard let view = content.markdownView else {
        throw AppletCommandError(.refused, "the tab shows no document")
      }

      let handle = try begin(.scroll)

      landing(handle, view) {
        guard await view.scrollToHeading(heading) else { return nil }

        return await view.landedAnchor()
      }

      return .immediate(handleReply(handle))

    default:
      throw AppletCommandError(
        .badArgument, "the anchor does not fit the kind of document the tab shows")
    }
  }

  private func placed(_ target: TextViewerAnchor, handle: Int) -> AppletCommandReply {
    remote.settle(handle, .done(RemoteLanding(anchor: place(target))))

    return .immediate(handleReply(handle))
  }

  /// Ends a Markdown scroll when the page reports where it landed. A page that was replaced, or
  /// that stopped, leaves the scroll superseded.
  private func landing(
    _ handle: Int, _ view: MarkdownView, _ scroll: @escaping @MainActor () async -> MarkdownAnchor?
  ) {
    Task { @MainActor [weak self] in
      let landed = await scroll()

      guard let self else { return }

      guard let landed else {
        remote.settle(handle, .superseded)
        return
      }

      remote.settle(
        handle,
        .done(RemoteLanding(anchor: .markdown(line: landed.line, fraction: landed.fraction))))
    }
  }

  // MARK: Find

  func find(_ query: String, backward: Bool) throws(AppletCommandError) -> AppletCommandReply {
    let handle = try begin(.find)

    finder.search(query: query, backward: backward) { [weak self] end in
      guard let self else { return }

      switch end {
      case .superseded:
        remote.settle(handle, .superseded)

      case .finished(let landing):
        remote.settle(
          handle,
          .done(
            RemoteLanding(
              count: landing.count, capped: landing.capped, current: landing.current,
              anchor: landing.anchor)))
      }
    }

    return .immediate(handleReply(handle))
  }
}

extension TextViewerApplet: UserFileSourcing {
  public var userFileSource: String? { selected.record.path }

  public func userFileSource(of tab: AppletTabID) -> String? { tabByID[tab]?.record.path }

  public func userFileRealPaths(of tab: AppletTabID) -> [String] {
    guard let tab = tabByID[tab] else { return [] }

    return tab.readTrail.realPaths(of: tab.record.path)
  }

  /// The tab bar a capture draws, so the titles of tabs the caller may not read can be blanked.
  public var captureTabBar: AppletTabBar? { publishedTabs.showsBar ? container.tabBar : nil }
}

extension TextViewerApplet {
  public var programTabOpenRefusal: String {
    ViewerOpen.tabOpenRefusal(
      viewer: "text viewer", empty: "file", replacing: "send to a tab to replace its content")
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    tabOwners.set(caller, for: publishedTabs.first.id)
  }

  public func handOverTabs(to caller: AppletCaller) {
    tabOwners.handOver(publishedTabs.all.map(\.id), to: caller)
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners.owner(of: tab)
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    tabOwners.grantEnded(caller)
  }
}

extension TextViewerApplet: ControllerKeyPassing {
  /// True when any tab shows Markdown, or will. A key reaches a controller from a page only when
  /// the key owner reaches that page's tab, which `controllerKeyReach` answers.
  public var bodyPassesControllerKeys: Bool {
    tabs.contains { $0.bodyPassesControllerKeys }
  }
}
