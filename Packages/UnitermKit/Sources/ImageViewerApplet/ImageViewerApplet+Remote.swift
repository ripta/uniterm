import AppKit
import AppletKit
import ImageViewerModel
import SourceAccess

/// The viewer's side of the applet command hook. Shared dispatch has already checked the
/// controller's authority, the schema version, and every argument by the time `perform` runs.
///
/// Show, step, and zoom change the pane, so each answers at once with a handle, and its result is
/// kept for `wait`. A remote caller receives no events, so `wait` is how it learns what is shown.
/// An attached exec driver receives the `shown` event instead.
///
/// Nothing from a file the caller may not read leaves the pane. A reply and an event carry the
/// image's path, its place in the listing, and the listing's size only when the caller's scope
/// holds both the source and the image's own real path. Otherwise they say only that the image is
/// outside the scope.
extension ImageViewerApplet: AppletCommandHandling {
  public var commandSchema: AppletCommandSchema { Self.remoteSchema }

  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    if command.name == ViewerOpen.name { return try open(command) }

    let id = try namedTab(of: command)

    guard let tab = tabByID[id] else { throw AppletCommandError(.notFound, "the tab is not open") }

    switch command.name {
    case "show":
      guard let opened = command.opened["path"], let scope = command.access.scope,
        let realPath = DescriptorPath.read(opened.fileDescriptor)
      else { throw AppletCommandError(.failed, "the host opened nothing to show") }

      try tab.requireRoom()

      return try tab.show(
        opened: opened, scope: scope, realPath: realPath, grant: command.readGrant)

    case "next":
      return try tab.stepRemotely(.next, access: command.access)

    case "previous":
      return try tab.stepRemotely(.previous, access: command.access)

    case "first":
      return try tab.stepRemotely(.first, access: command.access)

    case "last":
      return try tab.stepRemotely(.last, access: command.access)

    case "zoom":
      return try tab.zoomRemotely(command.arguments, access: command.access)

    case "wait":
      guard case .string(let text)? = command.arguments["handle"] else {
        throw AppletCommandError(.badArgument, "the handle is missing")
      }

      guard let number = HandleText.serial(text) else {
        throw AppletCommandError(.notFound, "there is no result under that handle")
      }

      var milliseconds = ImageViewerRemote.defaultWait

      if case .number(let given)? = command.arguments["timeout-ms"] { milliseconds = Int(given) }

      // A handle belongs to the tab it was made for. A wait that names another tab with it is told
      // there is no such result, in either direction, so a tab's handle is never read through
      // another tab's grant.
      return try tab.remote.wait(
        for: number, milliseconds: milliseconds, access: command.access)

    default:
      throw AppletCommandError(.unknownCommand, "the viewer has no such command")
    }
  }

  // MARK: Open

  /// Opens a file as a new tab beside the ones the pane holds, selects it, and answers with the
  /// tab's identity and the load's handle. The opener owns the tab. A pane that holds no file gives
  /// its empty tab to the file, with a new ID.
  private func open(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the open command needs a grant to act under")
    }

    guard let opened = command.opened["path"], let scope = command.access.scope,
      let realPath = DescriptorPath.read(opened.fileDescriptor)
    else { throw AppletCommandError(.failed, "the host opened nothing to open") }

    var reply: AppletCommandReply?
    var failure: AppletCommandError?

    let took = try host?.applet(self, take: .opening, for: command.budget) {
      let tab = insertEmptyTab(startDirectory: currentDirectory, for: caller)

      do {
        reply = try tab.open(
          opened: opened, scope: scope, realPath: realPath, grant: command.readGrant)
      } catch let error as AppletCommandError {
        failure = error

        return false
      } catch {
        return false
      }

      return true
    }

    if let failure { throw failure }

    guard took == true, let reply else {
      throw AppletCommandError(.failed, "the pane could not open the file")
    }

    return reply
  }
}

extension ImageTab {
  // MARK: Handles

  /// A command with an effect refuses before it starts when the tab can keep no more results.
  func requireRoom() throws(AppletCommandError) {
    guard remote.hasRoom else {
      throw AppletCommandError(
        .busy, "the tab keeps results for too many commands still running. Wait on one first")
    }
  }

  /// The effect has happened, so the reply cannot fail. `requireRoom` checked a moment ago on the
  /// same turn of the main actor, so a handle is always there.
  func started(
    _ kind: ImageHandleTable.Kind, wanted: String?, held: Bool = false
  ) throws(AppletCommandError) -> AppletCommandReply {
    guard let handle = remote.begin(kind, wanted: wanted, held: held) else {
      throw AppletCommandError(.failed, "the pane could not keep a result for the command")
    }

    return .immediate(
      JSONValue.object(["handle": .string(HandleText.text(handle))]).naming(tab: id))
  }

