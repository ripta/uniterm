import Foundation
import SourceAccess

/// How strongly an applet type claims a content type. The rank is uniterm's own routing. It never
/// becomes a Launch Services rank.
public enum OpenRank: String, Sendable, Equatable, Hashable {
  /// The applet is the default for the type.
  case owner

  /// The applet can open the type and is not the default.
  case alternate
}

/// One content type an applet type opens, named by its type identifier, such as `public.folder`.
public struct OpenedType: Sendable, Equatable, Hashable {
  public let identifier: String
  public let rank: OpenRank

  public init(_ identifier: String, rank: OpenRank) {
    self.identifier = identifier
    self.rank = rank
  }
}

/// One URL scheme an applet type opens, such as `https`. A scheme is lowercase and has no colon.
/// `file` is never declared, since a `file:` URL is matched as a file by its content type.
public struct OpenedScheme: Sendable, Equatable, Hashable {
  public let scheme: String
  public let rank: OpenRank

  public init(_ scheme: String, rank: OpenRank) {
    self.scheme = scheme
    self.rank = rank
  }
}

/// What an applet type declares about the files and URLs it opens. It is plain data, so the router
/// and the tests can read every declaration without starting an applet.
///
/// An applet declares `public.folder` for a folder and never `public.directory`, so a package such
/// as an app bundle is not a folder to it. The factory that turns a file into an applet is kept
/// apart, since building one can need the host's engine. So is a type's prepare step, which sits in
/// a table beside the factories.
public struct AppletTypeDeclaration: Sendable, Equatable {
  /// The same identifier the applet's description carries.
  public let typeID: String

  /// What a chooser calls the applet.
  public let displayName: String

  /// The SF Symbol that stands for the applet beside its name, such as in a palette row.
  public let symbolName: String

  public let opens: [OpenedType]

  /// The URL schemes the type opens, each as a new tab in a pane of the type. Schemes resolve by
  /// rank alone. Nothing saves a choice for one, and no chooser asks.
  public let schemes: [OpenedScheme]

  /// The access-mode and driver combinations the type declares. A type that declares none
  /// supports only disconnected access with no driver. Read `supportedControl` for the set that
  /// applies.
  public let controlSupport: Set<ControlCombination>

  public init(
    typeID: String, displayName: String, symbolName: String, opens: [OpenedType],
    schemes: [OpenedScheme] = [], controlSupport: Set<ControlCombination> = []
  ) {
    self.typeID = typeID
    self.displayName = displayName
    self.symbolName = symbolName
    self.opens = opens
    self.schemes = schemes
    self.controlSupport = controlSupport
  }

  /// The combinations a pane of this type may use. Disconnected with no driver is always among
  /// them, since a pane must be able to refuse every program.
  public var supportedControl: Set<ControlCombination> {
    controlSupport.union([.disconnected])
  }

  /// The combinations a pane of `typeID` may use. A type with no declaration, such as the
  /// launcher or a placeholder, gets the default.
  public static func supportedControl(
    forType typeID: String, in declarations: [AppletTypeDeclaration]
  ) -> Set<ControlCombination> {
    declarations.first { $0.typeID == typeID }?.supportedControl ?? [.disconnected]
  }
}

/// Makes an applet that opens one file or folder. This is the entry point an applet's own open
/// panel and drop use. The start directory is explicit and absolute. It comes from the request,
/// and the factory never reads it from another pane. The factory throws when it cannot open the
/// file. An applet that also adopts `SourceReplacing` implements `replaceSource` through the same
/// code, so a pane-local Open and a routed open take the same path.
///
/// The source holds the file that was checked and opened for this open, when there is one. The
/// applet's first read reads that file and not what the path holds by then.
public typealias AppletSourceFactory =
  @MainActor (_ source: SourceFile, _ startDirectory: String) throws ->
  any Applet

/// A question an applet's prepare step asks before its pane is made, such as whether to open a
/// file that lists many tabs.
///
/// It holds raw text. The router escapes and shortens every item and the file name before it shows
/// them, so an applet never decides what is safe to put on screen.
public struct OpenQuestion: Sendable, Equatable {
  public var title: String
  public var detail: String

  /// The first items the question lists, raw. The rest are counted in `unlistedCount`.
  public var items: [String]

  /// How many items exist past `items`. The question says "and N more" for them and for any item
  /// the dialog itself leaves out.
  public var unlistedCount: Int

  public var confirmTitle: String
  public var cancelTitle: String

  public init(
    title: String, detail: String, items: [String] = [], unlistedCount: Int = 0,
    confirmTitle: String, cancelTitle: String = "Cancel"
  ) {
    self.title = title
    self.detail = detail
    self.items = items
    self.unlistedCount = unlistedCount
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
  }
}

/// What a prepare step read from a file. The payload is the applet's own and only its factory reads
/// it. The question, when there is one, is asked before the factory runs.
public struct PreparedSource: Sendable {
  public let payload: any Sendable
  public let question: OpenQuestion?

  public init(payload: any Sendable, question: OpenQuestion? = nil) {
    self.payload = payload
    self.question = question
  }
}

/// Why a prepare step refused a file. The text is already a sentence that names the file.
public struct PrepareFailure: Error, Sendable, Equatable {
  public let message: String

  public init(message: String) {
    self.message = message
  }
}

/// An applet type's open in two steps, for a type whose file must be read before any pane exists.
///
/// The router runs `prepare` off the main thread. It reads the file that was checked and opened
/// for this open, never the path, so a file that takes the path meanwhile is not read. It has no
/// effect and shows nothing. The router then asks the prepared question, if any.
///
/// Once the question is confirmed, or when there is none, the router runs `complete`, also off the
/// main thread. It does the work only an open needs, so a cancelled question never pays for it.
///
/// The router hands what `complete` returned to `make`, which never reads the file again. So what
/// a question names is what opens.
///
/// A type with a preparation has no plain factory, so no path can make its pane without the read.
public struct AppletSourcePreparation {
  /// `isCancelled` turns true once nobody wants the answer. A preparation that reads in chunks asks
  /// between them and stops, which frees the read's place on its drive.
  public typealias Prepare =
    @Sendable (
      _ file: URL, _ type: String, _ contents: CheckedFile, _ isCancelled: () -> Bool
    ) -> Result<PreparedSource, PrepareFailure>

  public typealias Complete = @Sendable (_ prepared: PreparedSource) -> PreparedSource

  public typealias Make =
    @MainActor (_ prepared: PreparedSource, _ file: URL, _ startDirectory: String) throws ->
    any Applet

  public let prepare: Prepare
  public let complete: Complete
  public let make: Make

  public init(
    prepare: @escaping Prepare, complete: @escaping Complete = { $0 }, make: @escaping Make
  ) {
    self.prepare = prepare
    self.complete = complete
    self.make = make
  }
}
