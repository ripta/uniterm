import AppKit
import AppletKit
import DirectoryResolution

#if DEBUG
  /// A viewer that gained a second tab and forgot to override the defaults that assume one. It
  /// adopts the shared protocols and answers only the single-source requirements, so a test shows
  /// that the defaults fail closed for it.
  @MainActor
  public final class ForgetfulViewerFixture: FixtureApplet, UserFileSourcing, SourceReplacing {
    public var userFileSource: String?

    public private(set) var replaced = 0

    public let sourceSwap = SourceSwap()
    public let directoryResolver = DirectoryResolver(
      look: { _ in .folder }, home: "/synthetic/home")
    public let openPicker: OpenPicker = { _, _ in [] }
    public var shownSourceName: String? { userFileSource }

    public init() {
      super.init(typeID: "fixture-forgetful-viewer", title: "Forgetful", buttonTitle: "Go")
    }

    public func replaceSource(with file: URL, startDirectory: String) throws {
      replaced += 1
    }

    public func beginAsideLoad(of file: URL, startDirectory: String) -> AsideLoad {
      replaced += 1

      return Task {}
    }
  }
#endif
