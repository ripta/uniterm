#if DEBUG
  import AppKit
  import AppletKit
  import WindowKit

  /// A save panel that a UI test answers through files, so the system's panel never shows.
  ///
  /// A pick first writes the `.asked` file beside the answer file. It says `sheet` when the panel
  /// would hang from a window and `modal` when it would not, then the start directory and the
  /// suggested name, one per line. The test reads it to know the panel was asked for, and where
  /// from.
  ///
  /// The pick then waits for the answer file, as the panel waits for a person. It holds one
  /// absolute path, and an empty file answers cancel. The pick removes the file once read, so the
  /// next pick waits for a new answer. No answer within the wait answers cancel.
  ///
  /// The screenshot commands ask with their own request, and the applets' save panels with
  /// `SavePanelRequest`. Both go through the same files.
  struct SavePanelTestHook {
    let answerFile: URL

    static let answerWait = Duration.seconds(30)

    var askedFile: URL { answerFile.appendingPathExtension("asked") }

    @MainActor
    func pick(_ request: ScreenshotSaveRequest, over window: NSWindow?) async -> URL? {
      await answer(directory: request.directory.path, name: request.name, over: window)
    }

    /// The choice names the first type the request offers, as the panel's default format.
    @MainActor
    func pick(_ request: SavePanelRequest, over window: NSWindow?) async -> SavePanelChoice? {
      guard
        let url = await answer(
          directory: request.folder, name: request.suggestedName, over: window)
      else { return nil }

      return SavePanelChoice(url: url, contentType: request.contentTypes.first)
    }

    @MainActor
    private func answer(directory: String, name: String, over window: NSWindow?) async -> URL? {
      let asked = "\(window == nil ? "modal" : "sheet") \(directory)\n\(name)\n"
      try? Data(asked.utf8).write(to: askedFile)

      let clock = ContinuousClock()
      let deadline = clock.now + Self.answerWait

      while clock.now < deadline {
        if let answer = try? String(contentsOf: answerFile, encoding: .utf8) {
          try? FileManager.default.removeItem(at: answerFile)

          let path = answer.trimmingCharacters(in: .whitespacesAndNewlines)

          return path.isEmpty ? nil : URL(fileURLWithPath: path)
        }

        try? await Task.sleep(for: .milliseconds(100))
      }

      return nil
    }
  }
#endif
