import ControllerPackage
import CryptoKit
import Darwin
import Foundation
import ProcessInspection
import ScriptWire

/// The app's listening socket for script helpers.
///
/// An accept thread takes each connection. A thread for each connection then reads and decodes its
/// frames, so no read or decode ever runs on the main thread. Every call reaches the main actor
/// through `events`.
public final class ScriptListener: @unchecked Sendable {
  /// The most peers served at once. The next one is refused.
  public static let maxConnections = 32

  /// How long a peer may take from connecting to declaring itself a script or a REPL before it is
  /// turned away. Without a bound, same-user peers could hold every slot by never declaring.
  static let declarationTimeout: TimeInterval = 5

  /// What a declared file's one deadline adds for each MiB the begin announces. It assumes the
  /// bytes move at no less than 2 MiB a second, which leaves a cap-sized file about 4 times the
  /// time that authentication, hashing, and a socket on an idle machine take.
  static let secondsPerMiB: TimeInterval = 0.5

  /// The one deadline for a declared file, from its begin to its declaration. It is the base wait
  /// plus an allowance for each MiB announced, rounded up. `totalBytes` is the sum of every count
  /// the begin announces, so a begin for several files uses the same rule.
  static func declarationTimeout(forBytes totalBytes: Int) -> TimeInterval {
    let mebibytes = (max(totalBytes, 0) + (1 << 20) - 1) >> 20

    return declarationTimeout + Double(mebibytes) * secondsPerMiB
  }

  /// This instance's own address, `<pid>.sock`.
  public let path: String

  /// The well-known address, when this instance owns it. Only the first instance to start does.
  public let wellKnownPath: String?

  public let events: AsyncStream<ScriptEvent>

  private let continuation: AsyncStream<ScriptEvent>.Continuation
  private let listenDescriptors: [Int32]
  private let wellKnown: ScriptSocketFiles.WellKnown?
  private let wakeRead: Int32
  private let wakeWrite: Int32
  private let readPeer: @Sendable (Int32) throws -> ScriptPeer
  private let declarationTimeout: TimeInterval
  private let identityCheck: CommandIdentityCheck?
  private let lock = NSLock()
  private var connections: [UInt64: ScriptConnection] = [:]
  private var serving = 0
  private var chunkFrames = 0
  private var nextConnectionID: UInt64 = 1
  private var stopped = false

  private init(
    path: String, listenDescriptor: Int32, wellKnown: ScriptSocketFiles.WellKnown?,
    wake: (Int32, Int32), readPeer: @escaping @Sendable (Int32) throws -> ScriptPeer,
    declarationTimeout: TimeInterval, identityCheck: CommandIdentityCheck?
  ) {
    let (events, continuation) = AsyncStream<ScriptEvent>.makeStream()

    self.path = path
    self.wellKnownPath = wellKnown?.path
    self.events = events
    self.continuation = continuation
    self.listenDescriptors = [listenDescriptor] + (wellKnown.map { [$0.descriptor] } ?? [])
    self.wellKnown = wellKnown
    self.wakeRead = wake.0
    self.wakeWrite = wake.1
    self.readPeer = readPeer
    self.declarationTimeout = declarationTimeout
    self.identityCheck = identityCheck
  }

  /// Listens at `<directory>/<pid>.sock`. Each running instance has its own address, named by its
  /// process ID. The folder is created private to this user.
  ///
  /// The first instance to start also listens at the well-known address, and holds the lock that
  /// owns it until it stops. A later instance leaves the address alone. A socket file that a
  /// crashed instance left is removed first.
  ///
  /// `commandIdentity` is the identity of the app's own command. The command's code identity
  /// message is checked against what the app kept at launch. It has no default, so a caller cannot
  /// leave the check out by accident. A test that wants no check calls
  /// `startWithoutCommandIdentityForTests`, or `startForTests` from inside this module.
  public static func start(
    directory: URL, commandIdentity: any ControllerHelperIdentity
  ) throws -> ScriptListener {
    try startForTests(directory: directory, commandIdentity: commandIdentity)
  }

