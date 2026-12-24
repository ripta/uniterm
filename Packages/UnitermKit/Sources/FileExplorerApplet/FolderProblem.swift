import Darwin
import Foundation
import SourceAccess

/// Why the pane shows a message in place of its folder's listing.
enum FolderProblem: Equatable {
  case missing

  /// macOS has not allowed uniterm to read the folder. `settingApplies` is true where System
  /// Settings holds a switch for it.
  case refused(settingApplies: Bool)

  /// Any other failure, by its `errno`.
  case unreadable(Int32)

  init(failure: Int32, settingApplies: Bool) {
    switch failure {
    case ENOENT: self = .missing
    case EPERM: self = .refused(settingApplies: settingApplies)
    default: self = .unreadable(failure)
    }
  }

  /// A refusal offers no retry, since macOS asks once and then fails every later read.
  func message(folder: String) -> String {
    let folder = "\u{201C}\(folder)\u{201D}"

    switch self {
    case .missing:
      return "\(folder) cannot be found."

    case .refused(let settingApplies):
      let line = "macOS has not allowed uniterm to read \(folder)."

      guard settingApplies else { return line }

      return "\(line) You can allow it in System Settings, Privacy & Security, Files and Folders."

    case .unreadable(let code):
      return "\(folder) could not be read: \(String(cString: strerror(code)))."
    }
  }
}

/// The places whose refusal System Settings can undo under Privacy & Security, Files and Folders:
/// what Desktop, Documents, and Downloads hold, and network volumes. Another protected folder may
/// have no switch there, so its message names no setting. That covers everything under the user's
/// Library, even when the home folder is on a network volume.
///
/// Every call here can block, so it runs on the listing's thread. It relies on `stat`, which still
/// answers for a folder macOS has refused.
enum FilesAndFolders {
  static func holds(
    _ path: String, home: String = NSHomeDirectory(),
    isLocal: (String) -> Bool = FilesAndFolders.isOnLocalVolume,
    reading: RealPath.Reader = RealPath.system
  ) -> Bool {
    let real = resolved(path, reading: reading)

    if isAtOrUnder(real, ["\(home)/Library"]) { return false }

    if !isLocal(path) { return true }

    return isAtOrUnder(real, ["Desktop", "Documents", "Downloads"].map { "\(home)/\($0)" })
  }

  /// The folders are matched by what they are, so another spelling of one, such as another letter
  /// case or a link into it, still counts.
  private static func isAtOrUnder(_ path: String, _ folders: [String]) -> Bool {
    let sought = folders.compactMap(identity(of:))
    var current = path

    while true {
      if let found = identity(of: current), sought.contains(found) { return true }

      let above = (current as NSString).deletingLastPathComponent

      guard above != current, !above.isEmpty else { return false }

      current = above
    }
  }

  private struct Identity: Equatable {
    var device: dev_t
    var file: ino_t
  }

  private static func identity(of path: String) -> Identity? {
    var info = stat()

    guard stat(path, &info) == 0 else { return nil }

    return Identity(device: info.st_dev, file: info.st_ino)
  }

  private static func resolved(_ path: String, reading: RealPath.Reader) -> String {
    RealPath.of(path, reading: reading).value ?? path
  }

  /// A volume that cannot be asked counts as local, so no setting is named on a guess.
  static func isOnLocalVolume(_ path: String) -> Bool {
    var volume = statfs()

    guard statfs(path, &volume) == 0 else { return true }

    return volume.f_flags & UInt32(MNT_LOCAL) != 0
  }
}
