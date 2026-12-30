import Foundation
import PathNames
import StatusKit

/// The shape of one value an applet command or event carries. Shared dispatch checks a command's
/// arguments against it before the applet sees them, so an applet never handles a value it did not
/// declare.
public indirect enum AppletValueSchema: Sendable, Equatable {
  /// A string of at most `maxBytes` UTF-8 bytes.
  case string(maxBytes: Int)

  /// An absolute path of at most `maxBytes` UTF-8 bytes that a caller names and the host opens.
  ///
  /// The host opens the path inside the caller's read scope before the applet sees the command.
  /// The applet receives the opened file or folder in `ValidatedAppletCommand.opened`, never the
  /// path, and the argument itself reads as null. A caller with no path-reading power, or a path
  /// outside its scope, is refused before the applet runs.
  case path(maxBytes: Int)

  /// An absolute path of at most `maxBytes` UTF-8 bytes that must lie inside the input file's folder
  /// the caller's run holds. Dispatch checks it by name only and opens nothing. The applet gets an
  /// `ImageFolderGrant` in `ValidatedAppletCommand.imageFolder`, never the path, and the argument
  /// itself reads as null.
  ///
  /// It is allowed only as a top-level field of a command, and a command declares at most one. A
  /// caller whose run holds no input folder is refused before the applet runs.
  case grantedFolder(maxBytes: Int)

  /// A whole number from `minimum` to `maximum`, both included.
  case integer(minimum: Int, maximum: Int)

  /// A finite number from `minimum` to `maximum`, both included.
  case number(minimum: Double, maximum: Double)

  case boolean

  /// A string that is one of the names listed.
  case choice([String])

  /// At most `maxCount` values of one shape.
  case array(of: AppletValueSchema, maxCount: Int)

  /// Any JSON value, nested at most `maxDepth` levels deep, whose encoded size is at most
  /// `maxBytes`. It is for arguments an applet passes on as data, such as a script's typed
  /// arguments. The applet checks what its names and shapes mean.
  case json(maxBytes: Int, maxDepth: Int)

  case object(AppletObjectSchema)

  /// An object whose fields depend on the string in its `field`, such as a shape whose `type` says
  /// whether it takes a radius or a size. The string names one of `cases`, and the rest of the
  /// object must fit that case's schema. An unknown name is refused by name, and so is a field the
  /// named case does not have, so a field that belongs to another case is never ignored. A case's
  /// schema never lists `field` itself.
  case tagged(field: String, cases: [String: AppletObjectSchema])
}

/// The fields of an object value. A field the schema does not name is refused, so a newer caller's
/// extra field is never silently ignored.
public struct AppletObjectSchema: Sendable, Equatable {
  public struct Field: Sendable, Equatable {
    public let schema: AppletValueSchema
    public let isRequired: Bool

    /// The minor version that added this field. An event field newer than a driver's minor is
    /// left out of the event the driver receives. A field added after the first minor is always
    /// optional, since an older driver never sends or reads it.
    public let addedInMinor: Int

    public init(_ schema: AppletValueSchema, required: Bool = true, since minor: Int = 0) {
      precondition(minor >= 0, "a field cannot be added before minor 0")
      precondition(!(required && minor > 0), "a field added after minor 0 must be optional")

      self.schema = schema
      isRequired = required
      addedInMinor = minor
    }
  }

  public let fields: [String: Field]

  public init(_ fields: [String: Field] = [:]) {
    self.fields = fields
  }

  public static let empty = AppletObjectSchema()
}

/// One command or event: its name, what it carries, and an example a driver author can copy.
public struct AppletMessageSchema: Sendable, Equatable {
  public let name: String
  public let summary: String
  public let arguments: AppletObjectSchema
  public let example: JSONValue

  /// True for a command that may answer with a pending reply. Only a command that has had no effect
  /// while its reply is pending may wait, since a failed pending reply tells the caller that nothing
  /// ran. Dispatch fails a pending reply from any other command.
  public let mayWait: Bool

  /// True for a command whose pending reply carries nothing a read grant gave it. The end of the
  /// caller's read grant then leaves the reply standing, and the applet answers it. Every other
  /// pending reply started under a read grant fails once that grant ends.
  public let replyNeedsNoReadGrant: Bool