  /// A listener with no command identity, which admits any identity without a comparison. Only a
  /// test starts one this way, and the name says so. The app starts its listener with `start`.
  public static func startWithoutCommandIdentityForTests(directory: URL) throws -> ScriptListener {
    try startForTests(directory: directory)
  }

  /// The listener as a test starts it. `commandIdentity` defaults to none, which admits any
  /// identity without a comparison. `readPeer` reads who is on the other end of a connection, and
  /// a test replaces it to play a peer of another user. `declarationTimeout` is likewise only a
  /// test's to change.
  static func startForTests(
    directory: URL, readPeer: (@Sendable (Int32) throws -> ScriptPeer)? = nil,
    declarationTimeout: TimeInterval = ScriptListener.declarationTimeout,
    commandIdentity: (any ControllerHelperIdentity)? = nil
  ) throws -> ScriptListener {
    try startForTests(
      directory: directory, instanceName: String(getpid()), readPeer: readPeer,
      declarationTimeout: declarationTimeout, commandIdentity: commandIdentity)
  }

  /// Starts with a name other than the process ID. Only a test uses it, to stand two instances in
  /// one process.
  static func startForTests(
    directory: URL, instanceName: String, readPeer: (@Sendable (Int32) throws -> ScriptPeer)? = nil,
    declarationTimeout: TimeInterval = ScriptListener.declarationTimeout,
    commandIdentity: (any ControllerHelperIdentity)? = nil
  ) throws -> ScriptListener {
    try ScriptSocketDirectory.prepare(directory)

    ScriptSocketFiles.removeStaleSockets(in: directory)

    let path = directory.appendingPathComponent("\(instanceName).sock").path
    let descriptor = try ScriptSocketFiles.bindListening(path: path)
    let wellKnown: ScriptSocketFiles.WellKnown?

    do {
      wellKnown = try ScriptSocketFiles.WellKnown.claim(directory: directory)
    } catch {
      Darwin.close(descriptor)
      unlink(path)

      throw error
    }

    var wake: [Int32] = [0, 0]

    guard pipe(&wake) == 0 else {
      let code = errno

      Darwin.close(descriptor)
      unlink(path)
      wellKnown?.release()

      throw ScriptListenerError.socket(path, code)
    }

    for fd in wake {
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    let listener = ScriptListener(
      path: path, listenDescriptor: descriptor, wellKnown: wellKnown, wake: (wake[0], wake[1]),
      readPeer: readPeer ?? { try ScriptPeer.read(descriptor: $0) },
      declarationTimeout: declarationTimeout,
      identityCheck: commandIdentity.map { CommandIdentityCheck(helper: $0) })
    let thread = Thread { listener.acceptLoop() }

    thread.name = "uniterm.script.accept"
    thread.stackSize = 1 << 20
    thread.start()

    return listener
  }

  /// Stops listening and ends every connection. Safe to call twice.
  ///
  /// The socket files are gone when this returns, since the app may exit right after.
  ///
  /// This is the one owner of the wake pipe's write end, so a stop after the accept loop's own
  /// exit never touches a closed descriptor.
  public func stop() {
    lock.lock()

    guard !stopped else {
      lock.unlock()

      return
    }

    stopped = true
    unlink(path)
    wellKnown?.release()

    var byte: UInt8 = 1
    _ = write(wakeWrite, &byte, 1)
    Darwin.close(wakeWrite)

    let open = Array(connections.values)

    lock.unlock()

    for connection in open {
      connection.close()
    }

    continuation.finish()
  }

  /// The connections whose reader has not finished.
  var servingCount: Int {
    lock.lock()
    defer { lock.unlock() }

    return serving
  }

  private var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }

