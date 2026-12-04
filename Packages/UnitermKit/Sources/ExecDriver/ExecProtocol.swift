import AppletKit
import ControllerPackage
import Foundation
import SourceAccess

/// The exec wire's version and bounds, which the app and every driver share.
///
/// The wire is UTF-8 JSON, one object per LF-terminated line, on the driver's stdin and stdout.
/// Both sides start with a hello that names the protocol version, the applet type, and its command
/// schema version. No command or event flows until both sides accept the other's hello. Each side
/// refuses any protocol version but its own at the hello.
///
/// The protocol is an external version. It is 0 and stays 0 until uniterm's maintainers declare it
/// version 1. At 0 a change lands in place, and nothing promises that an older driver still runs.
/// A driver's message is read with its old meaning or refused, never read under a new meaning.
/// Drivers written for the versions that counted breaking revisions before this reset, 1 through
/// 4, are refused at the hello.
///
/// Every message, and every key of one, that this build does not know is refused by name. A change
/// of meaning never reuses a message type or a key. The changed thing takes a new name, and the
/// old one goes into `ExecRetired`. The meaning of an omitted key is part of its message's
/// meaning, so a message that changes what an omission does takes a new name too.
public enum ExecProtocol {
  public static let version = 0

  /// The most clipboard text one typed clipboard request reads or writes, in UTF-8 bytes. A larger
  /// clipboard is refused, never cut. A longer write is refused as that one call while its line
  /// fits a frame. A line past the frame still ends the driver, since the reader never learns its
  /// request ID.
  ///
  /// JSON escapes a control character to six bytes. The bound is an eighth of a frame. A text at
  /// the bound therefore fits one frame with the rest of its message, however it is escaped.
  public static let maxClipboardBytes = 128 * 1024

  /// The longest frame, newline excluded. The reader refuses a longer line before it has
  /// buffered the whole of it.
  public static let maxFrameBytes = 1 << 20

  /// The most bytes held for a driver in each direction: frames read but not yet handled, and
  /// frames written but not yet taken by the driver.
  public static let maxRetainedBytes = 4 << 20

  /// The commands whose replies the app holds until the outbound queue has room. A read of a kept
  /// result sends up to a chunk, so a driver that sends every read before it reads its stdin would
  /// fill the retained bound and be ended. The app holds the read itself, and runs it when room
  /// opens, so the handle it names resolves when the reply is sent.
  public static let heldCommands: Set<String> = ["read-result"]

  /// The room a held read needs before it runs: a chunk at the ceiling as base64, and its envelope.
  public static let heldReadReserve = ResultLimits.live.driverChunkBytes / 3 * 4 + 4096

  /// A held read runs only while the retained outbound bytes plus the reads already running stay
  /// under this. The rest of the bound is headroom for pushed events and other replies.
  public static let heldReadThreshold = 3 << 20

  /// The most reads held for one driver. A read past it is refused with `busy`, and is safe to send
  /// again after the driver reads its replies.
  public static let maxHeldReads = ResultLimits.live.heldReads

  /// How deeply a frame's values may nest.
  public static let maxDepth = 32

  /// The most values one frame may hold. With the frame's size, it bounds the decoded memory.
  public static let maxValues = 65_536

  /// The most frames the main thread handles in one turn.
  public static let framesPerTurn = 64

  /// The longest request ID a driver may choose, as a string, in UTF-8 bytes.
  public static let maxRequestIDBytes = 64

  /// The longest command or applet type name, in UTF-8 bytes.
  public static let maxNameBytes = 64

  /// The longest identity of a pane or a tab, in UTF-8 bytes.
  public static let maxIdentityBytes = 64

  /// The longest title a find may match, in UTF-8 bytes.
  public static let maxTitleBytes = 256

  /// The longest refusal text a driver may send, in UTF-8 bytes. Longer text is cut.
  public static let maxRefusalBytes = 512

  /// What to do when the driver and this uniterm disagree. It never picks a side by comparing
  /// numbers, since a driver from before the reset names a version above this one.
  public static let staleDriverAdvice =
    "Rebuild the driver against this uniterm, or update uniterm if the driver is the newer one."
}

