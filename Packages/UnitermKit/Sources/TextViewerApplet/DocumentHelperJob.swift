import AppletKit
import Darwin
import DocumentWire
import Foundation
import HelperHost
import LookupWire
import SourceAccess
import TextViewerModel

/// A regular file opened read-only for the helper. It owns the descriptor, which the helper
/// receives.
final class OpenedDocumentFile: @unchecked Sendable {
  let descriptor: Int32
  let path: String
  let size: Int

  /// Set when the descriptor belongs to a file a lookup helper opened, which closes it off the
  /// main thread. This file then closes nothing.
  private let owner: AnyObject?

  private init(descriptor: Int32, path: String, size: Int, owner: AnyObject? = nil) {
    self.descriptor = descriptor
    self.path = path
    self.size = size
    self.owner = owner
  }

  deinit {
    if owner == nil { Darwin.close(descriptor) }
  }

  /// Takes a file that closes itself, off the main thread, once nothing holds it.
  convenience init(owning file: LookupFile, path: String, size: Int) {
    self.init(
      descriptor: file.withDescriptor { $0 }, path: path, size: size, owner: file)
  }

  /// The decoder's file for a checked file, made inside the file's turn.
  static func reading(
    _ checked: CheckedFile, path: String, limit: Int, turn: ReadTurn
  ) throws -> OpenedDocumentFile {
    let size = try RegularFile.info(of: checked, path: path).get().size

    guard size <= limit else {
      throw FileReadError.tooLarge(path: path, bytes: size, limit: limit)
    }

    // The decoder maps what it is handed, and then waits on a drive with no limit. So a file of
    // another drive reaches it as a copy on this Mac, where there is room for one.
    if !turn.isOnStartupDisk,
      let copy = try LocalCopy.make(
        of: checked.file, path: path, size: size, limit: limit,
        isCancelled: { turn.isCancelled }, freeSpace: turn.freeSpace)
    {
      return OpenedDocumentFile(owning: copy.file, path: path, size: copy.size)
    }

    return try adopting(checked, path: path).get()
  }

  /// Reads from a file that was checked and opened already.
  static func adopting(_ checked: CheckedFile, path: String) -> Result<
    OpenedDocumentFile, SourceAccessError
  > {
    RegularFile.info(of: checked, path: path).map { info in
      let file = checked.file

      return OpenedDocumentFile(
        descriptor: file.withDescriptor { $0 }, path: path, size: info.size, owner: file)
    }
  }

  /// The decoder's file for an image that the Markdown page names, made inside the file's turn.
  /// `file` is kept open for as long as the result holds it.
  static func drawing(
    _ file: LookupFile, path: String, size: Int, limit: Int, turn: ReadTurn, held: LocalCopy.Held
  ) throws -> OpenedDocumentFile {
    guard size <= limit else {
      throw FileReadError.tooLarge(path: path, bytes: size, limit: limit)
    }

    if !turn.isOnStartupDisk,
      let copy = try LocalCopy.make(
        of: file, path: path, size: size, limit: limit, held: held,
        isCancelled: { turn.isCancelled }, freeSpace: turn.freeSpace)
    {
      return OpenedDocumentFile(owning: copy.file, path: path, size: copy.size)
    }

    return OpenedDocumentFile(owning: file, path: path, size: size)
  }

  /// Opens `path`, accepting only a regular file after symlinks are followed. The app never reads
  /// the bytes. The helper does, from this descriptor.
  static func open(path: String) -> Result<OpenedDocumentFile, SourceAccessError> {
    RegularFile.open(path: path).map {
      OpenedDocumentFile(descriptor: $0.descriptor, path: path, size: $0.info.size)
    }
  }
}

extension HelperLocation {
  /// The document decoder in the app bundle. A debug build honors `UNITERM_DOCUMENT_HELPER`.
  static var bundledDocumentDecoder: HelperLocation {
    bundled(named: "DocumentDecoder", debugOverride: "UNITERM_DOCUMENT_HELPER")
  }
}

/// Tuning for one decode. Tests shorten the times and the cap to reach each limit.
struct DocumentHelperSettings: Sendable {
  var location: HelperLocation
  var reaping = HelperReaping.system
  var limits = TextViewerLimits.standard
  var probeInterval: Duration = .milliseconds(250)
  var pongGrace: Duration = .seconds(3)

