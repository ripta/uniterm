import BrowserModel
import Foundation
import ListWire
import WebKit

/// Lists written as filter text. The catalog converts the text to WebKit rules in the sandboxed
/// list converter, and from there the rules take the path every list takes: validate, compile,
/// save, publish.
///
/// The source record describes the rules. A second record names the text they came from, and the
/// catalog keeps that text and the report of its conversion in files of their own. A relaunch reads
/// the rules and never calls the converter. The converter runs for an import, for an update whose
/// text changed, and once for each converter revision, so an improved converter reaches lists
/// already saved.
extension ContentBlockingCatalog {
  /// A body that passed every check before WebKit sees it.
  struct Admitted {
    /// The rules, as bytes WebKit's checks and the compile call read.
    let json: Data
    let validated: ValidatedRuleList

    /// Set for a body that was filter text.
    let conversion: ContentBlockingConversion?
    let text: Data?
    let summary: ConversionSummary?

    var report: Data? { summary?.encoded() }

    /// What the body takes in the folder: the rules, the text, and the report.
    var totalBytes: Int { json.count + (text?.count ?? 0) + (report?.count ?? 0) }

    func companions(for source: ContentBlockingSource) -> [ContentBlockingStorage.Companion] {
      guard let text, let report, let textName = source.textFileName,
        let reportName = source.reportFileName
      else { return [] }

      return [
        ContentBlockingStorage.Companion(name: textName, data: text),
        ContentBlockingStorage.Companion(name: reportName, data: report),
      ]
    }
  }

  /// Checks a body that is a list in either format. Filter text is converted first, and the rules
  /// it makes are then checked as any list is. `textHash` is the text's hash when the caller has
  /// it already.
  func admit(
    _ body: Data, forSubscription: Bool, attempt: Int, textHash: String? = nil
  ) async throws(ContentBlockingError) -> Admitted {
    switch try ContentBlockingFormat.detect(body, forSubscription: forSubscription) {
    case .webKitJSON:
      let validated = try await Self.validated(body)

      return Admitted(
        json: body, validated: validated, conversion: nil, text: nil, summary: nil)

    case .filterText:
      let converted = try await convert(body)
      let validated = try await Self.validated(converted.json)
      let hash = await Self.hashed(body)

      let conversion = ContentBlockingConversion(
        textHash: textHash ?? hash, textBytes: body.count,
        converter: Int(ListProtocol.converterVersion), attempted: attempt)

      return Admitted(
        json: converted.json, validated: validated, conversion: conversion, text: body,
        summary: converted.summary)
    }
  }

  func convert(_ text: Data) async throws(ContentBlockingError) -> ContentBlockingConverted {
    guard let converter else { throw .convertersUnavailable }

    do {
      return try await converter.convert(text)
    } catch {
      var message = error.message

      if let summary = error.summary, summary.skippedFilters > 0 {
        message += " \(summary.skippedFilters) filters were also left out."
      }

      throw .conversionFailed(message)
    }
  }

  nonisolated static func hashed(_ data: Data) async -> String {
    await Task.detached(priority: .userInitiated) { ContentBlockingRules.hexDigest(of: data) }
      .value
  }

  // MARK: Reports

  /// Keeps the report of a conversion in memory, so the manager shows it with no file read.
  func remember(_ admitted: Admitted, for source: ContentBlockingSource) {
    guard let name = source.reportFileName, let summary = admitted.summary else { return }

    reports[name] = summary
  }

  /// What the conversion that made `source` left out. It reads the report file off the main thread
  /// the first time. A source with no report, or one whose file is gone or unreadable, answers nil.
  public func report(for source: ContentBlockingSource) async -> ConversionSummary? {
    guard let name = source.reportFileName else { return nil }

    if let held = reports[name] { return held }

    guard let storage, let data = await storage.readReport(source) else { return nil }

    let summary = await Task.detached(priority: .userInitiated) {
      try? ConversionSummary.decode(data)
    }.value

    if let summary { reports[name] = summary }

    return summary
  }

  // MARK: Converter revisions

  /// Whether a saved source was converted by an older converter, and is due for another try. A
  /// source whose last try failed waits a day, so a failing list does not start a conversion at
  /// every launch. A source a newer converter made is kept as it is.
  func needsReconversion(_ source: ContentBlockingSource) -> Bool {
    guard let conversion = source.conversion,
      conversion.converter < Int(ListProtocol.converterVersion)
    else { return false }

    guard conversion.problem != nil else { return true }

    return seconds(now()) - conversion.attempted >= 24 * 3600
  }

  /// Starts the pass that converts every older conversion again. It runs after the catalog settles
  /// and never holds a page's first load.
  func startReconversion() {
    guard reconversion == nil, converter != nil, storage != nil, !isReadOnly, !loadFailed else {
      return
    }

    reconversion = Task { @MainActor [weak self] in
      guard let self else { return }

      for source in document.sources where needsReconversion(source) {
        await reconvert(source.id)
      }
    }
  }

  /// Returns once the reconversion pass has ended. A test uses it to wait with no timer.
  func whenReconverted() async {
    await reconversion?.value
  }

  /// Converts the saved text of one source again. The rules it makes replace the accepted ones,
  /// and a failure leaves them in force and says why in the source's record.
  func reconvert(_ id: UUID) async {
    await tracked(id, waiting: true) { [self] in await performReconversion(id) }
  }

  /// The attempt is written before the converter runs. A converter that kills the app leaves that
  /// record, so the next launch waits a day instead of starting it again.
  private func performReconversion(_ id: UUID) async {
    guard let storage, let start = trackedSource(id), let conversion = start.conversion,
      !isReadOnly
    else { return }

    let moment = seconds(now())

    let began = await record(
      id, expecting: start.hash,
      ContentBlockingStorage.Note(
        checked: start.subscription?.checked, failures: start.subscription?.failures ?? 0,
        retry: start.subscription?.retry,
        conversion: .problem("The conversion did not finish.", attempted: moment)))

    guard case .written = began else { return }

    do {
      let text = try await storage.readText(start)

      let admitted = try await admit(
        text, forSubscription: false, attempt: moment, textHash: conversion.textHash)

      guard let record = admitted.conversion, record.textHash == conversion.textHash else {
        throw ContentBlockingError.unreadable("the saved text of \(start.name) changed on disk")
      }

      let replacement = start.accepting(
        admitted.validated, subscription: start.subscription, conversion: record)

      guard await publishReplacement(replacement, replacing: start, admitted: admitted) else {
        return
      }

      await cleanUp()
    } catch {
      let message = Self.bounded(ContentBlockingError(error).errorDescription ?? "")

      Self.logger.error(
        "list \(start.name, privacy: .public) was not converted again: \(message)")

      await record(
        id, expecting: start.hash,
        ContentBlockingStorage.Note(
          checked: start.subscription?.checked, failures: start.subscription?.failures ?? 0,
          retry: start.subscription?.retry, conversion: .problem(message, attempted: moment)))
    }
  }
}