/// A name the exec wire retired, so a driver that still sends it is refused by name. A message
/// type is retired with no key. A key is retired with the type of the message it sat in.
public struct ExecRetiredName: Equatable, Sendable {
  public let messageType: String
  public let key: String?

  public init(messageType: String, key: String? = nil) {
    self.messageType = messageType
    self.key = key
  }
}

/// The names the exec wire retired while it stays at version 0. A change of meaning never reuses
/// a message type or a key. The changed thing takes a new name, and its old name is added here.
public enum ExecRetired {
  /// A command named its pane by number in `pane`. A pane is named by the identity the hello and
  /// every answer carry, under `pane-id`.
  public static let names: [ExecRetiredName] = [
    ExecRetiredName(messageType: "command", key: "pane")
  ]
}

/// Why the wire failed. Each one closes the channel, and the pane shows the text.
public enum ExecWireError: Error, Sendable, Equatable, CustomStringConvertible {
  case frameTooLong
  case partialFrameAtEOF
  case malformed(String)
  case tooDeep
  case tooManyValues

  /// A message type or a key that this build does not know, or one it retired. The text names it.
  /// The driver or uniterm is out of date, and the text says to rebuild or update.
  case unrecognized(String)

  public var description: String {
    switch self {
    case .frameTooLong:
      return "the driver wrote a line longer than \(ExecProtocol.maxFrameBytes) bytes"

    case .partialFrameAtEOF:
      return "the driver's output ended in the middle of a line"

    case .malformed(let why):
      return "the driver wrote a line that is not a message: \(why)"

    case .tooDeep:
      return "the driver wrote a message nested more than \(ExecProtocol.maxDepth) levels deep"

    case .tooManyValues:
      return "the driver wrote a message with more than \(ExecProtocol.maxValues) values"

    case .unrecognized(let what):
      return "the driver wrote \(what). \(ExecProtocol.staleDriverAdvice)"
    }
  }
}

/// A message from a driver. The app validates each one and trusts none of them.
public enum ExecDriverMessage: Sendable, Equatable {
  /// A hello at this protocol version, whose applet type and schema version are read in this
  /// protocol's shape.
  case hello(protocolVersion: Int, appletType: String, schemaVersion: AppletSchemaVersion)

  /// A hello at another protocol version. Its other fields may be in another shape, so none is
  /// read. The case carries no schema version, so a hello that never matched this protocol cannot
  /// reach the check of a schema version, whatever version the schemas are at.
  case helloOfAnotherVersion(protocolVersion: Int)

  /// A command for the applet of a pane. The ID is the driver's own, and the reply carries it
  /// back. The pane is an identity: the driver's own, which its hello carried, or another pane of
  /// a group the driver owns. A command to an applet with tabs also names a tab. The command names
  /// the applet type and schema version it was written for, as a remote command does.
  case command(
    id: JSONValue, pane: String, tab: String?, appletType: String,
    schemaVersion: AppletSchemaVersion, name: String, arguments: JSONValue)

  /// A search for the tabs or panes the driver may name. It returns identities.
  case find(id: JSONValue, query: ExecFindQuery)

  /// A layout for the driver's own subtree, anchored at its pane. The window reads the layout.
  case layout(id: JSONValue, layout: JSONValue)

  /// A read of the clipboard's plain text. It is a power of its own, apart from writes.
  case clipboardRead(id: JSONValue)

  /// A write of plain text to the clipboard. It is a power of its own, apart from reads. The text
  /// may pass `maxClipboardBytes`, and the channel refuses that write alone.
  case clipboardWrite(id: JSONValue, text: String)

  /// The commands the driver declares, and the keys that trigger them. The list is as the driver
  /// wrote it.
  ///
  /// A list that breaks a rule is answered as a bad argument and does not end the driver, so the
  /// wire passes it on unread. The declaration then waits for the user's answer, and its reply may
  /// come long after.
  case declareCommands(id: JSONValue, commands: JSONValue)

  /// The directories the driver asks to have read for it. The list is as the driver wrote it.
  ///
  /// A list that breaks a rule is answered as a bad argument and does not end the driver, so the
  /// wire passes it on unread. The request then waits for the user's answer, and its reply may come
  /// long after.
  case requestRead(id: JSONValue, directories: JSONValue)

