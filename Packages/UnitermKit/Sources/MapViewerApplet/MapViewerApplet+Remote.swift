import AppKit
import AppletKit
import GeoData
import SourceAccess
import Theme

/// The map's side of the applet command hook. Shared dispatch has already checked the caller's
/// authority, the schema version, and the shape of every argument by the time `perform` runs.
///
/// A pin command edits the document the way the user's pin actions do. It is one undo step, marks
/// the map unsaved, and reaches the file only through the user's Save. Every command answers at
/// once, except that `read-pins` may hold its reply until its listing is built. A command that
/// throws changes nothing.
///
/// A caller must hold the path-reading power over the pane's file, checked here at the effect so a
/// command that waited for its turn is checked as it runs. A refusal names no path.
extension MapViewerApplet: AppletCommandHandling {
  public var commandSchema: AppletCommandSchema { Self.remoteSchema }

  public nonisolated static var remoteSchema: AppletCommandSchema { MapTab.remoteSchema }

  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    if command.name == ViewerOpen.name { return try open(command) }

    let id = try namedTab(of: command)

    guard let tab = tabByID[id] else { throw AppletCommandError(.notFound, "the tab is not open") }

    let reply = try tab.run(command)

    guard case .immediate(let value) = reply else { return reply }

    return .immediate(value.naming(tab: id))
  }

  /// Opens a file in a tab of its own and answers with the tab's identity. The new tab is selected
  /// and owned by the opener, like one the user opens. A pane that holds nothing gives its
  /// placeholder tab up for it.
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
        opening: file, startDirectory: SourceStartDirectory.of(file, isFolder: false),
        for: caller)

      return true
    }

    guard took == true, let made else {
      throw AppletCommandError(.failed, "the pane could not open the file")
    }

    return .immediate(JSONValue.object([:]).naming(tab: made))
  }
}

extension MapTab {
  func run(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let arguments = command.arguments

    if Self.editCommands.contains(command.name) {
      guard mayShow(record.path, to: command.access) else {
        throw ControlDispatcher.unreadable
      }

      if holdsProgramEdits { throw Self.settlingRefusal() }
    }

    switch command.name {
    case "add-pin":
      return .immediate(try addPin(arguments))

    case "remove-pin":
      return .immediate(try removePin(arguments))

    case "clear-pins":
      return .immediate(try clearPins(arguments))

    case "set-pins":
      return .immediate(try setPins(arguments))

    case "set-region":
      return .immediate(try setRegion(arguments))

    case "pins":
      return .immediate(try startListing(command))

    case "read-pins":
      return try readListing(command)

    default:
      throw AppletCommandError(.unknownCommand, "the map has no such command")
    }
  }

  static let editCommands: Set<String> = ["add-pin", "remove-pin", "clear-pins", "set-pins"]

  /// Whether the caller may be told of `path`, and of every file the tab read there.
  private func mayShow(_ path: String?, to access: ReadAccess) -> Bool {
    access.mayShow(source: path)
      && readTrail.realPaths(of: path).allSatisfy { access.mayShow(source: $0) }
  }

  // MARK: Commands

