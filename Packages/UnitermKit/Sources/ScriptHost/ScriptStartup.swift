import Darwin
import Foundation
import ScriptWire

/// The script listener's start, made before the terminal engine exists.
///
/// Every pane's `UNITERM_SOCKET` names an address its instance answers on, and the engine takes
/// that address as it is built. So the listener binds, and claims the well-known address, first.
/// The rest of scripting can start later, since the listener holds each connection's events until
/// the host reads them.
public struct ScriptStartup {
  /// The listener, or why it did not start. A failed start leaves the app running without
  /// scripting.
  public let listener: Result<ScriptListener, any Error>

  /// What every pane's `UNITERM_SOCKET` names. It is nil only when the home folder is unknown, and
  /// no command can find an address then either.
  public let paneAddress: String?

  /// Starts the listener in the folder `directory` gives.
  ///
  /// The pane address is the address that outlives the instance. An instance that holds the
  /// well-known address names it, so a tmux server in its pane keeps working across a restart.
  /// Any other instance names its own `<pid>.sock`, including one whose scripting failed to start,
  /// so a bare command there says no uniterm is reachable and never reaches another app. When the
  /// folder itself could not be made, the pane still names the `<pid>.sock` path the instance
  /// would have used.
  public static func begin(
    directory: () throws -> URL, commandIdentity: any ControllerHelperIdentity,
    processID: pid_t = getpid(),
    home: () -> String? = { ScriptAddress.homeDirectory() }
  ) -> ScriptStartup {
    let folder: URL

    do {
      folder = try directory()
    } catch {
      let fallback = home().map { URL(fileURLWithPath: ScriptAddress.directory(home: $0)) }

      return ScriptStartup(
        listener: .failure(error),
        paneAddress: fallback.map { ownPath(in: $0, processID: processID) })
    }

    do {
      let listener = try ScriptListener.start(directory: folder, commandIdentity: commandIdentity)

      return ScriptStartup(
        listener: .success(listener), paneAddress: listener.wellKnownPath ?? listener.path)
    } catch {
      return ScriptStartup(
        listener: .failure(error), paneAddress: ownPath(in: folder, processID: processID))
    }
  }

  private static func ownPath(in directory: URL, processID: pid_t) -> String {
    directory.appendingPathComponent("\(processID).sock").path
  }
}