  /// The power a caller must hold for this command, on top of its control of the pane. Shared
  /// dispatch refuses the command without it, at submission and again at delivery. Nil needs
  /// none.
  public let permission: AppletCommandPermission?

  /// Other powers that serve in place of `permission`. A caller holding any one of `permission` and
  /// these may send the command. `permission` stays the one a program is asked for.
  public let alternatePermissions: Set<AppletCommandPermission>

  /// The capability this command needs, by its name in the applet's capability set. Shared dispatch
  /// refuses the command with `unsupported-capability` when the set lacks it. Nil needs none.
  public let capability: String?

  /// The minor version that added this command or event. An event newer than a driver's minor is
  /// never sent to that driver, since the driver could not know to ignore it.
  public let addedInMinor: Int

  /// True for a command that acts on the pane as a whole, such as the browser's open, which makes a
  /// tab. A caller names the pane for it. Every other command of an applet with tabs acts on one
  /// tab, and its caller names that tab.
  public let actsOnPane: Bool

  /// The budget kind this command spends when it moves the keyboard, changes the selection, opens
  /// something, or asks. The applet asks the host's gate to make the move, so the budget is checked
  /// first and spent only once the move succeeded. Nil for a command that takes none of these.
  public let takes: ProgramBudgetKind?

  /// True for a command whose effect is costly enough that the dispatcher delivers at most one such
  /// command to a window in one main-thread turn. The commands behind it keep their order and wait
  /// for the next turn. Every command still gets its own reply when it is delivered.
  public let onePerTurn: Bool

  public init(
    name: String, summary: String, arguments: AppletObjectSchema = .empty,
    example: JSONValue = .object([:]), mayWait: Bool = false, replyNeedsNoReadGrant: Bool = false,
    requires permission: AppletCommandPermission? = nil,
    orAny alternatePermissions: Set<AppletCommandPermission> = [], capability: String? = nil,
    since minor: Int = 0, actsOnPane: Bool = false, takes: ProgramBudgetKind? = nil,
    onePerTurn: Bool = false
  ) {
    precondition(permission != nil || alternatePermissions.isEmpty, "alternates need a primary")

    precondition(minor >= 0, "a message cannot be added before minor 0")

    precondition(
      arguments.grantedFolderFieldCount <= 1 && !arguments.hasNestedGrantedFolder,
      "a granted folder is one top-level field of a command")

    self.name = name
    self.summary = summary
    self.arguments = arguments
    self.example = example
    self.mayWait = mayWait
    self.replyNeedsNoReadGrant = replyNeedsNoReadGrant
    self.permission = permission
    self.alternatePermissions = alternatePermissions
    self.capability = capability
    addedInMinor = minor
    self.actsOnPane = actsOnPane
    self.takes = takes
    self.onePerTurn = onePerTurn
  }

  /// The event `data` as a caller written for `version` may receive it. Nil when the event came
  /// after that version's minor, so the caller never sees a message it cannot ignore. A field that
  /// came after it is dropped, and the rest of the event is kept.
  ///
  /// A caller written for another major is never sent anything, since a change of meaning is what
  /// bumps the major.
  public func event(
    _ data: [String: JSONValue], deliveredTo version: AppletSchemaVersion,
    of schema: AppletCommandSchema
  ) -> [String: JSONValue]? {
    guard version.major == schema.version.major, addedInMinor <= version.minor else { return nil }

    var kept = data

    for (name, field) in arguments.fields where field.addedInMinor > version.minor {
      kept.removeValue(forKey: name)
    }

    return kept
  }
}

/// A command schema version, as a major and a minor.
///
/// A schema is an external version. It is 0.0 and stays 0.0 until uniterm's maintainers declare it
/// 1.0. At 0.0 nothing bumps. A change lands in place, and a caller written for an older shape is
/// either read with its old meaning or refused, never read under a new meaning.
///
/// From 1.0 on, a new command or a new optional reply field bumps the minor. A change in meaning
/// or a removed command bumps the major. An applet accepts a caller written for its own major and
/// any minor up to its own, since a caller never uses what a later minor added.
public struct AppletSchemaVersion: Sendable, Hashable, CustomStringConvertible {
  public let major: Int
  public let minor: Int

