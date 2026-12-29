import Darwin
import DocumentWire
import Foundation
import HelperHost
import LookupWire
import SourceAccess
import TextViewerModel

/// A PDF's page count and the first outline title of each page that has one, by ascending page.
public struct PDFPageIndexResult: Equatable, Sendable {
  public struct Title: Equatable, Sendable {
    public let page: Int
    public let title: String

    public init(page: Int, title: String) {
      self.page = page
      self.title = title
    }
  }

  public let pageCount: Int
  public let titles: [Title]

  public init(pageCount: Int, titles: [Title]) {
    self.pageCount = pageCount
    self.titles = titles
  }
}

/// Why a page index was not made. The text is the user's to read.
public enum PDFPageIndexFailure: Error, Equatable, Sendable {
  /// The file is not a PDF, is locked, or is past a limit the reader keeps. The text says which.
  case declined(String)

  /// The reader could not start, stopped, or sent what the app refused.
  case helper(String)

  /// The request was cancelled, and has no answer.
  case cancelled
}

/// Reads a PDF's page count and outline in the sandboxed document helper, on a descriptor the
/// caller owns.
///
/// The app never reads the file's bytes. The helper starts for this one request and is gone when it
/// returns. Cancelling the task that awaits the index kills the helper.
public enum PDFPageIndexer {
  /// Indexes the PDF `descriptor` holds. The descriptor is duplicated, so the caller's own copy
  /// keeps its offset and stays open. Anything but a regular file within the viewer's PDF cap is
  /// declined without starting a helper.
  @MainActor
  public static func index(descriptor: Int32, reads: DriveReads = .shared) async -> Result<
    PDFPageIndexResult, PDFPageIndexFailure
  > {
    await index(descriptor: descriptor, settings: .bundled, reads: reads)
  }

  @MainActor
  static func index(
    descriptor: Int32, settings: DocumentHelperSettings, reads: DriveReads = .shared
  ) async -> Result<PDFPageIndexResult, PDFPageIndexFailure> {
    // A duplicate made here closes off the main thread, as the last close of it may have to.
    let copy = dup(descriptor)

    guard copy >= 0 else { return .failure(.helper("The PDF could not be opened.")) }

    let passed = LookupFile.passed(copy)
    let limit = settings.limits.maxPDFBytes
    let file: OpenedDocumentFile

    do {
      file = try await reads.run(onDriveOfOpen: copy, as: .view) { turn in
        try reading(passed, limit: limit, turn: turn)
      }
    } catch is CancellationError {
      return .failure(.cancelled)
    } catch let failure as PDFPageIndexFailure {
      return .failure(failure)
    } catch let error as LocalCopyError {
      return .failure(.helper(error.message(for: "The PDF")))
    } catch FileReadError.access(let error) where error.stoppedDriveReason != nil {
      return .failure(.helper("The PDF could not be read: \(error.stoppedDriveReason ?? "")."))
    } catch {
      return .failure(.helper("The PDF could not be opened."))
    }

    let job = DocumentHelperJob(settings: settings)

    let outcome = await withTaskCancellationHandler {
      await job.pageIndex(file: file)
    } onCancel: {
      Task { @MainActor in job.cancel() }
    }

    switch outcome {
    case .success(let index):
      return .success(
        PDFPageIndexResult(
          pageCount: index.pageCount,
          titles: index.titles.map { PDFPageIndexResult.Title(page: $0.page, title: $0.title) }))

    case .failure(.cancelled):
      return .failure(.cancelled)

    case .failure(.declined(let kind, _)):
      return .failure(.declined(text(for: kind)))

    case .failure(.helper(let end)):
      return .failure(.helper(text(for: end)))
    }
  }

  /// The helper's file for the passed one. It asks the file's drive, so it runs inside its turn.
  private nonisolated static func reading(
    _ passed: LookupFile, limit: Int, turn: ReadTurn
  ) throws -> OpenedDocumentFile {
    var info = stat()

    guard passed.withDescriptor({ fstat($0, &info) }) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw PDFPageIndexFailure.declined("The input is not a regular file.")
    }

    let size = Int(info.st_size)
    let tooLarge = PDFPageIndexFailure.declined(
      "The PDF is over the \(limit) bytes the viewer shows. Pick a smaller file.")

    guard size <= limit else { throw tooLarge }

    do {
      if !turn.isOnStartupDisk,
        let copy = try LocalCopy.make(
          of: passed, path: "", size: size, limit: limit, isCancelled: { turn.isCancelled },
          freeSpace: turn.freeSpace)
      {
        return OpenedDocumentFile(owning: copy.file, path: "", size: copy.size)
      }
    } catch FileReadError.tooLarge {
      throw tooLarge
    }

    return OpenedDocumentFile(owning: passed, path: "", size: size)
  }

  /// The helper is untrusted, so none of its bytes reach the user's terminal. Each kind has one
  /// fixed text that the app owns.
  static func text(for kind: DocumentFailureKind) -> String {
    switch kind {
    case .unreadable:
      return "The PDF could not be read. It may be locked, damaged, or not a PDF."
    case .limit:
      return "The PDF is past a limit the document reader keeps."
    case .noSource:
      return "The document reader was given no file."
    }
  }

  static func text(for end: HelperEnd) -> String {
    switch end {
    case .crashed: return "The document reader stopped while reading the PDF."
    case .unresponsive: return "The document reader stopped answering."
    case .overranTimeBound: return "The PDF took longer to read than the time bound allows."
    case .overFootprint: return "The PDF needs more memory than the document reader may use."
    case .misbehaved: return "The document reader sent an answer that uniterm refused."
    case .versionMismatch: return "The document reader does not match this uniterm."
    case .unavailable: return "The document reader could not start."
    }
  }
}
