import Darwin
import Foundation
import SourceAccess
import Synchronization

/// Where a table's rows come from. A file is the usual source. A nested value that a cell holds
/// loads from memory through the same entry point, with no file behind it. A byte stream joins when
/// its first caller lands, and spools to a file for the formats that need random access.
public enum TableSource: Sendable, Equatable {
  /// A file. `sheet` names the sheet of a workbook to read, and the first visible sheet shows when
  /// it is nil or the workbook has no sheet of that name. Other formats ignore it.
  case file(URL, sheet: String? = nil)

  /// A file that was checked and opened for this open. Its first read reads that file, and `URL`
  /// is its path, at which the helper of its drive opens every later read.
  case opened(SourceFile, URL, sheet: String? = nil)

  /// A JSON value that a nested cell holds, shown as a table of its own. `name` stands in for a
  /// path in messages.
  case embeddedJSON(name: String, bytes: [UInt8])
}

/// How far a load has come.
public struct LoadProgress: Sendable, Equatable {
  public var bytesRead = 0
  public var totalBytes = 0

  /// Rows that a size cap cut short. See `CSVParser`.
  public var truncatedRows = 0

  /// The sheets a workbook offers, in order. Empty for a file that is not a workbook.
  public var sheets: [String] = []

  /// The sheet the rows come from.
  public var selectedSheet: String?

  public var fraction: Double? {
    totalBytes > 0 ? min(1, Double(bytesRead) / Double(totalBytes)) : nil
  }
}

/// Why a load ended.
public enum LoadEnd: Sendable, Equatable {
  case completed

  /// The memory budget ran out. The snapshot holds the first rows of the file.
  case stoppedAtBudget

  /// The system warned about memory. The snapshot holds the first rows of the file.
  case stoppedLowMemory

  /// Every open file together reached the budget's ceiling. The snapshot holds the first rows of
  /// the file.
  case stoppedAtCeiling

  case failed(TableLoadError)
  case cancelled

  /// True when the load ended early with the first rows of the file.
  var isStoppedEarly: Bool {
    self == .stoppedAtBudget || self == .stoppedLowMemory || self == .stoppedAtCeiling
  }
}

public enum LoadEvent: Sendable {
  case snapshot(TableSnapshot, LoadProgress)
  case finished(TableSnapshot, LoadEnd, LoadProgress)

  /// Which file the load reads.
  case read(FileIdentity)

  /// The path of a handed file holds another file than the one read. It may come after `finished`.
  case pathReplaced
}

/// One load of a session, as its loader runs it: what to read, the budget it reads under, and the
/// turn it takes on its file's drive.
public struct TableRead: Sendable {
  /// What the rows come from.
  public enum Content: Sendable {
    /// A file, with what gives it open. `checksPath` is set for a file that was handed over open,
    /// whose path may hold another file by now.
    case file(URL, sheet: String?, from: SourceFile, checksPath: Bool)

    case embeddedJSON(name: String, bytes: [UInt8])
  }

  public let content: Content
  public let lease: TableBudget.Lease
  public let pageTarget: Int
  public let kind: ReadKind

  /// Gives the read its turn on a drive, and says what a path holds.
  let sources: SourceResolver

  /// Where the read notes the file it opened.
  let trail: ReadTrail

  let isSelected: @MainActor () -> Bool
  let waiting: DriveWaiting?

  /// The file the rows come from, or nil for a value held in memory.
  public var url: URL? {
    if case .file(let url, _, _, _) = content { return url }

    return nil
  }
}

/// Reads a source into a snapshot of rows, off the main thread, under a memory budget.
///
/// The loader reads regular files only. A FIFO, a device, or a socket is refused before any read.
/// The rows go into pages of about `pageTarget` bytes. Each page reserves its cost from the lease when
/// it seals. A page the budget refuses is dropped, and the load ends with the pages before it.
public enum TableLoader {
  /// The size at which the row page being filled seals.
  public static let defaultPageTarget = 1 << 20

  /// The least time between two snapshots of a running load.
  static let snapshotInterval = Duration.milliseconds(100)

