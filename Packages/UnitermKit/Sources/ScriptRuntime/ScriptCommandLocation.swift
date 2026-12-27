import Darwin
import Foundation
import ScriptWire
import SourceAccess

/// Whether this process is the command that ships inside a uniterm bundle.
///
/// The command on `PATH` is a symlink into the bundle. Following the link leads to
/// `<name>.app/Contents/Helpers/uniterm`, in a bundle whose main executable exists. A copy of the
/// command anywhere else fails the check, since it would not travel with the app and would meet
/// an app of another version.
enum ScriptCommandLocation {
  static let message =
    "This uniterm command is not the one inside the uniterm app. Reinstall the command from "
    + "uniterm's menu, \(CommandLineToolTitle.install)."

  static let pathNotUTF8Message =
    "uniterm's own path is not valid UTF-8, so it cannot check that this command is the one inside "
    + "the app. Rename the folder with the name that is not, then reinstall the command from "
    + "uniterm's menu, \(CommandLineToolTitle.install)."

  /// The bytes of the running executable's path with every link followed, or nil when the system
  /// will not say.
  static func currentExecutableBytes() -> [UInt8]? {
    var size: UInt32 = 0

    _ = _NSGetExecutablePath(nil, &size)

    var buffer = [CChar](repeating: 0, count: Int(size))

    guard _NSGetExecutablePath(&buffer, &size) == 0,
      let resolved = Darwin.realpath(buffer, nil)
    else { return nil }

    defer { free(resolved) }

    return UnsafeRawBufferPointer(start: resolved, count: strlen(resolved)).map { $0 }
  }

  static func currentExecutable() -> RealPath {
    guard let bytes = currentExecutableBytes() else { return .failed(errno) }

    return String(validating: bytes, as: UTF8.self).map(RealPath.path) ?? .notUTF8
  }

  /// Nil when `executable` is the bundle's own command. Otherwise the message to show.
  static func refusal(for executable: RealPath) -> String? {
    executable == .notUTF8 ? pathNotUTF8Message : refusal(forResolved: executable.value)
  }

  /// Nil when `path`, already resolved, is the bundle's own command. Otherwise the message to show.
  static func refusal(forResolved path: String?) -> String? {
    guard let path else { return message }

    let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)

    guard parts.count >= 4, parts[parts.count - 1] == "uniterm",
      parts[parts.count - 2] == "Helpers", parts[parts.count - 3] == "Contents",
      parts[parts.count - 4].hasSuffix(".app")
    else { return message }

    let helpers = (path as NSString).deletingLastPathComponent
    let contents = (helpers as NSString).deletingLastPathComponent

    guard let main = mainExecutable(contents: contents) else { return message }

    var info = stat()

    guard stat(main, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_mode & S_IXUSR != 0
    else { return message }

    return nil
  }

  /// The bundle's main executable, named by `CFBundleExecutable` in its Info.plist.
  private static func mainExecutable(contents: String) -> String? {
    let plist = (contents as NSString).appendingPathComponent("Info.plist")

    guard let data = FileManager.default.contents(atPath: plist),
      let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
      let info = object as? [String: Any],
      let name = info["CFBundleExecutable"] as? String,
      !name.isEmpty, !name.contains("/")
    else { return nil }

    return ((contents as NSString).appendingPathComponent("MacOS") as NSString)
      .appendingPathComponent(name)
  }
}