  /// Whether probes wait for the helper's first frame. Only tests set it, since they shorten the
  /// pong grace to reach a limit fast. On a loaded machine, a helper's start, or a stand-in shell's,
  /// can take longer than that short grace. The watchdog would then end it as unresponsive before
  /// the frame under test arrived. The app keeps the full grace, so it never sets it.
  var holdsProbesUntilFirstFrame = false

  static var bundled: DocumentHelperSettings {
    DocumentHelperSettings(location: .bundledDocumentDecoder)
  }
}

/// How one decode ended, short of a reply.
enum DocumentDecodeEnd: Error, Equatable, Sendable {
  /// The helper declined and kept running. The text is the helper's.
  case declined(DocumentFailureKind, String)

  /// The helper stopped, was stopped, or sent bytes the app refused.
  case helper(HelperEnd)

  /// The decode was cancelled by a newer open, a reload, or a close.
  case cancelled
}

/// One decode in one helper process.
///
/// The helper starts when `run` is called and is gone when it returns. Nothing keeps a helper
/// between documents, so none outlives its pane, and a reopened pane starts a fresh one. Cancelling
/// kills the process. The app ends the helper when its footprint passes the cap or the decode runs
/// past the time bound.
@MainActor
final class DocumentHelperJob {
  private let settings: DocumentHelperSettings
  private var process: HelperProcess?
  private var cancelled = false
  private var ended: HelperEnd?
  private var liveness: HelperLiveness
  private var watchdog: Task<Void, Never>?
  private var heardFrame = false

  /// The footprint last read, which tests report.
  private(set) var lastFootprint: Int?

  init(settings: DocumentHelperSettings) {
    self.settings = settings
    liveness = HelperLiveness(
      timeBound: settings.limits.decodeTimeBound, pongGrace: settings.pongGrace,
      footprintCap: settings.limits.footprintCap)
  }

  var processID: pid_t? { process?.pid }

  /// Ends the helper at once. A `run` in progress returns `cancelled`.
  func cancel() {
    cancelled = true
    watchdog?.cancel()
    process?.kill()
  }

  /// What the reply so far has settled, as the assembler of one kind of request reports it.
  private enum Progress<Value> {
    case pending
    case complete(Value)
    case declined(DocumentFailureKind, String)
  }

  func run(kind: DocumentKind, file: OpenedDocumentFile) async -> Result<
    DocumentReply, DocumentDecodeEnd
  > {
    let request: UInt32 = 1
    var assembler = DocumentReplyAssembler(request: request, limits: settings.limits.replyLimits)

    return await supervise(
      frame: DocumentAppMessage.decode(request: request, kind: kind).frame(),
      descriptor: file.descriptor
    ) { message in
      switch try assembler.accept(message) {
      case .pending: return .pending
      case .complete(let reply): return .complete(reply)
      case .failed(let kind, let text): return .declined(kind, text)
      }
    }
  }

  /// Draws page `page` of the PDF `file` holds, counted from 1, to fit inside `width` by `height`
  /// pixels. The helper starts for this one draw and is gone when it returns.
  func drawPage(file: OpenedDocumentFile, page: Int, width: Int, height: Int) async -> Result<
    RawImage, DocumentDecodeEnd
  > {
    let request: UInt32 = 1
    var assembler = PageReplyAssembler(
      request: request, width: width, height: height, maxPixels: settings.limits.maxImagePixels)

    return await supervise(
      frame: DocumentAppMessage.drawPage(
        request: request, page: UInt32(page), width: UInt32(width), height: UInt32(height)
      ).frame(),
      descriptor: file.descriptor
    ) { message in
      switch try assembler.accept(message) {
      case .pending: return .pending
      case .complete(let image): return .complete(image)
      case .failed(let kind, let text): return .declined(kind, text)
      }
    }
  }

  /// Reads the page count and the outline titles of the PDF `file` holds. The helper starts for
  /// this one request and is gone when it returns. The app reads no byte of the file.
  func pageIndex(file: OpenedDocumentFile) async -> Result<PageIndex, DocumentDecodeEnd> {
    let request: UInt32 = 1
    var assembler = PageIndexReplyAssembler(request: request)

    return await supervise(
      frame: DocumentAppMessage.pageIndex(request: request).frame(), descriptor: file.descriptor
    ) { message in
      switch try assembler.accept(message) {
      case .pending: return .pending
      case .complete(let index): return .complete(index)
      case .failed(let kind, let text): return .declined(kind, text)
      }
    }
  }