  /// Snapshots the document for the caller's listing and answers at once with its handle. The
  /// listing builds off the main thread, and `read-pins` reads it a page at a time. The command
  /// replaces the listing the caller held, which is its effect.
  private func startListing(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> JSONValue
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.refused, "a listing belongs to a program's grant")
    }

    guard mayShow(record.path, to: command.access) else { throw ControlDispatcher.unreadable }

    if editBlock == .opening { throw Self.error(for: .blocked(.opening)) }

    let handle = listings.begin(
      for: caller, snapshot: document ?? GeoJSONPatcher.emptyDocument, path: record.path)

    return .object(["handle": .string(handle)])
  }

  /// Reads one page of the caller's listing. The gate runs again on every read, and again when a
  /// read that waited is answered, so a Save As to a place the caller may not read ends the reads.
  private func readListing(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard case .string(let handle)? = command.arguments["handle"] else {
      throw AppletCommandError(.badArgument, "the handle is missing")
    }

    let offset = Self.number(command.arguments["offset"]).map { Int($0) } ?? 0
    let access = command.access

    return try listings.read(
      handle: handle, offset: offset, for: command.caller,
      mayShow: { [weak self] in self?.mayShow($0, to: access) ?? false })
  }

  /// Puts a pin on the map, or changes one. A stored ID names the pin, and a pin with that ID is
  /// patched in place, or added when none holds it. A position with the coordinate the caller
  /// expects there names a pin the file already holds, with an optional ID to store on it.
  private func addPin(_ arguments: [String: JSONValue]) throws(AppletCommandError) -> JSONValue {
    let id = try Self.optionalID(arguments["id"])
    let address = try Self.position(arguments["at"])

    guard id != nil || address != nil else {
      throw AppletCommandError(.badArgument, "name the pin with an id, or with at")
    }

    let patch = try Self.patch(from: arguments, storedID: address == nil ? nil : id, at: "the pin")
    let edit: PinEdit

    switch (address, id) {
    case (let address?, _):
      edit = .patch(address, patch)

    case (nil, let id?):
      edit = .place(id: id, patch)

    case (nil, nil):
      throw AppletCommandError(.badArgument, "name the pin with an id, or with at")
    }

    let outcome = try edited(edit) { outcome in
      if outcome.added > 0 { return "Add Pin" }

      return patch.coordinate == nil ? "Edit Pin" : "Move Pin"
    }

    var reply: [String: JSONValue] = ["created": .bool(outcome.added > 0)]

    if outcome.addsPastLimit { reply["notice"] = .string(Self.pastTheLimit(limits.maxPoints)) }

    return .object(reply)
  }

  private func removePin(_ arguments: [String: JSONValue]) throws(AppletCommandError) -> JSONValue {
    let id = try Self.optionalID(arguments["id"])
    let address = try Self.position(arguments["at"])

    switch (id, address) {
    case (let id?, nil):
      switch applyEdit(.delete(.stored(id)), named: "Remove Pin") {
      case .success:
        return .object(["removed": .bool(true)])

      case .failure(.patch(.notFound)):
        return .object(["removed": .bool(false)])

      case .failure(let refusal):
        throw Self.error(for: refusal)
      }

    case (nil, let address?):
      _ = try edited(.delete(address)) { _ in "Remove Pin" }

      return .object(["removed": .bool(true)])

    default:
      throw AppletCommandError(.badArgument, "name the pin with an id, or with at, and not both")
    }
  }

  private func clearPins(_ arguments: [String: JSONValue]) throws(AppletCommandError) -> JSONValue {
    let scope = try Self.translated { () throws(CommandPinError) in
      try CommandPins.scope(Self.text(arguments["prefix"]) ?? "")
    }

    let outcome = try edited(.clearScope(scope)) { _ in "Clear Pins" }

    return .object(["removed": .number(Double(outcome.removed))])
  }

  /// Makes the pins under a prefix exactly the listed ones, as one document replacement.
  private func setPins(_ arguments: [String: JSONValue]) throws(AppletCommandError) -> JSONValue {
    let scope = try Self.translated { () throws(CommandPinError) in
      try CommandPins.scope(Self.text(arguments["prefix"]) ?? "")
    }

    guard case .array(let values)? = arguments["pins"] else {
      throw AppletCommandError(.badArgument, "the pins are missing")
    }

    var pins: [ScopedPin] = []
    var seen = Set<[UInt8]>()

    for (index, value) in values.enumerated() {
      guard case .object(let fields) = value else {
        throw AppletCommandError(.badArgument, "pins[\(index)] must be an object")
      }

      let id = try Self.storedID(Self.text(fields["id"]) ?? "", at: "pins[\(index)]")

      guard scope.matches(id) else {
        throw AppletCommandError(
          .badArgument, "pins[\(index)]: the ID must start with \"\(scope.scope)\"")
      }

      guard seen.insert(Array(id.utf8)).inserted else {
        throw AppletCommandError(.badArgument, "pins[\(index)]: the ID is used twice")
      }

      pins.append(ScopedPin(id: id, patch: try Self.patch(from: fields, at: "pins[\(index)]")))
    }

    let outcome = try edited(.setScope(scope, pins)) { _ in "Replace Pins" }
    var reply: [String: JSONValue] = [
      "added": .number(Double(outcome.added)), "changed": .number(Double(outcome.changed)),
      "removed": .number(Double(outcome.removed)),
    ]

    if outcome.addsPastLimit { reply["notice"] = .string(Self.pastTheLimit(limits.maxPoints)) }

    return .object(reply)
  }

  /// The error a program gets for an edit sent while the user is asked about the tab's unsaved
  /// pins, or while a close's saves run. It says to retry, and names nothing the file holds. The
  /// user's own edit is never refused for this.
  static func settlingRefusal() -> AppletCommandError {
    AppletCommandError(
      .refused, "the map is settling its unsaved pins with the user. Try again once that ends")
  }

  /// Applies an edit for a program, and turns a refusal into the error it gets.
  private func edited(
    _ edit: PinEdit, naming name: (GeoJSONPatcher.Outcome) -> String
  ) throws(AppletCommandError) -> GeoJSONPatcher.Outcome {
    switch applyEdit(edit, naming: name) {
    case .success(let made): return made.patch
    case .failure(let refusal): throw Self.error(for: refusal)
    }
  }

  /// The error a program gets for an edit the pane did not make. The pane's failed-read state is
  /// `failed`, since only the user's Go Back clears it. An edit refused while a file opens is
  /// `refused`, and says to retry. Neither names a path or anything the file holds.
  static func error(for refusal: EditRefusal) -> AppletCommandError {
    switch refusal {
    case .blocked(.opening):
      return AppletCommandError(.refused, "the map is opening its file. Try again once it opens")

    case .blocked(.unreadable):
      return AppletCommandError(
        .failed,
        "the map cannot read its pins as edited, so edits are off. The user can choose Go Back to "
          + "the Last Readable Map in the Map menu to continue")

    case .pastTheBound(let limit):
      return AppletCommandError(.refused, pastTheBound(limit))

    case .patch(let error):
      return Self.error(for: error)
    }
  }

  private static func error(for error: PinEditError) -> AppletCommandError {
    switch error {
    case .notFound:
      return AppletCommandError(
        .refused, "no pin matches that address, or the pin there is not at the coordinate given")

    case .notEditable(let id):
      return AppletCommandError(
        .refused,
        "the pin \"\(id.prefix(32))\" is part of a MultiPoint or a geometry collection. The map "
          + "does not rewrite those shapes, so nothing changed")

    case .idNotUnique(let id):
      return AppletCommandError(
        .refused,
        "more than one pin holds the ID \"\(id.prefix(32))\", so it names no single pin. Nothing "
          + "changed")

    case .outsideScope(let id):
      return AppletCommandError(
        .badArgument, "the ID \"\(id.prefix(32))\" does not start with the prefix and a slash")

    case .invalidCoordinate:
      return AppletCommandError(.badArgument, "a coordinate must be a finite number")

    case .missingCoordinate:
      return AppletCommandError(.badArgument, "a pin that is new needs a coordinate")

    case .unreadable(let failure):
      return AppletCommandError(
        .failed,
        "the map's document could not be read for editing: \(failure.reason) at byte "
          + "\(failure.offset)")
    }
  }

  private func setRegion(_ arguments: [String: JSONValue]) throws(AppletCommandError) -> JSONValue {
    guard case .object(let center)? = arguments["center"],
      case .object(let span)? = arguments["span"],
      let latitude = Self.number(center["latitude"]),
      let longitude = Self.number(center["longitude"]),
      let latitudeDelta = Self.number(span["latitude-delta"]),
      let longitudeDelta = Self.number(span["longitude-delta"])
    else { throw AppletCommandError(.badArgument, "the center and span are missing") }

    guard
      let region = GeoRegion(
        center: GeoCoordinate(latitude: latitude, longitude: longitude),
        span: GeoSpan(latitudeDelta: latitudeDelta, longitudeDelta: longitudeDelta))
    else {
      throw AppletCommandError(
        .badArgument, "the region is off the globe. Its edges must stay between the poles")
    }

    builtContent?.show(region: region)
    regionSettled(region)

    return .object([:])
  }

  // MARK: Events

  func mapClicked(at coordinate: GeoCoordinate) {
    guard let events = pane?.events, events.isConnected, coordinate.latitude.isFinite,
      coordinate.longitude.isFinite
    else { return }

    events.emit(
      "map-clicked",
      .object([
        "tab": .string(id.replyText),
        "latitude": .number(max(-90, min(90, coordinate.latitude))),
        "longitude": .number(Self.wrapped(longitude: coordinate.longitude)),
      ]))
  }

  /// Tells an attached driver which pin the user selected. The event names the pin by the address
  /// a listing gives, but only when the receiver may see the pane's file now. Otherwise it carries
  /// the source marker alone, so nothing from the user's file reaches a driver that may not read it.
  func pinSelected(_ annotation: MapPinAnnotation) {
    guard let events = pane?.events, events.isConnected else { return }

    var fields: [String: JSONValue] = [
      "source": .string("file"), "tab": .string(id.replyText),
    ]

    if mayShow(record.path, to: events.access), let address = selectedAddress(of: annotation) {
      fields[address.key] = address.value
    }

    events.emit("pin-selected", .object(fields))
  }

  /// The address of a selected pin: its stored ID when that alone names it, else its position with
  /// the coordinate the map shows there.
  private func selectedAddress(of annotation: MapPinAnnotation) -> (
    key: String, value: JSONValue
  )? {
    let pin = annotation.pin

    guard let ordinal = pin.id.split(separator: ":").first.flatMap({ Int($0) }) else { return nil }

    if pin.id.hasSuffix(":0"), let id = addressIndex.uniqueIDs[ordinal] {
      return ("id", .string(id))
    }

    return ("at", MapPinListings.address(position: pin.id, coordinate: pin.coordinate))
  }

  private static func wrapped(longitude: Double) -> Double {
    guard longitude < -180 || longitude > 180 else { return longitude }

    let shifted = (longitude + 180).truncatingRemainder(dividingBy: 360)

    return (shifted < 0 ? shifted + 360 : shifted) - 180
  }

  // MARK: Reading arguments

  private static func text(_ value: JSONValue?) -> String? {
    if case .string(let text)? = value { return text }

    return nil
  }

  private static func number(_ value: JSONValue?) -> Double? {
    if case .number(let number)? = value { return number }

    return nil
  }

  /// A pin ID the caller chose, checked for the shape every stored ID shares.
  private static func storedID(_ raw: String, at place: String = "the pin")
    throws(AppletCommandError) -> String
  {
    do {
      return try CommandPins.pinID(raw)
    } catch {
      throw AppletCommandError(.badArgument, "\(place): \(error.message)")
    }
  }

  private static func optionalID(_ value: JSONValue?) throws(AppletCommandError) -> String? {
    guard let raw = text(value) else { return nil }

    return try storedID(raw)
  }

  /// The pin address an `at` argument names, or nil when there is none. The position is the pin's
  /// place in the file, and the coordinate is where the caller expects the pin to sit.
  private static func position(_ value: JSONValue?) throws(AppletCommandError) -> PinAddress? {
    guard case .object(let fields)? = value else { return nil }

    guard let position = text(fields["position"]),
      case .object(let coordinate)? = fields["coordinate"],
      let latitude = number(coordinate["latitude"]), let longitude = number(coordinate["longitude"])
    else { throw AppletCommandError(.badArgument, "at needs a position and a coordinate") }

    return .position(position, GeoCoordinate(latitude: latitude, longitude: longitude))
  }

  /// What a command's pin fields change. A field the command omits keeps the pin's value.
  private static func patch(
    from fields: [String: JSONValue], storedID: String? = nil, at place: String
  ) throws(AppletCommandError) -> PinPatch {
    var latitude: Double?
    var longitude: Double?

    if case .object(let coordinate)? = fields["coordinate"] {
      latitude = number(coordinate["latitude"])
      longitude = number(coordinate["longitude"])
    }

    do {
      return try CommandPins.patch(
        latitude: latitude, longitude: longitude, label: text(fields["label"]),
        accent: text(fields["accent"]), glyph: text(fields["glyph"]), storedID: storedID)
    } catch {
      throw AppletCommandError(.badArgument, "\(place): \(error.message)")
    }
  }

  private static func translated<T>(_ body: () throws(CommandPinError) -> T)
    throws(AppletCommandError) -> T
  {
    do {
      return try body()
    } catch {
      throw AppletCommandError(.badArgument, error.message)
    }
  }
}

