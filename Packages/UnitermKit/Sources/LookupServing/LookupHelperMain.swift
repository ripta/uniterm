import Foundation
import LookupWire

/// The helper's entry point. The shipped helper and the package's own build both call it from a
/// thin `main`.
public enum LookupHelperMain {
  public static func run(arguments: [String]) -> Int32 {
    #if DEBUG
      if arguments.dropFirst().first == "--probe-sandbox" {
        return LookupSandboxProbe.run(arguments: Array(arguments.dropFirst(2)))
      }
    #endif

    // Before the first message is read, and never without it.
    guard LookupSandbox.apply() else { return LookupServerEnd.unsandboxed }

    LookupFileLimit.raise()

    let socket = FramedSocket(descriptor: HelperChannel.socketDescriptor)

    return LookupServer(socket: socket).run()
  }
}