  /// Runs one load of a session. A value held in memory is parsed on Swift's shared threads. A
  /// file is read on a thread of its drive, in one of the drive's places, which the load keeps until
  /// its last chunk is parsed. The helper of the drive opens it, so nothing here goes by the path.
  ///
  /// The path of a handed file may hold another file by the time it is read, on another drive than
  /// the file's. The helper is asked beside the read, once the load has its place, and the load
  /// returns when it has answered.
  @MainActor
  public static func load(_ read: TableRead, emit: @escaping @Sendable (LoadEvent) -> Void) async {
    switch read.content {
    case .embeddedJSON(let name, let bytes):
      await parse(embedded: bytes, name: name, for: read, emit: emit)

    case .file(let url, let sheet, let file, let checksPath):
      let lease = read.lease
      let target = read.pageTarget
      let pages = LoadedPages()
      let look = PathLook()
      let sources = read.sources

      do {
        // A read that is stuck on its drive outlives the cancel, so its rows are let go here.
        try await withTaskCancellationHandler {
          try await sources.reads.read(
            file, as: read.kind, isSelected: read.isSelected, waiting: read.waiting
          ) { checked, turn in
            // Noted before the first row, so no row is ever shown ahead of it.
            read.trail.note(checked, for: [url.path])

            loadBlocking(
              .file(url, sheet: sheet), lease: lease, pageTarget: target, limits: .standard,
              checked: checked, pages: pages, isCancelled: { turn.isCancelled }
            ) { event in
              emit(event)

              // No answer says nothing, and neither does a path that holds nothing now.
              if checksPath, case .read(let identity) = event {
                look.start {
                  if let there = await sources.identity(at: url.path), there != identity {
                    emit(.pathReplaced)
                  }
                }
              }
            }
          }

          await look.answered()
        } onCancel: {
          pages.drop()
          look.cancel()
        }
      } catch {
        let end: LoadEnd

        switch error {
        case is CancellationError:
          end = .cancelled

        case let error as SourceAccessError:
          end = .failed(TableLoadError(error))

        case let error as SourceUncheckedError:
          end = .failed(.unchecked(path: url.path, reason: error.reason))

        default:
          end = .failed(.unreadable(path: url.path, reason: error.localizedDescription))
        }

        emit(.finished(.empty, end, LoadProgress()))
      }
    }
  }

  @concurrent
  private static func parse(
    embedded bytes: [UInt8], name: String, for read: TableRead,
    emit: @escaping @Sendable (LoadEvent) -> Void
  ) async {
    loadBlocking(
      .embeddedJSON(name: name, bytes: bytes), lease: read.lease, pageTarget: read.pageTarget,
      limits: .standard, isCancelled: { Task.isCancelled }, emit: emit)
  }

  /// The same load with the spreadsheet caps spelled out. Tests and the fuzzer shrink them to
  /// reach a cap with a small file.
  static func loadBlocking(
    _ source: TableSource, lease: TableBudget.Lease, pageTarget: Int = defaultPageTarget,
    limits: SpreadsheetLimits, checked: CheckedFile? = nil,
    pages: LoadedPages = LoadedPages(), isCancelled: @escaping @Sendable () -> Bool = { false },
    emit: @escaping (LoadEvent) -> Void
  ) {
    var run = LoadRun(
      lease: lease, pageTarget: pageTarget, limits: limits, loaded: pages,
      isCancelled: isCancelled, emit: emit)

    switch source {
    case .file(let url, let sheet):
      run.load(file: url, sheet: sheet, checked: checked)

    case .opened(_, let url, let sheet):
      run.load(file: url, sheet: sheet, checked: checked)

    case .embeddedJSON(let name, let bytes):
      run.load(embedded: bytes, name: name)
    }
  }

  /// The same load on the calling thread. Tests and the fuzzer call it directly.
  public static func loadBlocking(
    _ source: TableSource, lease: TableBudget.Lease, pageTarget: Int = defaultPageTarget,
    isCancelled: @escaping @Sendable () -> Bool = { false }, emit: @escaping (LoadEvent) -> Void
  ) {
    loadBlocking(
      source, lease: lease, pageTarget: pageTarget, limits: .standard, isCancelled: isCancelled,
      emit: emit)
  }
}

/// The look at a handed file's path, which runs beside the read and is withdrawn with the load.
private final class PathLook: Sendable {
  private let held = Mutex<(task: Task<Void, Never>?, isCancelled: Bool)>((nil, false))

  func start(_ look: @escaping @Sendable () async -> Void) {
    held.withLock { held in
      if !held.isCancelled { held.task = Task { await look() } }
    }
  }

  func answered() async {
    await held.withLock { $0.task }?.value
  }

  func cancel() {
    held.withLock { held in
      held.isCancelled = true
      held.task?.cancel()
    }
  }
}

/// The sealed pages of one load, which a cancel empties from outside the thread that fills them.
/// Only the page being filled and the chunk being parsed stay with a read that is stuck. Nothing
/// counts the pages once the load is cancelled, so a drive that never answers cannot use up the
/// memory that other loads get.
final class LoadedPages: Sendable {
  private let held = Mutex<(pages: [RowPage], isDropped: Bool)>(([], false))

  var all: [RowPage] { held.withLock { $0.pages } }

  func append(_ page: RowPage) {
    held.withLock { held in
      if !held.isDropped { held.pages.append(page) }
    }
  }

