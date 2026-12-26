import DirectoryResolution
import ScriptHost

extension DirectoryResolver {
  /// The folder a script, a layout, or a driver names. One that is not there and one that could not
  /// be checked are refused apart, so a caller never takes the second for the first.
  ///
  /// `stillAllowed` runs before the second refusal. A caller whose authority ended during the check
  /// is told that instead.
  @MainActor
  func named(
    _ directory: String, missing: String, stillAllowed: @MainActor () throws -> Void
  ) async throws -> ResolvedDirectory {
    switch await check(directory) {
    case .folder(let found):
      return found

    case .notFolder:
      throw ScriptCallError.badArgument(missing)

    case .unchecked(let reason):
      try stillAllowed()

      throw ScriptCallError.failed("The directory \(directory) could not be checked. \(reason)")
    }
  }

  /// Each folder a layout names, checked once.
  @MainActor
  func named(
    _ directories: [String], stillAllowed: @MainActor () throws -> Void
  ) async throws -> [String: ResolvedDirectory] {
    var resolved: [String: ResolvedDirectory] = [:]

    for directory in directories where resolved[directory] == nil {
      resolved[directory] = try await named(
        directory, missing: "the directory \(directory) does not exist",
        stillAllowed: stillAllowed)
    }

    return resolved
  }
}