  public init(_ major: Int, _ minor: Int = 0) {
    self.major = major
    self.minor = minor
  }

  /// True when an applet at this version takes a caller written for `requested`.
  public func accepts(_ requested: AppletSchemaVersion) -> Bool {
    requested.major == major && requested.minor <= minor
  }

  public var description: String { "\(major).\(minor)" }
}

/// A command name an applet no longer takes, and the commands that replaced it.
///
/// A changed meaning takes a new name, and the old name is refused by name before any effect, with
/// text that says what to use instead. A caller written for the old meaning never acts under the
/// new one.
public struct AppletRetiredCommand: Sendable, Equatable {
  public let name: String

  /// What a caller uses now, as a sentence tail such as `add-pin, which edits the map's document`.
  public let replacement: String

  public init(name: String, replacement: String) {
    self.name = name
    self.replacement = replacement
  }
}

/// The commands an applet type takes and the events it emits, under one schema version. A caller
/// names the type and the version it was written for, and a version the applet does not accept is
/// refused before any effect.
public struct AppletCommandSchema: Sendable, Equatable {
  public let appletType: String
  public let version: AppletSchemaVersion
  public let commands: [AppletMessageSchema]
  public let events: [AppletMessageSchema]

  /// The command names refused as retired. A retired name is never also a live command.
  public let retired: [AppletRetiredCommand]

  /// The most bytes an exec driver's command to this applet may carry as arguments, as compact
  /// JSON, or nil for no bound beyond the exec wire's frame. Shared dispatch refuses a command over
  /// it as that one request, with an error that names the bound, before any check of the
  /// arguments. A Janet script's commands have the script wire's own bound, so this one does not
  /// apply to them.
  public let maxDriverArgumentBytes: Int?

  public init(
    appletType: String, version: AppletSchemaVersion, commands: [AppletMessageSchema],
    events: [AppletMessageSchema], retired: [AppletRetiredCommand] = [],
    maxDriverArgumentBytes: Int? = nil
  ) {
    precondition(
      retired.allSatisfy { gone in !commands.contains { $0.name == gone.name } },
      "a retired command name cannot also be a live command")

    precondition((maxDriverArgumentBytes ?? 1) > 0, "a driver argument bound must be positive")

    self.appletType = appletType
    self.version = version
    self.commands = commands
    self.events = events
    self.retired = retired
    self.maxDriverArgumentBytes = maxDriverArgumentBytes
  }

  public func retiredCommand(named name: String) -> AppletRetiredCommand? {
    retired.first { $0.name == name }
  }

  public func command(named name: String) -> AppletMessageSchema? {
    commands.first { $0.name == name }
  }

  public func event(named name: String) -> AppletMessageSchema? {
    events.first { $0.name == name }
  }
}

extension AppletCommandSchema {
  /// Why a command may not go to a place named this way, or nil when it may. An applet that opens
  /// tabs is commanded through a tab, and a command that acts on the pane as a whole is sent to the
  /// pane. An applet with one tab takes either. A command the schema does not know is left to
  /// dispatch to refuse. The text never names a place.
  @MainActor
  public func targetRefusal(for command: String, in applet: any Applet, tab: AppletTabID?)
    -> String?
  {
    guard let schema = self.command(named: command) else { return nil }

    if schema.actsOnPane {
      return tab == nil
        ? nil : "The \(command) command acts on a pane, so name the pane, not a tab."
    }

    guard tab == nil, applet is any TabAddressing else { return nil }

    return "This pane's applet has tabs, so the \(command) command names one. Find a tab to name."
  }
}

/// Why a command did not run. The code lets a caller tell its own mistake from a refusal. The
/// message is for a person, and never names a pane other than the target.
public struct AppletCommandError: Error, Sendable, Equatable {
  public enum Code: String, Sendable, Equatable, CaseIterable {
    /// The target pane runs another applet type than the command names.
    case unsupportedApplet = "unsupported-applet"

    /// The target applet does not speak the schema version the command names.
    case unsupportedVersion = "unsupported-version"

    case unknownCommand = "unknown-command"
    case badArgument = "bad-argument"

