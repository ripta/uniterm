import Foundation
@_exported import HelperWire
import PathNames

/// What the protocol version and its sizes mean for both sides. A mismatch is refused before any
/// call runs.
///
/// The hello is one message with one field, in every version. A peer built against another
/// version can therefore always read the other's hello, and the refusal names the version.
///
/// The protocol is an external version. It is 0 and stays 0 until uniterm's maintainers declare it
/// version 1. At 0 a change lands in place, and nothing promises that an older program still
/// runs. A program's message is read with its old meaning or refused, never read under a new
/// meaning. Programs built for the versions that counted breaking revisions before this reset, 1
/// through 14, are refused at the hello.
///
/// A decoder refuses a message tag, a call tag, an enumerated value, or trailing bytes it does not
/// know, by name, and the text says to rebuild the program or update uniterm. A change of meaning
/// takes a new tag. A positional field has no name, so a field whose meaning changes takes a new
/// message tag, and the old tag goes into `ScriptRetiredNames`.
///
/// The bundled `uniterm` command and its REPL send their code identity right after the hello, and
/// before `begin` or `attach`. A program built against this library on its own sends none.
public enum ScriptProtocol {
  public static let version: UInt16 = 0

  /// What the user is told when the two sides name different versions. It names both and says how
  /// to fix either side. It never says to relaunch uniterm, since the identity check catches a
  /// command that comes from another build of this bundle. It never picks a remedy by comparing
  /// the numbers, since a program from before the reset names a version above this one.
  public static func versionMismatchText(program: UInt16, uniterm: UInt16) -> String {
    "The program speaks ScriptWire version \(program), and this uniterm speaks version "
      + "\(uniterm). \(ScriptRetiredNames.advice)"
  }

  /// The longest code identity the bundled command may present, in bytes. A code directory hash is
  /// 20 bytes today.
  public static let maxIdentityBytes = 64

  /// The largest body any message may declare. The reader checks it before it allocates.
  public static let maxControlBody = 64 * 1024

  /// The most clipboard text one typed clipboard call reads or writes, in UTF-8 bytes. A larger
  /// clipboard is refused, never cut.
  public static let maxClipboardBytes = 32 * 1024

  /// The size of a controller's version digest, a SHA-256.
  public static let versionDigestBytes = 32

  /// The longest script name a peer may announce, in UTF-8 bytes.
  public static let maxNameBytes = 128

  /// The most bytes of JSON one file declaration may hold. It leaves room in the control frame for
  /// the message's own header.
  public static let maxDeclarationBytes = 32 * 1024

  /// The most bytes one chunk of a byte stream may carry. A stream's begin announces how many
  /// bytes follow, and the chunks that follow are cut at this size or less.
  public static let maxChunkBytes = 32 * 1024

  /// The most bytes of sidecar signature a file begin may carry. The signature reader's own cap is
  /// defined from this, so the two cannot drift.
  public static let maxSignatureBytes = 4 * 1024

  /// The longest status text a script may post, in UTF-8 bytes. It matches the host function's own
  /// check in the Janet shim.
  public static let maxStatusBytes = 2048

  /// The longest failure message a reply may carry, in UTF-8 bytes.
  public static let maxFailureBytes = 512

  /// The largest ID a script may hold. A Janet number is a double, so every ID below this value is
  /// an exact integer in it.
  public static let maxID: UInt64 = (1 << 53) - 1

  /// The longest applet kind a script may name, in UTF-8 bytes.
  public static let maxKindBytes = 32

  /// The longest identity of a window, a pane, or a tab, in UTF-8 bytes.
  public static let maxIdentityTextBytes = 64

  /// The longest SF Symbol name or tint name a menu bar icon call may carry, in UTF-8 bytes.
  public static let maxMenuBarSymbolBytes = 128

  /// The longest title a find may match, in UTF-8 bytes.
  public static let maxFindTitleBytes = 256

  /// The longest applet command name a script may send, in UTF-8 bytes.
  public static let maxCommandNameBytes = 64

  /// The most bytes of JSON one applet command's arguments may hold. It leaves room in the control
  /// frame for the rest of the call.
  public static let maxCommandArgumentBytes = 32 * 1024

  /// The most bytes of JSON one layout request may hold. It leaves room in the control frame for
  /// the rest of the call.
  public static let maxLayoutBytes = 32 * 1024

  /// The largest major or minor of a command schema version a script may name.
  public static let maxSchemaVersion: UInt32 = 1 << 31 - 1

  /// The most bytes of JSON one form spec may hold. It leaves room in the control frame for the
  /// rest of the call, and it is the spec reader's own cap.
  public static let maxFormBytes = 32 * 1024

  /// The longest directory a script may name, in UTF-8 bytes. It matches the system's path limit.
  public static let maxDirectoryBytes = 1024

  /// The longest file name a script may give to content it sends, in UTF-8 bytes. It matches the
  /// system's file name limit.
  public static let maxFileNameBytes = 255

  /// The most content one send may carry, in bytes. A send is the only message with a larger
  /// frame, so the reader allocates this much only for a message of its own type.
  public static let maxSendBytes = 1024 * 1024

  /// The largest payload a reply may carry. It leaves room in the frame for the reply's header.
  public static let maxReplyPayload = maxControlBody - 1024

  /// The most pages a PDF input may have. A deck of more is refused by name, since the index must
  /// fit one frame of this wire and one of the document helper's.
  public static let maxInputPages = 5_000

  /// The longest outline title an input index carries, in UTF-8 bytes. A longer title is cut by the
  /// reader that makes the index, never refused here.
  public static let maxInputTitleBytes = 240

  /// The most bytes the titles of one input index may hold, counted as 6 bytes of framing and the
  /// title's bytes for each. It leaves room in the control frame for the message's own header.
  public static let maxInputOutlineBytes = 60_000

  /// What one title costs against `maxInputOutlineBytes`, beyond its own bytes.
  public static let inputTitleOverhead = 6

  /// The environment variable the app passes a REPL's token in. The helper reads it first and then
  /// drops the whole environment.
  public static let replTokenVariable = "UNITERM_REPL_TOKEN"

  /// The size of a REPL's token, in bytes. Every byte is random.
  public static let tokenBytes = 32

  /// The longest line a REPL reports or recalls, in UTF-8 bytes. Janet's line editor holds 1023
  /// bytes of a line, so a line it returns always fits.
  public static let maxReplLineBytes = 1024

  /// The most lines one history message may carry. The app splits a longer history across
  /// messages, so no message passes the control frame's size.
  public static let historyLinesPerMessage = 32

  /// The most lines of a restored history the helper keeps to recall. It is the line editor's own
  /// limit. The app sends no more than this across all of a history's messages, and the helper
  /// refuses a history that holds more.
  public static let recallLines = 100

  /// The most memory one helper's Janet VM may hold, in bytes. The helper's allocator enforces it.
  /// It matches `UNITERM_JANET_DEFAULT_MEMORY_CAP` in the Janet shim, which a test proves.
  public static let helperMemoryCap = 1 << 30

  /// How far past the cap a REPL helper's footprint may go before the app kills it. The cap counts
  /// only what Janet's allocator hands out, and the footprint counts everything the process holds.
  public static let footprintKillMargin = helperMemoryCap / 4
}

/// Which way a new pane splits the pane beside it.
public enum ScriptAxis: UInt8, Sendable, Equatable, CaseIterable {
  /// The panes sit side by side.
  case row = 1

  /// The panes are stacked.
  case column = 2
}

/// A pane as the host resolved it from an identity. It never crosses the wire.
/// A program names a place only by an opaque identity, and the window layer turns that into this.
public struct ScriptPaneReference: Sendable, Equatable {
  public var window: UInt64
  public var pane: UInt64

  /// The applet's own ID of the tab, as its reply spells it, when the reference names one. Nil
  /// names the pane.
  public var tab: String?

  public init(window: UInt64, pane: UInt64, tab: String? = nil) {
    self.window = window
    self.pane = pane
    self.tab = tab
  }
}

/// The place a call acts on. A program holds no selector that uniterm resolves when the call
/// arrives. It names a place by an identity it was given, or by one of two aliases for its own
/// source.
public enum ScriptTarget: Sendable, Equatable {
  /// An identity of a window, a pane, or a tab, as an earlier answer or a find gave it. The text
  /// is opaque. The app finds the place only while it is open in this launch, and a call checks
  /// that the identity names the kind of place it needs.
  case place(String)