  /// Starts a program's show: the file loads beside what the tab shows, and the handle stays held
  /// until it commits.
  func show(
    opened: OpenedPath, scope: ReadScope, realPath: String, grant: ReadGrantWatch? = nil
  ) throws(AppletCommandError) -> AppletCommandReply {
    try requireRoom()

    let reply = try started(.show, wanted: nil, held: true)

    guard let handle = remote.running.last?.id else {
      throw AppletCommandError(.failed, "the pane could not keep a result for the command")
    }

    beginShow(opened: opened, scope: scope, realPath: realPath, handle: handle, grant: grant)

    return reply
  }

  /// Loads a source the host opened for a program's open, as this tab's own first load. The tab
  /// has its name at once, and a file that fails shows its reason in the tab, so the pane never
  /// keeps an empty tab for it. The handle settles on what the tab shows, or on the failure.
  func open(
    opened: OpenedPath, scope: ReadScope, realPath: String, grant: ReadGrantWatch? = nil
  ) throws(AppletCommandError) -> AppletCommandReply {
    try requireRoom()

    guard let sources = pane?.sources else {
      throw AppletCommandError(.failed, "the pane is closing")
    }

    supersedeAside()

    record = ImageViewerDescription(
      startDirectory: record.startDirectory, path: realPath, sort: record.sort)
    describesFromRecord = false
    restoreWaitsForStart = false

    let sort = record.sort
    let supported = types

    startLoading(wanted: nil, origin: .user, reading: nil) {
      await SourceLoader.load(
        opened: opened, scope: scope, realPath: realPath, sort: sort, types: supported,
        sources: sources)
    }

    watchDrivenLoad(grant)

    return try started(.show, wanted: nil)
  }

  // MARK: Stepping

  /// Steps through the folder for a caller. A caller whose scope does not hold the tab's source
  /// is refused, since the step would tell it what the folder holds. At either end of the order
  /// the step answers with the image on screen.
  func stepRemotely(_ step: ListingStep, access: ReadAccess)
    throws(AppletCommandError) -> AppletCommandReply
  {
    guard access.mayShow(source: record.path) else { throw ControlDispatcher.unreadable }

    guard hasSource else { throw AppletCommandError(.refused, "the pane shows no image") }

    guard listing.count > 0 else {
      if case .problem = phase {
        throw AppletCommandError(.refused, "the pane shows no image")
      }

      let wait =
        remote.running.last.map { ". Wait on handle \(HandleText.text($0.id)) first" }
        ?? ". Try again once it ends"

      throw AppletCommandError(.busy, "the pane is still opening its source" + wait)
    }

    try requireRoom()

    let target = listing.target(for: step)
    let wanted = target.map { listing.images[$0].name } ?? listing.current?.name
    let reply = try started(.step, wanted: wanted)

    self.step(step)

    // At an end of the order nothing moves, so a selected image that could not be checked is not
    // going to show.
    if target == nil, let uncheckedName, uncheckedName != committedName {
      failRemote(.unreadable, path: nil)
    }

    observeRemote()

    return reply
  }

  // MARK: Zoom

  /// What a zoom command asks for, before the pane's image is known.
  private enum ZoomRequest {
    case fit
    case actual
    case multiple(Double)

    init(_ arguments: [String: JSONValue]) throws(AppletCommandError) {
      switch (arguments["to"], arguments["scale"]) {
      case (.string("fit")?, nil):
        self = .fit

      case (.string("actual")?, nil):
        self = .actual

      case (nil, .number(let multiple)?):
        self = .multiple(multiple)

      default:
        throw AppletCommandError(
          .badArgument, "give either to, as fit or actual, or scale, as a multiple of actual size")
      }
    }
  }

  func zoomRemotely(
    _ arguments: [String: JSONValue], access: ReadAccess
  ) throws(AppletCommandError) -> AppletCommandReply {
    let request = try ZoomRequest(arguments)

    guard canZoom, let viewport = content.viewport else {
      guard !mayRefuseZoom(access) else {
        throw AppletCommandError(.refused, "the pane shows no image to zoom")
      }

      return try zoomNothing()
    }

    let target: ImageViewerView.ZoomTarget

    switch request {
    case .fit:
      target = .fit

    case .actual:
      target = .actual

    case .multiple(let multiple):
      let scale = multiple * viewport.actualScale
      let ceiling = viewport.maxScale(backing: Double(content.backingScale))

      // A caller that may not see the image is not refused, so the refusal cannot name the ceiling.
      guard scale <= ceiling * 1.0001 || !mayTell(access) else {
        let most = ceiling / viewport.actualScale

        throw AppletCommandError(
          .badArgument,
          "the most this image zooms is \(most.formatted(.number.precision(.significantDigits(1...4))))"
            + " times actual size")
      }

      target = .scale(scale)
    }

    try requireRoom()

    let reply = try started(.zoom, wanted: nil)

    if !mayTell(access) { endZoomAtOnce() }

    content.zoom(target)
    observeRemote()

    return reply
  }