// MARK: - The schema

extension MapTab {
  private nonisolated static var accentNames: [String] { ThemeToken.accents.map(\.rawValue) }

  private nonisolated static let coordinate = AppletValueSchema.object(
    AppletObjectSchema([
      "latitude": .init(.number(minimum: -90, maximum: 90)),
      "longitude": .init(.number(minimum: -180, maximum: 180)),
    ]))

  /// The fields that change a pin. Each is optional, and an omitted one keeps the pin's value. An
  /// empty label, accent, or glyph sets that field back to its default.
  private nonisolated static var patchFields: [String: AppletObjectSchema.Field] {
    [
      "coordinate": .init(coordinate, required: false),
      "label": .init(.string(maxBytes: CommandPinLimits.maxLabelBytes), required: false),
      "accent": .init(.choice([""] + accentNames), required: false),
      "glyph": .init(.string(maxBytes: CommandPinLimits.maxGlyphBytes), required: false),
    ]
  }

  private nonisolated static let positionBytes = 32

  private nonisolated static let at = AppletValueSchema.object(
    AppletObjectSchema([
      "position": .init(.string(maxBytes: positionBytes)),
      "coordinate": .init(coordinate),
    ]))

  private nonisolated static func example(
    id: String, latitude: Double, longitude: Double, label: String
  ) -> JSONValue {
    .object([
      "id": .string(id),
      "coordinate": .object(["latitude": .number(latitude), "longitude": .number(longitude)]),
      "label": .string(label), "accent": .string("peach"), "glyph": .string("\u{2605}"),
    ])
  }