  /// The caller's own window, for a program that has no source pane. It names where a new pane
  /// opens, so only an open of a pane takes it. A caller with a source pane is refused it by name.
  case ownWindow

  /// The caller's own source tab, such as the terminal tab a script runs in. A program with no
  /// source tab is refused it by name.
  case ownTab
}

/// The access a pane a script opens starts with. A script can enable control only on a pane it
/// creates in its own group, never on a pane that exists.
public enum ScriptPaneAccess: UInt8, Sendable, Equatable, CaseIterable {
  case disconnected = 0
  case remoteControlled = 1
}

extension ByteWriter {
  mutating func put(target: ScriptTarget) {
    switch target {
    case .ownWindow:
      put(UInt8(2))

    case .place(let identity):
      put(UInt8(3))
      put(string: identity, limit: ScriptProtocol.maxIdentityTextBytes)

    case .ownTab:
      put(UInt8(4))
    }
  }

  mutating func put(id: UInt64) {
    put(UInt32(truncatingIfNeeded: id >> 32))
    put(UInt32(truncatingIfNeeded: id))
  }

  /// The `--allow` names of a begin, at most `ControllerBegin.maxCapabilities` of them.
  mutating func put(capabilities: [String]) {
    put(UInt8(min(capabilities.count, ControllerBegin.maxCapabilities)))

    for name in capabilities.prefix(ControllerBegin.maxCapabilities) {
      put(string: name, limit: ControllerBegin.maxCapabilityBytes)
    }
  }

  /// A string that may be absent. A flag says which.
  mutating func put(optional text: String?, limit: Int) {
    guard let text else {
      put(UInt8(0))
      return
    }

    put(UInt8(1))
    put(string: text, limit: limit)
  }
}

extension ByteReader {
  /// An ID. One above `ScriptProtocol.maxID` cannot be a Janet integer, so the app never sees it
  /// from a helper that checks its arguments.
  mutating func id() throws -> UInt64 {
    let high = UInt64(try u32())
    let low = UInt64(try u32())
    let value = high << 32 | low

    guard value <= ScriptProtocol.maxID else {
      throw WireError.badValue("an ID is too large for a script number")
    }

    return value
  }

  mutating func target(retired: ScriptRetiredNames = .current) throws -> ScriptTarget {
    let form = try u8()

    switch form {
    case 2: return .ownWindow
    case 3: return .place(try string(limit: ScriptProtocol.maxIdentityTextBytes))
    case 4: return .ownTab
    default: throw retired.refusal(targetForm: form)
    }
  }

  /// JSON text with a 32-bit length before it. The length is checked against `limit` before any
  /// byte is read. `what` names the text in the error, such as "the layout is".
  mutating func json(limit: Int, what: String) throws -> String {
    let count = Int(try u32())

    guard count <= limit else { throw WireError.tooLong(declared: count, limit: limit) }

    guard remaining >= count else { throw WireError.truncated }

    var bytes = Data()

    for _ in 0..<count { bytes.append(try u8()) }

    guard let text = String(data: bytes, encoding: .utf8) else {
      throw WireError.badValue("\(what) not UTF-8")
    }

    return text
  }

  /// Exactly `count` bytes. A body that ends first is truncated, and one that goes on is refused
  /// as trailing bytes by the message's own check.
  mutating func bytes(count: Int) throws -> Data {
    guard remaining >= count else { throw WireError.truncated }

    var bytes = Data()

    for _ in 0..<count { bytes.append(try u8()) }

    return bytes
  }

  /// The `--allow` names of a begin: a count, then each name.
  mutating func capabilities() throws -> [String] {
    let count = Int(try u8())

    guard count <= ControllerBegin.maxCapabilities else {
      throw WireError.tooLong(declared: count, limit: ControllerBegin.maxCapabilities)
    }

    var names: [String] = []

    for _ in 0..<count {
      names.append(try string(limit: ControllerBegin.maxCapabilityBytes))
    }

    return names
  }

  mutating func optionalString(limit: Int) throws -> String? {
    let flag = try u8()

    switch flag {
    case 0: return nil
    case 1: return try string(limit: limit)
    default: throw ScriptRetiredNames.unknownValue("an optional-string flag", flag)
    }
  }
}

/// How serious a script's status message is.
public enum ScriptStatusLevel: UInt8, Sendable, Equatable, CaseIterable {
  case info = 0
  case warning = 1
  case error = 2
}

/// The command schema version a script was written for, as a major and a minor.
public struct ScriptSchemaVersion: Equatable, Sendable {
  public let major: UInt32
  public let minor: UInt32

  public init(major: UInt32, minor: UInt32 = 0) {
    self.major = major
    self.minor = minor
  }
}

/// A search over the places a program may name. It returns identities, which the program names in
/// its later calls. Nothing in it picks a place when a later call arrives.
public struct ScriptFindQuery: Equatable, Sendable {
  /// What the search returns: tabs, each with the pane that holds it, or panes.
  public enum Subject: UInt8, Sendable, Equatable, CaseIterable {
    case tabs = 1
    case panes = 2
  }

  /// Who owns the place: the caller, another program, or the user.
  public enum Owner: UInt8, Sendable, Equatable, CaseIterable {
    case caller = 1
    case otherProgram = 2
    case user = 3
  }

  /// How the results are ordered. Nearest measures from the caller's source pane.
  public enum Order: UInt8, Sendable, Equatable, CaseIterable {
    case first = 1
    case last = 2
    case nearest = 3
  }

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

extension ByteWriter {
  mutating func put(find query: ScriptFindQuery) {
    put(query.subject.rawValue)
    put(optional: query.applet, limit: ScriptProtocol.maxKindBytes)
    put(query.owner?.rawValue ?? 0)
    put(optional: query.title, limit: ScriptProtocol.maxFindTitleBytes)
    put(query.order.rawValue)
  }
}

extension ByteReader {
  mutating func find() throws -> ScriptFindQuery {
    let subjectByte = try u8()

    guard let subject = ScriptFindQuery.Subject(rawValue: subjectByte) else {
      throw ScriptRetiredNames.unknownValue("a find subject", subjectByte)
    }

    let applet = try optionalString(limit: ScriptProtocol.maxKindBytes)
    let ownerByte = try u8()

    guard ownerByte == 0 || ScriptFindQuery.Owner(rawValue: ownerByte) != nil else {
      throw ScriptRetiredNames.unknownValue("a find owner", ownerByte)
    }

    let title = try optionalString(limit: ScriptProtocol.maxFindTitleBytes)

    guard title?.isEmpty != true else {
      throw WireError.badValue("a find title is empty, which matches nothing")
    }

    let orderByte = try u8()

    guard let order = ScriptFindQuery.Order(rawValue: orderByte) else {
      throw ScriptRetiredNames.unknownValue("a find order", orderByte)
    }

    return ScriptFindQuery(
      subject: subject, applet: applet, owner: ScriptFindQuery.Owner(rawValue: ownerByte),
      title: title, order: order)
  }
}

/// What a capture shows, as a script names it.
public enum ScriptCaptureTarget: UInt8, Sendable, Equatable, CaseIterable {
  /// The selected tab's content alone. The place is a tab identity.
  case tab = 1

  /// The whole applet view, tab bar included. The place is a pane identity, and no tab.
  case pane = 2

  /// The whole document of a page. The place is a tab identity.
  case fullPage = 3
}

/// A host function call. Each case is one function, named on the wire by a 16-bit code that never
/// changes meaning. A new function takes a new code and keeps the others.
public enum ScriptCall: Equatable, Sendable {
  case postStatus(level: ScriptStatusLevel, text: String)
  case listWindows
  case zoomPane(pane: ScriptTarget)
  case unzoomPane(pane: ScriptTarget)
  case openWindow(layout: String)
  case placeWindow

  /// Puts up the caller's menu bar icon, or changes it. The symbol is an SF Symbol name, and the
  /// tint is one of the named colors, or nil for none. The app checks both.
  case setMenuBarIcon(symbol: String, tint: String?)

  /// Replaces the caller's whole part of its menu bar drop-down. The layout is JSON.
  case setMenuBarMenu(layout: String)

  /// Takes the caller's menu bar icon down. It does nothing when none is up.
  case removeMenuBarIcon

  /// Asks to adopt the restored group on the caller's own pane. The reply waits for the user.
  case adoptGroup

  /// The panes of a window, which an identity names. A window number names none.
  case listPanes(window: String)
  case openPane(
    kind: String, beside: ScriptTarget, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess)
  case openTab(pane: ScriptTarget, directory: String?)

