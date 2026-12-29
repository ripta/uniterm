import ControllerPackage
import Darwin
import Foundation
import LookupWire
import ScriptWire

/// Why the listener turned a peer away.
public enum ScriptRefusal: Sendable, Equatable {
  /// The peer runs as another user.
  case otherUser(uid: uid_t)

  /// The peer's protocol version is not this app's. The user is told to rebuild the program or
  /// update uniterm, and never to relaunch, since a relaunch cannot change either.
  case versionMismatch(found: UInt16)

  /// The bundled command's code identity did not match, or a command that should have sent one did
  /// not. The text says which command to run, or to relaunch uniterm. The command is not the one
  /// this running app started with.
  case commandIdentity(String)

  /// The peer sent bytes the protocol does not allow, or none in time.
  case protocolViolation(String)

  /// A REPL presented a token the app did not issue, or one it had already accepted.
  case replTokenRefused

  /// The app already serves as many peers as it allows.
  case tooManyConnections

  /// The peer stopped reading replies, so the app ended the connection.
  case peerNotReading

  /// A program that already has a script or a REPL connected tried to begin another. A command
  /// opens its session before any script code runs, so a second one comes from script code.
  case secondSession

  /// The bundled command opened a session with the plain begin. It sends an undeclared begin for a
  /// file that declares nothing, so a plain begin from it comes from script code.
  case plainBeginFromCommand

  /// The bundled command sent the declaration meant for programs that talk to the socket
  /// directly. The command says what it runs with its own begins.
  case declarationFromCommand

  /// What the user is told.
  public var text: String {
    switch self {
    case .otherUser(let uid):
      return "A program run by another user (\(uid)) tried to script uniterm."
    case .versionMismatch(let found):
      return ScriptProtocol.versionMismatchText(program: found, uniterm: ScriptProtocol.version)
    case .commandIdentity(let text): return text
    case .protocolViolation(let detail): return "A script connection broke the protocol: \(detail)"
    case .replTokenRefused:
      return "A REPL presented a token that uniterm did not issue, or had already accepted."
    case .tooManyConnections: return "Too many scripts are connected to uniterm."
    case .peerNotReading: return "A script stopped reading uniterm's replies and was disconnected."
    case .secondSession:
      return "A program that already has a script or a REPL connected tried to begin another."
    case .declarationFromCommand:
      return
        "The uniterm command sent the declaration for a program that talks to the socket "
        + "directly, so the session was refused."
    case .plainBeginFromCommand:
      return
        "The uniterm command opened a script session without saying whether its file declares "
        + "powers, so the session was refused."
    }
  }
}

/// The bytes of a declared script file as the app received them. The version is the SHA-256 the
/// listener took over every byte, and never a digest the command claimed.
public struct ReceivedFile: Sendable, Equatable {
  /// The SHA-256 of the whole file.
  public let version: Data

  /// The bytes, kept only when the file came with a signature to verify over them.
  public let bytes: Data?

  public init(version: Data, bytes: Data?) {
    self.version = version
    self.bytes = bytes
  }
}

/// The input file's descriptor of a PDF run, as the command passed it. It owns the descriptor and
/// closes it when the last reference goes, so every path that drops the event, the run, or the
/// connection closes it. The app only reads the descriptor's status. The sandboxed document helper
/// is the one that reads the bytes.
public final class ScriptInputDescriptor: @unchecked Sendable {
  private let lock = NSLock()

  /// Closed off the caller's thread once nothing holds it, since the last close of a file on a drive
  /// that stopped answering can block.
  private var held: LookupFile?

  public init(_ descriptor: Int32, closer: LookupFileCloser = .shared) {
    held = LookupFile.passed(descriptor, closer: closer)
  }

  /// The file, or nil once closed. It stays open while a caller holds it.
  public var file: LookupFile? {
    lock.lock()
    defer { lock.unlock() }

    return held
  }

  public func close() {
    lock.lock()
    defer { lock.unlock() }

    held = nil
  }

  /// True when `file` is a regular file. The check reads the file's status only, which asks the
  /// drive and can block, so it runs inside a turn of the file's drive.
  public static func isRegularFile(_ file: LookupFile) -> Bool {
    var info = stat()

    guard file.withDescriptor({ fstat($0, &info) }) == 0 else { return false }

    return info.st_mode & S_IFMT == S_IFREG
  }
}

/// A controller package as the app received it, every listed file hashed against the digest the
/// descriptor lists. A native entry's files were written to a snapshot as they arrived. A Janet
/// entry has no snapshot, since the command runs the bytes it already holds.
public struct ReceivedPackage: Sendable {
  public let controller: VerifiedController
  public let snapshot: ControllerSnapshot?

  public init(controller: VerifiedController, snapshot: ControllerSnapshot?) {
    self.controller = controller
    self.snapshot = snapshot
  }
}

/// What the listener hands to the main actor, in order. Every event is already decoded and
/// checked.
public enum ScriptEvent: Sendable {
  case begun(ScriptConnection, name: String)

  /// A helper declared the connection a controller run, in place of naming a script.
  case controllerBegun(ScriptConnection, ControllerBegin)

  /// The command's controller stream ended and every listed file verified.
  case packageReceived(ScriptConnection, ReceivedPackage)

  /// A helper declared the connection a run of a declared script file.
  case fileBegun(ScriptConnection, FileBegin)

  /// A helper reported what the file it sent declares, as JSON text. The app reads it strictly
  /// before it believes any of it. `file` is what the app received and hashed itself.
  case fileDeclared(
    ScriptConnection, json: String, inputFolder: SentInputFolder?, file: ReceivedFile)

  /// The command passed a PDF input's descriptor. The descriptor is nil when the message came with
  /// no descriptor or with more than one, which the app refuses by name.
  case inputDescribed(ScriptConnection, ScriptInputDescriptor?)

  /// A helper declared the connection a run of a script file that declares nothing.
  case undeclaredBegun(ScriptConnection, UndeclaredBegin)

  /// A program that talks to the socket directly declared its name and permissions, as JSON text.
  case directDeclared(ScriptConnection, json: String)

  /// A helper declared the connection a `uniterm open`. It makes no calls.
  case openBegun(ScriptConnection, OpenBegin)

  /// The bundled command declared the connection a question-only session. It makes no script
  /// calls beyond the form calls.
  case questionBegun(ScriptConnection)
  case request(ScriptConnection, id: UInt32, call: ScriptCall)

  /// A REPL's helper presented its token. It is the first message of the connection.
  case attached(ScriptConnection, token: Data)

  /// A REPL's helper reports a line the user entered.
  case replLine(ScriptConnection, String)

  /// A REPL's helper reports whether a form is evaluating.
  case replEvaluating(ScriptConnection, Bool)

  /// A helper answered a ping.
  case pong(ScriptConnection, UInt32)

  /// A REPL's helper is ending itself because it reached its memory cap.
  case replMemoryLimit(ScriptConnection)
  case closed(ScriptConnection)
  case refused(ScriptPeer?, ScriptRefusal)
}
