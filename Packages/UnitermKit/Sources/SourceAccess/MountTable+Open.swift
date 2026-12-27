import Foundation
import LookupWire

extension LookupFile {
  /// Takes over a descriptor that arrived from outside the lookup helpers, so its close waits behind
  /// those of its own drive alone. One whose drive the mount table does not tell gets a queue of its
  /// own.
  public static func passed(
    _ descriptor: Int32, closer: LookupFileCloser = .shared,
    volumes: [MountedVolume] = MountTable.read() ?? []
  ) -> LookupFile {
    let device = MountTable.device(ofOpen: descriptor, in: volumes)

    return LookupFile(
      descriptor: descriptor, device: device, closer: device == 0 ? LookupFileCloser() : closer)
  }
}

extension MountTable {
  /// The device number of the volume that holds an open file, or 0 when no mounted volume does.
  ///
  /// It is told by the path the system gives for the descriptor and by the mount table, neither of
  /// which asks the drive, where `fstat` blocks on a mount that stopped answering.
  public static func device(ofOpen descriptor: Int32, in volumes: [MountedVolume] = read() ?? [])
    -> UInt64
  {
    guard let path = DescriptorPath.read(descriptor).flatMap(LookupPath.init),
      let volume = volume(of: path, in: volumes)
    else { return 0 }

    return volume.device
  }
}
