#if DEBUG
  import Foundation

  /// Holds each map write until a file exists, so a UI test quits while a save is under way. A UI
  /// test sets `UNITERM_TEST_HOLD_MAP_WRITE` to the path of that file. A write that reaches the
  /// hold writes `<release file>.held`, which the test waits for before it goes on. The hold never
  /// lasts for a set time.
  enum MapWriteHoldTestHook {
    static func hold(environment: [String: String]) -> (@Sendable () async -> Void)? {
      guard let path = environment["UNITERM_TEST_HOLD_MAP_WRITE"], path.hasPrefix("/") else {
        return nil
      }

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
  }
#endif
