#if DEBUG
  import Darwin
  import DirectoryResolution
  import FileRouting
  import Foundation

  /// Stalls the directory check for one folder, as a network mount that stopped answering would.
  /// A UI test sets `UNITERM_TEST_STALLED_DIRECTORY` to the folder. A check of that folder, or of
  /// any path below it, never returns. Every other path is checked as usual.
  ///
  /// The check parks on a semaphore that nothing ever signals, so no test needs a release file, and
  /// a stalled check ends with the app. The resolver bounds the parked checks, so a test that
  /// stalls a folder cannot use up the threads of the checks that follow.
  enum StalledDirectoryTestHook {
    private static let neverSignaled = DispatchSemaphore(value: 0)

    static func exists(environment: [String: String]) -> DirectoryResolver.Exists? {
      guard let stalled = environment["UNITERM_TEST_STALLED_DIRECTORY"], stalled.hasPrefix("/")
      else { return nil }

      let root = stalled.hasSuffix("/") ? stalled : stalled + "/"

      return { path in
        if path == stalled || path.hasPrefix(root) {
          neverSignaled.wait()
        }

        return DirectoryResolver.isLocalDirectory(path)
      }
    }
  }

  /// Stalls the look at one file to open. A UI test sets `UNITERM_TEST_STALLED_OPEN` to the file.
  /// Its look ends when the open is cancelled, or once the test creates the same path with
  /// `.release` added, and then it answers as usual. Every other file is looked at as usual.
  enum StalledOpenTestHook {
    static func looker(environment: [String: String], otherwise: @escaping FileLooker)
      -> FileLooker?
    {
      guard let stalled = environment["UNITERM_TEST_STALLED_OPEN"], stalled.hasPrefix("/")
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
