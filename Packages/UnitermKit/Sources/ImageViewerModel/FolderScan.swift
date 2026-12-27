import Foundation
import LookupWire
import SourceAccess
import os

/// What a folder scan reports.
public enum ScanUpdate: Sendable, Equatable {
  /// More images, in the order the disk gave them.
  case batch([ListedImage])

  /// How many images are not in the listing because their names are not valid UTF-8. It comes
  /// before `finished`, and only when there is one.
  case leftOut(Int)

  /// Every image has been reported.
  case finished

  /// Every image, in `sort` order. The scan sorted them off the main thread, just before
  /// `finished`, so the main thread need not.
  case ordered(ImageSort, [ListedImage])

  /// The folder could not be read to its end. Batches already reported stand.
  case failed(FolderFailure)
}

/// How a scan paces itself. Tests shrink the batch, hold the scan between batches, and end the wait
/// for links by hand.
public struct ScanPace: Sendable {
  public var batchSize: Int

  /// Runs off the main thread before each batch is handed over. A test blocks in it to keep a scan
  /// partial.
  public var beforeBatch: (@Sendable (Int) -> Void)?

  /// Stands in for the bytes of each entry's name. A test uses it, since the local disk holds no
  /// name that is not valid UTF-8.
  public var entryBytes: (@Sendable ([UInt8]) -> [UInt8])?

  /// How long the listing waits for what its links lead to after the last answer. A link on a drive
  /// that does not answer is then listed by its name.
  public var linkPatience: Duration = .seconds(2)

  /// How long the listing holds back what it already knows while links are looked up.
  public var linkHold: Duration = .milliseconds(500)

  public var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

  public init(
    batchSize: Int = 256, beforeBatch: (@Sendable (Int) -> Void)? = nil,
    entryBytes: (@Sendable ([UInt8]) -> [UInt8])? = nil
  ) {
    self.batchSize = batchSize
    self.beforeBatch = beforeBatch
    self.entryBytes = entryBytes
  }
}

extension OpenedFolder {
  /// The images of the folder in `sort` order. Hidden files and subfolders are left out, and a
  /// file is an image when `types` says its name is one.
  public func list(supporting types: SupportedImageTypes, sort: ImageSort) async -> Result<
    [ListedImage], FolderFailure
  > {
    var images: [ListedImage] = []

    let result = await scan(supporting: types, pace: ScanPace()) {
      images.append(contentsOf: $0)
    }

    return result.map { _ in FolderListing.sorted(images, by: sort) }
  }

  /// A listed link that has yet to be looked at.
  private struct Link {
    /// The name as text, or nil when it is not valid UTF-8.
    let name: String?
    let bytes: Data
    let modified: Double
  }

  /// Reads the folder and hands the images over in full batches, in the order the disk gives them.
  /// A scan of a large folder reports as it goes, so the caller can show an image before the scan
  /// ends. What is left of the last batch goes with the images that links lead to.
  ///
  /// An image whose name is not valid UTF-8 is not listed, since a repaired name can name another
  /// file. The result counts those, so the caller can say so.
  func scan(
    supporting types: SupportedImageTypes, pace: ScanPace, ask: SourceAsk = SourceAsk(),
    isolation: isolated (any Actor)? = #isolation, deliver: ([ListedImage]) -> Void
  ) async -> Result<Int, FolderFailure> {
    var batch: [ListedImage] = []
    var links: [Link] = []
    var seen = Set<Data>()
    var leftOut = 0

    func add(_ name: String?, modified: Double) {
      guard let name else {
        leftOut += 1
        return
      }

      batch.append(ListedImage(name: name, modified: modified))

      if batch.count >= pace.batchSize {
        deliver(batch)
        batch = []
      }
    }

    // A scoped folder never follows a link while it lists. Whether a link's target exists, and
    // what it is, would tell a controller about a file outside its scope. The link counts as an
    // image by its name, and opening it later goes through the scope.
    for await read in access.list(folder, !isScoped, ask) {
      if Task.isCancelled { return .success(leftOut) }

      switch read {
      case .entries(let entries):
        // A listing that starts over gives the same names again.
        for entry in entries where seen.insert(entry.name).inserted {
          var bytes = [UInt8](entry.name)

          if let entryBytes = pace.entryBytes { bytes = entryBytes(bytes) }

          guard bytes.first != UInt8(ascii: ".") else { continue }

          let name = String(validating: bytes, as: UTF8.self)

          // The extension alone says whether a name with no text is an image's.
          guard types.supports(fileName: name ?? Self.standIn(for: bytes)),
            let details = entry.details
          else { continue }

          let modified =
            Double(details.modifiedSeconds) + Double(details.modifiedNanoseconds) / 1_000_000_000

          switch entry.kind {
          case .regularFile: add(name, modified: modified)
          case .link where isScoped: add(name, modified: modified)
          case .link: links.append(Link(name: name, bytes: entry.name, modified: modified))
          default: break
          }
        }

      case .finished:
        break

      case .failed(let failure):
        if !batch.isEmpty { deliver(batch) }

        return .failure(failure)
      }
    }

    let found = await targets(of: links, pace: pace) {
      // What is known is shown while the links are still looked up.
      if !batch.isEmpty {
        deliver(batch)
        batch = []
      }
    }

    for (link, target) in zip(links, found) {
      switch target {
      case .file(_, let modified): add(link.name, modified: modified)

      // Nothing says that it is no image, so it is listed by its name.
      case .unchecked: add(link.name, modified: link.modified)

      case .other: break
      }
    }

    if !batch.isEmpty { deliver(batch) }

    return .success(leftOut)
  }