  /// A capture of a pane or one of its tabs. The pane is an identity, the driver's own or a member
  /// of a group it owns. Only a content or full-page capture names a tab, and only a pane capture
  /// names none. The reply is held until the PNG is ready, and carries a handle for it.
  case capture(id: JSONValue, pane: String, of: ExecCaptureTarget, tab: String?)

  /// A read of one chunk of a kept capture, from a byte offset.
  case readResult(id: JSONValue, handle: String, offset: Int)

  /// Frees a kept capture.
  case discard(id: JSONValue, handle: String)

  /// The driver refuses the app, such as for an app hello it does not support. The text is shown.
  case refusal(String)
}

/// A find as a driver writes it. It names no place, and returns identities.
public struct ExecFindQuery: Sendable, Equatable {
  public enum Subject: String, Sendable { case tabs, panes }
  public enum Owner: String, Sendable { case me, other, user }
  public enum Order: String, Sendable { case first, last, nearest }

  public var subject: Subject
  public var applet: String?
  public var owner: Owner?
  public var title: String?
  public var order: Order

  public init(
    subject: Subject, applet: String? = nil, owner: Owner? = nil, title: String? = nil,
    order: Order = .first
  ) {
    self.subject = subject
    self.applet = applet
    self.owner = owner
    self.title = title
    self.order = order
  }
}

/// What triggered an invocation: the command palette, or the key the driver bound to the command.
public enum ExecInvocationInput: Sendable, Equatable {
  case palette
  case key(ControllerKey)
}

/// Why the app tells a driver that its commands ended.
public enum ExecCommandsEnd: String, Sendable, Equatable {
  /// The user revoked the driver. The run goes on with its own pane and its applet.
  case revoked
}

/// Why the app tells a driver that its read grant ended.
public enum ExecReadEnd: String, Sendable, Equatable {
  /// The user revoked the driver. The run goes on with its own pane and its applet.
  case revoked
}

/// A message to a driver.
public enum ExecAppMessage: Sendable, Equatable {
  /// The hello names the driver's own pane by its identity, which the driver names in its commands
  /// and compares with the identities its finds return.
  case hello(
    protocolVersion: Int, appletType: String, schemaVersion: AppletSchemaVersion, paneID: String)
  case event(name: String, data: JSONValue)
  case reply(id: JSONValue, result: JSONValue)

  /// `reason` is a finer name than the code, which only a few failures carry. A driver that does
  /// not know a reason acts on the code.
  case error(id: JSONValue?, code: String, message: String, reason: String? = nil)

  /// The user invoked one of the driver's commands. The pane is the identity of the pane whose
  /// content had the keyboard, as the hello and every answer name a pane.
  case invocation(command: String, pane: String, input: ExecInvocationInput)

  /// The driver's commands are over, and no invocation follows. A driver that never held its
  /// commands is never sent this.
  case commandsEnded(ExecCommandsEnd)

  /// The driver's read grant is over, and a path it names is refused from now on. A driver that
  /// never held the grant is never sent this.
  case readEnded(ExecReadEnd)
}

/// Why a driver's list of directories is not one this uniterm takes. The text goes to the driver.
public struct ExecReadRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  public let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// Why a driver's list of commands is not one this uniterm takes. The text goes to the driver.
public struct ExecCommandsRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  public let description: String

  init(_ description: String) {
    self.description = description
  }
}