  func drop() {
    held.withLock { $0 = ([], true) }
  }
}

struct LoadRun {
  let lease: TableBudget.Lease
  let pageTarget: Int
  let limits: SpreadsheetLimits
  let isCancelled: @Sendable () -> Bool
  let emit: (LoadEvent) -> Void

  private let loaded: LoadedPages

  /// The sealed pages.
  var pages: [RowPage] { loaded.all }

  var builder = RowPageBuilder()
  var progress = LoadProgress()
  var end: LoadEnd?

  private var header: [String]?
  private var maxCells = 0
  private var firstRow = true
  private var lastSnapshot = ContinuousClock.now

  /// How far into the file `fill` has read.
  private var offset = 0

  var json = JSONReadState()
  var sheet = SheetReadState()

  init(
    lease: TableBudget.Lease, pageTarget: Int, limits: SpreadsheetLimits, loaded: LoadedPages,
    isCancelled: @escaping @Sendable () -> Bool, emit: @escaping (LoadEvent) -> Void
  ) {
    self.loaded = loaded
    self.lease = lease
    self.pageTarget = pageTarget
    self.limits = limits
    self.isCancelled = isCancelled
    self.emit = emit
  }

  mutating func load(file url: URL, sheet: String?, checked: CheckedFile?) {
    let path = url.path
    let ext = url.pathExtension.lowercased()

    let descriptor: Int32
    let info: RegularFile.Info

    if let checked {
      switch RegularFile.info(of: checked, path: path) {
      case .failure(let error):
        finish(.failed(TableLoadError(error)))
        return

      case .success(let found):
        descriptor = checked.file.withDescriptor { $0 }
        info = found
      }
    } else {
      switch RegularFile.open(path: path) {
      case .failure(let error):
        finish(.failed(TableLoadError(error)))
        return

      case .success(let opened):
        descriptor = opened.descriptor
        info = opened.info
      }
    }

    // A checked file's descriptor is its own to close, off the threads that read.
    defer {
      if checked == nil { close(descriptor) }
    }

    defer { withExtendedLifetime(checked) {} }

    var status = stat()

    if fstat(descriptor, &status) == 0 {
      emit(.read(FileIdentity(status)))
    }

    switch Format.of(extension: ext) {
    case .unsupported(let description):
      finish(.failed(.unsupportedFormat(path: path, description: description)))
      return

    case .csv:
      progress.totalBytes = info.size
      readCSV(from: descriptor, fileExtension: ext, path: path)

    case .json:
      progress.totalBytes = info.size
      readJSON(from: descriptor, fileExtension: ext, path: path)

    case .spreadsheet:
      progress.totalBytes = info.size
      readSpreadsheet(
        from: descriptor, fileSize: info.size, path: path, sheet: sheet)
    }
  }

  private mutating func readCSV(from descriptor: Int32, fileExtension: String, path: String) {
    var chunk = [UInt8](repeating: 0, count: 256 << 10)
    var sample: [UInt8] = []
    var atEnd = false

    while sample.count < CSVRule.sampleSize, !atEnd {
      guard let count = fill(descriptor, &chunk, into: &sample, path: path) else { return }

      atEnd = count == 0
    }

    let head = Array(sample.prefix(CSVRule.sampleSize))
    let (encoding, bom) = CSVRule.encoding(
      of: head, isWholeFile: atEnd && head.count == sample.count)

    var sniffed: [UInt8] = []
    var sniffer = TextTranscoder(encoding)
    sniffer.convert(head[bom...], final: false, into: &sniffed)

    var transcoder = TextTranscoder(encoding)
    var text: [UInt8] = []
    transcoder.convert(sample[bom...], final: atEnd, into: &text)

    var parser = CSVParser(
      delimiter: CSVRule.delimiter(in: sniffed, fileExtension: fileExtension))

    feed(&parser, text[...], final: atEnd)

    var raw: [UInt8] = []

    while !atEnd, end == nil {
      raw.removeAll(keepingCapacity: true)

      guard let count = fill(descriptor, &chunk, into: &raw, path: path) else { return }

      atEnd = count == 0
      text.removeAll(keepingCapacity: true)
      transcoder.convert(raw[...], final: atEnd, into: &text)
      feed(&parser, text[...], final: atEnd)
    }

    guard end == nil else { return }

    progress.truncatedRows = parser.truncatedRows

    if !sealPage() { return }

    finish(.completed)
  }

