import SourceAccess

extension ReadScope {
  /// Where each directory leads on this disk, as the app's lookups answer for a live run. A
  /// directory that is not there is left out.
  public func resolvedDirectories() -> [String: String] {
    var resolved: [String: String] = [:]

    for directory in directories {
      resolved[directory] = RealPath.of(directory).value
    }

    return resolved
  }
}
