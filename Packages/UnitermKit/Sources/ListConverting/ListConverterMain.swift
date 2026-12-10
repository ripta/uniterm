import Darwin
import Foundation
import ListWire

/// The helper's entry point. The shipped helper and the unsandboxed test helper both call it from
/// a thin `main`.
public enum ListConverterMain {
  public static func run(arguments: [String]) -> Int32 {
    #if DEBUG
      if arguments.dropFirst().first == "--probe-sandbox" {
        return SandboxProbe.run(arguments: Array(arguments.dropFirst(2)))
      }
    #endif

    let socket = FramedSocket(descriptor: ListProtocol.socketDescriptor)
    let server = ListHelperServer(socket: socket)

    return server.run()
  }
}
