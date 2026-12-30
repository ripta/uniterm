#if DEBUG
  import Foundation
  import PathNames

  /// Holds each map write until a file exists, so a UI test quits while a save is under way. A UI
  /// test sets `UNITERM_TEST_HOLD_MAP_WRITE` to the path of that file. A write that reaches the
  /// hold writes `<release file>.held`, which the test waits for before it goes on. The hold never
  /// lasts for a set time. A held write that has returned writes `<release file>.written`.
  enum MapWriteHoldTestHook {
    static func hold(environment: [String: String]) -> (@Sendable () async -> Void)? {
      guard let path = releasePath(environment) else { return nil }

      return {
        await withCheckedContinuation { continuation in
          DispatchQueue.global().async {
            FileManager.default.createFile(atPath: path + ".held", contents: Data())
            LayoutReadHoldTestHook.waitForFile(at: path)
            continuation.resume()
          }
        }
      }
    }

    static func written(environment: [String: String]) -> (@Sendable () -> Void)? {
      guard let path = releasePath(environment) else { return nil }

      return { FileManager.default.createFile(atPath: path + ".written", contents: Data()) }
    }

    private static func releasePath(_ environment: [String: String]) -> String? {
      guard let path = environment["UNITERM_TEST_HOLD_MAP_WRITE"], PathNames.isAbsolute(path) else {
        return nil
      }

      return path
    }
  }
#endif