  /// The map's remote commands and its two events, at schema 0.0.
  ///
  /// A pin command edits the map's document, as the user's pin actions do. One pin is addressed by
  /// the `uniterm:id` the file stores, or by its place in the file with the coordinate the caller
  /// expects there. A command that scopes many pins names an ID prefix, matched at a slash. Each
  /// edit is one undo step, and the file changes only when the user saves.
  nonisolated static let remoteSchema = AppletCommandSchema(
    appletType: MapViewerDescription.typeID, version: AppletSchemaVersion(0, 0),
    commands: [
      ViewerOpen.schema(opening: "a GeoJSON file", example: "/Users/me/places.geojson"),
      AppletMessageSchema(
        name: "add-pin",
        summary:
          "Edits the map's document to place a pin, as the user's Add Pin does. Name the pin by id, the ID the file stores, or by at, its place in the file with the coordinate the caller expects there. An id that no pin holds adds a pin and needs a coordinate. An id that one pin holds changes that pin in place. With at, an id also stores that ID on the pin. An omitted label, accent, glyph, or coordinate keeps the pin's value, and an empty label, accent, or glyph sets it back to the default. The accent is a palette accent name, and the glyph is one or two characters or an SF Symbol name. Text is capped in UTF-8 bytes. A pin at a place the file does not hold, or at another coordinate, is refused. Answers with created, and a notice when the new pin is past the map's point limit and does not show. The edit is one undo step and leaves the map unsaved.",
        arguments: AppletObjectSchema(
          patchFields.merging([
            "id": .init(.string(maxBytes: CommandPinLimits.maxIDBytes), required: false),
            "at": .init(at, required: false),
          ]) { first, _ in first }),
        example: .object([
          "id": .string("trucks/7"),
          "coordinate": .object(["latitude": .number(37.7749), "longitude": .number(-122.4194)]),
          "label": .string("Truck 7"), "accent": .string("peach"),
        ]), onePerTurn: true),
      AppletMessageSchema(
        name: "remove-pin",
        summary:
          "Edits the map's document to remove one pin, named by id or by at, as add-pin names one. An id that no pin holds removes nothing, and the reply says removed is false. A place with another coordinate than the pin's is refused. The edit is one undo step.",
        arguments: AppletObjectSchema([
          "id": .init(.string(maxBytes: CommandPinLimits.maxIDBytes), required: false),
          "at": .init(at, required: false),
        ]),
        example: .object(["id": .string("trucks/7")]), onePerTurn: true),
      AppletMessageSchema(
        name: "clear-pins",
        summary:
          "Edits the map's document to remove every pin whose stored ID starts with the prefix and a slash. The prefix trucks reaches trucks/7 and never trucks2/7 or trucks. A pin with no stored ID is never reached. A pin in a MultiPoint or a geometry collection in that set refuses the whole command. The edit is one undo step, and one that removes nothing leaves no step. Answers with the number of pins removed.",
        arguments: AppletObjectSchema([
          "prefix": .init(.string(maxBytes: CommandPinLimits.maxPrefixBytes))
        ]),
        example: .object(["prefix": .string("trucks")]), onePerTurn: true),
      AppletMessageSchema(
        name: "set-pins",
        summary:
          "Edits the map's document so the pins under a prefix are exactly the ones listed, as one edit. Each pin's id must start with the prefix and a slash. A pin the document already holds is changed in place and keeps its other properties. A new one needs a coordinate. A pin under the prefix that the list does not name is removed. A pin in a MultiPoint or a geometry collection under the prefix, or an id held by more than one pin, refuses the whole command before any change. Fields are as add-pin's. Answers with the numbers of pins added, changed, and removed. A run again sends this to replace its own earlier pins. The edit is one undo step.",
        arguments: AppletObjectSchema([
          "prefix": .init(.string(maxBytes: CommandPinLimits.maxPrefixBytes)),
          "pins": .init(
            .array(
              of: .object(
                AppletObjectSchema(
                  patchFields.merging([
                    "id": .init(.string(maxBytes: CommandPinLimits.maxIDBytes))
                  ]) { first, _ in first })),
              maxCount: CommandPinLimits.maxPinsPerCommand)),
        ]),
        example: .object([
          "prefix": .string("trucks"),
          "pins": .array([
            example(id: "trucks/7", latitude: 37.7749, longitude: -122.4194, label: "Truck 7"),
            example(id: "trucks/9", latitude: 37.8044, longitude: -122.2712, label: "Truck 9"),
          ]),
        ]), onePerTurn: true),
      AppletMessageSchema(
        name: "pins",
        summary:
          "Takes a snapshot of the map's document as it is now, which reflects every edit already answered, and answers at once with a handle. Read the listing with read-pins. A caller holds one listing, and a new pins call replaces it. The listing ends when the run ends, the grant is revoked, the pane's control changes, the pane closes, or the map loads another file or clears its file. Lists every pin the file holds, including the ones past the map's point limit, and the points in a geometry collection with editable false. Needs the path-reading power over the pane's file, like the pin edits. A pane that is opening its file refuses. A pane whose edited document the reader refuses still lists its current bytes.",
        example: .object([:])),
      AppletMessageSchema(
        name: "read-pins",
        summary:
          "Reads one page of the listing a pins call made, from the snapshot that call took, whatever edits landed since. Answers with pins, offset, and total. Read again at offset plus the number of pins returned until the offset reaches total. Each entry has an id when the pin's stored ID alone names it, else an at address of its position and coordinate. It always has label, coordinate, and editable. Pass id or at straight to add-pin or remove-pin. A page holds at most 1,024 pins and fits 56 KiB, and a label is cut to 1,024 bytes. May wait until the listing is built. The gate runs on every read against the snapshot's file and the pane's file now, and a refusal keeps the listing. An unknown handle, or one a newer pins call replaced, is not found.",
        arguments: AppletObjectSchema([
          "handle": .init(.string(maxBytes: 32)),
          "offset": .init(.integer(minimum: 0, maximum: Int(Int32.max)), required: false),
        ]),
        example: .object(["handle": .string("p1"), "offset": .number(0)]), mayWait: true),
      AppletMessageSchema(
        name: "set-region",
        summary:
          "Moves the map to show a region, given as a center and a span in degrees. The region's edges must stay between the poles. The region is saved with the pane, as Go to Place saves one.",
        arguments: AppletObjectSchema([
          "center": .init(coordinate),
          "span": .init(
            .object(
              AppletObjectSchema([
                "latitude-delta": .init(.number(minimum: 0.000001, maximum: 180)),
                "longitude-delta": .init(.number(minimum: 0.000001, maximum: 360)),
              ]))),
        ]),
        example: .object([
          "center": .object(["latitude": .number(37.77), "longitude": .number(-122.42)]),
          "span": .object(["latitude-delta": .number(0.5), "longitude-delta": .number(0.5)]),
        ])),
    ],
    events: [
      AppletMessageSchema(
        name: "map-clicked",
        summary:
          "The user pressed and released the primary button on the empty map, without dragging. A click on a pin or a cluster does not send this event.",
        arguments: AppletObjectSchema([
          "tab": .init(.string(maxBytes: 256)),
          "latitude": .init(.number(minimum: -90, maximum: 90)),
          "longitude": .init(.number(minimum: -180, maximum: 180)),
        ]),
        example: .object([
          "tab": .string("t:1"), "latitude": .number(37.77), "longitude": .number(-122.42),
        ])),
      AppletMessageSchema(
        name: "pin-selected",
        summary:
          "The user selected one pin. The event carries source file. It also carries the pin's address, an id or an at, when the receiver may read the pane's file now, checked as the event is sent. The address is the one pins gives and add-pin and remove-pin take. A receiver that may not read the file gets source alone, and no value from the file. Selecting a cluster sends no event.",
        arguments: AppletObjectSchema([
          "tab": .init(.string(maxBytes: 256)),
          "source": .init(.choice(["file"])),
          "id": .init(.string(maxBytes: CommandPinLimits.maxIDBytes), required: false),
          "at": .init(at, required: false),
        ]),
        example: .object([
          "tab": .string("t:1"), "source": .string("file"),
          "at": .object([
            "position": .string("3:0"),
            "coordinate": .object(["latitude": .number(37.77), "longitude": .number(-122.42)]),
          ]),
        ])),
    ],
    retired: [
      AppletRetiredCommand(
        name: "add", replacement: "add-pin, which edits the map's document, or set-pins"),
      AppletRetiredCommand(
        name: "remove", replacement: "remove-pin, which edits the map's document"),
      AppletRetiredCommand(
        name: "clear", replacement: "clear-pins, which edits the map's document"),
      AppletRetiredCommand(
        name: "set-layer", replacement: "set-pins, which edits the map's document"),
    ])
}
