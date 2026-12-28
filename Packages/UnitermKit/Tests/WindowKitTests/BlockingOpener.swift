import Dispatch

/// Waits on a thread of Dispatch's own, so an opener a test holds back parks none of Swift's shared
/// threads.
func held(by signal: DispatchSemaphore, timeout: DispatchTimeInterval = .seconds(30)) async {
  await withCheckedContinuation { continuation in
    DispatchQueue.global().async {
      _ = signal.wait(timeout: .now() + timeout)
      continuation.resume()
    }
  }
}
