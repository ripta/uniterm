#if DEBUG
  import DirectoryResolution
  import FileRouting
  import Foundation
  import PathNames

  /// Stands in for the check of one folder, or of any path below it. Every other path is checked as
  /// usual.
  ///
  /// A UI test sets `UNITERM_TEST_STALLED_DIRECTORY` to a folder whose checks never answer, as on a
  /// network mount that stopped answering. A check of it ends only when nothing wants it.
  ///
  /// It sets `UNITERM_TEST_UNCHECKED_DIRECTORY` to a folder whose checks answer that it could not be
  /// checked, until the test creates the same path with `.release` added.
  enum StalledDirectoryTestHook {
    static func look(environment: [String: String], otherwise: @escaping DirectoryResolver.Look)
      -> DirectoryResolver.Look?
    {
      let stalled = folder(environment["UNITERM_TEST_STALLED_DIRECTORY"])
      let unchecked = folder(environment["UNITERM_TEST_UNCHECKED_DIRECTORY"])

      guard stalled != nil || unchecked != nil else { return nil }

      return { question in
        if let stalled, holds(stalled, question.path) {
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
          }

          return .unchecked(DirectoryResolver.cancelledReason)
        }

        if let unchecked, holds(unchecked, question.path),
          !FileManager.default.fileExists(atPath: unchecked + ".release")
        {
          return .unchecked("The drive is not answering.")
        }

        return await otherwise(question)
      }
    }

    private static func folder(_ value: String?) -> String? {
      value.flatMap { PathNames.isAbsolute($0) ? $0 : nil }
    }

    private static func holds(_ folder: String, _ path: String) -> Bool {
      PathNames.droppingEmpty(path).starts(with: PathNames.droppingEmpty(folder))
    }
  }

  /// Stalls the look at one file to open. A UI test sets `UNITERM_TEST_STALLED_OPEN` to the file.
  /// Its look ends when the open is cancelled, or once the test creates the same path with
  /// `.release` added, and then it answers as usual. Every other file is looked at as usual.
  enum StalledOpenTestHook {
    static func looker(environment: [String: String], otherwise: @escaping FileLooker)
      -> FileLooker?
    {
      guard let stalled = environment["UNITERM_TEST_STALLED_OPEN"], PathNames.isAbsolute(stalled)
      else { return nil }

      return { file, again in
        guard file.path == stalled else { return await otherwise(file, again) }

        while !Task.isCancelled {
          if FileManager.default.fileExists(atPath: stalled + ".release") {
            return await otherwise(file, again)
          }

          try? await Task.sleep(for: .milliseconds(100))
        }

        return .unchecked("The lookup was cancelled.")
      }
    }
  }
#endif