    /// The caller may not command the target now, or the target takes no commands.
    case refused

    /// The target is not open.
    case notFound = "not-found"

    /// Too many commands wait for the target. Nothing was dropped: this one was refused whole.
    case busy

    /// The applet failed while it ran the command, and changed nothing.
    case failed

    /// The caller does not hold the power the command needs.
    case permissionMissing = "permission-missing"

    /// The command names a tab the caller did not open.
    case notOwned = "not-owned"

    /// The command needs a capability that is not in the applet's capability set, so nothing ran.
    /// It travels on the wire kind `unsupported`.
    case unsupportedCapability = "unsupported-capability"

    /// The command's budget is spent, so it was refused whole and nothing ran. The budget refills
    /// over time.
    case rateLimited = "rate-limited"

    /// A wait ended before what it waited on could be reported, as when the run ends or the pane
    /// closes. It never says the effect the wait was for was undone, so the caller treats the
    /// effect as unknown. It travels on the wire kind `ended`.
    case ended
  }

  public let code: Code
  public let message: String

  /// A finer name for why, for a caller that acts on more than the code. Only a few failures carry
  /// one, such as a capture's. The exec wire sends it beside the code.
  public let reason: String?

  public init(_ code: Code, _ message: String, reason: String? = nil) {
    self.code = code
    self.message = message
    self.reason = reason
  }
}

extension AppletValueSchema {
  /// Throws a bad-argument error that names the path to the first value that does not fit.
  public func validate(_ value: JSONValue, at path: String) throws(AppletCommandError) {
    switch (self, value) {
    case (.string(let maxBytes), .string(let text)):
      guard text.utf8.count <= maxBytes else {
        throw AppletCommandError(
          .badArgument, "\(path) is \(text.utf8.count) bytes, and the most is \(maxBytes)")
      }

    case (.integer(let minimum, let maximum), .number(let number)):
      guard number.isFinite, number == number.rounded(), number >= Double(minimum),
        number <= Double(maximum)
      else {
        throw AppletCommandError(
          .badArgument, "\(path) must be a whole number from \(minimum) to \(maximum)")
      }

    case (.number(let minimum, let maximum), .number(let number)):
      guard number.isFinite, number >= minimum, number <= maximum else {
        throw AppletCommandError(
          .badArgument, "\(path) must be a number from \(minimum) to \(maximum)")
      }

    case (.path(let maxBytes), .string(let text)),
      (.grantedFolder(let maxBytes), .string(let text)):
      guard text.utf8.count <= maxBytes else {
        throw AppletCommandError(
          .badArgument, "\(path) is \(text.utf8.count) bytes, and the most is \(maxBytes)")
      }

      guard PathNames.isAbsolute(text), !text.utf8.contains(0) else {
        throw AppletCommandError(.badArgument, "\(path) must be an absolute path")
      }

    case (.boolean, .bool):
      return

    case (.choice(let names), .string(let text)):
      guard names.contains(text) else {
        throw AppletCommandError(
          .badArgument, "\(path) must be one of \(names.joined(separator: ", "))")
      }

    case (.array(let element, let maxCount), .array(let values)):
      guard values.count <= maxCount else {
        throw AppletCommandError(
          .badArgument, "\(path) holds \(values.count) values, and the most is \(maxCount)")
      }

      for (index, value) in values.enumerated() {
        try element.validate(value, at: "\(path)[\(index)]")
      }

    case (.object(let schema), .object(let fields)):
      try schema.validate(fields, at: path)

    case (.tagged(let field, let cases), .object(let fields)):
      let (name, schema) = try Self.taggedCase(of: fields, field: field, cases: cases, at: path)

      var rest = fields
      rest.removeValue(forKey: field)

      for key in rest.keys.sorted() where schema.fields[key] == nil {
        throw AppletCommandError(
          .badArgument, "\(path) is a \(name), which has no field \"\(key)\"")
      }

      try schema.validate(rest, at: path)

    case (.json(let maxBytes, let maxDepth), _):
      var size = 0

      try Self.measure(value, depth: 0, maxDepth: maxDepth, size: &size, limit: maxBytes, at: path)

    default:
      throw AppletCommandError(.badArgument, "\(path) must be \(kindName)")
    }
  }

