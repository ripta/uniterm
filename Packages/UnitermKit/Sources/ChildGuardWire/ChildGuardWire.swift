import Foundation
import HelperWire

/// What a registered child is, which says how the guard ends it when the app is gone.
public enum ChildKind: UInt8, Sendable, Equatable {
  /// An exec driver. It leads a process group of its own. The guard asks the group to end, then
  /// continues it, then kills what is left after the grace period.
  case exec = 1

  /// A terminal session's leader. It leads a session of its own, and the shell it starts leads a
  /// group of its own inside it. The guard continues and hangs up every process of the session, as
  /// an orderly quit does, so a stopped one acts on the hangup. A process that ignores the hangup
  /// survives. After the grace period the guard kills the leader's own group.
  case terminal = 2
}

/// One child the guard watches: its leader, and when the leader started.
public struct ChildRegistration: Equatable, Sendable {
  public let id: UInt32
  public let pid: pid_t
  public let startedMicroseconds: Int
  public let kind: ChildKind

  public init(id: UInt32, pid: pid_t, startedMicroseconds: Int, kind: ChildKind) {
    self.id = id
    self.pid = pid
    self.startedMicroseconds = startedMicroseconds
    self.kind = kind
  }
}

/// What a spawn site calls to have the guard end its child when the app dies. A site that gets no
/// registrar runs its child unguarded.
///
/// `register` never blocks on the guard's answer. It returns nil when no guard runs, or when the
/// leader is one the guard must never signal.
public protocol ChildRegistrar: AnyObject, Sendable {
  func register(leader: pid_t, startedMicroseconds: Int, kind: ChildKind) -> UInt32?
  func unregister(_ id: UInt32)
}

/// The messages between the app and its guard. The guard is a helper that uniterm builds, so the
/// wire is internal and has no version of its own. The helper and the app always ship together.
public enum GuardMessage: Equatable, Sendable {
  /// App to guard: watch this child.
  case register(ChildRegistration)

  /// App to guard: the child ended or was handed on. Forget it.
  case unregister(id: UInt32)

  /// App to guard: the app is quitting in order. End without signalling anything.
  case standDown

  /// Guard to app: the registration with this ID is in the guard's registry.
  case registered(id: UInt32)

  enum FrameType {
    static let register: UInt8 = 0x01
    static let unregister: UInt8 = 0x02
    static let standDown: UInt8 = 0x03
    static let registered: UInt8 = 0x81
  }

  /// The most body bytes a frame of this type may declare. An unknown type gets none, so the reader
  /// refuses it before it allocates.
  public static func bodyLimit(_ type: UInt8) -> Int {
    switch type {
    case FrameType.register: return 4 + 4 + 8 + 1
    case FrameType.unregister, FrameType.registered: return 4
    case FrameType.standDown: return 0
    default: return 0
    }
  }

  public var frame: Data {
    var body = ByteWriter()
    let type: UInt8

    switch self {
    case .register(let registration):
      type = FrameType.register
      body.put(registration.id)
      body.put(UInt32(bitPattern: registration.pid))
      body.put(UInt32(truncatingIfNeeded: registration.startedMicroseconds >> 32))
      body.put(UInt32(truncatingIfNeeded: registration.startedMicroseconds))
      body.put(registration.kind.rawValue)

    case .unregister(let id):
      type = FrameType.unregister
      body.put(id)

    case .standDown:
      type = FrameType.standDown

    case .registered(let id):
      type = FrameType.registered
      body.put(id)
    }

    return FrameHeader.frame(type: type, body: body.bytes)
  }

  public static func decode(type: UInt8, body: Data) throws -> GuardMessage {
    var reader = ByteReader(body)

    switch type {
    case FrameType.register:
      let id = try reader.u32()
      let pid = Int32(bitPattern: try reader.u32())
      let high = Int(try reader.u32())
      let low = Int(try reader.u32())
      let rawKind = try reader.u8()

      try reader.finished()

      guard let kind = ChildKind(rawValue: rawKind) else {
        throw WireError.badValue("a child kind of \(rawKind)")
      }

      guard pid > 1 else { throw WireError.badValue("a leader of \(pid)") }

      return .register(
        ChildRegistration(
          id: id, pid: pid, startedMicroseconds: high << 32 | low, kind: kind))

    case FrameType.unregister:
      let id = try reader.u32()

      try reader.finished()

      return .unregister(id: id)

    case FrameType.standDown:
      try reader.finished()

      return .standDown

    case FrameType.registered:
      let id = try reader.u32()

      try reader.finished()

      return .registered(id: id)

    default:
      throw WireError.unknownType(type)
    }
  }
}