  /// What each link leads to. The wait ends once no link has answered for `linkPatience`, so one
  /// that leads to a drive that stopped answering holds back nothing. `overdue` runs once when they
  /// have taken `linkHold`.
  private func targets(
    of links: [Link], pace: ScanPace, isolation: isolated (any Actor)? = #isolation,
    overdue: () -> Void
  ) async -> [NameTarget] {
    enum Waited {
      case link(Int, NameTarget)
      case overdue
      case patienceEnded
    }

    var found = [NameTarget](repeating: .unchecked, count: links.count)

    guard !links.isEmpty else { return found }

    let prefix = Data(path.utf8) + Data("/".utf8)
    let answered = OSAllocatedUnfairLock(initialState: 0)

    await withTaskGroup(of: Waited?.self) { group in
      for (index, link) in links.enumerated() {
        group.addTask { [access] in .link(index, await access.target(prefix + link.bytes)) }
      }

      group.addTask {
        var last: Int

        repeat {
          last = answered.withLock { $0 }

          do {
            try await pace.sleep(pace.linkPatience)
          } catch {
            return nil
          }
        } while last != answered.withLock({ $0 })

        return .patienceEnded
      }

      group.addTask {
        do {
          try await pace.sleep(pace.linkHold)
        } catch {
          return nil
        }

        return .overdue
      }

      var left = links.count

      results: for await result in group {
        switch result {
        case .link(let index, let target):
          found[index] = target
          answered.withLock { $0 += 1 }
          left -= 1

          if left == 0 { break results }

        case .overdue:
          overdue()

        case .patienceEnded, nil:
          break results
        }
      }

      group.cancelAll()
    }

    return found
  }

  /// A name with the extension of `bytes`, for asking what kind of file they name. It names no file.
  private static func standIn(for bytes: [UInt8]) -> String {
    let parts = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)

    guard parts.count > 1, let last = parts.last,
      let ext = String(validating: Array(last), as: UTF8.self)
    else { return "" }

    return "x." + ext
  }
}

public enum FolderScan {
  /// Scans `folder` off the main thread and reports through the stream. Ending the stream's
  /// consumer stops the scan and withdraws its lookups.
  public static func updates(
    of folder: OpenedFolder, supporting types: SupportedImageTypes, sort: ImageSort,
    pace: ScanPace = ScanPace(), ask: SourceAsk = SourceAsk()
  ) -> AsyncStream<ScanUpdate> {
    AsyncStream { continuation in
      let scan = Task.detached(priority: .userInitiated) {
        var batches = 0
        var everything: [ListedImage] = []

        let result = await folder.scan(supporting: types, pace: pace, ask: ask) { batch in
          pace.beforeBatch?(batches)
          batches += 1
          everything.append(contentsOf: batch)
          continuation.yield(.batch(batch))
        }

        switch result {
        case .success(let leftOut):
          if leftOut > 0 { continuation.yield(.leftOut(leftOut)) }

          if !Task.isCancelled {
            continuation.yield(.ordered(sort, FolderListing.sorted(everything, by: sort)))
          }

          continuation.yield(.finished)
        case .failure(let failure): continuation.yield(.failed(failure))
        }

        continuation.finish()
      }

      continuation.onTermination = { _ in scan.cancel() }
    }
  }
}