  /// Opens one file the way the user's open routes it, under the path-reading power. The file lands
  /// as a tab in the named pane, which must take it, or with no pane named, in a new pane beside
  /// the caller's source pane for an applet that never takes a file in place. The reply is an
  /// outcome record.
  case openFile(path: String, pane: ScriptTarget?)

  case send(pane: ScriptTarget, name: String, content: Data)

  /// One applet command for a pane. It names the applet type and the command schema version the
  /// script was written for, and the app refuses either when the pane does not support it. The
  /// arguments are a JSON object as text, which the app checks against the applet's schema.
  case sendCommand(
    pane: ScriptTarget, appletType: String, schemaVersion: ScriptSchemaVersion, command: String,
    arguments: String)

  /// A layout for the caller's subtree, anchored at a pane it may control. The layout is a JSON
  /// object as text, which the app parses and checks.
  case requestLayout(pane: ScriptTarget, layout: String)

  /// Reads the clipboard's plain text. It is a power of its own, which the user grants apart from
  /// pane control and apart from writes.
  case readClipboard

  /// Replaces the clipboard with plain text. It is a power of its own, apart from reads.
  case writeClipboard(text: String)

  /// Shows a form to the user, as JSON text that the app reads strictly. The reply is the form's
  /// handle at once. The answers wait under the handle for `waitForm`.
  case openForm(spec: String)

  /// Waits for a form's result. It only reads, so its reply may come later. Reading does not
  /// consume the result.
  case waitForm(form: UInt64)

  /// Frees a form's handle. A form still open closes as ended.
  case discardForm(form: UInt64)

  /// Finds the tabs or panes the caller may name, and answers with their identities.
  case find(ScriptFindQuery)

  /// Captures what a pane or tab shows as a PNG. It only reads, so its reply may come later. The
  /// reply is a result handle once the image is ready.
  case capture(of: ScriptCaptureTarget, place: ScriptTarget)

  /// Reads one chunk of a capture's PNG from a byte offset. Reading does not free the handle.
  case readCapture(handle: String, offset: UInt64)

  /// Frees a capture's handle. A program knows a handle only once its capture finished, so no
  /// discard names a capture still pending.
  case discardCapture(handle: String)

  /// Reads the command events a controller's run recorded, after a cursor. With no cursor it answers
  /// at once with the newest cursor and no events, so a reader starts from now. It only looks, so
  /// its reply may come later, after the timeout in milliseconds or once an event is waiting.
  case readCommandEvents(cursor: UInt64?, timeoutMilliseconds: UInt32)

  /// Fails every read of command events the connection has waiting, as ended, and answers at once.
  /// A script that an interrupt cut out of a read sends it, so the abandoned read gives its slot
  /// back and the connection can call again. It shares the read's code and its Janet function.
  case cancelCommandEvents

  /// The longest result handle a script may name, in UTF-8 bytes.
  public static let maxHandleBytes = 32

  /// The longest a read of command events may wait, in milliseconds.
  public static let maxCommandEventWait: UInt32 = 30_000

  var code: UInt16 {
    switch self {
    case .postStatus: return 1
    case .zoomPane: return 20
    case .unzoomPane: return 21
    case .openWindow: return 22
    case .placeWindow: return 23
    case .setMenuBarIcon: return 24
    case .removeMenuBarIcon: return 25
    case .setMenuBarMenu: return 26
    case .adoptGroup: return 27
    case .openFile: return 28
    case .listWindows: return 2
    case .listPanes: return 14
    case .openPane: return 4
    case .openTab: return 5
    case .send: return 6
    case .sendCommand: return 7
    case .requestLayout: return 8
    case .readClipboard: return 9
    case .writeClipboard: return 10
    case .openForm: return 11
    case .waitForm: return 12
    case .discardForm: return 13
    case .find: return 15
    case .capture: return 16
    case .readCapture: return 17
    case .discardCapture: return 18
    case .readCommandEvents, .cancelCommandEvents: return 19
    }
  }

  /// The code of the one call that carries content, and so has a frame of its own type.
  static let sendCode: UInt16 = 6

  func encode(into body: inout ByteWriter) {
    body.put(code)

    switch self {
    case .postStatus(let level, let text):
      body.put(level.rawValue)
      body.put(string: text, limit: ScriptProtocol.maxStatusBytes)

    case .listWindows, .placeWindow, .removeMenuBarIcon, .adoptGroup:
      break

    case .setMenuBarIcon(let symbol, let tint):
      body.put(string: symbol, limit: ScriptProtocol.maxMenuBarSymbolBytes)
      body.put(optional: tint, limit: ScriptProtocol.maxMenuBarSymbolBytes)

    case .openWindow(let layout), .setMenuBarMenu(let layout):
      let bytes = Data(layout.utf8.prefix(ScriptProtocol.maxLayoutBytes))
      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

    case .zoomPane(let pane), .unzoomPane(let pane):
      body.put(target: pane)

    case .listPanes(let window):
      body.put(string: window, limit: ScriptProtocol.maxIdentityTextBytes)

    case .openPane(let kind, let beside, let axis, let directory, let access):
      body.put(string: kind, limit: ScriptProtocol.maxKindBytes)
      body.put(target: beside)
      body.put(axis?.rawValue ?? 0)
      body.put(optional: directory, limit: ScriptProtocol.maxDirectoryBytes)
      body.put(access.rawValue)

    case .openTab(let pane, let directory):
      body.put(target: pane)
      body.put(optional: directory, limit: ScriptProtocol.maxDirectoryBytes)

    case .openFile(let path, let pane):
      body.put(string: path, limit: ScriptProtocol.maxDirectoryBytes)

      if let pane {
        body.put(UInt8(1))
        body.put(target: pane)
      } else {
        body.put(UInt8(0))
      }

    case .send(let pane, let name, let content):
      body.put(target: pane)
      body.put(string: name, limit: ScriptProtocol.maxFileNameBytes)
      body.put(raw: content)

    case .sendCommand(let pane, let type, let version, let command, let arguments):
      body.put(target: pane)
      body.put(string: type, limit: ScriptProtocol.maxKindBytes)
      body.put(version.major)
      body.put(version.minor)
      body.put(string: command, limit: ScriptProtocol.maxCommandNameBytes)
      let bytes = Data(arguments.utf8.prefix(ScriptProtocol.maxCommandArgumentBytes))

      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

    case .requestLayout(let pane, let layout):
      body.put(target: pane)

      let bytes = Data(layout.utf8.prefix(ScriptProtocol.maxLayoutBytes))

      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

    case .readClipboard:
      break

    case .writeClipboard(let text):
      body.put(string: text, limit: ScriptProtocol.maxClipboardBytes)

    case .openForm(let spec):
      let bytes = Data(spec.utf8.prefix(ScriptProtocol.maxFormBytes))

      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

    case .waitForm(let form), .discardForm(let form):
      body.put(id: form)

    case .find(let query):
      body.put(find: query)

    case .capture(let target, let place):
      body.put(target.rawValue)
      body.put(target: place)

    case .readCapture(let handle, let offset):
      body.put(string: handle, limit: Self.maxHandleBytes)
      body.put(id: offset)

    case .discardCapture(let handle):
      body.put(string: handle, limit: Self.maxHandleBytes)

    case .readCommandEvents(let cursor, let timeout):
      body.put(cursor == nil ? UInt8(0) : UInt8(1))
      body.put(id: cursor ?? 0)
      body.put(timeout)

    case .cancelCommandEvents:
      body.put(UInt8(2))
      body.put(id: 0)
      body.put(UInt32(0))
    }
  }

