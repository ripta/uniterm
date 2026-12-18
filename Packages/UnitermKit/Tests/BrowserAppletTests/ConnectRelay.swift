import Foundation
import Network
import WebKit

/// An HTTP CONNECT proxy that sends every tunnel to one local port, whatever host it names. A web
/// view that uses it as its proxy reaches a fixture server under any host name, so a test can ask for
/// a real host that a rule list names and still never leave the machine.
///
/// It tunnels bytes and reads none of them. It exists for the starter list's host-anchored rules.
final class ConnectRelay: @unchecked Sendable {
  private let listener: NWListener
  private let target: UInt16
  private let queue = DispatchQueue(label: "uniterm.test.connect-relay")

  private let lock = NSLock()

  /// The hosts the web view asked to reach, in order. A test reads it to show the proxy was used.
  private var hosts: [String] = []

  /// Every step of every tunnel, in order, each tagged with its connection's number. A test puts it
  /// in a failure message, so a load that never finished shows which step it stopped at.
  private var steps: [String] = []
  private var connections = 0

  var tunneledHosts: [String] {
    lock.lock()
    defer { lock.unlock() }

    return hosts
  }

  var trace: [String] {
    lock.lock()
    defer { lock.unlock() }

    return steps
  }

  var port: UInt16 { listener.port?.rawValue ?? 0 }

  static func start(forwardingTo target: UInt16) async throws -> ConnectRelay {
    let parameters = NWParameters.tcp

    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)

    let listener = try NWListener(using: parameters)
    let relay = ConnectRelay(listener: listener, target: target)

    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      let once = OnceFlag()

      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          if once.take() { continuation.resume() }

        case .failed(let error):
          if once.take() { continuation.resume(throwing: error) }

        default:
          break
        }
      }

      listener.newConnectionHandler = { connection in relay.accept(connection) }
      listener.start(queue: relay.queue)
    }

    return relay
  }

  private init(listener: NWListener, target: UInt16) {
    self.listener = listener
    self.target = target
  }

  func stop() {
    listener.cancel()
  }

  /// The proxy setting for a website data store.
  @MainActor
  func configure(_ store: WKWebsiteDataStore) {
    let endpoint = NWEndpoint.hostPort(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)

    store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
  }

  private func record(_ number: Int, _ step: String) {
    lock.lock()
    steps.append("c\(number) \(step)")
    lock.unlock()
  }

  private func accept(_ client: NWConnection) {
    lock.lock()
    connections += 1
    let number = connections
    lock.unlock()

    record(number, "accepted")

    client.stateUpdateHandler = { [self] state in record(number, "client \(state)") }
    client.start(queue: queue)
    readHead(client, number: number, held: Data())
  }

  private func readHead(_ client: NWConnection, number: Int, held: Data) {
    client.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
      [self] data, _, isComplete, error in
      var buffer = held

      if let data { buffer.append(data) }

      guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
        if error != nil || isComplete {
          record(
            number,
            "head ended after \(buffer.count) bytes, complete \(isComplete), "
              + "error \(String(describing: error))")
          client.cancel()
        } else {
          readHead(client, number: number, held: buffer)
        }

        return
      }

      let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
      let words = head.split(separator: "\r\n").first?.split(separator: " ") ?? []

      guard words.count >= 2, words[0] == "CONNECT" else {
        record(number, "not a CONNECT: \(words.prefix(2).joined(separator: " "))")
        client.cancel()
        return
      }

      let host = String(words[1].split(separator: ":").first ?? "")

      lock.lock()
      hosts.append(host)
      lock.unlock()

      record(number, "CONNECT \(words[1])")

      let server = NWConnection(
        host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target) ?? .any, using: .tcp)
      let early = Data(buffer[end.upperBound...])

      server.stateUpdateHandler = { [self] state in
        record(number, "server \(state)")

        switch state {
        case .ready:
          server.stateUpdateHandler = { [self] state in record(number, "server \(state)") }

          client.send(
            content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
            completion: .contentProcessed { [self] error in
              record(number, "established sent, error \(String(describing: error))")

              if !early.isEmpty { server.send(content: early, completion: .idempotent) }

              pipe(number, "to server", from: client, to: server, carried: early.count)
              pipe(number, "to client", from: server, to: client, carried: 0)
            })

        case .failed, .cancelled:
          client.cancel()

        default:
          break
        }
      }

      server.start(queue: queue)
    }
  }

  private func pipe(
    _ number: Int, _ direction: String, from source: NWConnection, to destination: NWConnection,
    carried: Int
  ) {
    source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
      [self] data, _, isComplete, error in
      let carried = carried + (data?.count ?? 0)

      if let data, !data.isEmpty {
        destination.send(
          content: data, completion: .contentProcessed { _ in })
      }

      if error != nil || isComplete {
        record(
          number,
          "\(direction) ended after \(carried) bytes, complete \(isComplete), "
            + "error \(String(describing: error))")

        destination.send(
          content: nil, contentContext: .finalMessage, isComplete: true,
          completion: .contentProcessed { _ in
            destination.cancel()
            source.cancel()
          })

        return
      }

      pipe(number, direction, from: source, to: destination, carried: carried)
    }
  }
}

private final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var taken = false

  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }

    if taken { return false }

    taken = true

    return true
  }
}
