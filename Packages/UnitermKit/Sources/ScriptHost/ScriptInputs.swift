import Foundation
import ScriptWire
import SourceAccess

extension ScriptHost {
  /// Takes the input file's descriptor of a PDF run. The command passes it once, after the app
  /// admitted the run and before its script made a call. The app reads no byte of it. It checks
  /// that the descriptor names a regular file, and hands it to the sandboxed document helper
  /// through the page indexer. The answer is the page count and the outline titles, or a refusal
  /// that ends the run.
  ///
  /// The descriptor's owner closes it on every path: a refusal, a second message, a run that was
  /// not admitted, a revoke, a peer that went away, a helper that failed to start, a cancel, and
  /// the end of the event stream.
  func receiveInput(_ connection: ScriptConnection, descriptor: ScriptInputDescriptor?) {
    guard !connection.isClosed, sessions[connection.id]?.refused != true else { return }

    guard let descriptor else {
      return refuseController(
        connection, "The input file must come with exactly one descriptor, and it did not.")
    }

    guard inputStates[connection.id] == .awaiting, controllerRuns[connection.id] != nil,
      admissionStillWanted(connection)
    else {
      return refuseController(
        connection,
        "The input file came at the wrong time: before the run was admitted, a second time, after "
          + "a call, or for a run that declares none.")
    }

    inputStates[connection.id] = .received

    guard let file = descriptor.file else {
      return refuseController(connection, "This uniterm cannot read a PDF input.")
    }

    indexTasks[connection.id] = Task { @MainActor [weak self, reads] in
      // What the file is comes from its drive, so it is asked in the drive's turn.
      let isRegularFile = try? await reads.run(
        onDriveOfOpen: file.withDescriptor { $0 }, as: .view
      ) { _ in ScriptInputDescriptor.isRegularFile(file) }

      // Nil once the run that waited for the turn is gone.
      guard let self, let isRegularFile else { return descriptor.close() }

      guard isRegularFile, let pageIndexer = self.pageIndexer else {
        let text =
          isRegularFile
          ? "This uniterm cannot read a PDF input."
          : "The input is not a regular file. A folder, a pipe, a socket, or a device cannot be a "
            + "PDF."

        return self.finishInput(
          connection, descriptor: descriptor, outcome: .failure(.init(text: text)))
      }

      let outcome = await pageIndexer(file.withDescriptor { $0 })

      self.finishInput(connection, descriptor: descriptor, outcome: outcome)
    }
  }

  private func finishInput(
    _ connection: ScriptConnection, descriptor: ScriptInputDescriptor,
    outcome: Result<PageIndexResult, PageIndexFailure>
  ) {
    descriptor.close()
    indexTasks[connection.id] = nil

    guard !connection.isClosed, sessions[connection.id]?.refused != true,
      admissionStillWanted(connection)
    else { return }

    switch outcome {
    case .failure(let failure):
      refuseController(connection, TerminalText.printable(failure.text))

    case .success(let found):
      do {
        let index = try ScriptInputIndex(
          pageCount: found.pageCount,
          titles: found.titles.map { ScriptInputIndex.Title(page: $0.page, title: $0.title) })

        connection.send(.inputIndex(index))
      } catch {
        refuseController(
          connection, "uniterm refused the PDF: the reader sent an index that did not hold up.")
      }
    }
  }

  /// Ends what a run's input file left behind: the index read under way, and the state of the
  /// message. The read's descriptor closes when its task ends.
  func endInput(of id: UInt64) {
    inputStates[id] = nil
    indexTasks.removeValue(forKey: id)?.cancel()
  }
}
