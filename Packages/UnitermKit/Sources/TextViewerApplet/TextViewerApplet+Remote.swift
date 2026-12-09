import AppKit
import AppletKit
import PDFKit
import SourceAccess
import TextViewerModel

/// The viewer's side of the applet command hook. Shared dispatch has already checked the
/// controller's authority, the schema version, and every argument by the time `perform` runs.
extension TextViewerApplet: AppletCommandHandling {
  public var commandSchema: AppletCommandSchema { Self.remoteSchema }

  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    if command.name == ViewerOpen.name { return try open(command) }

    let tab = try namedTab(of: command)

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

      try requireRoom()
      sourceSwap.cancel()

      return .immediate(handleReply(try beginInlineAside(text, slide: slide, tab: tab), tab: tab))

    case "reload":
      guard record.path != nil else {
        throw AppletCommandError(.refused, "the pane shows no file to read again")
      }

      try requireRoom()
      reload()

      return try started(.load, in: tab)

    case "scroll":
      try requireNoSlide()

      let anchor = try RemoteAnchor(json: command.arguments["anchor"] ?? .null)

      try requireSettledDocument()
      try requireRoom()

      do {
        return try scroll(to: anchor, in: tab)
      } catch  where error.code == .badArgument && !shows(command.access, tab: tab) {
        // An anchor past the end of a file the caller may not see would tell it how long the file
        // is. The command answers as it does for a fit, and moves nothing.
        let handle = try begin(.scroll, in: tab)

        remote.settle(handle, .done(RemoteLanding()))

        return .immediate(handleReply(handle, tab: tab))
      }

    case "find":
      guard case .string(let query)? = command.arguments["query"],
        FindMatching.prepared(query) != nil
      else { throw AppletCommandError(.badArgument, "the query is empty") }

      try requireNoSlide()

      var backward = false

      if case .bool(let flag)? = command.arguments["backward"] { backward = flag }

      try requireSettledDocument()
      try requireRoom()

      return try find(query, backward: backward, in: tab)

    case "wait":
      guard case .number(let number)? = command.arguments["handle"] else {
        throw AppletCommandError(.badArgument, "the handle is missing")
      }

      var milliseconds = TextViewerRemote.defaultWait

      if case .number(let given)? = command.arguments["timeout-ms"] { milliseconds = Int(given) }

      let access = command.access

      // A wait belongs to the tab its handle does, so it is judged by that tab's file. The selected
      // tab, or the tab the wait names, may be another file.
      let owner = remote.tab(of: Int(number)) ?? tab

      return try remote.wait(
        for: Int(number), milliseconds: milliseconds,
        mayShow: { [weak self] in self?.shows(access, tab: owner) ?? false })