  private var kindName: String {
    switch self {
    case .string: return "a string"
    case .path, .grantedFolder: return "a path"
    case .integer: return "a whole number"
    case .number: return "a number"
    case .boolean: return "true or false"
    case .choice: return "a string"
    case .array: return "an array"
    case .object: return "an object"
    case .tagged(let field, _): return "an object with a \"\(field)\" field"
    case .json: return "a JSON value"
    }
  }

  /// The case a tagged object names, with its name. The tag must be a string that names one of the
  /// cases. The refusal lists the names the schema takes, so a caller sees what this build knows.
  private static func taggedCase(
    of fields: [String: JSONValue], field: String, cases: [String: AppletObjectSchema],
    at path: String
  ) throws(AppletCommandError) -> (String, AppletObjectSchema) {
    let names = cases.keys.sorted().joined(separator: ", ")

    guard let tag = fields[field] else {
      throw AppletCommandError(
        .badArgument, "\(path) needs the field \"\(field)\", one of \(names)")
    }

    guard case .string(let name) = tag else {
      throw AppletCommandError(.badArgument, "\(path).\(field) must be one of \(names)")
    }

    guard let schema = cases[name] else {
      throw AppletCommandError(
        .badArgument,
        "\(path).\(field) is \"\(name.prefix(64))\", which this build does not know. It takes "
          + names)
    }

    return (name, schema)
  }

  /// The schema of the case a tagged object names, or nil when it names none. The walks over paths
  /// use it, and leave an object that names no case to `validate`.
  fileprivate static func taggedSchema(
    of fields: [String: JSONValue], field: String, cases: [String: AppletObjectSchema]
  ) -> AppletObjectSchema? {
    guard case .string(let name)? = fields[field] else { return nil }

    return cases[name]
  }

  /// Walks a JSON value, counting a close estimate of its encoded bytes. Stops at the first value
  /// past the depth or the size.
  private static func measure(
    _ value: JSONValue, depth: Int, maxDepth: Int, size: inout Int, limit: Int, at path: String
  ) throws(AppletCommandError) {
    guard depth <= maxDepth else {
      throw AppletCommandError(
        .badArgument, "\(path) nests more than \(maxDepth) levels deep")
    }

    switch value {
    case .null: size += 4
    case .bool: size += 5
    case .number: size += 24
    case .string(let text): size += text.utf8.count + 2

    case .array(let values):
      size += 2 + values.count

      for element in values {
        try measure(
          element, depth: depth + 1, maxDepth: maxDepth, size: &size, limit: limit, at: path)

        guard size <= limit else { break }
      }

    case .object(let fields):
      size += 2 + fields.count * 4

      for (key, element) in fields {
        size += key.utf8.count

        try measure(
          element, depth: depth + 1, maxDepth: maxDepth, size: &size, limit: limit, at: path)

        guard size <= limit else { break }
      }
    }

    guard size <= limit else {
      throw AppletCommandError(
        .badArgument, "\(path) is larger than \(limit) bytes")
    }
  }
}

extension AppletValueSchema {
  /// Every path-typed value in `value`, by the name of the argument it sits at. A value that does
  /// not fit the schema is left to `validate`, so this lists only what fits.
  func collectPaths(
    in value: JSONValue, at name: String, into found: inout [(name: String, path: String)]
  ) {
    switch (self, value) {
    case (.path, .string(let text)):
      found.append((name, text))

    case (.array(let element, _), .array(let values)):
      for (index, value) in values.enumerated() {
        element.collectPaths(in: value, at: "\(name)[\(index)]", into: &found)
      }

    case (.object(let schema), .object(let fields)):
      schema.collectPaths(in: fields, at: name, into: &found)

    case (.tagged(let field, let cases), .object(let fields)):
      Self.taggedSchema(of: fields, field: field, cases: cases)?
        .collectPaths(in: fields, at: name, into: &found)

    default:
      return
    }
  }

