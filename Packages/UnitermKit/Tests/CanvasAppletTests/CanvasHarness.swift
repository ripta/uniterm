import AppKit
import AppletKit
import CanvasApplet
import Theme
import XCTest

/// A canvas behind shared dispatch, with the queue stepped by hand. Every command a test sends
/// takes the path a program's command takes: the schema check, the driver bound, then the applet.
@MainActor
final class CanvasHarness {
  let applet: CanvasApplet
  let window: NSWindow

  /// The `next-clicks` timeouts, which a test fires by hand.
  let waits = ManualCanvasWaits()

  private var pending: [@MainActor () -> Void] = []
  private(set) lazy var dispatcher = ControlDispatcher { [weak self] body in
    self?.pending.append(body)
  }

  /// `make` builds the canvas from the hand-fired wait scheduler. A test passes one to set hooks or
  /// bounds the default canvas does not take.
  init(
    size: NSSize = NSSize(width: 400, height: 300),
    make: (@escaping CanvasWaitScheduler) -> CanvasApplet = { CanvasApplet(waitScheduler: $0) }
  ) {
    applet = make(waits.scheduler)
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = applet.view
    applet.apply(.latte)
  }

  func close() {
    applet.close()
    window.close()
  }

  /// Sends one command and returns its reply.
  @discardableResult
  func send(
    _ name: String, _ arguments: [String: JSONValue] = [:], as grant: String = "driver 1",
    kind: AppletCallerKind = .driver
  ) -> Result<JSONValue, AppletCommandError> {
    var result: Result<JSONValue, AppletCommandError>?

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: "canvas", schemaVersion: AppletSchemaVersion(0, 0), name: name,
        arguments: .object(arguments)),
      to: applet, authority: { nil },
      caller: { CommandCaller(identity: AppletCaller(grant: grant), kind: kind) },
      reply: { result = $0 })

    while result == nil, !pending.isEmpty {
      let bodies = pending
      pending = []
      for body in bodies { body() }
    }

    return result ?? .failure(AppletCommandError(.failed, "no reply"))
  }

  /// The reply to a command that may wait. It holds nil until the command answers.
  final class Reply {
    var result: Result<JSONValue, AppletCommandError>?
  }

  /// Sends a command and delivers it, but does not wait for a reply that pends. The test reads the
  /// reply once it has made the command answer.
  func begin(
    _ name: String, _ arguments: [String: JSONValue] = [:], as grant: String = "driver 1",
    kind: AppletCallerKind = .driver
  ) -> Reply {
    let reply = Reply()

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: "canvas", schemaVersion: AppletSchemaVersion(0, 0), name: name,
        arguments: .object(arguments)),
      to: applet, authority: { nil },
      caller: { CommandCaller(identity: AppletCaller(grant: grant), kind: kind) },
      reply: { reply.result = $0 })

    while !pending.isEmpty {
      let bodies = pending
      pending = []
      for body in bodies { body() }
    }

    return reply
  }

  /// Sends a command that must succeed, and fails the test with the error when it does not.
  @discardableResult
  func ok(
    _ name: String, _ arguments: [String: JSONValue] = [:], as grant: String = "driver 1",
    file: StaticString = #filePath, line: UInt = #line
  ) -> JSONValue {
    switch send(name, arguments, as: grant) {
    case .success(let value):
      return value

    case .failure(let error):
      XCTFail("\(name) failed: \(error.message)", file: file, line: line)
      return .null
    }
  }

  /// The message of a command that must fail, with its code.
  func failure(
    _ name: String, _ arguments: [String: JSONValue] = [:], as grant: String = "driver 1",
    kind: AppletCallerKind = .driver, file: StaticString = #filePath, line: UInt = #line
  ) -> AppletCommandError {
    switch send(name, arguments, as: grant, kind: kind) {
    case .success(let value):
      XCTFail("\(name) succeeded: \(value)", file: file, line: line)
      return AppletCommandError(.failed, "")

    case .failure(let error):
      return error
    }
  }
}

/// A wait scheduler a test fires by hand, so no test sleeps for a timeout.
@MainActor
final class ManualCanvasWaits {
  private var timers: [(id: Int, seconds: Double, action: @MainActor () -> Void)] = []
  private var nextID = 0