  /// Public because the helper reads back the call its shim wrote, before it sends the call.
  public static func decode(
    from reader: inout ByteReader, retired: ScriptRetiredNames = .current
  ) throws -> ScriptCall {
    let callTag = try reader.u16()

    switch callTag {
    case 1:
      let levelByte = try reader.u8()

      guard let level = ScriptStatusLevel(rawValue: levelByte) else {
        throw ScriptRetiredNames.unknownValue("a status level", levelByte)
      }

      return .postStatus(
        level: level, text: try reader.string(limit: ScriptProtocol.maxStatusBytes))

    case 2:
      return .listWindows

    case 20:
      return .zoomPane(pane: try reader.target(retired: retired))

    case 21:
      return .unzoomPane(pane: try reader.target(retired: retired))

    case 22:
      return .openWindow(
        layout: try reader.json(limit: ScriptProtocol.maxLayoutBytes, what: "the layout is"))

    case 23:
      return .placeWindow

    case 24:
      return .setMenuBarIcon(
        symbol: try reader.string(limit: ScriptProtocol.maxMenuBarSymbolBytes),
        tint: try reader.optionalString(limit: ScriptProtocol.maxMenuBarSymbolBytes))

    case 25:
      return .removeMenuBarIcon

    case 26:
      return .setMenuBarMenu(
        layout: try reader.json(limit: ScriptProtocol.maxLayoutBytes, what: "the menu is"))

    case 27:
      return .adoptGroup

    case 28:
      let path = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)
      let flag = try reader.u8()

      switch flag {
      case 0: return .openFile(path: path, pane: nil)
      case 1: return .openFile(path: path, pane: try reader.target(retired: retired))
      default: throw ScriptRetiredNames.unknownValue("a pane flag", flag)
      }

    case 14:
      return .listPanes(window: try reader.string(limit: ScriptProtocol.maxIdentityTextBytes))

    case 15:
      return .find(try reader.find())

    case 4:
      let kind = try reader.string(limit: ScriptProtocol.maxKindBytes)
      let beside = try reader.target(retired: retired)
      let axisByte = try reader.u8()

      guard axisByte == 0 || ScriptAxis(rawValue: axisByte) != nil else {
        throw ScriptRetiredNames.unknownValue("a split axis", axisByte)
      }

      let directory = try reader.optionalString(limit: ScriptProtocol.maxDirectoryBytes)
      let accessByte = try reader.u8()

      guard let access = ScriptPaneAccess(rawValue: accessByte) else {
        throw ScriptRetiredNames.unknownValue("a pane access", accessByte)
      }

      return .openPane(
        kind: kind, beside: beside, axis: ScriptAxis(rawValue: axisByte), directory: directory,
        access: access)

    case 5:
      return .openTab(
        pane: try reader.target(retired: retired),
        directory: try reader.optionalString(limit: ScriptProtocol.maxDirectoryBytes))

    case 6:
      let pane = try reader.target(retired: retired)
      let name = try reader.string(limit: ScriptProtocol.maxFileNameBytes)
      // The content is the rest of the body by design. Its size is the field's own bound.
      let content = reader.rest()

      guard content.count <= ScriptProtocol.maxSendBytes else {
        throw WireError.tooLong(declared: content.count, limit: ScriptProtocol.maxSendBytes)
      }

      return .send(pane: pane, name: name, content: content)

    case 7:
      let pane = try reader.target(retired: retired)
      let type = try reader.string(limit: ScriptProtocol.maxKindBytes)
      let major = try reader.u32()
      let minor = try reader.u32()

      guard major <= ScriptProtocol.maxSchemaVersion, minor <= ScriptProtocol.maxSchemaVersion
      else {
        throw WireError.badValue("a schema version is too large")
      }

      let command = try reader.string(limit: ScriptProtocol.maxCommandNameBytes)
      let arguments = try reader.json(
        limit: ScriptProtocol.maxCommandArgumentBytes, what: "the arguments are")

      return .sendCommand(
        pane: pane, appletType: type,
        schemaVersion: ScriptSchemaVersion(major: major, minor: minor), command: command,
        arguments: arguments)

    case 8:
      let pane = try reader.target(retired: retired)
      let layout = try reader.json(limit: ScriptProtocol.maxLayoutBytes, what: "the layout is")

      return .requestLayout(pane: pane, layout: layout)

    case 9:
      return .readClipboard

    case 10:
      return .writeClipboard(text: try reader.string(limit: ScriptProtocol.maxClipboardBytes))

    case 11:
      return .openForm(
        spec: try reader.json(limit: ScriptProtocol.maxFormBytes, what: "the form spec is"))

    case 12:
      return .waitForm(form: try reader.id())

    case 13:
      return .discardForm(form: try reader.id())

    case 16:
      let targetByte = try reader.u8()

      guard let target = ScriptCaptureTarget(rawValue: targetByte) else {
        throw ScriptRetiredNames.unknownValue("a capture target", targetByte)
      }

      return .capture(of: target, place: try reader.target(retired: retired))

    case 17:
      return .readCapture(
        handle: try reader.string(limit: maxHandleBytes), offset: try reader.id())

    case 18:
      return .discardCapture(handle: try reader.string(limit: maxHandleBytes))

    case 19:
      let flag = try reader.u8()
      let cursor = try reader.id()
      let timeout = try reader.u32()

      guard flag <= 2, flag == 1 || cursor == 0 else {
        throw ScriptRetiredNames.unknownValue("a cursor flag", flag)
      }

      if flag == 2 {
        guard timeout == 0 else { throw WireError.badValue("a cancel carries no wait") }

        return .cancelCommandEvents
      }

      guard timeout <= maxCommandEventWait else {
        throw WireError.badValue("a command event wait is at most \(maxCommandEventWait) ms")
      }

      return .readCommandEvents(cursor: flag == 1 ? cursor : nil, timeoutMilliseconds: timeout)

    default:
      throw retired.refusal(callTag: callTag)
    }
  }
}

/// Why a call did not succeed. The kind lets a script tell its own mistake from a refusal.
public enum ScriptFailureKind: UInt8, Sendable, Equatable, CaseIterable {
  /// The call's arguments are not acceptable.
  case badArgument = 1

  /// The app declined the call, such as for a missing window.
  case refused = 2

  /// The app failed while it ran the call.
  case failed = 3

  /// The window, pane, or tab the call names is not open in this launch. It may have closed, or
  /// the reference may come from an earlier launch. The text never names another pane.
  case notFound = 4

  /// The pane runs another applet type than the call names, or does not support the command
  /// schema version it names. Nothing ran.
  case unsupported = 5

  /// The applet command ran, and its reply could not be sent to the script. The command's effect
  /// stands, so the script must not take this for a refusal.
  case replyLost = 6

  /// The app is still working on another call of the same kind from this caller, such as a layout
  /// it is preparing. Nothing ran, and the call may be sent again once the other one is answered.
  case busy = 7

  /// The form ended before the user answered it: the run ended, the program's authority ended, or
  /// the form was discarded. Nothing was submitted.
  case ended = 8

  /// The call's budget is spent, so the app refused it whole and nothing ran. The budget refills
  /// over time, so the call may be sent again later.
  case rateLimited = 9
}

/// The app's answer to one call.
public enum ScriptResult: Equatable, Sendable {
  /// The call ran. The payload is the function's result, which is empty for a function that
  /// returns nothing.
  case ok(Data)

  case failure(ScriptFailureKind, String)
}

/// A run of a controller package, which the bundle's own command asks the app to admit. The command
/// read the package with the invoker's own access, so the app never opens a path the program chose.
///
/// The begin names no path. It announces the bytes that follow in chunks, in this order: the
/// descriptor, the signature when there is one, a table of each listed file's path and byte count,
/// and then each listed file in the table's order. The descriptor is too large for a control frame,
/// so it rides the stream. The app reads no chunk until it has authenticated the peer, refuses on
/// the descriptor and the table before it accepts a file's bytes, and hashes each file as it
/// arrives against the digest the descriptor lists. A digest from the command would be a claim the
/// app cannot check, so none is sent.
public struct ControllerBegin: Equatable, Sendable {
  public enum Entry: UInt8, Sendable, Equatable, CaseIterable {
    /// The command runs the package's Janet entry in its own VM, once the app admits it.
    case janet = 1

    /// The command execs the package's native entry from the app's snapshot.
    case native = 2
  }

  /// The most capabilities one run may ask for, and the longest name of one.
  public static let maxCapabilities = 32
  public static let maxCapabilityBytes = 32

  public let entry: Entry

  /// The Janet capabilities the user granted the run with `--allow`. Each must be one the
  /// descriptor declares.
  public let capabilities: [String]

  /// How many bytes of `controller.json` come first. The app refuses a count over its cap before
  /// it reads any.
  public let descriptorBytes: Int

  /// How many bytes of signature follow the descriptor, or nil when the package has none. A
  /// present signature of no bytes is still present, and the app refuses it.
  public let signatureBytes: Int?

  /// How many bytes of the table of listed files come after the signature.
  public let countsBytes: Int

