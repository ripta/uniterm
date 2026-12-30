#if DEBUG
  import Darwin
  import Foundation
  import PathNames

  /// Holds the layout read until a file exists, so a UI test acts while the launch is still
  /// reading. A UI test sets `UNITERM_TEST_HOLD_LAYOUT_READ` to the path of a file it creates to
  /// release the read. The hold never lasts for a set time. A dispatch source on the file's folder
  /// wakes the read when the folder changes, and the read checks for the file then.
  enum LayoutReadHoldTestHook {
    static func hold(environment: [String: String]) -> @Sendable () -> Void {
      guard let path = environment["UNITERM_TEST_HOLD_LAYOUT_READ"], PathNames.isAbsolute(path)
      else {
        return {}
      }

      return { waitForFile(at: path) }
    }

    /// Writes `<release file>.quit-N` for the Nth quit that the read's hold answered. A UI test
    /// waits for the file before it sends the next key or releases the read, so it never races
    /// the app's handling of a quit. Only the main thread calls it.
    @MainActor
    static func noteQuit(environment: [String: String]) {
      guard let path = environment["UNITERM_TEST_HOLD_LAYOUT_READ"], PathNames.isAbsolute(path)
      else {
        return
      }

      quitsNoted += 1

      FileManager.default.createFile(atPath: path + ".quit-\(quitsNoted)", contents: Data())
    }

    /// Writes `<release file>.dropped-N` for the Nth quit that was dropped because one already
    /// waited. A UI test that sends a second quit waits for the file, so it knows the app handled
    /// that quit and did not merely outlive the check.
    @MainActor
    static func noteDroppedQuit(environment: [String: String]) {
      guard let path = environment["UNITERM_TEST_HOLD_LAYOUT_READ"], PathNames.isAbsolute(path)
      else {
        return
      }

      quitsDropped += 1

      FileManager.default.createFile(atPath: path + ".dropped-\(quitsDropped)", contents: Data())
    }

    @MainActor private static var quitsNoted = 0
    @MainActor private static var quitsDropped = 0

    static func waitForFile(at path: String) {
      let folder = (path as NSString).deletingLastPathComponent
      let descriptor = open(folder, O_EVTONLY)

      guard descriptor >= 0 else { return }

      let wake = DispatchSemaphore(value: 0)
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor, eventMask: .write, queue: DispatchQueue.global())

      source.setEventHandler { wake.signal() }
      source.setCancelHandler { close(descriptor) }
      source.resume()

      while !FileManager.default.fileExists(atPath: path) {
        wake.wait()
      }

      source.cancel()
    }
  }
#endif