  /// Reads one chunk and appends it to `bytes`. Returns the count, or nil after the load has ended,
  /// with the read's error or because it was cancelled.
  mutating func fill(
    _ descriptor: Int32, _ chunk: inout [UInt8], into bytes: inout [UInt8], path: String
  ) -> Int? {
    if isCancelled() {
      finish(.cancelled)
      return nil
    }

    while true {
      // No read position moves, since a passed descriptor shares its position with every copy.
      let count = chunk.withUnsafeMutableBytes {
        pread(descriptor, $0.baseAddress, $0.count, off_t(offset))
      }

      if count < 0 {
        if errno == EINTR { continue }

        finish(.failed(.posix(errno, path: path)))
        return nil
      }

      bytes.append(contentsOf: chunk[0..<count])
      offset += count
      progress.bytesRead += count
      return count
    }
  }

  private mutating func feed(_ parser: inout CSVParser, _ text: ArraySlice<UInt8>, final: Bool) {
    guard end == nil else { return }

    parser.feed(text) { row, ends in
      accept(row: row, ends: ends)
      return end == nil
    }

    if final, end == nil {
      parser.finish { row, ends in
        accept(row: row, ends: ends)
        return end == nil
      }
    }

    progress.truncatedRows = parser.truncatedRows
    publishIfDue()
  }

  private mutating func accept(row: [UInt8], ends: [UInt32]) {
    if firstRow {
      firstRow = false
      var start = 0
      var cells: [String] = []

      for cellEnd in ends {
        cells.append(String(decoding: row[start..<Int(cellEnd)], as: UTF8.self))
        start = Int(cellEnd)
      }

      maxCells = max(maxCells, cells.count)

      if CSVRule.isHeader(cells) {
        header = cells
        return
      }
    }

    maxCells = max(maxCells, ends.count)
    builder.append(row: row, ends: ends)

    if builder.cost >= pageTarget {
      _ = sealPage()
    }
  }

  /// Checks for cancellation once in 256 rows, so a read of small rows stays cheap.
  ///
  /// Ends the load and returns true when it was cancelled.
  mutating func cancelled(atRow count: Int) -> Bool {
    guard count & 0xFF == 0, isCancelled() else { return false }

    finish(.cancelled)
    return true
  }

  /// Moves the page being filled into the sealed pages, if the budget lets it. Returns false after
  /// the load ended because it did not.
  mutating func sealPage() -> Bool {
    guard builder.rowCount > 0 else { return true }

    let page = builder.sealed()

    switch lease.reserve(page.cost) {
    case .granted:
      loaded.append(page)
      builder.reset()
      return true

    case .overBudget:
      finish(.stoppedAtBudget)
      return false

    case .memoryPressure:
      finish(.stoppedLowMemory)
      return false

    case .overCeiling:
      finish(.stoppedAtCeiling)
      return false

    case .released:
      finish(.cancelled)
      return false
    }
  }

  func snapshot(includingPartialPage: Bool) -> TableSnapshot {
    var all = pages

    if includingPartialPage, builder.rowCount > 0 {
      all.append(builder.sealed())
    }

    if json.isActive {
      return TableSnapshot(columns: json.columns.columns, pages: all)
    }

    if sheet.isActive {
      return TableSnapshot(
        columns: TableColumn.columns(
          header: sheet.header, count: max(sheet.columns, sheet.header?.count ?? 0)),
        pages: all)
    }

    let count = max(maxCells, header?.count ?? 0)
    return TableSnapshot(columns: TableColumn.columns(header: header, count: count), pages: all)
  }

  mutating func publishIfDue() {
    guard end == nil else { return }

    let now = ContinuousClock.now

    guard now - lastSnapshot >= TableLoader.snapshotInterval else { return }

    lastSnapshot = now
    emit(.snapshot(snapshot(includingPartialPage: true), progress))
  }

  /// Ends the load. A load that stopped early still reports the rows it holds.
  mutating func finish(_ reason: LoadEnd) {
    guard end == nil else { return }

    end = reason

    switch reason {
    case .failed, .cancelled:
      emit(.finished(.empty, reason, progress))

    case .completed, .stoppedAtBudget, .stoppedLowMemory, .stoppedAtCeiling:
      emit(.finished(snapshot(includingPartialPage: false), reason, progress))
    }
  }
}

private enum Format {
  case csv
  case json
  case spreadsheet
  case unsupported(description: String)

  /// The format a file name's extension names. CSV, TSV, and JSON load. A GeoJSON file is JSON, so it
  /// loads too. The spreadsheet extensions go to the workbook reader, which decides by content
  /// whether it is a workbook it can read or a format it names and refuses. The rest say that the
  /// viewer does not read them.
  static func of(extension ext: String) -> Format {
    switch ext {
    case "csv", "tsv", "tab":
      return .csv

    case "json", "jsonl", "ndjson", "geojson":
      return .json

    case "xlsx", "xlsm", "xls", "xlsb":
      return .spreadsheet

    case "":
      return .unsupported(description: "a file with no extension")

    default:
      return .unsupported(description: "a .\(ext) file")
    }
  }
}