  /// The timeouts asked for and not yet fired or cancelled, in seconds.
  var armed: [Double] { timers.map(\.seconds) }

  var scheduler: CanvasWaitScheduler {
    { [self] seconds, action in
      nextID += 1

      let id = nextID

      timers.append((id, seconds, action))

      return { [weak self] in self?.timers.removeAll { $0.id == id } }
    }
  }

  /// Fires every armed timeout.
  func fireAll() {
    let due = timers

    timers = []

    for timer in due { timer.action() }
  }
}

/// JSON builders for drawing commands, so a test reads as the program writes.
enum Draw {
  static func point(_ x: Double, _ y: Double) -> JSONValue {
    .object(["x": .number(x), "y": .number(y)])
  }

  static func rect(
    _ id: String, x: Double = 10, y: Double = 10, width: Double = 40, height: Double = 30,
    style: [String: JSONValue] = [:]
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "type": .string("rect"), "id": .string(id), "origin": point(x, y),
      "size": .object(["width": .number(width), "height": .number(height)]),
    ]

    if !style.isEmpty { fields["style"] = .object(style) }

    return .object(fields)
  }

  static func circle(_ id: String, x: Double = 100, y: Double = 100, radius: Double = 20)
    -> JSONValue
  {
    .object([
      "type": .string("circle"), "id": .string(id), "center": point(x, y),
      "radius": .number(radius),
    ])
  }

  static func connector(_ id: String, _ from: String, _ to: String) -> JSONValue {
    .object([
      "type": .string("connector"), "id": .string(id), "from": .string(from), "to": .string(to),
      "end-marker": .string("arrow"),
    ])
  }

  static func add(_ layer: String, _ shapes: JSONValue...) -> [String: JSONValue] {
    ["layer": .string(layer), "shapes": .array(shapes)]
  }
}

/// Reading a canvas's pixels, through the pane's capture, for the tests that check what it draws.
@MainActor
extension XCTestCase {
  func capture(_ canvas: CanvasHarness, _ request: CaptureRequest) throws -> CGImage {
    var result: CaptureResult?

    canvas.applet.capture(request) { result = $0 }

    return try XCTUnwrap(result).get().image
  }

  /// The image's pixels as sRGB bytes, four to a pixel, with rows counted from the top.
  func rgba(_ image: CGImage) -> [UInt8] {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)

    data.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    return data
  }

  /// How many pixels in `rect`, in the image's points from the top left, are close to `color`.
  func count(_ color: ThemeColor, in rect: CGRect, of image: CGImage) -> Int {
    let width = image.width
    let data = rgba(image)
    let area = rect.integral.intersection(
      CGRect(x: 0, y: 0, width: width, height: image.height))
    var found = 0

    guard !area.isNull else { return 0 }

    for y in Int(area.minY)..<Int(area.maxY) {
      for x in Int(area.minX)..<Int(area.maxX) {
        let at = (y * width + x) * 4

        if close((data[at], data[at + 1], data[at + 2]), color) { found += 1 }
      }
    }

    return found
  }

  /// The color of one pixel, counting rows from the top.
  func pixel(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
    var data = [UInt8](repeating: 0, count: 4)

    data.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

      context.draw(
        image,
        in: CGRect(
          x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    }

    return (data[0], data[1], data[2])
  }

  /// True when each channel is within 24 of the expected value. The capture draws into a calibrated
  /// color space, which moves a saturated channel by up to about 16. The flavors these tests tell
  /// apart differ by far more.
  func close(_ found: (UInt8, UInt8, UInt8), _ expected: ThemeColor) -> Bool {
    abs(Int(found.0) - Int(expected.red)) <= 24 && abs(Int(found.1) - Int(expected.green)) <= 24
      && abs(Int(found.2) - Int(expected.blue)) <= 24
  }
}

extension JSONValue {
  subscript(key: String) -> JSONValue? {
    guard case .object(let fields) = self else { return nil }

    return fields[key]
  }

  var numberValue: Double? {
    if case .number(let value) = self { return value }
    return nil
  }
}