  private func supervise<Value>(
    frame: Data, descriptor: Int32, accept: (DocumentHelperMessage) throws -> Progress<Value>
  ) async -> Result<Value, DocumentDecodeEnd> {
    guard !cancelled else { return .failure(.cancelled) }

    guard let url = settings.location.url else {
      return .failure(
        .helper(.unavailable("The document reader is missing from this copy of uniterm.")))
    }

    let spawned: HelperProcess

    do {
      spawned = try HelperProcess.spawn(executable: url, reaping: settings.reaping)
    } catch {
      return .failure(.helper(.unavailable("The document reader could not start (\(error)).")))
    }

    process = spawned
    heardFrame = false
    defer { finish() }

    let stream = AsyncStream<HelperRead<DocumentHelperMessage>>.makeStream()

    spawned.startReading(
      threadName: "uniterm.document-helper.reader",
      bodyLimit: { DocumentHelperMessage.bodyLimit(type: $0) },
      decode: DocumentHelperMessage.decode(type:body:),
      deliver: { event in
        stream.continuation.yield(event)

        switch event {
        case .exitDelayed, .exited: stream.continuation.finish()
        case .message, .violation, .closed: break
        }
      })

    var sawHello = false

    // A send fails only once the helper's end of the socket has closed. The reader then reports why
    // the helper ended: a bad frame it refused, or an exit. That report decides the result below, so
    // a send that loses the race to the reader's kill never hides a misbehaving helper. The kill
    // makes sure the report comes.
    do {
      try spawned.socket.send(DocumentAppMessage.hello(version: DocumentProtocol.version).frame())
      try spawned.socket.send(frame, descriptor: descriptor)

      liveness.markBusy()
      startWatchdog()
    } catch {
      spawned.kill()
    }

    for await event in stream.stream {
      heardFrame = true

      if cancelled { return .failure(.cancelled) }

      if let ended { return .failure(.helper(ended)) }

      switch event {
      case .violation(let text):
        return .failure(.helper(.misbehaved(text)))

      // A helper that was cancelled or timed out has returned above, with no wait for its exit.
      // Otherwise the exit says how it ended.
      case .closed:
        watchdog?.cancel()
        continue

      case .exitDelayed:
        return .failure(.helper(.crashed("The document reader stopped.")))

      case .exited(let status):
        let text = "The document reader \(HelperProcess.describe(status: status))."

        return .failure(.helper(.crashed(text)))

      case .message(let message):
        if !sawHello {
          do {
            try DocumentHelperMessage.validateHello(message)
          } catch {
            return .failure(.helper(.versionMismatch))
          }

          sawHello = true
          continue
        }

        if case .pong(let value) = message {
          liveness.pong(value)
          continue
        }

        do {
          switch try accept(message) {
          case .pending: continue
          case .complete(let value): return .success(value)
          case .declined(let kind, let text): return .failure(.declined(kind, text))
          }
        } catch {
          return .failure(.helper(.misbehaved("\(error)")))
        }
      }
    }

    if cancelled { return .failure(.cancelled) }

    return .failure(.helper(ended ?? .crashed("The document reader stopped.")))
  }

  private func startWatchdog() {
    let interval = settings.probeInterval

    watchdog = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)

        guard let self, !Task.isCancelled else { return }

        self.probe()
      }
    }
  }

  private func probe() {
    guard let process, liveness.isBusy else { return }

    if settings.holdsProbesUntilFirstFrame && !heardFrame { return }

    let footprint = process.footprint()

    if let footprint { lastFootprint = footprint }

    switch liveness.probe(footprint: footprint) {
    case .healthy:
      break

    case .end(let reason):
      ended = reason
      process.kill()

    case .sendPing(let value):
      try? process.socket.send(DocumentAppMessage.ping(nonce: value).frame())
    }
  }

  private func finish() {
    watchdog?.cancel()
    watchdog = nil
    liveness.markIdle()
    process?.kill()
    process = nil
  }
}
