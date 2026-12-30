import Foundation
import PathNames

/// The one string test an applet applies to a directory it reports. It does no file-system work.
public enum AppletDirectory {
  /// The path when it is absolute, and nil otherwise. A path a shell reported after an ssh login,
  /// such as `me@host:/srv`, or a relative one, is not a place on this machine.
  public static func absolute(_ path: String?) -> String? {
    guard let path, PathNames.isAbsolute(path) else { return nil }

    return path
  }
}