  /// True when a zoom with no image on screen may be refused for `access`.
  ///
  /// The refusal says the pane holds no decodable image. That is only the caller's to know when its
  /// scope holds the pane's source and the real path of the image the source opened. A pane with no
  /// file of the user's has nothing to hide, so it is refused for every caller.
  private func mayRefuseZoom(_ access: ReadAccess) -> Bool {
    guard record.path != nil else { return true }

    return access.mayShow(source: record.path)
      && sourceRealPath.map { access.mayShow(source: $0) } ?? false
  }

  /// Ends the zoom just started with nothing to tell.
  ///
  /// This caller may not see the image. How long a zoom takes, and whether the helper refuses it,
  /// both say something about that image. So the handle reads `done` before the call returns,
  /// whatever the pane does next. The zoom itself still runs.
  private func endZoomAtOnce() {
    guard let entry = remote.running.last(where: { $0.kind == .zoom }) else { return }

    remote.settle(
      entry.id, .zoomed(ZoomReport(isFit: true, scale: 1, source: record.path, path: nil)))
  }

  /// Answers a zoom that has no image to act on, for a caller that may not be told so.
  ///
  /// The caller gets what it would get with an image on screen, a handle that is already `done`.
  /// Only the shape of its own arguments can refuse it, and that was checked already.
  private func zoomNothing() throws(AppletCommandError) -> AppletCommandReply {
    try requireRoom()

    let reply = try started(.zoom, wanted: nil)

    endZoomAtOnce()

    return reply
  }

}

extension ImageViewerApplet {
  /// The image viewer's remote commands and its one event.
  ///
  /// Show names a file or a folder, and the host opens it inside the caller's read scope before the
  /// pane sees the command. A step at either end answers with the image on screen. Zoom takes fit,
  /// actual size, or a multiple of actual size. Every command with an effect answers at once with
  /// a handle, and `wait` holds a pending reply until the handle ends.
  public nonisolated static let remoteSchema = AppletCommandSchema(
    appletType: ImageViewerDescription.typeID, version: AppletSchemaVersion(0, 0),
    commands: [
      AppletMessageSchema(
        name: "show",
        summary:
          "Shows an image, or the first image of a folder, in place of what the tab shows. The path must be absolute and inside the caller's read scope. Answers with a handle.",
        arguments: AppletObjectSchema(["path": .init(.path(maxBytes: ReadScope.maxPathBytes))]),
        example: .object(["path": .string("/Users/me/Pictures/trip")])),
      ViewerOpen.schema(
        opening: "an image or a folder of images", example: "/Users/me/Pictures/trip"),
      AppletMessageSchema(
        name: "next",
        summary:
          "Shows the next image of the folder. At the last image it answers with that image. Answers with a handle.",
        example: .object([:])),
      AppletMessageSchema(
        name: "previous",
        summary:
          "Shows the previous image of the folder. At the first image it answers with that image. Answers with a handle.",
        example: .object([:])),
      AppletMessageSchema(
        name: "first", summary: "Shows the first image of the folder. Answers with a handle.",
        example: .object([:])),
      AppletMessageSchema(
        name: "last",
        summary:
          "Shows the last image listed so far. While the folder lists, that may not be its last. Answers with a handle.",
        example: .object([:])),
      AppletMessageSchema(
        name: "zoom",
        summary:
          "Zooms the image on screen. Give to as fit or actual, or scale as a multiple of actual size, where 1 is actual size. A scale below fit shows fit. Answers with a handle.",
        arguments: AppletObjectSchema([
          "to": .init(.choice(["fit", "actual"]), required: false),
          "scale": .init(.number(minimum: 0.001, maximum: 1000), required: false),
        ]),
        example: .object(["scale": .number(2)])),
      AppletMessageSchema(
        name: "wait",
        summary:
          "Replies once a handle ends, or after timeout-ms. The state is shown, done, failed, superseded, or pending. A shown reply carries the image's path, index, and count, and whether the count is still partial, or only that the image is outside the caller's scope. It changes nothing, so it may wait.",
        arguments: AppletObjectSchema([
          "handle": .init(.string(maxBytes: HandleText.maxBytes)),
          "timeout-ms": .init(
            .integer(minimum: 0, maximum: ImageViewerRemote.maxWait), required: false),
        ]),
        example: .object(["handle": .string("h1"), "timeout-ms": .number(5000)]), mayWait: true),
    ],
    events: [
      AppletMessageSchema(
        name: "shown",
        summary:
          "An image settled on screen, or the folder listing's count or partial flag changed. A driver whose read scope does not hold the image receives only outside-scope as true, since the path, the index, and the count say what the folder holds. That includes a driver that holds no read scope.",
        arguments: AppletObjectSchema([
          "tab": .init(.string(maxBytes: 256)),
          "outside-scope": .init(.boolean),
          "path": .init(.string(maxBytes: 4096), required: false),
          "index": .init(.integer(minimum: 0, maximum: Int(Int32.max)), required: false),
          "count": .init(.integer(minimum: 0, maximum: Int(Int32.max)), required: false),
          "partial": .init(.boolean, required: false),
        ]),
        example: .object(["tab": .string("t:1"), "outside-scope": .bool(true)]))
    ])
}