  /// `value` with every path-typed value passed through `transform`. A value that does not fit the
  /// schema stays as it is, for `validate` to refuse.
  func transformingPaths(in value: JSONValue, _ transform: (String) -> String) -> JSONValue {
    switch (self, value) {
    case (.path, .string(let text)):
      return .string(transform(text))

    case (.array(let element, _), .array(let values)):
      return .array(values.map { element.transformingPaths(in: $0, transform) })

    case (.object(let schema), .object(let fields)):
      return .object(schema.transformingPaths(in: fields, transform))

    case (.tagged(let field, let cases), .object(let fields)):
      guard let schema = Self.taggedSchema(of: fields, field: field, cases: cases) else {
        return value
      }

      return .object(schema.transformingPaths(in: fields, transform))

    default:
      return value
    }
  }

  /// `value` with every path-typed value replaced by null. The applet never sees a raw path.
  func strippingPaths(from value: JSONValue) -> JSONValue {
    switch (self, value) {
    case (.path, .string), (.grantedFolder, .string):
      return .null

    case (.array(let element, _), .array(let values)):
      return .array(values.map { element.strippingPaths(from: $0) })

    case (.object(let schema), .object(let fields)):
      return .object(schema.strippingPaths(from: fields))

    case (.tagged(let field, let cases), .object(let fields)):
      guard let schema = Self.taggedSchema(of: fields, field: field, cases: cases) else {
        return value
      }

      return .object(schema.strippingPaths(from: fields))

    default:
      return value
    }
  }
}

extension AppletValueSchema {
  fileprivate var holdsGrantedFolder: Bool {
    switch self {
    case .grantedFolder: return true
    case .array(let element, _): return element.holdsGrantedFolder
    case .object(let schema): return schema.fields.values.contains { $0.schema.holdsGrantedFolder }

    case .tagged(_, let cases):
      return cases.values.contains { schema in
        schema.fields.values.contains { $0.schema.holdsGrantedFolder }
      }

    default: return false
    }
  }
}

extension AppletObjectSchema {
  fileprivate var grantedFolderFieldCount: Int {
    fields.values.filter {
      if case .grantedFolder = $0.schema { return true }

      return false
    }.count
  }

  fileprivate var hasNestedGrantedFolder: Bool {
    fields.values.contains { field in
      if case .grantedFolder = field.schema { return false }

      return field.schema.holdsGrantedFolder
    }
  }

  /// The top-level granted folder in `value`, by the field's name, when the command sent one.
  func grantedFolder(in value: [String: JSONValue]) -> String? {
    for (key, field) in fields {
      if case .grantedFolder = field.schema, case .string(let text)? = value[key] { return text }
    }

    return nil
  }

  func collectPaths(
    in value: [String: JSONValue], at name: String,
    into found: inout [(name: String, path: String)]
  ) {
    for (key, field) in fields.sorted(by: { $0.key < $1.key }) {
      guard let fieldValue = value[key] else { continue }

      field.schema.collectPaths(
        in: fieldValue, at: name.isEmpty ? key : "\(name).\(key)", into: &found)
    }
  }

  func transformingPaths(
    in value: [String: JSONValue], _ transform: (String) -> String
  ) -> [String: JSONValue] {
    var result = value

    for (key, field) in fields {
      guard let fieldValue = value[key] else { continue }

      result[key] = field.schema.transformingPaths(in: fieldValue, transform)
    }

    return result
  }

  func strippingPaths(from value: [String: JSONValue]) -> [String: JSONValue] {
    var result = value

    for (key, field) in fields {
      guard let fieldValue = value[key] else { continue }

      result[key] = field.schema.strippingPaths(from: fieldValue)
    }

    return result
  }

  /// Checks every field. A field the schema does not name, or a required one that is missing, is a
  /// bad argument.
  public func validate(_ value: [String: JSONValue], at path: String) throws(AppletCommandError) {
    for key in value.keys.sorted() where fields[key] == nil {
      throw AppletCommandError(.badArgument, "\(path) has no field \"\(key)\"")
    }

    for (key, field) in fields.sorted(by: { $0.key < $1.key }) {
      guard let fieldValue = value[key] else {
        if field.isRequired {
          throw AppletCommandError(.badArgument, "\(path) needs the field \"\(key)\"")
        }

        continue
      }

      try field.schema.validate(fieldValue, at: "\(path).\(key)")
    }
  }
}
