import Darwin
import Foundation
import LookupPool
import LookupWire

/// Why the pane shows a message in place of its folder's listing.
enum FolderProblem: Equatable {
  case missing

  /// macOS has not allowed uniterm to read the folder. `settingApplies` is true where System
  /// Settings holds a switch for it.
  case refused(settingApplies: Bool)

  /// Any other failure, by its `errno`.
  case unreadable(Int32)

  /// The folder could not be checked, so nothing is known of it.
  case unchecked(LookupUnchecked)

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

    case .unchecked(let reason):
      return "\(folder) could not be checked. \(reason.message)"
    }
  }
}

/// The places whose refusal System Settings can undo under Privacy & Security, Files and Folders:
/// what Desktop, Documents, and Downloads hold, and network volumes. Another protected folder may
/// have no switch there, so its message names no setting. That covers everything under the user's
/// Library, even when the home folder is on a network volume.
///
/// Every look goes through a lookup helper, which still answers for a folder macOS has refused. Once
/// one of them cannot be checked, no setting is named.
enum FilesAndFolders {
  static func holds(
    _ path: LookupPath, home: String = NSHomeDirectory(), looking: any FolderLooking
  ) async -> Bool {
    let real: LookupPath

    switch await looking.answer(.info(path, followsLink: true)) {
    case .yes(.info(_, let at)): real = at
    case .yes, .no: real = path
    case .unchecked: return false
    }

    guard let underLibrary = await isAtOrUnder(real, ["\(home)/Library"], looking: looking),
      !underLibrary
    else { return false }

    // A volume that the mount table does not have counts as local, so no setting is named on a
    // guess.
    if looking.volume(of: real)?.isLocal == false { return true }

    let protected = ["Desktop", "Documents", "Downloads"].map { "\(home)/\($0)" }

    return await isAtOrUnder(real, protected, looking: looking) ?? false
  }

  /// The folders are matched by what they are, so another spelling of one, such as another letter
  /// case or a link into it, still counts. Nil once one could not be checked.
  private static func isAtOrUnder(
    _ path: LookupPath, _ folders: [String], looking: any FolderLooking
  ) async -> Bool? {
    var sought: [Identity] = []

    for folder in folders {
      guard let folder = LookupPath(folder) else { continue }

      switch await looking.answer(.info(folder, followsLink: true)) {
      case .yes(.info(let info, _)): sought.append(Identity(info))
      case .yes, .no: break
      case .unchecked: return nil
      }
    }

    guard !sought.isEmpty else { return false }

    var names = MountPaths.components(path.bytes)

    while true {
      var bytes = Data()

      for name in names { bytes += Data("/".utf8) + name }

      guard let current = LookupPath(bytes: bytes.isEmpty ? Data("/".utf8) : bytes) else {
        return false
      }

      switch await looking.answer(.info(current, followsLink: true)) {
      case .yes(.info(let info, _)):
        if sought.contains(Identity(info)) { return true }

      case .yes, .no: break
      case .unchecked: return nil
      }

      guard !names.isEmpty else { return false }

      names.removeLast()
    }
  }

  private struct Identity: Equatable {
    var device: UInt64
    var file: UInt64

    init(_ info: LookupInfo) {
      device = info.device
      file = info.inode
    }
  }
}
