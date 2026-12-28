/// What a name holds at one moment: whether a file is there, which one, how big and how recently
/// written, and who may use it. A watcher compares signatures to tell a change from none.
public struct FileSignature: Equatable, Sendable {
  public let exists: Bool
  public let device: UInt64
  public let inode: UInt64
  public let size: UInt64
  public let seconds: Int64
  public let nanoseconds: UInt32
  public let mode: UInt32
  public let owner: UInt32
  public let group: UInt32

  public static let missing = FileSignature(
    exists: false, device: 0, inode: 0, size: 0, seconds: 0, nanoseconds: 0, mode: 0, owner: 0,
    group: 0)

  public init(
    exists: Bool = true, device: UInt64, inode: UInt64, size: UInt64, seconds: Int64,
    nanoseconds: UInt32, mode: UInt32, owner: UInt32, group: UInt32
  ) {
    self.exists = exists
    self.device = device
    self.inode = inode
    self.size = size
    self.seconds = seconds
    self.nanoseconds = nanoseconds
    self.mode = mode
    self.owner = owner
    self.group = group
  }

  /// True when the name holds the file of this device and inode.
  public func isFile(device: UInt64, inode: UInt64) -> Bool {
    exists && self.device == device && self.inode == inode
  }
}