    default:
      throw AppletCommandError(.unknownCommand, "the viewer has no such command")
    }
  }

  /// True when the caller may be told about the file `tab` shows. Content a controller sent itself
  /// and the viewer's own inline text always may be.
  private func shows(_ access: ReadAccess, tab: AppletTabID) -> Bool {
    mayShow(access, tab: tab)
  }

  // MARK: Open

  /// True while the pane holds no file and no content, which is a pane's placeholder tab.
  var holdsNothing: Bool { record.path == nil && !record.inlineContent }

  /// Opens a file as the pane's tab and answers with the tab's identity. The pane holds one
  /// document until it gains tabs, so an open on a pane that shows one is refused and never
  /// replaces it. On an empty pane the placeholder gives way to a new tab with a new ID, owned by
  /// the opener.
  private func open(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the open command needs a grant to act under")
    }

    guard let opened = command.opened["path"], let real = DescriptorPath.read(opened.fileDescriptor)
    else { throw AppletCommandError(.failed, "the host opened nothing to open") }

    guard holdsNothing else { throw AppletCommandError(.refused, ViewerOpen.occupiedRefusal) }

    try requireRoom()

    var made: AppletTabID?

    let took = try host?.applet(self, take: .opening, for: command.budget) {
      let file = URL(fileURLWithPath: real)

      sourceSwap.cancel()

      guard
        (try? replaceSource(
          with: file, startDirectory: SourceStartDirectory.of(file, isFolder: false))) != nil
      else { return false }

      made = replacePlaceholderTab(owner: caller)

      return true
    }

    guard took == true, let made else {
      throw AppletCommandError(.failed, "the pane could not open the file")
    }

    return try started(.load, in: made)
  }

  /// Gives the pane's only tab a new ID, owned by `owner`, and reports it. The old tab's owner and
  /// notices go with it.
  private func replacePlaceholderTab(owner: AppletCaller) -> AppletTabID {
    let old = publishedTabs.first.id
    let new = AppletTabID.make()

    tabOwners.forget(old)
    tabOwners.set(owner, for: new)

    publishedTabs = AppletTabList(
      first: authority.applyingOneTabMarker(
        to: AppletTab(id: new, title: publishedTabs.first.title)))
    host?.appletTabsDidChange(self, change: .all)

    return new
  }

  // MARK: Handles

  /// A command with an effect refuses before it starts when the pane can keep no more results.
  private func requireRoom() throws(AppletCommandError) {
    guard remote.hasRoom else {
      throw AppletCommandError(
        .busy, "the pane keeps results for too many commands still running. Wait on one first")
    }
  }

  /// The effect has happened, so the reply cannot fail. `requireRoom` checked a moment ago on the
  /// same turn of the main actor, so a handle is always there.
  private func started(_ kind: RemoteHandleTable.Kind, in tab: AppletTabID)
    throws(AppletCommandError) -> AppletCommandReply
  {
    guard let handle = remote.begin(kind, tab: tab) else {
      throw AppletCommandError(.failed, "the pane could not keep a result for the command")
    }

    return .immediate(handleReply(handle, tab: tab))
  }

  /// A reply names the tab it filled, and the host turns the ID into the tab's identity.
  private func handleReply(_ handle: Int, tab: AppletTabID) -> JSONValue {
    JSONValue.object(["handle": .number(Double(handle))]).naming(tab: tab)
  }

  /// A slide shrinks to fit and a loaded image can change its height, so where a scroll or a find
  /// lands could tell the controller which images the user's grant holds. Both are refused before
  /// they start.
  private func requireNoSlide() throws(AppletCommandError) {
    if showsSlide {
      throw AppletCommandError(
        .refused, "the pane shows a slide, which is not scrolled or searched")
    }
  }

  /// Scroll and find act on a document that has settled. While a load runs, the answer is busy and
  /// names the load's handle when a command started it. Nothing happens either way.
  private func requireSettledDocument() throws(AppletCommandError) {
    if loadInFlight {
      var message = "a load is running"

      if let handle = remote.activeLoad {
        message += ". Wait on handle \(handle) first"
      } else {
        message += ". Try again once it ends"
      }

      throw AppletCommandError(.busy, message)
    }

    if case .message = content.body {
      throw AppletCommandError(.refused, "the pane shows no document")
    }
  }

  // MARK: Scroll

  private func scroll(to anchor: RemoteAnchor, in tab: AppletTabID) throws(AppletCommandError)
    -> AppletCommandReply
  {
    switch (anchor, content.body) {
    case (.page(let index, let x, let y), .pdf):
      guard let document = content.pdfView.document, index < document.pageCount else {
        throw AppletCommandError(.badArgument, "the page is past the end of the document")
      }

      return place(
        TextViewerAnchor(page: index, x: x, y: y), handle: try begin(.scroll, in: tab), in: tab)

    case (.character(let index), .text):
      guard index < max(1, textLength ?? 0) else {
        throw AppletCommandError(.badArgument, "the character is past the end of the document")
      }

      return place(.text(characterIndex: index), handle: try begin(.scroll, in: tab), in: tab)

    case (.line(let line, let fraction), .markdown):
      guard let view = content.markdownView else {
        throw AppletCommandError(.refused, "the pane shows no document")
      }

      let handle = try begin(.scroll, in: tab)

      landing(handle, view) {
        await view.scroll(to: MarkdownAnchor(line: line, fraction: fraction))
      }

      return .immediate(handleReply(handle, tab: tab))

    case (.heading(let index), _):
      guard contents.entries.indices.contains(index) else {
        throw AppletCommandError(
          .badArgument,
          "the contents list has \(contents.entries.count) entries, and heading \(index) is past its end"
        )
      }

      let entry = contents.entries[index]

      guard case .markdown(let heading) = entry.target else {
        let handle = try begin(.scroll, in: tab)

        remote.settle(handle, .done(RemoteLanding(anchor: scroll(toEntry: entry))))

        return .immediate(handleReply(handle, tab: tab))
      }

      guard let view = content.markdownView else {
        throw AppletCommandError(.refused, "the pane shows no document")
      }

      let handle = try begin(.scroll, in: tab)

      landing(handle, view) {
        guard await view.scrollToHeading(heading) else { return nil }

        return await view.landedAnchor()
      }

      return .immediate(handleReply(handle, tab: tab))

    default:
      throw AppletCommandError(
        .badArgument, "the anchor does not fit the kind of document the pane shows")
    }
  }

  private func begin(_ kind: RemoteHandleTable.Kind, in tab: AppletTabID) throws(AppletCommandError)
    -> Int
  {
    guard let handle = remote.begin(kind, tab: tab) else {
      throw AppletCommandError(.busy, "the pane keeps results for too many commands still running")
    }

    return handle
  }

  private func place(_ target: TextViewerAnchor, handle: Int, in tab: AppletTabID)
    -> AppletCommandReply
  {
    remote.settle(handle, .done(RemoteLanding(anchor: place(target))))

    return .immediate(handleReply(handle, tab: tab))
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

  private func find(_ query: String, backward: Bool, in tab: AppletTabID)
    throws(AppletCommandError) -> AppletCommandReply
  {
    let handle = try begin(.find, in: tab)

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

    return .immediate(handleReply(handle, tab: tab))
  }
}

extension TextViewerApplet: UserFileSourcing {
  public var userFileSource: String? { record.path }

  public func userFileSource(of tab: AppletTabID) -> String? { record.path }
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
  /// True when the pane shows Markdown, or will: the file's name says so, or the content a program
  /// sent is Markdown by definition. It reads the saved description, so it holds before the page
  /// view is built.
  public var bodyPassesControllerKeys: Bool {
    if case .markdown = content.body { return true }

    if record.inlineContent { return true }

    guard let path = record.path else { return false }

    return TextFormatRule.format(forFileNamed: (path as NSString).lastPathComponent) == .markdown
  }
}