    return stopped
  }

  private func acceptLoop() {
    defer {
      stop()

      for descriptor in listenDescriptors {
        Darwin.close(descriptor)
      }

      Darwin.close(wakeRead)
    }

    while !isStopped {
      var polls = listenDescriptors.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }

      polls.append(pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0))

      guard poll(&polls, nfds_t(polls.count), -1) >= 0 || errno == EINTR else { return }

      if polls[polls.count - 1].revents != 0 { return }

      for ready in polls.dropLast() where ready.revents & Int16(POLLIN) != 0 {
        let accepted = accept(ready.fd, nil, nil)

        guard accepted >= 0 else { continue }

        _ = fcntl(accepted, F_SETFD, FD_CLOEXEC)

        admit(accepted)
      }
    }
  }

  private func admit(_ descriptor: Int32) {
    lock.lock()

    guard !stopped, serving < Self.maxConnections else {
      let full = !stopped

      lock.unlock()
      Darwin.close(descriptor)

      if full { continuation.yield(.refused(nil, .tooManyConnections)) }

      return
    }

    serving += 1

    let id = nextConnectionID

    nextConnectionID += 1
    lock.unlock()

    let thread = Thread { [self] in
      serve(descriptor: descriptor, id: id)

      lock.lock()
      serving -= 1
      lock.unlock()
    }

    thread.name = "uniterm.script.reader.\(id)"
    thread.stackSize = 1 << 20
    thread.start()
  }

  private func serve(descriptor: Int32, id: UInt64) {
    let socket = FramedSocket(descriptor: descriptor)

    identityCheck?.awaitKept()

    // The audit token carries the process ID version that every call is checked against, so a
    // peer without one has no generation to keep and is turned away.
    guard let peer = try? readPeer(descriptor), peer.token != nil else {
      continuation.yield(
        .refused(nil, .protocolViolation("the peer's credentials were unreadable")))
      socket.shutdownAndClose()

      return
    }

    guard peer.uid == geteuid() else {
      continuation.yield(.refused(peer, .otherUser(uid: peer.uid)))
      socket.shutdownAndClose()

      return
    }

    let deadline = Date().addingTimeInterval(declarationTimeout)

    setReadTimeout(declarationTimeout, on: descriptor)

    do {
      try handshake(socket)
    } catch WireError.versionMismatch(let found, _) {
      continuation.yield(.refused(peer, .versionMismatch(found: found)))
      socket.shutdownAndClose()

      return
    } catch {
      continuation.yield(.refused(peer, .protocolViolation(describe(error))))
      socket.shutdownAndClose()

      return
    }

    guard let peerStartTime = ProcessInspection.startTime(of: peer.pid) else {
      continuation.yield(
        .refused(peer, .protocolViolation("the peer process is no longer running")))
      socket.shutdownAndClose()

      return
    }

    let connection = ScriptConnection(
      id: id, peer: peer, peerStartTime: peerStartTime, socket: socket,
      // The events hold their connections, so a connection that held the stream would keep its
      // socket for as long as the app ran.
      onOverflow: { [weak self] connection in
        self?.continuation.yield(.refused(connection.peer, .peerNotReading))
      })

    lock.lock()
    connections[id] = connection
    lock.unlock()

    readCalls(from: connection, descriptor: descriptor, deadline: deadline)

    connection.close()

    lock.lock()
    connections[id] = nil
    lock.unlock()

    continuation.yield(.closed(connection))
  }

  /// Reads the helper's hello and answers with the app's own, whether the versions agree or not,
  /// so the helper can tell the user what happened. A mismatch then throws.
  private func handshake(_ socket: FramedSocket) throws {
    let frame = try socket.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))
    let hello = try ScriptHelperMessage.decode(type: frame.type, body: frame.body)

    try socket.send(ScriptAppMessage.hello(version: ScriptProtocol.version).frame())
    try ScriptHelperMessage.validateHello(hello)
  }

  /// What a connection has declared itself to be. A connection starts undeclared, and its first
  /// message other than a call declares it a script or a REPL. It cannot declare itself again.
  private enum Role {
    case undeclared
    case script
    case repl

    /// A `uniterm open`. It sends its begin and then only listens, so every other message from it
    /// is a violation.
    case open

    /// A question-only session. It makes form calls and nothing else.
    case questionOnly
  }

  /// Reads until the connection ends. The declaration is due by `deadline`, and a peer that has
  /// not declared by then is closed. A declared connection reads without a bound.
  private func readCalls(from connection: ScriptConnection, descriptor: Int32, deadline: Date) {
    var role = Role.undeclared
    var received: ReceivedFile?
    var fileDeclared = false
    var identity: Data?
    var frameType: UInt8?

    while !connection.isClosed {
      frameType = nil

      do {
        if role == .undeclared {
          setReadTimeout(max(deadline.timeIntervalSinceNow, 0.001), on: descriptor)
        }

        let frame = try connection.socket.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))

        frameType = frame.type

        let message = try ScriptHelperMessage.decode(type: frame.type, body: frame.body)

        // Only the input descriptor message may carry a descriptor. One that rode in with any other
        // frame is closed here, so a peer cannot leave a wrong descriptor waiting for that message.
        var isInputDescriptor = false

        if case .inputDescriptor = message { isInputDescriptor = true }

        if !isInputDescriptor {
          for stray in connection.socket.drainDescriptors() { Darwin.close(stray) }
        }

        if message.declaresRole, role == .undeclared,
          refuseCommandIdentity(identity, of: connection, answeringAttach: message.isAttach)
        {
          return
        }

        switch message {
        case .hello:
          throw WireError.badValue("a second hello")

        case .identity(let hash):
          guard role == .undeclared, identity == nil else {
            throw WireError.badValue(
              "a code identity after the connection began, or twice. It must come right after "
                + "the hello")
          }

          identity = hash

        case .begin(let name):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .script
          setReadTimeout(0, on: descriptor)
          continuation.yield(.begun(connection, name: name))

        case .controllerBegin(let begin):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .script
          setReadTimeout(0, on: descriptor)
          continuation.yield(.controllerBegun(connection, begin))

          guard let package = readPackageBytes(from: connection, begin: begin) else { return }

          continuation.yield(.packageReceived(connection, package))

        case .fileBegin(let begin):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .script
          setReadTimeout(0, on: descriptor)
          continuation.yield(.fileBegun(connection, begin))

          guard let file = readFileBytes(from: connection, begin: begin) else { return }

          received = file

        case .chunk:
          refuseStream(
            connection,
            "The program sent a chunk of bytes that no begin announced, or more bytes than its begin "
              + "announced.")

          return

        case .undeclaredBegin(let begin):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .script
          setReadTimeout(0, on: descriptor)
          continuation.yield(.undeclaredBegun(connection, begin))

        case .directDeclaration(let json):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .script
          setReadTimeout(0, on: descriptor)
          continuation.yield(.directDeclared(connection, json: json))

        case .openBegin(let begin):
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .open
          setReadTimeout(0, on: descriptor)
          continuation.yield(.openBegun(connection, begin))

        case .questionBegin:
          guard role == .undeclared else { throw WireError.badValue("a second begin") }

          role = .questionOnly
          setReadTimeout(0, on: descriptor)
          continuation.yield(.questionBegun(connection))

        case .fileDeclaration(let json, let inputFolder):
          guard let file = received, !fileDeclared else {
            throw WireError.badValue("a declaration from a connection that began no file, or twice")
          }

          fileDeclared = true
          continuation.yield(
            .fileDeclared(connection, json: json, inputFolder: inputFolder, file: file))

        case .inputDescriptor:
          guard role == .script, received != nil, fileDeclared else {
            throw WireError.badValue(
              "an input descriptor from a connection that has not declared a script file")
          }

          let held = connection.socket.drainDescriptors()

          if held.count == 1 {
            continuation.yield(.inputDescribed(connection, ScriptInputDescriptor(held[0])))
          } else {
            for descriptor in held { Darwin.close(descriptor) }

            continuation.yield(.inputDescribed(connection, nil))
          }

        case .attach(let token):
          guard role == .undeclared else {
            throw WireError.badValue("a token after the connection began")
          }

          role = .repl
          setReadTimeout(0, on: descriptor)
          continuation.yield(.attached(connection, token: token))

        case .replLine(let text):
          guard role == .repl else {
            throw WireError.badValue("a line from a connection that is not a REPL")
          }

          continuation.yield(.replLine(connection, text))

        case .replEvaluating(let running):
          guard role == .repl else {
            throw WireError.badValue("an evaluating flag from a connection that is not a REPL")
          }

          continuation.yield(.replEvaluating(connection, running))

        case .pong(let nonce):
          guard role != .undeclared, role != .open else {
            throw WireError.badValue("a pong from a connection that has not begun, or an open")
          }

          continuation.yield(.pong(connection, nonce))

        case .memoryLimit:
          guard role == .repl else {
            throw WireError.badValue("a memory notice from a connection that is not a REPL")
          }

          continuation.yield(.replMemoryLimit(connection))

        case .request(let id, let call):
          guard role == .script || role == .repl || role == .questionOnly else {
            throw WireError.badValue("a call from a connection that has not begun, or an open")
          }

          guard role != .questionOnly || call.kind.power == .askUser else {
            throw WireError.badValue("a call other than a form call on a question-only session")
          }

          connection.slots.wait()

          guard !connection.isClosed else { return }

          continuation.yield(.request(connection, id: id, call: call))
        }
      } catch WireError.closed {
        return
      } catch {
        if !connection.isClosed {
          // A tag this build retired is an older program's begin. Its refusal names the retired
          // message, so the program can say what to do. Any other failure before the begin,
          // including a tag nobody ever used, is told nothing, as before.
          if role == .undeclared, let type = frameType,
            ScriptRetiredNames.current.retiresHelperMessage(tag: type),
            case WireError.notRecognized(let text) = error
          {
            try? connection.socket.send(ScriptAppMessage.controllerRefused(text).frame())
          }

          continuation.yield(.refused(connection.peer, .protocolViolation(describe(error))))
        }

        return
      }
    }
  }

  /// Reads the chunks a file begin announced, once the host allows them. The count is a claim the
  /// reader enforces: a stream that stops short, or runs past it, is refused. The bytes are hashed
  /// as they arrive. They are kept only for a file that came with a signature, since only the
  /// signature's check needs them whole.
  ///
  /// Returns nil when the connection ended, was refused, or broke the count. The reader then
  /// stops, so a refused peer's chunks are never read.
  private func readFileBytes(from connection: ScriptConnection, begin: FileBegin) -> ReceivedFile? {
    guard connection.awaitChunkPermission() != nil else { return nil }

    var hasher = SHA256()
    var kept: Data? = begin.signature == nil ? nil : Data()

    kept?.reserveCapacity(begin.byteCount)

    let complete = readChunks(
      from: connection, count: begin.byteCount,
      stopped: { count in
        "The script's bytes stopped after \(count) of the \(begin.byteCount) its begin announced."
      },
      overran: "The program sent more bytes than the \(begin.byteCount) its begin announced.",
      consume: { bytes in
        hasher.update(data: bytes)
        kept?.append(bytes)
      })

    guard complete else { return nil }

    return ReceivedFile(version: Data(hasher.finalize()), bytes: kept)
  }

  /// Reads a controller package's stream once the host allows it: the descriptor, the signature,
  /// the table of listed files, and then each file in the table's order. It reads the descriptor,
  /// the signature, and the table whole, since they are small and bounded, and checks them before
  /// it takes one byte of any file. Each file's chunks are hashed, and written for a native entry,
  /// before the next chunk is read, so one chunk is all it holds. A file that does not match the
  /// digest the descriptor lists ends the stream.
  ///
  /// The checks run on this thread, so no file byte is read before they pass and none of the work
  /// touches the main actor. The reader owns a native entry's partial run folder until it hands
  /// the finished snapshot over, and removes it on every path that does not.
  ///
  /// Returns nil when the connection ended or the stream was refused.
  private func readPackageBytes(from connection: ScriptConnection, begin: ControllerBegin)
    -> ReceivedPackage?
  {
    guard let grant = connection.awaitChunkPermission() else { return nil }

    do {
      try PackageManifest.checkAnnounced(begin)
    } catch {
      refuseContent(connection, error)

      return nil
    }

    func section(_ name: String, _ count: Int) -> Data? {
      var bytes = Data()

      bytes.reserveCapacity(count)

      let complete = readChunks(
        from: connection, count: count,
        stopped: { "\(name) stopped after \($0) of the \(count) bytes its begin announced." },
        overran: "The program sent more bytes than the \(count) its begin announced for \(name).",
        consume: { bytes.append($0) })

      return complete ? bytes : nil
    }

    guard let descriptor = section("controller.json", begin.descriptorBytes) else { return nil }

    var signature: Data?

    if let count = begin.signatureBytes {
      guard let bytes = section("controller.sig", count) else { return nil }

      signature = bytes
    }

    guard let counts = section("the table of files", begin.countsBytes) else { return nil }

    let manifest: PackageManifest

    do {
      manifest = try PackageManifest.check(
        descriptor: descriptor, signature: signature, counts: counts, entry: begin.entry,
        capabilities: begin.capabilities)
    } catch {
      refuseContent(connection, error)

      return nil
    }

    var writer: SnapshotWriter?

    if begin.entry == .native {
      guard let runsRoot = grant.runsRoot else { return nil }

      do {
        writer = try SnapshotWriter(manifest: manifest, descriptorBytes: descriptor, in: runsRoot)
      } catch {
        refuseContent(connection, error)

        return nil
      }
    }

    var handedOver = false

    defer { if !handedOver { writer?.abort() } }

    // The command exits when it learns of a refusal, so the run folder goes before any refusal is
    // sent. Removed after it, the folder could still be there when the run has ended for the
    // command.
    func refuse(_ error: any Error) {
      writer?.abort()
      refuseContent(connection, error)
    }

    let receiver = PackageReceiver(sink: writer)

    for file in manifest.files {
      do {
        try receiver.beginFile(file)
      } catch {
        refuse(error)

        return nil
      }

      let complete = readChunks(
        from: connection, count: file.count,
        stopped: {
          "\(file.path) stopped after \($0) of the \(file.count) bytes the package announced."
        },
        overran: "The program sent more bytes of \(file.path) than the \(file.count) the package "
          + "announced.",
        beforeRefusing: { writer?.abort() },
        consume: { try receiver.append($0) })

      guard complete else { return nil }

      do {
        try receiver.endFile()
      } catch {
        refuse(error)

        return nil
      }
    }

    let snapshot: ControllerSnapshot?

    do {
      snapshot = try writer?.finish()
    } catch {
      refuse(error)

      return nil
    }

    handedOver = true

    return ReceivedPackage(controller: manifest.controller, snapshot: snapshot)
  }

  /// Reads chunks until `count` bytes have gone to `consume`, one chunk at a time. A frame that is
  /// not a chunk, a stream that stops short, and a chunk that runs past the count are refused with
  /// the text the caller gives. A `consume` that throws refuses the stream with the error.
  ///
  /// Returns false when the connection ended, was refused, or broke the count. The caller then
  /// stops reading. `beforeRefusing` runs before any refusal goes out, so the caller can drop what
  /// the refused stream left behind before the peer hears of it.
  private func readChunks(
    from connection: ScriptConnection, count: Int, stopped: (Int) -> String, overran: String,
    beforeRefusing: () -> Void = {}, consume: (Data) throws -> Void
  ) -> Bool {
    var received = 0

    while received < count {
      do {
        let frame = try connection.socket.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))

        guard
          case .chunk(let bytes) = try ScriptHelperMessage.decode(
            type: frame.type, body: frame.body)
        else {
          beforeRefusing()
          refuseStream(connection, stopped(received))

          return false
        }

        guard bytes.count <= count - received else {
          beforeRefusing()
          refuseStream(connection, overran)

          return false
        }

        noteChunk()

        do {
          try consume(bytes)
        } catch {
          beforeRefusing()
          refuseContent(connection, error)

          return false
        }

        received += bytes.count
      } catch WireError.closed {
        return false
      } catch {
        beforeRefusing()

        if !connection.isClosed {
          continuation.yield(.refused(connection.peer, .protocolViolation(describe(error))))
        }

        return false
      }
    }

    return true
  }

  /// Tells the peer why its package is refused. A package that fails its checks is the command's
  /// to report, so this is no protocol violation and the host is not told of one.
  private func refuseContent(_ connection: ScriptConnection, _ error: any Error) {
    let text = "uniterm refused the controller: \(error)"

    try? connection.socket.send(ScriptAppMessage.controllerRefused(text).frame())
  }

  /// Tells the peer why its stream is refused, straight on the socket, since the reader closes the
  /// connection next and a queued reply could lose the race.
  private func refuseStream(_ connection: ScriptConnection, _ text: String) {
    try? connection.socket.send(ScriptAppMessage.controllerRefused(text).frame())
    continuation.yield(.refused(connection.peer, .protocolViolation(text)))
  }

  private func noteChunk() {
    lock.lock()
    chunkFrames += 1
    lock.unlock()
  }

  /// How many chunk frames the reader has taken off any connection. A test reads it to show that a
  /// refused peer's chunks were never read.
  var chunkFramesRead: Int {
    lock.lock()
    defer { lock.unlock() }

    return chunkFrames
  }

  /// Refuses a connection whose command identity does not hold, and tells the peer why when it can
  /// still read. Returns true when the connection was refused. It runs when the peer first
  /// declares what it is, so the refusal reaches the way the peer waits for its answer: a REPL
  /// reads an attach refusal, and every other declaration reads a controller refusal.
  private func refuseCommandIdentity(
    _ presented: Data?, of connection: ScriptConnection, answeringAttach: Bool
  ) -> Bool {
    guard let identityCheck else { return false }

    let peerPath = ProcessInspection.executablePath(of: connection.peer.pid)

    guard let text = identityCheck.refusal(presented: presented, peerPath: peerPath) else {
      return false
    }

    let answer: ScriptAppMessage = answeringAttach ? .attachRefused(text) : .controllerRefused(text)

    try? connection.socket.send(answer.frame())
    continuation.yield(.refused(connection.peer, .commandIdentity(text)))

    return true
  }

  private func describe(_ error: any Error) -> String {
    scriptWireText(error)
  }

  /// Zero removes the bound. A positive time is at least a millisecond, since a zero timeval
  /// means no timeout.
  private func setReadTimeout(_ seconds: TimeInterval, on descriptor: Int32) {
    let bounded = seconds > 0 ? max(seconds, 0.001) : 0
    let whole = bounded.rounded(.down)
    var timeout = timeval(
      tv_sec: Int(whole), tv_usec: Int32((bounded - whole) * 1_000_000))

    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  }

  /// Finds a connection by its ID. Returns nil when the connection is not found or has closed.
  public func findConnection(_ id: UInt64) -> ScriptConnection? {
    lock.lock()
    defer { lock.unlock() }

    return connections[id]
  }
}