public enum ExecWire {
  /// One line for the driver, with its newline. A JSON encoder escapes every newline inside a
  /// string, so the line holds exactly one.
  public static func frame(_ message: ExecAppMessage) -> Data {
    let object: [String: JSONValue]

    switch message {
    case .hello(let version, let type, let schema, let paneID):
      object = [
        "type": .string("hello"), "protocol": .number(Double(version)),
        "applet": .string(type), "pane-id": .string(paneID),
        "schema": .array([.number(Double(schema.major)), .number(Double(schema.minor))]),
      ]

    case .event(let name, let data):
      object = ["type": .string("event"), "name": .string(name), "data": data]

    case .reply(let id, let result):
      object = ["type": .string("reply"), "id": id, "result": result]

    case .error(let id, let code, let text, let reason):
      var error: [String: JSONValue] = ["code": .string(code), "message": .string(text)]

      if let reason { error["reason"] = .string(reason) }

      object = ["type": .string("error"), "id": id ?? .null, "error": .object(error)]

    case .invocation(let command, let pane, let input):
      let kind: JSONValue

      switch input {
      case .palette:
        kind = .object(["kind": .string("palette")])

      case .key(let key):
        kind = .object(["kind": .string("key"), "key": .string(key.spelling)])
      }

      object = [
        "type": .string("invocation"), "command": .string(command), "pane": .string(pane),
        "input": kind,
      ]

    case .commandsEnded(let reason):
      object = [
        "type": .string("commands"), "state": .string("ended"), "reason": .string(reason.rawValue),
      ]

    case .readEnded(let reason):
      object = [
        "type": .string("read"), "state": .string("ended"), "reason": .string(reason.rawValue),
      ]
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

    // Encoding a JSON value of finite numbers cannot fail. A number that is not finite comes only
    // from a bug, and an empty object is sent in its place so the line stays one message.
    let data = (try? encoder.encode(JSONValue.object(object))) ?? Data("{}".utf8)

    return data + Data([0x0A])
  }

  /// Decodes one line, without its newline. The bounds on nesting and values are checked before
  /// the JSON decoder sees the bytes.
  ///
  /// A message type or key the decoder does not know is refused by name. `retired` is only a test's
  /// to change.
  public static func decode(
    _ line: Data, retired: [ExecRetiredName] = ExecRetired.names
  ) throws(ExecWireError) -> ExecDriverMessage {
    try checkBounds(line)

    let value: JSONValue

    do {
      value = try JSONDecoder().decode(JSONValue.self, from: line)
    } catch {
      throw .malformed("it is not JSON")
    }

    guard case .object(let fields) = value else { throw .malformed("it is not an object") }

    guard case .string(let type)? = fields["type"] else { throw .malformed("it has no type") }

    switch type {
    case "hello":
      let protocolVersion = try integer(fields["protocol"], "protocol")

      // A driver of another protocol may write its other fields in another shape, and may carry
      // keys this protocol does not have. The hello then still decodes, so the refusal names both
      // protocol versions, instead of calling the line malformed or its keys unknown.
      guard protocolVersion == ExecProtocol.version else {
        return .helloOfAnotherVersion(protocolVersion: protocolVersion)
      }

      try refuseUnknownKeys(
        of: fields, in: "hello", known: ["protocol", "applet", "schema"], retired)

      return .hello(
        protocolVersion: protocolVersion,
        appletType: try name(fields["applet"], "applet"),
        schemaVersion: try schemaVersion(fields["schema"]))

    case "command":
      try refuseUnknownKeys(
        of: fields, in: "command",
        known: ["id", "name", "arguments", "pane-id", "tab-id", "applet", "schema"], retired)

      let arguments = fields["arguments"] ?? .object([:])

      guard case .object = arguments else { throw .malformed("its arguments are not an object") }

      let id = try requestID(fields["id"])
      let command = try name(fields["name"], "name")

      guard let target = fields["pane-id"] else {
        throw .unrecognized(
          "a \"command\" message that names no pane, which this uniterm refuses. Name the pane "
            + "with pane-id, the identity the app's hello carries")
      }

      var tab: String?

      if let named = fields["tab-id"] { tab = try identity(named, "tab-id") }

      return .command(
        id: id, pane: try identity(target, "pane-id"), tab: tab,
        appletType: try name(fields["applet"], "applet"),
        schemaVersion: try schemaVersion(fields["schema"]), name: command,
        arguments: arguments)

    case "find":
      try refuseUnknownKeys(
        of: fields, in: "find", known: ["id", "subject", "applet", "owner", "title", "order"],
        retired)

      return .find(id: try requestID(fields["id"]), query: try findQuery(fields))

    case "layout":
      try refuseUnknownKeys(of: fields, in: "layout", known: ["id", "layout"], retired)

      guard let layout = fields["layout"], case .object = layout else {
        throw .malformed("its layout is not an object")
      }

      return .layout(id: try requestID(fields["id"]), layout: layout)

    case "clipboard-read":
      try refuseUnknownKeys(of: fields, in: "clipboard-read", known: ["id"], retired)

      return .clipboardRead(id: try requestID(fields["id"]))

    case "clipboard-write":
      try refuseUnknownKeys(of: fields, in: "clipboard-write", known: ["id", "text"], retired)

      // Text past the clipboard bound is still a message. The channel refuses that one write.
      guard case .string(let text)? = fields["text"] else {
        throw .malformed("its text is not a string")
      }

      return .clipboardWrite(id: try requestID(fields["id"]), text: text)

    case "declare-commands":
      try refuseUnknownKeys(of: fields, in: "declare-commands", known: ["id", "commands"], retired)

      // The list is read by the channel, so a list that breaks a rule is answered and the driver
      // stays. A frame with no list reaches it as null.
      return .declareCommands(
        id: try requestID(fields["id"]), commands: fields["commands"] ?? .null)

    case "request-read":
      try refuseUnknownKeys(of: fields, in: "request-read", known: ["id", "directories"], retired)

      // The channel reads the list, so a list that breaks a rule is answered and the driver stays.
      // A frame with no list reaches it as null.
      return .requestRead(
        id: try requestID(fields["id"]), directories: fields["directories"] ?? .null)

    case "capture":
      try refuseUnknownKeys(of: fields, in: "capture", known: ["id", "pane", "of", "tab"], retired)

      let id = try requestID(fields["id"])

      guard let target = fields["pane"] else {
        throw .unrecognized(
          "a \"capture\" message that names no pane, which this uniterm refuses. Name the pane "
            + "with pane, the identity the app's hello and a find carry")
      }

      guard case .string(let text)? = fields["of"], let of = ExecCaptureTarget(rawValue: text)
      else { throw .malformed("its of is not content, pane, or full-page") }

      var tab: String?

      if let named = fields["tab"] { tab = try identity(named, "tab") }

      return .capture(id: id, pane: try identity(target, "pane"), of: of, tab: tab)

    case "read-result":
      try refuseUnknownKeys(
        of: fields, in: "read-result", known: ["id", "handle", "offset"], retired)

      let offset = try integer(fields["offset"], "offset")

      guard offset >= 0 else { throw .malformed("its offset is not a whole number of 0 or more") }

      return .readResult(
        id: try requestID(fields["id"]), handle: try handle(fields["handle"]), offset: offset)

    case "discard":
      try refuseUnknownKeys(of: fields, in: "discard", known: ["id", "handle"], retired)

      return .discard(id: try requestID(fields["id"]), handle: try handle(fields["handle"]))

    case "error":
      // The text is `error.message` or the top-level `message`. Both forms are read.
      try refuseUnknownKeys(of: fields, in: "error", known: ["error", "message"], retired)

      var text = "the driver gave no reason"

      if case .object(let error)? = fields["error"], case .string(let message)? = error["message"] {
        text = message
      } else if case .string(let message)? = fields["message"] {
        text = message
      }

      return .refusal(
        String(decoding: text.utf8.prefix(ExecProtocol.maxRefusalBytes), as: UTF8.self))

    default:
      let shown = String(type.prefix(32))

      if retired.contains(where: { $0.messageType == type && $0.key == nil }) {
        throw .unrecognized("the message type \"\(shown)\", which this uniterm retired")
      }

      throw .unrecognized("the message type \"\(shown)\", which this uniterm does not know")
    }
  }

  /// Refuses a key of a message that this build does not know, by name. The type key is known to
  /// every message. A retired key is named as retired, since a driver that still sends it means
  /// what it meant before.
  private static func refuseUnknownKeys(
    of fields: [String: JSONValue], in messageType: String, known: Set<String>,
    _ retired: [ExecRetiredName]
  ) throws(ExecWireError) {
    for key in fields.keys.sorted() where key != "type" && !known.contains(key) {
      let shown = String(key.prefix(32))

      if retired.contains(where: { $0.messageType == messageType && $0.key == key }) {
        throw .unrecognized(
          "the key \"\(shown)\" in a \"\(messageType)\" message, which this uniterm retired")
      }

      throw .unrecognized(
        "the key \"\(shown)\" in a \"\(messageType)\" message, which this uniterm does not know")
    }
  }

  private static func integer(_ value: JSONValue?, _ field: String) throws(ExecWireError) -> Int {
    guard case .number(let number)? = value, number.isFinite, number == number.rounded(),
      abs(number) < 2_147_483_648.0
    else { throw .malformed("its \(field) is not a whole number") }

    return Int(number)
  }

  /// A schema version is `[major, minor]`, two whole numbers that are not negative.
  private static func schemaVersion(_ value: JSONValue?) throws(ExecWireError)
    -> AppletSchemaVersion
  {
    guard case .array(let parts)? = value, parts.count == 2 else {
      throw .malformed("its schema is not [major, minor]")
    }

    let major = try integer(parts[0], "schema major")
    let minor = try integer(parts[1], "schema minor")

    guard major >= 0, minor >= 0 else { throw .malformed("its schema is not [major, minor]") }

    return AppletSchemaVersion(major, minor)
  }

  private static func name(_ value: JSONValue?, _ field: String) throws(ExecWireError) -> String {
    guard case .string(let text)? = value, !text.isEmpty,
      text.utf8.count <= ExecProtocol.maxNameBytes
    else { throw .malformed("its \(field) is not a name") }

    return text
  }

  /// A handle is the text a capture's reply gave. Its bound is an identity's.
  private static func handle(_ value: JSONValue?) throws(ExecWireError) -> String {
    guard case .string(let text)? = value, !text.isEmpty,
      text.utf8.count <= ExecProtocol.maxIdentityBytes
    else { throw .malformed("its handle is not a handle") }

    return text
  }

  /// An identity is the text an earlier answer or the hello gave. A whole number is no identity.
  private static func identity(_ value: JSONValue, _ field: String) throws(ExecWireError)
    -> String
  {
    guard case .string(let text) = value, !text.isEmpty,
      text.utf8.count <= ExecProtocol.maxIdentityBytes
    else { throw .malformed("its \(field) is not an identity") }

    guard !text.hasPrefix("own-") else {
      throw .unrecognized(
        "the alias \"\(text.prefix(32))\" in a \"\(field)\", which a driver does not hold. It names "
          + "its own pane by the pane-id its hello carries, and finds a tab with a find")
    }

    return text
  }

  /// Reads a driver's list of commands: a list of `{name, title, keys}`, with `keys` optional.
  ///
  /// The list keeps the rules of a Janet controller's: the same bounds, the same key spellings, and
  /// no repeated name or key. A field of a command that this build does not know is refused by
  /// name, as the wire refuses one in a message.
  public static func declaredCommands(_ value: JSONValue) throws(ExecCommandsRefusal)
    -> [DeclaredCommand]
  {
    guard case .array(let elements) = value else {
      throw ExecCommandsRefusal("the commands are not a list")
    }

    let known: Set<String> = ["name", "title", "keys"]
    var commands: [DeclaredCommand] = []

    for element in elements {
      guard case .object(let fields) = element else {
        throw ExecCommandsRefusal("a command is not an object")
      }

      if let extra = fields.keys.sorted().first(where: { !known.contains($0) }) {
        throw ExecCommandsRefusal(
          "the key \"\(extra.prefix(32))\" in a command, which this uniterm does not know. A "
            + "command has name, title, and keys")
      }

      guard case .string(let name)? = fields["name"] else {
        throw ExecCommandsRefusal("a command's name is not a string")
      }

      guard case .string(let title)? = fields["title"] else {
        throw ExecCommandsRefusal("the title of \"\(name.prefix(40))\" is not a string")
      }

      var keys: [ControllerKey] = []

      if let listed = fields["keys"] {
        guard case .array(let spellings) = listed else {
          throw ExecCommandsRefusal("the keys of \"\(name.prefix(40))\" are not a list")
        }

        for spelled in spellings {
          guard case .string(let spelling) = spelled else {
            throw ExecCommandsRefusal("a key of \"\(name.prefix(40))\" is not a string")
          }

          do {
            keys.append(
              try ControllerKey(spelling: spelling, sigil: ControllerCommandSet.Wording.exec.sigil))
          } catch {
            throw ExecCommandsRefusal("\(error)")
          }
        }
      }

      commands.append(DeclaredCommand(name: name, title: title, keys: keys))
    }

    do {
      try ControllerCommandSet.check(commands, wording: .exec)
    } catch ControllerPackageError.malformed(let text) {
      throw ExecCommandsRefusal(text)
    } catch {
      throw ExecCommandsRefusal("\(error)")
    }

    return commands
  }

  /// Reads a driver's list of directories to read: strings, as many and as long as a read scope
  /// takes. A directory may be relative. The window's launch directory is what it resolves against,
  /// so the list comes back as the driver wrote it.
  public static func readDirectories(_ value: JSONValue) throws(ExecReadRefusal) -> [String] {
    guard case .array(let elements) = value else {
      throw ExecReadRefusal("the directories are not a list")
    }

    guard !elements.isEmpty, elements.count <= ReadScope.maxDirectories else {
      throw ExecReadRefusal(
        "a request lists 1 to \(ReadScope.maxDirectories) directories, and this one lists "
          + "\(elements.count)")
    }

    var directories: [String] = []

    for element in elements {
      guard case .string(let directory) = element else {
        throw ExecReadRefusal("a directory is not a string")
      }

      guard !directory.isEmpty else { throw ExecReadRefusal("a directory is empty") }

      guard directory.utf8.count <= ReadScope.maxPathBytes else {
        throw ExecReadRefusal(
          "a directory is \(directory.utf8.count) bytes, and the most one takes is "
            + "\(ReadScope.maxPathBytes)")
      }

      guard !directory.utf8.contains(0) else {
        throw ExecReadRefusal("a directory holds a NUL byte")
      }

      directories.append(directory)
    }

    return directories
  }

  private static func findQuery(_ fields: [String: JSONValue]) throws(ExecWireError)
    -> ExecFindQuery
  {
    guard case .string(let subjectText)? = fields["subject"],
      let subject = ExecFindQuery.Subject(rawValue: subjectText)
    else { throw .malformed("its subject is not tabs or panes") }

    var query = ExecFindQuery(subject: subject)

    if let value = fields["applet"] { query.applet = try name(value, "applet") }

    if let value = fields["owner"] {
      guard case .string(let text) = value, let owner = ExecFindQuery.Owner(rawValue: text) else {
        throw .malformed("its owner is not me, other, or user")
      }

      query.owner = owner
    }

    if let value = fields["title"] {
      guard case .string(let text) = value, !text.isEmpty,
        text.utf8.count <= ExecProtocol.maxTitleBytes
      else {
        throw .malformed("its title is not text of 1 to \(ExecProtocol.maxTitleBytes) bytes")
      }

      query.title = text
    }

    if let value = fields["order"] {
      guard case .string(let text) = value, let order = ExecFindQuery.Order(rawValue: text) else {
        throw .malformed("its order is not first, last, or nearest")
      }

      query.order = order
    }

    return query
  }

  /// A request ID is a whole number or a short string, as the driver chose it.
  private static func requestID(_ value: JSONValue?) throws(ExecWireError) -> JSONValue {
    switch value {
    case .number(let number)? where number.isFinite && number == number.rounded():
      return .number(number)

    case .string(let text)? where text.utf8.count <= ExecProtocol.maxRequestIDBytes:
      return .string(text)

    default:
      throw .malformed("its id is not a whole number or a short string")
    }
  }

  /// Counts nesting and values in one pass over the bytes, outside strings. It reads every byte
  /// once and keeps two counters, so a hostile line costs no more than its length.
  static func checkBounds(_ line: Data) throws(ExecWireError) {
    var depth = 0
    var values = 0
    var inString = false
    var escaped = false

    for byte in line {
      if inString {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          inString = false
        }

        continue
      }

      switch byte {
      case 0x22:
        inString = true
        values += 1

      case 0x5B, 0x7B:
        depth += 1
        values += 1

        guard depth <= ExecProtocol.maxDepth else { throw .tooDeep }

      case 0x5D, 0x7D:
        depth -= 1

      case 0x2C:
        values += 1

      default:
        break
      }

      guard values <= ExecProtocol.maxValues else { throw .tooManyValues }
    }
  }
}