  public init(
    entry: Entry, capabilities: [String] = [], descriptorBytes: Int, signatureBytes: Int? = nil,
    countsBytes: Int
  ) {
    self.entry = entry
    self.capabilities = capabilities
    self.descriptorBytes = descriptorBytes
    self.signatureBytes = signatureBytes
    self.countsBytes = countsBytes
  }
}

/// A run of a declared script file, which the bundle's own command asks the app to admit. The
/// command read the file with the invoker's own access, so the app never opens a path the program
/// chose. The begin announces what follows: the script's bytes arrive in `chunk` messages right
/// after it, exactly `byteCount` of them, and the declaration comes after the last chunk.
///
/// The begin carries what the app cannot get from the bytes alone. That is the file's name for the
/// review, the sidecar signature the command read beside it, and the capabilities the user granted.
/// The app hashes the bytes it receives and verifies the signature over them. A digest or a
/// verified flag from the command would be a claim the app cannot check, so none is sent.
public struct FileBegin: Equatable, Sendable {
  /// The file's absolute path, with every link resolved by the command. The app opens nothing at
  /// it. A review shows it as the program's claim, and an approval of a file with no ID of its own
  /// is grouped by it.
  public let path: String

  /// The file's last path component, which titles the review when the declaration names none.
  public let name: String

  /// How many bytes follow in chunks. The app refuses a count over its cap before it reads any.
  public let byteCount: Int

  /// The bytes of the `.sig` beside the file, or nil when there is none. A present signature of no
  /// bytes is still present, and the app refuses it.
  public let signature: Data?

  /// The Janet capabilities the user granted the run with `--allow`. Each must be one the
  /// declaration lists.
  public let capabilities: [String]

  public init(
    path: String, name: String, byteCount: Int, signature: Data? = nil,
    capabilities: [String] = []
  ) {
    self.path = path
    self.name = name
    self.byteCount = byteCount
    self.signature = signature
    self.capabilities = capabilities
  }
}

/// A run of a script file that declares nothing, which the bundle's own command asks the app to
/// admit. The command runs the file itself, so only a name and the `--allow` capabilities go to
/// the app. Nothing runs until the app answers.
public struct UndeclaredBegin: Equatable, Sendable {
  /// The script's file name, which labels its messages and its review.
  public let name: String

  /// The Janet capabilities the user granted the run with `--allow`. Nothing declares them, so the
  /// review only lists them.
  public let capabilities: [String]

  public init(name: String, capabilities: [String] = []) {
    self.name = name
    self.capabilities = capabilities
  }
}

/// A `uniterm open` command, which asks the app to route files to panes. It carries absolute paths
/// and nothing else. The command resolves a relative argument against its own working directory
/// first, and never looks at a target, so the app sees only the names the user typed.
///
/// A path is never cut to fit, since a cut path names another file. The command refuses a path or a
/// count that does not fit, and the reader refuses a frame that holds one.
public struct OpenBegin: Equatable, Sendable {
  /// The most paths one command may name.
  public static let maxPaths = 256

  /// The most bytes all the paths of one command may hold together. It leaves room in the control
  /// frame for the count and each path's length.
  public static let maxPathBytes = 48 * 1024

  public let paths: [String]

  public init(paths: [String]) {
    self.paths = paths
  }

  /// Why a list of paths cannot be sent, or nil when it can. Each path must be absolute, hold no
  /// NUL, and fit the path limit. The list must not be empty.
  public static func problem(with paths: [String]) -> String? {
    guard !paths.isEmpty else { return "no path was given" }

    guard paths.count <= maxPaths else {
      return "\(paths.count) paths is more than the \(maxPaths) one command may open"
    }

    var total = 0

    for path in paths {
      guard PathNames.isAbsolute(path) else { return "a path is not absolute" }

      guard !path.utf8.contains(0) else { return "a path holds a NUL byte" }

      guard path.utf8.count <= ScriptProtocol.maxDirectoryBytes else {
        return "a path is longer than \(ScriptProtocol.maxDirectoryBytes) bytes"
      }

      total += path.utf8.count
    }

    guard total <= maxPathBytes else {
      return "the paths hold more than \(maxPathBytes) bytes together"
    }

    return nil
  }
}

/// A PDF input's page count and the first outline title of each page that has one. The helper that
/// read the PDF made it, so every rule is checked where an index is made and where one is read.
///
/// The count is 1 through `ScriptProtocol.maxInputPages`. The titles number no more than the count,
/// name pages in strictly ascending order inside it, hold no title past the title cap, and together
/// stay inside the outline budget.
public struct ScriptInputIndex: Equatable, Sendable {
  public struct Title: Equatable, Sendable {
    public let page: Int
    public let title: String

    public init(page: Int, title: String) {
      self.page = page
      self.title = title
    }
  }

  public let pageCount: Int
  public let titles: [Title]

  public init(pageCount: Int, titles: [Title]) throws {
    guard pageCount >= 1, pageCount <= ScriptProtocol.maxInputPages else {
      throw WireError.badValue("a page count outside 1 to \(ScriptProtocol.maxInputPages)")
    }

    guard titles.count <= pageCount else {
      throw WireError.badValue("more outline titles than pages")
    }

    var last = 0
    var budget = 0

    for entry in titles {
      guard entry.page > last, entry.page <= pageCount else {
        throw WireError.badValue("an outline title out of page order or range")
      }

      let bytes = entry.title.utf8.count

      guard bytes <= ScriptProtocol.maxInputTitleBytes else {
        throw WireError.tooLong(declared: bytes, limit: ScriptProtocol.maxInputTitleBytes)
      }

      budget += bytes + ScriptProtocol.inputTitleOverhead
      last = entry.page
    }

    guard budget <= ScriptProtocol.maxInputOutlineBytes else {
      throw WireError.tooLong(declared: budget, limit: ScriptProtocol.maxInputOutlineBytes)
    }

    self.pageCount = pageCount
    self.titles = titles
  }
}

/// The folder of a script's input file, as the command named it and as it leads.
public struct SentInputFolder: Sendable, Equatable {
  /// The folder as the user named it, made absolute, with its links unresolved. It is what an
  /// approval names.
  public let written: String

  /// The canonical folder of the file the command read.
  public let canonical: String

  public init(written: String, canonical: String) {
    self.written = written
    self.canonical = canonical
  }
}

/// A message from a script helper. The app validates each one and trusts none of them.
public enum ScriptHelperMessage: Equatable, Sendable {
  case hello(version: UInt16)

  /// Names the script, or the REPL, that the connection serves. The name labels the script's
  /// messages in the status bar.
  case begin(name: String)

  /// A host function call. The reply carries the same request ID.
  case request(id: UInt32, call: ScriptCall)

  /// A REPL helper presents its single-use token. It comes after the hello and the identity, in
  /// place of `begin`, and names the REPL pane the connection serves.
  case attach(token: Data)

  /// The code directory hash of the bundled command that sent it. The bundled command and its REPL
  /// send it right after the hello, and before `begin`, `attach`, or any other declaration. The
  /// app refuses the other order by name. The app compares the hash with the one it kept for its
  /// own command at launch. A program built against this library on its own sends none, and the
  /// app admits it as before. The message keeps one form in every version.
  case identity(codeDirectoryHash: Data)

  /// A line the user entered in the REPL, reported before it is evaluated. The app keeps its own
  /// copy of the history from these.
  case replLine(String)

  /// Whether the REPL is evaluating a form now. The app asks it before it closes the pane.
  case replEvaluating(Bool)

  /// The answer to the app's ping. The helper's watchdog thread sends it, never the VM thread, so
  /// a busy VM still answers.
  case pong(UInt32)

  /// The helper's allocator is about to end the process for passing its memory cap. The helper
  /// writes this frame itself, in one write, before it exits.
  case memoryLimit

  /// Declares the connection a controller run, in place of `begin`. The package's bytes arrive in
  /// `chunk` messages right after it. The app answers with `controllerAdmitted` or
  /// `controllerRefused`, and no call is answered before that.
  case controllerBegin(ControllerBegin)

  /// Declares the connection a run of a declared script file, in place of `begin`. The script's
  /// bytes follow in chunks, then the declaration. The app answers with `fileRunAdmitted` or
  /// `controllerRefused`, and no call is answered before the run is admitted.
  case fileBegin(FileBegin)

  /// The next bytes of the stream a begin announced. The app reads a chunk only after it has
  /// authenticated the peer, and only up to the count the begin gave. A chunk is never empty.
  ///
  /// A chunk carries no name or position, so what the bytes are comes from the begin that
  /// announced them. A begin that announces several parts, such as a package's descriptor and its
  /// files, gives each part's byte count, and the parts are cut from the stream in that order. A
  /// chunk never spans two parts. A package's own table says the count of each of its files.
  case chunk(Data)

