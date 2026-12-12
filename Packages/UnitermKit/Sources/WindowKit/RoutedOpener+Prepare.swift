import AppKit
import AppletKit
import Foundation
import ScriptHost

/// A type with a preparation was asked to open through a path that skips it. The text is already a
/// sentence.
struct NeedsPreparation: LocalizedError {
  let file: URL

  var errorDescription: String? {
    "\u{201C}\(file.lastPathComponent)\u{201D} must be read before its pane opens."
  }
}

/// What a file's preparation and its question came to.
enum PrepareOutcome {
  /// The file was read and any question was confirmed. The factory takes this.
  case ready(PreparedSource)

  /// The preparation refused the file. The text names it.
  case refused(String)

  /// The user cancelled the question. Nothing is made and nothing is posted.
  case cancelled
}

extension RoutedOpener {
  /// True when the applet type opens a file only through its preparation.
  func prepares(_ typeID: String) -> Bool {
    preparations[typeID] != nil
  }

  /// Reads the file through the type's preparation, off the main thread, then asks its question in
  /// a sheet on `window`, or app-modal when there is none. Every answer waits for the sheet to
  /// leave, so the pane placed next sees a window with no sheet.
  ///
  /// Only an open that goes ahead runs the preparation's `complete` step, off the main thread.
  func prepare(
    _ file: URL, type: String, typeID: String, over window: NSWindow?
  ) async -> PrepareOutcome {
    guard let preparation = preparations[typeID] else {
      return .refused(NoAppletForFile(file: file).text)
    }

    let read = await Self.run(preparation.prepare, file: file, type: type)

    let prepared: PreparedSource

    switch read {
    case .failure(let failure): return .refused(failure.message)
    case .success(let source): prepared = source
    }

    if let question = prepared.question {
      let confirmed = await confirmPrepared(Self.confirmation(for: question, file: file), window)

      await Self.waitForSheetToDetach(from: window, sleeper: sheetSleeper)

      guard confirmed else { return .cancelled }
    }

    return .ready(await Self.complete(preparation.complete, prepared))
  }

  @concurrent
  private static func run(
    _ prepare: AppletSourcePreparation.Prepare, file: URL, type: String
  ) async -> Result<PreparedSource, PrepareFailure> {
    prepare(file, type)
  }

  @concurrent
  private static func complete(
    _ complete: AppletSourcePreparation.Complete, _ prepared: PreparedSource
  ) async -> PreparedSource {
    complete(prepared)
  }

  /// Prepares every file whose applet has a preparation, in order, and asks each one's question.
  /// A refused file becomes a failure, and a cancelled one leaves the open with no message. A group
  /// left with no file is dropped.
  func prepared(
    _ groups: [WalkGroup], over anchor: RouteAnchor?, report: inout RoutedOpenReport
  ) async -> [WalkGroup] {
    var kept: [WalkGroup] = []

    for group in groups {
      guard prepares(group.appletTypeID) else {
        kept.append(group)
        continue
      }

      var files: [WalkItem] = []

      for var item in group.files {
        let window = OpenWalk.origin(for: anchor, in: windows, caller: .user)?.controller.window

        switch await prepare(
          item.file, type: item.type, typeID: group.appletTypeID, over: window)
        {
        case .ready(let prepared):
          item.prepared = prepared
          files.append(item)

        case .refused(let message):
          report.failures.append(message)

        case .cancelled:
          break
        }
      }

      if !files.isEmpty { kept.append(WalkGroup(appletTypeID: group.appletTypeID, files: files)) }
    }

    return kept
  }

  /// The dialog for a preparation's question. A file and its listed items are untrusted text: each
  /// item is shortened, then every control, format, and separator character in it and in the file's
  /// name is written out as its code point, as the open approvals write a path.
  ///
  /// The question's detail continues a sentence whose subject is the file's name.
  static func confirmation(for question: OpenQuestion, file: URL) -> CloseConfirmation {
    let name = OpenApprovalText.display(file.lastPathComponent)

    return CloseConfirmation(
      title: question.title, detail: "\u{201C}\(name)\u{201D} \(question.detail)",
      labels: question.items.map { OpenApprovalText.display(shortened($0)) },
      confirmTitle: question.confirmTitle, cancelTitle: question.cancelTitle,
      unlisted: question.unlistedCount)
  }
}
