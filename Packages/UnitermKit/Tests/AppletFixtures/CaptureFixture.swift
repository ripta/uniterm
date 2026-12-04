import AppKit
import AppletKit

#if DEBUG
  /// A pane an exec driver can run in or command, that also captures. Its image is noise, so a PNG
  /// of it spans several chunks. A test holds a capture open, makes it fail with a reason, or scopes
  /// its tabs to their owners, as a browser does.
  @MainActor
  public final class CaptureFixture: FixtureApplet, AppletCommandHandling, PaneCapturing,
    TabScoping
  {
    public nonisolated static let typeID = "fixture-capture"

    public nonisolated static let schema = AppletCommandSchema(
      appletType: typeID, version: AppletSchemaVersion(0, 0),
      commands: [AppletMessageSchema(name: "ping", summary: "Answers with an empty object.")],
      events: [])

    public enum Mode {
      case immediate
      case held
    }

    public var mode = Mode.immediate

    /// The reason every capture fails with, when set.
    public var failure: CaptureReason?
    public var clamped = false

    /// The density of the image it makes, when it is not the request's. A capture reports the
    /// density its own image records, whatever the window's backing scale is.
    public var imageScale: CGFloat?

    /// True for an applet that takes the full-page target, as a browser does.
    public var takesFullPage = false

    /// The image's size in pixels. The pixels are noise, so the PNG is about as large as the raw
    /// bitmap, and `width * height * 4` bytes decide how many chunks it takes.
    public var pixels = (width: 600, height: 500)

    /// The grant each tab belongs to. With any set, a program's tab scope is the tabs it owns.
    public var tabOwners: [AppletTabID: AppletCaller] = [:]

    public private(set) var requests: [CaptureRequest] = []
    private var held: [@MainActor () -> Void] = []

    public var heldCount: Int { held.count }

    public init() {
      super.init(typeID: Self.typeID, title: "Capture fixture", buttonTitle: "Go")
    }

    public var commandSchema: AppletCommandSchema { Self.schema }

    public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
      -> AppletCommandReply
    {
      .immediate(.object([:]))
    }

    public var capturesFullPage: Bool { takesFullPage }

    public func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
      let all = publishedTabs.all.map(\.id)

      guard caller.identity != nil, !tabOwners.isEmpty else { return Set(all) }

      return Set(all.filter { tabOwners[$0] == caller.identity })
    }

    public func capture(
      _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
    ) {
      requests.append(request)

      let shown =
        request.target == .pane
        ? publishedTabs.all.map(\.id) : [request.tab ?? publishedTabs.selected]

      if let refusal = request.refusal(tabs: publishedTabs, takesFullPage: takesFullPage)
        ?? request.scopeRefusal(shown: shown, scope: tabScope(of: request.caller))
      {
        completion(.failure(refusal))
        return
      }

      if let failure {
        completion(.failure(CaptureFailure(failure)))
        return
      }

      let result = CaptureResult.success(image(for: request))

      switch mode {
      case .immediate: completion(result)
      case .held: held.append { completion(result) }
      }
    }

    /// Completes the oldest held capture.
    public func finish() {
      guard !held.isEmpty else { return }

      held.removeFirst()()
    }

    private func image(for request: CaptureRequest) -> CapturedImage {
      let (width, height) = pixels
      var bytes = [UInt8](repeating: 0, count: width * height * 4)

      for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }

      let image = bytes.withUnsafeMutableBytes { raw in
        CGContext(
          data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
      }

      return CapturedImage(image: image, scale: imageScale ?? request.scale, isClamped: clamped)
    }
  }
#endif