  /// What the file's first form declares, read by the command from the bytes it sent and converted
  /// to the descriptor's permission structure as JSON text. It follows the last chunk, and only
  /// once.
  ///
  /// `inputFolder` names the folder of the input file the command read, for a file that declares
  /// one. It is nil for a file that declares none. The text of the input file never crosses. A
  /// folder too long for the frame is sent as an empty one, which the app refuses, since a folder
  /// that was cut would name another folder.
  case fileDeclaration(String, inputFolder: SentInputFolder?)

  /// Hands over the input file of a PDF run, which is the one descriptor that travels beside this
  /// message. It follows the declaration and the app's admission, once, and only for a run whose
  /// declaration takes an input file. The body is empty, and the command reads no byte of the file.
  /// The app answers with `inputIndex`, or with `controllerRefused` and ends the run.
  case inputDescriptor

  /// Declares the connection a run of a script file that declares nothing, in place of `begin`.
  /// The app answers with `undeclaredAdmitted` or `controllerRefused`, and may first say the run
  /// waits for review. No call is answered before the run is admitted.
  case undeclaredBegin(UndeclaredBegin)

  /// Declares the connection a `uniterm open` command, in place of `begin`. The app answers with
  /// `openDone`, `openRateLimited`, or `controllerRefused`, and may first say the request waits for
  /// the user. The connection makes no call.
  case openBegin(OpenBegin)

  /// Declares the connection a question-only session, in place of `begin`. The command runs no
  /// script code, so the session may make only the three form calls. The app answers with
  /// `questionOnlyAdmitted` or `controllerRefused`, and no call is answered before that.
  case questionBegin

  /// Declares the connection a program that talks to the socket directly, in place of `begin`. It
  /// carries the program's name and the permissions it wants, as the JSON text a script file's
  /// declaration takes. The app holds the program's calls until the user answers, and refuses the
  /// connection by name when the user denies it. A direct client in no uniterm tab must send this
  /// first. The bundled command never does.
  case directDeclaration(String)

  /// The frame type of the one call that carries content.
  static let sendType: UInt8 = 4

  /// The frame type of a file's declaration. Tag 18 named one folder for the input file, and is
  /// retired.
  static let fileDeclarationType: UInt8 = 23

  /// The frame type of a chunk.
  static let chunkType: UInt8 = 20

  /// The frame type of a controller begin. Tag 10 named a package path for the app to read, and is
  /// retired.
  static let controllerBeginType: UInt8 = 21

  /// Whether the message tells the app what the connection is: a script, a REPL, a controller run,
  /// a file, an open, or a question session. The identity message must come before one.
  public var declaresRole: Bool {
    switch self {
    case .begin, .attach, .controllerBegin, .fileBegin, .undeclaredBegin, .openBegin,
      .questionBegin, .directDeclaration:
      return true

    default:
      return false
    }
  }

  /// Whether the message is a REPL's token, which the app answers with `attachRefused`.
  public var isAttach: Bool {
    if case .attach = self { return true }

    return false
  }

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .begin: return 2
    case .request(_, let call):
      if case .send = call { return Self.sendType }

