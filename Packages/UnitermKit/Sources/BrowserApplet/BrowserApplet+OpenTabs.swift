import AppletKit
import BrowserModel
import Foundation
import SourceAccess
import WebKit

/// What the browser's complete step built from a tab file: each tab's record and its encoded tree,
/// and the selected tab. Only the browser's factory reads it.
struct PreparedTabs: Sendable {
  let tabs: [BrowserDescription.Tab]
  let trees: [JSONValue]
  let selected: Int
}

/// The factory was handed a payload the browser's prepare step did not make.
struct NotPreparedTabs: LocalizedError {
  let file: URL

  var errorDescription: String? {
    "\u{201C}\(file.lastPathComponent)\u{201D} was not read as a tab file."
  }
}

extension BrowserApplet {
  /// A file that lists more tabs than this asks once before any pane is made. Firefox and Chrome
  /// warn at the same count for the same operation. A policy value with no setting.
  nonisolated static let tabThreshold = 15

  /// The open of a tab file in three steps.
  ///
  /// The read runs off the main thread. It parses every record and asks past the threshold.
  ///
  /// Once the open goes ahead, the trees are built, also off the main thread, so a cancelled open
  /// of a huge file never pays for them. The pane is then built from what was read.
  public static func tabFileOpening(
    dataStore: WKWebsiteDataStore, services: BrowserServices
  ) -> AppletSourcePreparation {
    AppletSourcePreparation(
      prepare: { file, type, contents, isCancelled in
        prepareTabFile(file, type: type, contents: contents, isCancelled: isCancelled)
      },
      complete: completeTabFile,
      make: { prepared, file, _ in
        guard let tabs = prepared.payload as? PreparedTabs else {
          throw NotPreparedTabs(file: file)
        }

        return BrowserApplet(opening: tabs, dataStore: dataStore, services: services)
      })
  }

  /// Reads and checks a tab file from the open file, not from its path. It reads at most the limit
  /// plus one byte, parses, and builds every tab's record. It blocks, so the router runs it off the
  /// main thread.
  ///
  /// No tab ceiling applies. A file past the threshold carries a question that names the count
  /// and lists the first addresses, raw, for the router to escape.
  nonisolated static func prepareTabFile(
    _ file: URL, type: String, contents: CheckedFile, limit: Int = TabSet.maximumFileBytes,
    isCancelled: () -> Bool = { false }
  ) -> Result<PreparedSource, PrepareFailure> {
    let name = file.lastPathComponent

    func refuse(_ failure: TabSetReadFailure) -> Result<PreparedSource, PrepareFailure> {
      .failure(PrepareFailure(message: failure.message(fileName: name)))
    }

    // A link to a tab file takes its target's format, as it takes its type. The open file names
    // the target.
    let target = contents.file.withDescriptor { DescriptorPath.read($0) } ?? file.path

    guard
      let format = TabSet.readableFormat(
        forType: type, fileExtension: (target as NSString).pathExtension)
    else { return refuse(.unsupportedFormat) }

    let data: Data

    switch RegularFile.readAll(contents, path: file.path, limit: limit, isCancelled: isCancelled) {
    case .success(let bytes):
      data = bytes

    case .failure(.tooLarge):
      return refuse(.tooLarge(limit: limit))

    case .failure(.access(let error)):
      return .failure(
        PrepareFailure(message: error.errorDescription ?? "\u{201C}\(name)\u{201D} was not read."))
    }

    let opened: OpenedTabSet

    do throws(TabSetReadFailure) {
      opened = try TabSet.reading(data, as: format)
    } catch {
      return refuse(error)
    }

    return .success(PreparedSource(payload: opened, question: question(for: opened)))
  }

  /// Builds each record's tree, for an open that goes ahead. It blocks, so the router runs it off
  /// the main thread. A payload the read did not make passes through, and the factory refuses it.
  nonisolated static func completeTabFile(_ prepared: PreparedSource) -> PreparedSource {
    guard let opened = prepared.payload as? OpenedTabSet else { return prepared }

    let tabs = PreparedTabs(
      tabs: opened.tabs, trees: opened.tabs.map(\.canonicalTree), selected: opened.selected)

    return PreparedSource(payload: tabs, question: prepared.question)
  }

  /// The question a file past the threshold asks. It lists the first addresses as the file holds
  /// them, and counts the rest, so a file of 10,000 tabs builds only the few lines it shows. A tab
  /// with no address is listed by its title, or as a blank tab.
  nonisolated static func question(for opened: OpenedTabSet) -> OpenQuestion? {
    let count = opened.tabs.count

    guard count > tabThreshold else { return nil }

    let listed = opened.tabs.prefix(listedTabs).map { $0.url ?? $0.title ?? "Blank tab" }

    return OpenQuestion(
      title: "Open \(count) tabs?",
      detail: "lists \(count) tabs. They open in a new browser pane, and only the selected tab "
        + "loads now.",
      items: listed, unlistedCount: count - listed.count, confirmTitle: "Open \(count) Tabs")
  }

  /// How many addresses the question lists before it counts the rest, as the app's other sheets
  /// list items.
  nonisolated static let listedTabs = 8
}
