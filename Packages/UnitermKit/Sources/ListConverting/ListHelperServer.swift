import Darwin
import Dispatch
import EasyListConversion
import Foundation
import ListWire

/// Serves the conversion protocol on a socket until the app closes it.
///
/// The thread that calls `run` reads messages and answers pings at once. A conversion goes to one
/// serial queue, so a conversion that runs long never stops the pong the app uses to tell a slow
/// conversion from a stopped helper.
public final class ListHelperServer: @unchecked Sendable {
  private let socket: FramedSocket
  private let queue = DispatchQueue(label: "uniterm.list-converter.work")

  public init(socket: FramedSocket) {
    self.socket = socket
  }

  /// Reads until the socket closes. Returns the process exit status.
  public func run() -> Int32 {
    let hello = ListHelperMessage.hello(
      version: ListProtocol.version, converter: ListProtocol.converterVersion)

    guard (try? socket.send(hello.frame())) != nil else { return 1 }

    while true {
      let frame: (type: UInt8, body: Data)

      do {
        frame = try socket.readFrame { ListAppMessage.bodyLimit(type: $0) }
      } catch WireError.closed {
        return 0
      } catch {
        return 2
      }

      guard let message = try? ListAppMessage.decode(type: frame.type, body: frame.body) else {
        return 3
      }

      switch message {
      case .hello(let version, _):
        guard version == ListProtocol.version else { return 4 }

      case .ping(let nonce):
        _ = try? socket.send(ListHelperMessage.pong(nonce: nonce).frame())

      case .convert(let request, let text):
        queue.async { [self] in convert(request: request, text: text) }
      }
    }
  }

  private func convert(request: UInt32, text: Data) {
    guard text.count <= ListProtocol.maxTextBytes else {
      reply(.failure(request: request, kind: .limit, text: "The list is larger than the bound."))
      return
    }

    guard let string = String(data: text, encoding: .utf8) else {
      reply(.failure(request: request, kind: .unreadable, text: "The list is not UTF-8 text."))
      return
    }

    #if DEBUG
      if let fault = FaultInjection.fault(in: text) {
        FaultInjection.perform(fault)
      }
    #endif

    let result = EasyListConverter.convert(text: string, options: ConversionOptions())

    reply(
      .report(
        request: request,
        summary: result.report.summary(converter: EasyListConverter.converterVersion)))

    switch result.verdict {
    case .rejectedUnbounded:
      reply(.failure(request: request, kind: .rejected, text: Self.rejection(result.report)))

    case .rejectedEmpty:
      reply(
        .failure(
          request: request, kind: .rejected,
          text: "No filter in the list converts to a rule this browser can use."))

    case .accepted:
      guard result.output.count <= ListProtocol.maxJSONBytes else {
        let size = result.output.count / (1024 * 1024)
        let limit = ListProtocol.maxJSONBytes / (1024 * 1024)

        reply(
          .failure(
            request: request, kind: .limit,
            text: "The converted list is \(size) MiB. The most the browser takes is \(limit) MiB."))

        return
      }

      reply(
        .converted(
          request: request, ruleCount: UInt32(result.ruleCount), json: Data(result.output)))
      reply(.done(request: request))
    }
  }

  /// The words for a list that was refused, from its first unbounded exception.
  static func rejection(_ report: ConversionReport) -> String {
    let summary = report.summary(converter: EasyListConverter.converterVersion)

    guard let first = summary.unbounded.first else { return "The list could not be bounded." }

    var text =
      "An exception in the list cannot be bounded: \(first.reason.text). "
      + "\(summary.unboundedExceptions) in all."

    if let example = first.examples.first { text += " Example: \(example)" }

    return text
  }

  private func reply(_ message: ListHelperMessage) {
    _ = try? socket.send(message.frame())
  }
}