      return 3
    case .attach: return 5
    case .replLine: return 6
    case .replEvaluating: return 7
    case .pong: return 8
    case .memoryLimit: return 9
    case .controllerBegin: return Self.controllerBeginType
    case .fileBegin: return 19
    case .chunk: return Self.chunkType
    case .fileDeclaration: return ScriptHelperMessage.fileDeclarationType
    case .undeclaredBegin: return 13
    case .openBegin: return 14
    case .questionBegin: return 15
    case .identity: return 16
    case .directDeclaration: return 17
    case .inputDescriptor: return 22
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version): body.put(version)

    case .begin(let name): body.put(string: name, limit: ScriptProtocol.maxNameBytes)

    case .pong(let nonce): body.put(nonce)

    case .memoryLimit, .questionBegin, .inputDescriptor: break

    case .controllerBegin(let begin):
      body.put(begin.entry.rawValue)
      body.put(capabilities: begin.capabilities)
      body.put(UInt32(clamping: begin.descriptorBytes))

      if let signature = begin.signatureBytes {
        body.put(UInt8(1))
        body.put(UInt32(clamping: signature))
      } else {
        body.put(UInt8(0))
      }

      body.put(UInt32(clamping: begin.countsBytes))

    case .fileBegin(let begin):
      body.put(string: begin.path, limit: ScriptProtocol.maxDirectoryBytes)
      body.put(string: begin.name, limit: ScriptProtocol.maxFileNameBytes)
      body.put(UInt32(clamping: begin.byteCount))

      // A signature too long for its field is written as it stands, and the reader refuses it, so
      // the app never verifies a cut signature.
      if let signature = begin.signature {
        body.put(UInt8(1))
        body.put(UInt16(clamping: signature.count))
        body.put(raw: signature.prefix(Int(UInt16.max)))
      } else {
        body.put(UInt8(0))
      }

      body.put(capabilities: begin.capabilities)

    case .chunk(let bytes): body.put(raw: bytes)

    case .fileDeclaration(let json, let folder):
      let bytes = Data(json.utf8.prefix(ScriptProtocol.maxDeclarationBytes))

      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

      if let folder {
        let paths = [folder.written, folder.canonical].map { Data($0.utf8) }
        let fits = paths.allSatisfy { $0.count <= ScriptProtocol.maxDirectoryBytes }

        body.put(UInt8(1))

        // Both paths or neither, so the app never reads one of them as the other.
        for path in paths {
          body.put(UInt16(fits ? path.count : 0))
          body.put(raw: fits ? path : Data())
        }
      } else {
        body.put(UInt8(0))
      }

    case .directDeclaration(let json):
      let bytes = Data(json.utf8.prefix(ScriptProtocol.maxDeclarationBytes))

      body.put(UInt32(bytes.count))
      body.put(raw: bytes)

    case .undeclaredBegin(let begin):
      body.put(string: begin.name, limit: ScriptProtocol.maxNameBytes)
      body.put(capabilities: begin.capabilities)

    case .openBegin(let begin):
      // Nothing is cut or dropped. A list or a path that does not fit makes a frame the reader
      // refuses, so the app never opens a different set of files than the user named.
      body.put(UInt16(clamping: begin.paths.count))

      for path in begin.paths {
        let bytes = Data(path.utf8)
        let fits = bytes.count <= ScriptProtocol.maxDirectoryBytes

        body.put(UInt16(fits ? bytes.count : 0))
        body.put(raw: fits ? bytes : Data())
      }

    case .attach(let token): body.put(raw: token)

    case .identity(let hash):
      body.put(UInt8(min(hash.count, ScriptProtocol.maxIdentityBytes)))
      body.put(raw: hash.prefix(ScriptProtocol.maxIdentityBytes))

    case .replLine(let text): body.put(string: text, limit: ScriptProtocol.maxReplLineBytes)

    case .replEvaluating(let running): body.put(running ? UInt8(1) : UInt8(0))

    case .request(let id, let call):
      body.put(id)
      call.encode(into: &body)
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  /// The most body bytes a message of `type` may declare.
  public static func bodyLimit(type: UInt8) -> Int {
    switch type {
    case sendType: return ScriptProtocol.maxSendBytes + ScriptProtocol.maxControlBody
    case chunkType: return ScriptProtocol.maxChunkBytes
    default: return ScriptProtocol.maxControlBody
    }
  }

  /// Decodes one frame. A tag this build does not know, a value it does not know, and bytes after
  /// a message's last field are refused by name. `retired` is only a test's to change.
  public static func decode(
    type: UInt8, body: Data, retired: ScriptRetiredNames = .current
  ) throws -> ScriptHelperMessage {
    do {
      return try decodeKnown(type: type, body: body, retired: retired)
    } catch WireError.trailingBytes {
      throw ScriptRetiredNames.trailingBytes(in: name(ofType: type), from: .helper)
    }
  }

  /// What a frame type is called in an error. A type this build does not know is only a number.
  static func name(ofType type: UInt8) -> String {
    switch type {
    case 1: return "hello"
    case 2: return "begin"
    case 3, sendType: return "call"
    case 5: return "attach"
    case 6: return "REPL line"
    case 7: return "REPL evaluating"
    case 8: return "pong"
    case 9: return "memory limit"
    case controllerBeginType: return "controller begin"
    case 19: return "file begin"
    case chunkType: return "chunk"
    case fileDeclarationType: return "file declaration"
    case 13: return "undeclared begin"
    case 14: return "open begin"
    case 15: return "question begin"
    case 16: return "identity"
    case 17: return "declaration"
    case 22: return "input descriptor"
    default: return "tag \(type)"
    }
  }

  private static func decodeKnown(
    type: UInt8, body: Data, retired: ScriptRetiredNames
  ) throws -> ScriptHelperMessage {
    var reader = ByteReader(body)
    let message: ScriptHelperMessage

    switch type {
    case 1:
      let version = try reader.u16()

      // A hello of another version is not read past its version field. It may hold fields this
      // build does not know, and the refusal names the versions instead.
      guard version == ScriptProtocol.version else { return .hello(version: version) }

      message = .hello(version: version)

    case 2: message = .begin(name: try reader.string(limit: ScriptProtocol.maxNameBytes))

    case 3, sendType:
      let id = try reader.u32()
      let call = try ScriptCall.decode(from: &reader, retired: retired)

      var isSend = false

      if case .send = call { isSend = true }

      guard isSend == (type == sendType) else {
        throw WireError.badValue("a call is in a frame of the wrong type")
      }

      message = .request(id: id, call: call)

    case 5:
      message = .attach(token: try reader.bytes(count: ScriptProtocol.tokenBytes))

    case 6: message = .replLine(try reader.string(limit: ScriptProtocol.maxReplLineBytes))

    case 7:
      switch try reader.u8() {
      case 0: message = .replEvaluating(false)
      case 1: message = .replEvaluating(true)
      default: throw WireError.badValue("an evaluating flag is not 0 or 1")
      }

    case 8: message = .pong(try reader.u32())

    case 9: message = .memoryLimit

    case controllerBeginType:
      let entryByte = try reader.u8()

      guard let entry = ControllerBegin.Entry(rawValue: entryByte) else {
        throw ScriptRetiredNames.unknownValue("a controller entry kind", entryByte)
      }

      let capabilities = try reader.capabilities()
      let descriptor = Int(try reader.u32())
      let signature: Int?

      switch try reader.u8() {
      case 0: signature = nil
      case 1: signature = Int(try reader.u32())
      case let other: throw ScriptRetiredNames.unknownValue("a signature flag", other)
      }

      let counts = Int(try reader.u32())

      message = .controllerBegin(
        ControllerBegin(
          entry: entry, capabilities: capabilities, descriptorBytes: descriptor,
          signatureBytes: signature, countsBytes: counts))

    case 19:
      let path = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)
      let name = try reader.string(limit: ScriptProtocol.maxFileNameBytes)
      let count = Int(try reader.u32())
      let signature: Data?

      switch try reader.u8() {
      case 0:
        signature = nil

      case 1:
        let length = Int(try reader.u16())

        guard length <= ScriptProtocol.maxSignatureBytes else {
          throw WireError.tooLong(declared: length, limit: ScriptProtocol.maxSignatureBytes)
        }

        signature = try reader.bytes(count: length)

      case let other:
        throw ScriptRetiredNames.unknownValue("a signature flag", other)
      }

      let capabilities = try reader.capabilities()

      message = .fileBegin(
        FileBegin(
          path: path, name: name, byteCount: count, signature: signature,
          capabilities: capabilities))

    case chunkType:
      let bytes = reader.rest()

      guard !bytes.isEmpty, bytes.count <= ScriptProtocol.maxChunkBytes else {
        throw WireError.badValue("a chunk is not 1 to \(ScriptProtocol.maxChunkBytes) bytes")
      }

      message = .chunk(bytes)

    case ScriptHelperMessage.fileDeclarationType:
      let json = try reader.json(
        limit: ScriptProtocol.maxDeclarationBytes, what: "the declaration is")

      switch try reader.u8() {
      case 0:
        message = .fileDeclaration(json, inputFolder: nil)

      case 1:
        let written = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)
        let canonical = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)

        message = .fileDeclaration(
          json, inputFolder: SentInputFolder(written: written, canonical: canonical))

      case let other:
        throw ScriptRetiredNames.unknownValue("an input folder flag", other)
      }

    case 13:
      let name = try reader.string(limit: ScriptProtocol.maxNameBytes)
      let capabilities = try reader.capabilities()

      message = .undeclaredBegin(UndeclaredBegin(name: name, capabilities: capabilities))

    case 14:
      let count = Int(try reader.u16())

      guard count <= OpenBegin.maxPaths else {
        throw WireError.tooLong(declared: count, limit: OpenBegin.maxPaths)
      }

      var paths: [String] = []
      var total = 0

      for _ in 0..<count {
        let path = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)

        total += path.utf8.count

        guard total <= OpenBegin.maxPathBytes else {
          throw WireError.tooLong(declared: total, limit: OpenBegin.maxPathBytes)
        }

        paths.append(path)
      }

      if let problem = OpenBegin.problem(with: paths) {
        throw WireError.badValue("an open begin is not acceptable: \(problem)")
      }

      message = .openBegin(OpenBegin(paths: paths))

    case 15: message = .questionBegin

    case 22: message = .inputDescriptor

    case 16:
      let count = Int(try reader.u8())

      guard (1...ScriptProtocol.maxIdentityBytes).contains(count) else {
        throw WireError.badValue(
          "a code identity is not 1 to \(ScriptProtocol.maxIdentityBytes) bytes")
      }

      message = .identity(codeDirectoryHash: try reader.bytes(count: count))

    case 17:
      message = .directDeclaration(
        try reader.json(limit: ScriptProtocol.maxDeclarationBytes, what: "the declaration is"))

    default: throw retired.refusal(messageTag: type, from: .helper)
    }

    try reader.finished()

    return message
  }

  /// What the app checks of the helper's hello.
  public static func validateHello(_ message: ScriptHelperMessage) throws {
    guard case .hello(let version) = message else {
      throw WireError.badValue("the helper did not start with a hello")
    }

    guard version == ScriptProtocol.version else {
      throw WireError.versionMismatch(found: version, expected: ScriptProtocol.version)
    }
  }
}

/// A message from the app. The helper validates each one.
public enum ScriptAppMessage: Equatable, Sendable {
  case hello(version: UInt16)

  case reply(id: UInt32, result: ScriptResult)

  /// The app turned a REPL's token away. The text says why, and the helper shows it and ends.
  case attachRefused(String)

  /// Lines of history for the REPL's line editor to recall, oldest first. The helper never
  /// evaluates them. The last message of a history has `final` set, and an empty history is one
  /// empty message with it set, so the helper always knows the app accepted its token.
  case history(lines: [String], final: Bool)

  /// A liveness probe. The helper's watchdog thread answers with a pong that carries the same
  /// nonce, whatever the VM thread is doing.
  case ping(UInt32)

  /// The user asked to stop what the helper is running. The watchdog thread carries it out by
  /// signalling the VM thread, which interrupts the form the way Ctrl-C does. It changes nothing
  /// when no form is running.
  case stop

  /// The app verified the controller and admitted the run. `version` is the SHA-256 of the
  /// descriptor the app received, which the command checks against the descriptor it sent.
  /// `snapshot` is the folder of the run's private copy, and only a native entry has one, since it
  /// must run from disk. A Janet entry runs from the bytes the command already holds, and the app
  /// writes nothing for it.
  case controllerAdmitted(snapshot: String?, version: Data)

  /// The app refused the run. The text says why, and the command shows it and runs nothing.
  case controllerRefused(String)

  /// The run waits for the user's review of its requested powers. The command shows the text and
  /// keeps waiting for the admission or the refusal. It may come once, before either.
  case controllerReviewing(String)

  /// The app verified a script file and admitted its run. The command runs the bytes it sent and
  /// read nowhere again. The message names no path and no digest, since the app made no copy.
  case fileRunAdmitted

  /// The app admitted a script file that declares nothing. The command runs it now.
  case undeclaredAdmitted

  /// The app took a `uniterm open` request. It says nothing about the files: a file that is
  /// missing, one no applet opens, and one that opened all get this same reply, and it carries no
  /// content. Whatever went wrong shows only in the app's own status message. A request the user
  /// did not allow gets `controllerRefused` instead.
  case openDone

