import LookupWire

/// The drive whose turn the running body of a read has, so an error from one of its system calls can
/// name the drive. It is told only for a drive other than the startup disk.
struct ReadDrive: Sendable {
  @TaskLocal static var current: ReadDrive?

  let drive: LookupDriveKey
  let volumes: @Sendable () -> [MountedVolume]

  /// How a reason for a drive that stopped answering starts.
  static let stoppedPrefix = "the drive \u{201C}"

  /// Why a system call failed with `code`, or nil where the code says nothing of the drive or no
  /// name is known.
  static func stoppedReason(_ code: Int32) -> String? {
    guard LookupDriveKey.silentErrnos.contains(code), let current,
      let name = current.drive.shownName(in: current.volumes())
    else { return nil }

    return stoppedPrefix + name + "\u{201D} is not answering"
  }
}
