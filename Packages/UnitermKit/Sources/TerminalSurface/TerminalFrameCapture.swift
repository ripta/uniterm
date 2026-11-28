import AppKit
internal import GhosttyKit

/// The captures that libghostty has not finished, by token. The token travels through the C
/// callback as its user data, so no Swift object crosses the boundary and a callback that never
/// comes leaks nothing.
///
/// A callback runs on the render thread. It takes its entry out exactly once and hands the result
/// to the main actor. A session that closes first fails what is left, after libghostty has freed
/// the surface and so can call back no more.
final class FrameCaptureLedger: @unchecked Sendable {
  typealias Completion = @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void

  static let shared = FrameCaptureLedger()

  private struct Entry {
    let owner: ObjectIdentifier
    let completion: Completion
  }

  private let lock = NSLock()
  private var entries: [UInt: Entry] = [:]
  private var next: UInt = 1

  func register(owner: ObjectIdentifier, completion: @escaping Completion) -> UInt {
    lock.lock()
    defer { lock.unlock() }

    let token = next
    next += 1
    entries[token] = Entry(owner: owner, completion: completion)

    return token
  }

  /// Completes one capture on the main actor, once. A token already taken does nothing.
  func finish(token: UInt, result: Result<TerminalFrame, TerminalFrameFailure>) {
    lock.lock()
    let entry = entries.removeValue(forKey: token)
    lock.unlock()

    guard let entry else { return }

    DispatchQueue.main.async { MainActor.assumeIsolated { entry.completion(result) } }
  }

  /// Fails every capture the owner still waits on.
  func failAll(owner: ObjectIdentifier) {
    lock.lock()
    let tokens = entries.filter { $0.value.owner == owner }.map(\.key)
    lock.unlock()

    for token in tokens { finish(token: token, result: .failure(.failed)) }
  }

  /// The most pixels one frame may hold, which is about 200 MB. It is the cap that the view capture
  /// uses, so one capture never costs more than the other. It covers an 8K display. A bigger surface
  /// is refused before any byte is copied, and the copy runs with libghostty's draw lock held, so
  /// this also bounds how long the renderer waits.
  static let maximumPixels = 50_000_000

  /// Copies the pixels out of the callback's buffer, which holds them only until it returns.
  static func frame(
    status: ghostty_capture_status_e, pixels: UnsafePointer<UInt8>?, width: Int, height: Int,
    bytesPerRow: Int, colorspace: UnsafeRawPointer?
  ) -> Result<TerminalFrame, TerminalFrameFailure> {
    switch status {
    case GHOSTTY_CAPTURE_OK: break
    case GHOSTTY_CAPTURE_EMPTY: return .failure(.empty)
    case GHOSTTY_CAPTURE_UNSUPPORTED: return .failure(.unsupported)
    default: return .failure(.failed)
    }

    guard let pixels, width > 0, height > 0, bytesPerRow >= width * 4 else {
      return .failure(.failed)
    }

    guard width <= maximumPixels / height else { return .failure(.tooLarge) }

    let data = Data(bytes: pixels, count: bytesPerRow * height)

    // The pixels carry whatever space libghostty tagged its surface with. A surface with no tag, or
    // one that does not read back, fails the capture. Guessing would shift every color.
    guard let provider = CGDataProvider(data: data as CFData), let colorspace,
      let space = CGColorSpace(
        propertyListPlist: Unmanaged<CFPropertyList>.fromOpaque(colorspace).takeUnretainedValue())
    else { return .failure(.failed) }

    let info =
      CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    guard
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return .failure(.failed) }

    return .success(TerminalFrame(image: image))
  }
}

/// libghostty calls this on the render thread, with its draw lock held. It copies the frame and
/// returns, and never calls back into libghostty.
func ghosttyFrameCallback(
  _ userdata: UnsafeMutableRawPointer?, _ status: ghostty_capture_status_e,
  _ pixels: UnsafePointer<UInt8>?, _ width: Int, _ height: Int, _ bytesPerRow: Int,
  _ colorspace: UnsafeRawPointer?
) {
  let token = UInt(bitPattern: userdata)

  FrameCaptureLedger.shared.finish(
    token: token,
    result: FrameCaptureLedger.frame(
      status: status, pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow,
      colorspace: colorspace))
}
