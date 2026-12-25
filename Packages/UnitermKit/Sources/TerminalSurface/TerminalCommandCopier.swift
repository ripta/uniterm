import AppKit

/// Reads a command's line or output a piece at a time, from any thread.
protocol TerminalCommandReader: Sendable {
  /// True once the session the command belongs to is closing.
  var isClosed: Bool { get }

  func read(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) -> Result<TerminalCommandText, TerminalCommandReadError>
}

/// Copies a command's text to the clipboard. An output can be as large as the scrollback, so it is
/// read off the main thread, a piece at a time, and the terminal runs on in between.
///
/// Only the newest copy writes, and only when nothing else wrote the clipboard since it began. A
/// copy never overwrites what the user copied after asking for it.
@MainActor
final class TerminalCommandCopier {
  /// The rows one piece reads, which is how long one piece holds the terminal's lock.
  nonisolated static let chunkRows = 512

  private let pasteboard: NSPasteboard
  private let chunkRows: Int
  private let awaitPrevious: @Sendable (Task<Gathered, Never>) async -> Void
  private var latest = 0

  /// The newest copy's reading. The next one waits for it to end, since the terminal keeps the place
  /// of one read only, and a late first piece would take it from the newer copy.
  private var reading: Task<Gathered, Never>?

  /// True while the copier keeps the newest copy's reading, and with it the text. A test reads it.
  var keepsText: Bool { reading != nil }

  /// `awaitPrevious` is how a newer copy waits for the reading before it to end. A test replaces it
  /// to learn that the newer copy is waiting.
  init(
    pasteboard: NSPasteboard, chunkRows: Int = TerminalCommandCopier.chunkRows,
    awaitPrevious: @escaping @Sendable (Task<Gathered, Never>) async -> Void = {
      _ = await $0.value
    }
  ) {
    self.pasteboard = pasteboard
    self.chunkRows = chunkRows
    self.awaitPrevious = awaitPrevious
  }

  func copy(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from reader: some TerminalCommandReader
  ) -> Task<TerminalCommandCopyOutcome, Never> {
    latest += 1

    let press = latest
    let changes = pasteboard.changeCount
    let rows = chunkRows
    let previous = reading
    let awaitPrevious = awaitPrevious

    previous?.cancel()

    let gathering = Task.detached(priority: .userInitiated) {
      if let previous { await awaitPrevious(previous) }

      return Self.gather(number, part: part, from: reader, chunkRows: rows)
    }
    reading = gathering

    return Task { @MainActor in
      let gathered = await gathering.value
      let outcome = self.write(gathered, press: press, changes: changes, reader: reader)

      // A finished reading keeps its text, up to a scrollback of it. A newer copy has put its own
      // here already.
      if press == self.latest { self.reading = nil }

      return outcome
    }
  }

  enum Gathered: Sendable {
    case text(String, trimmed: Bool)
    case failed(TerminalCommandCopyOutcome)
  }

  private nonisolated static func gather(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from reader: some TerminalCommandReader, chunkRows: Int
  ) -> Gathered {
    var pieces: [String] = []
    var position: TerminalCommandReadPosition?
    var trimmed = false

    repeat {
      guard !Task.isCancelled else { return .failed(.superseded) }

      switch reader.read(number, part: part, from: position, maxRows: chunkRows) {
      case .failure(let error):
        if reader.isClosed { return .failed(.closed) }

        switch error {
        case .gone: return .failed(.gone)
        case .lineUnknown: return .failed(.lineUnknown)
        case .failed: return .failed(.failed)
        }

      case .success(let piece):
        // Scrollback dropped the row the last piece ended on, so this one starts again from the
        // oldest row left.
        if position != nil && piece.isTrimmed { pieces = [] }

        trimmed = trimmed || piece.isTrimmed
        pieces.append(piece.text)
        position = piece.next
      }
    } while position != nil

    var text = pieces.joined()
    while text.last?.isNewline == true { text.removeLast() }

    return .text(text, trimmed: trimmed)
  }

  private func write(
    _ gathered: Gathered, press: Int, changes: Int, reader: some TerminalCommandReader
  ) -> TerminalCommandCopyOutcome {
    guard press == latest else { return .superseded }
    guard !reader.isClosed else { return .closed }

    switch gathered {
    case .failed(let outcome):
      return outcome

    case .text(let text, let trimmed):
      guard !text.isEmpty else { return .nothingToCopy }
      guard pasteboard.changeCount == changes else { return .clipboardChanged }

      pasteboard.clearContents()

      return pasteboard.setString(text, forType: .string) ? .copied(trimmed: trimmed) : .failed
    }
  }
}