  /// The app took no part of a `uniterm open` request, because the session's allowance to open
  /// files has no opening turn left. Nothing was queued. The text says that the budget refills over
  /// time, and names the form that opens many paths in one command.
  case openRateLimited(String)

  /// The app authenticated the command and admitted its question-only session. The command may
  /// make form calls now.
  case questionOnlyAdmitted

  /// The app's answer to `inputDescriptor`: the PDF's page count and outline titles, as the
  /// sandboxed document helper read them. A PDF that could not be read gets `controllerRefused`.
  case inputIndex(ScriptInputIndex)

  var wireType: UInt8 {
    switch self {
    case .hello: return 1
    case .inputIndex: return 17
    case .reply: return 2
    case .attachRefused: return 3
    case .history: return 4
    case .ping: return 5
    case .stop: return 6
    case .controllerAdmitted: return 15
    case .controllerRefused: return 8
    case .controllerReviewing: return 9
    case .fileRunAdmitted: return 14
    case .undeclaredAdmitted: return 11
    case .openDone: return 12
    case .openRateLimited: return 16
    case .questionOnlyAdmitted: return 13
    }
  }

  public func frame() -> Data {
    var body = ByteWriter()

    switch self {
    case .hello(let version): body.put(version)

    case .reply(let id, let result):
      body.put(id)

      switch result {
      case .ok(let payload):
        body.put(UInt8(0))
        body.put(raw: payload)

      case .failure(let kind, let text):
        body.put(kind.rawValue)
        body.put(string: text, limit: ScriptProtocol.maxFailureBytes)
      }

    case .attachRefused(let text):
      body.put(string: text, limit: ScriptProtocol.maxFailureBytes)

    case .ping(let nonce): body.put(nonce)

    case .inputIndex(let index):
      body.put(UInt32(clamping: index.pageCount))
      body.put(UInt32(clamping: index.titles.count))

      for entry in index.titles {
        body.put(UInt32(clamping: entry.page))
        body.put(string: entry.title, limit: ScriptProtocol.maxInputTitleBytes)
      }

    case .stop, .undeclaredAdmitted, .openDone, .questionOnlyAdmitted, .fileRunAdmitted: break

    case .controllerAdmitted(let snapshot, let version):
      if let snapshot {
        body.put(UInt8(1))
        body.put(string: snapshot, limit: ScriptProtocol.maxDirectoryBytes)
      } else {
        body.put(UInt8(0))
      }

      body.put(raw: version.prefix(ScriptProtocol.versionDigestBytes))

    case .controllerRefused(let text), .controllerReviewing(let text), .openRateLimited(let text):
      body.put(string: text, limit: ScriptProtocol.maxFailureBytes)

    case .history(let lines, let final):
      body.put(final ? UInt8(1) : UInt8(0))
      body.put(UInt16(min(lines.count, ScriptProtocol.historyLinesPerMessage)))

      for line in lines.prefix(ScriptProtocol.historyLinesPerMessage) {
        body.put(string: line, limit: ScriptProtocol.maxReplLineBytes)
      }
    }

    return FrameHeader.frame(type: wireType, body: body.bytes)
  }

  public static func bodyLimit(type: UInt8) -> Int {
    ScriptProtocol.maxControlBody
  }

  /// Decodes one frame. A tag this build does not know, a value it does not know, and bytes after
  /// a message's last field are refused by name. `retired` is only a test's to change.
  public static func decode(
    type: UInt8, body: Data, retired: ScriptRetiredNames = .current
  ) throws -> ScriptAppMessage {
    do {
      return try decodeKnown(type: type, body: body, retired: retired)
    } catch WireError.trailingBytes {
      throw ScriptRetiredNames.trailingBytes(in: name(ofType: type), from: .app)
    }
  }

  /// What a frame type is called in an error. A type this build does not know is only a number.
  static func name(ofType type: UInt8) -> String {
    switch type {
    case 1: return "hello"
    case 2: return "reply"
    case 3: return "attach refused"
    case 4: return "history"
    case 5: return "ping"
    case 6: return "stop"
    case 15: return "controller admitted"
    case 8: return "controller refused"
    case 9: return "controller reviewing"
    case 14: return "file run admitted"
    case 11: return "undeclared admitted"
    case 12: return "open done"
    case 16: return "open rate-limited"
    case 13: return "question-only admitted"
    case 17: return "input index"
    default: return "tag \(type)"
    }
  }

  private static func decodeKnown(
    type: UInt8, body: Data, retired: ScriptRetiredNames
  ) throws -> ScriptAppMessage {
    var reader = ByteReader(body)

    switch type {
    case 1:
      let version = try reader.u16()

      // A hello of another version is not read past its version field. It may hold fields this
      // build does not know, and the refusal names the versions instead.
      if version == ScriptProtocol.version { try reader.finished() }

      return .hello(version: version)

    case 2:
      let id = try reader.u32()
      let status = try reader.u8()

      if status == 0 {
        // The payload is the rest of the body by design. The call's own decoder reads it strictly.
        return .reply(id: id, result: .ok(reader.rest()))
      }

      guard let kind = ScriptFailureKind(rawValue: status) else {
        throw ScriptRetiredNames.unknownValue("a failure kind", status, from: .app)
      }

      let text = try reader.string(limit: ScriptProtocol.maxFailureBytes)
      try reader.finished()

      return .reply(id: id, result: .failure(kind, text))

    case 3:
      let text = try reader.string(limit: ScriptProtocol.maxFailureBytes)
      try reader.finished()

      return .attachRefused(text)

    case 4:
      let final: Bool

      switch try reader.u8() {
      case 0: final = false
      case 1: final = true
      default: throw WireError.badValue("a history flag is not 0 or 1")
      }

      let count = Int(try reader.u16())

      guard count <= ScriptProtocol.historyLinesPerMessage else {
        throw WireError.tooLong(declared: count, limit: ScriptProtocol.historyLinesPerMessage)
      }

      var lines: [String] = []

      for _ in 0..<count {
        lines.append(try reader.string(limit: ScriptProtocol.maxReplLineBytes))
      }

      try reader.finished()

      return .history(lines: lines, final: final)

    case 5:
      let nonce = try reader.u32()
      try reader.finished()

      return .ping(nonce)

    case 6:
      try reader.finished()

      return .stop

    case 15:
      let snapshot: String?

      switch try reader.u8() {
      case 0: snapshot = nil
      case 1: snapshot = try reader.string(limit: ScriptProtocol.maxDirectoryBytes)
      case let other: throw ScriptRetiredNames.unknownValue("a snapshot flag", other, from: .app)
      }

      let version = try reader.bytes(count: ScriptProtocol.versionDigestBytes)
      try reader.finished()

      return .controllerAdmitted(snapshot: snapshot, version: version)

    case 8:
      let text = try reader.string(limit: ScriptProtocol.maxFailureBytes)
      try reader.finished()

      return .controllerRefused(text)

    case 9:
      let text = try reader.string(limit: ScriptProtocol.maxFailureBytes)
      try reader.finished()

      return .controllerReviewing(text)

    case 16:
      let text = try reader.string(limit: ScriptProtocol.maxFailureBytes)
      try reader.finished()

      return .openRateLimited(text)

    case 14:
      try reader.finished()

      return .fileRunAdmitted

    case 11:
      try reader.finished()

      return .undeclaredAdmitted

    case 12:
      try reader.finished()

      return .openDone

    case 13:
      try reader.finished()

      return .questionOnlyAdmitted

    case 17:
      let pageCount = Int(try reader.u32())
      let count = Int(try reader.u32())

      guard count <= ScriptProtocol.maxInputPages else {
        throw WireError.tooLong(declared: count, limit: ScriptProtocol.maxInputPages)
      }

      var titles: [ScriptInputIndex.Title] = []

      for _ in 0..<count {
        let page = Int(try reader.u32())
        let title = try reader.string(limit: ScriptProtocol.maxInputTitleBytes)

        titles.append(ScriptInputIndex.Title(page: page, title: title))
      }

      try reader.finished()

      return .inputIndex(try ScriptInputIndex(pageCount: pageCount, titles: titles))

    default:
      throw retired.refusal(messageTag: type, from: .app)
    }
  }

  /// What the helper checks of the app's hello.
  public static func validateHello(_ message: ScriptAppMessage) throws {
    guard case .hello(let version) = message else {
      throw WireError.badValue("the app did not start with a hello")
    }

    guard version == ScriptProtocol.version else {
      throw WireError.versionMismatch(found: version, expected: ScriptProtocol.version)
    }
  }
}
