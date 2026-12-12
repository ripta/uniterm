import Foundation

/// The file formats a browser pane's tabs save to.
///
/// The tab-set format is uniterm's own JSON and keeps every tab, its title, and the selection.
/// `text/uri-list` and Netscape bookmark HTML let the tabs reach other tools. Neither can hold a
/// tab with no address or say which tab was selected.
///
/// The identifiers and extensions are published names. The app's `Info.plist` declares the same
/// values, and a drift test holds the two together.
public enum TabSetFormat: String, CaseIterable, Sendable {
  case tabSet
  case uriList
  case bookmarks

  /// The type identifier the app declares for the format. The tab-set identifier is also the
  /// file's in-file tag.
  public var identifier: String {
    switch self {
    case .tabSet: return "dev.uniterm.tabs"
    case .uriList: return "dev.uniterm.uri-list"
    case .bookmarks: return "dev.uniterm.bookmarks-html"
    }
  }

  /// The extension a saved file takes.
  public var fileExtension: String {
    switch self {
    case .tabSet: return "uniterm-tabs"
    case .uriList: return "uris"
    case .bookmarks: return "html"
    }
  }

  /// Every extension a file of the format may already carry. A name with one of them keeps it.
  public var fileExtensions: [String] {
    switch self {
    case .tabSet: return ["uniterm-tabs"]
    case .uriList: return ["uris", "uri"]
    case .bookmarks: return ["html", "htm"]
    }
  }

  /// What the save panel's format control calls the format.
  ///
  /// The bookmark format's type claims no extension, so `.html` files keep resolving to the
  /// system's HTML type. Its name says it is a bookmark file, since the control is the only place
  /// that tells it from a page.
  public var displayName: String {
    switch self {
    case .tabSet: return "uniterm Tab Set"
    case .uriList: return "URI List"
    case .bookmarks: return "Bookmark File (HTML)"
    }
  }

  /// The format a type identifier names, or nil for any other type.
  public init?(identifier: String) {
    guard let format = Self.allCases.first(where: { $0.identifier == identifier }) else {
      return nil
    }

    self = format
  }

  /// The name a file of this format saves under, from the name the user typed.
  ///
  /// A name that already ends in one of the format's extensions keeps it. A name that ends in
  /// another format's extension trades it for this format's. Any other name gains this format's
  /// extension, so `notes.v2` saves as `notes.v2.uris`.
  public func fileName(for entered: String) -> String {
    let name = entered as NSString
    let ext = name.pathExtension.lowercased()

    guard !ext.isEmpty else { return "\(entered).\(fileExtension)" }

    if fileExtensions.contains(ext) { return entered }

    let stem = name.deletingPathExtension

    if Self.allCases.contains(where: { $0.fileExtensions.contains(ext) }), !stem.isEmpty {
      return "\(stem).\(fileExtension)"
    }

    return "\(entered).\(fileExtension)"
  }
}

/// A browser pane's tabs as a tab file holds them.
///
/// Every value passes the layout's filters when the set is built, whatever its source. A URL that
/// does not parse, one the scheme policy would not restore, or one over 32 KiB is nothing
/// storable. A title is cut to 512 characters. So a `blob:`, `data:`, or `javascript:` URL never
/// reaches a file.
///
/// URLs are written unchanged otherwise. A query, a fragment, and credentials in the URL stay, as
/// they do in the layout file.
public struct TabSet: Equatable, Sendable {
  /// The in-file tag of the tab-set format.
  public static let typeTag = TabSetFormat.tabSet.identifier

  /// The tab-set format's own version. It is not the layout payload's version, and it bumps only
  /// for a change that an older reader would misread by ignoring a key it does not know.
  public static let currentVersion = 1

  /// The largest tab file uniterm writes or reads, in any format, in bytes.
  public static let maximumFileBytes = 32 * 1024 * 1024

  public struct Entry: Equatable, Sendable {
    /// Nil for a tab with nothing storable.
    public var url: String?
    public var title: String?

    public init(url: String? = nil, title: String? = nil) {
      self.url = url
      self.title = title
    }
  }

  public var entries: [Entry]

  /// The index of the selected tab in `entries`.
  public var selected: Int

  public init(entries: [Entry], selected: Int) {
    self.entries = entries
    self.selected = selected
  }

  /// The set a pane's tab records make, each record filtered again.
  public init(storing tabs: [BrowserDescription.Tab], selected: Int) {
    entries = tabs.map { tab in
      Entry(
        url: tab.url.flatMap { URL(string: $0) }.flatMap(BrowserDescription.storableURL),
        title: BrowserDescription.boundedTitle(tab.title))
    }

    self.selected = selected
  }

  /// Why a set was not encoded.
  public enum EncodeFailure: Error, Equatable {
    /// No tab has a storable URL, and the format cannot hold a tab without one.
    case nothingStorable(TabSetFormat)

    /// The encoded file would pass `limit` bytes.
    case tooLarge(limit: Int)
  }

  /// The file's bytes in `format`. A file larger than `limit` is refused, so uniterm never writes
  /// a tab file it refuses to open.
  public func encoded(
    as format: TabSetFormat, limit: Int = maximumFileBytes
  ) throws(EncodeFailure) -> Data {
    let text: String

    switch format {
    case .tabSet:
      text = tabSetText()

    case .uriList:
      text = try uriListText()

    case .bookmarks:
      text = try bookmarkText()
    }

    let bytes = Data(text.utf8)

    guard bytes.count <= limit else { throw .tooLarge(limit: limit) }

    return bytes
  }

  /// A limit as a sentence names it, such as `32 MiB`.
  public static func describe(limit: Int) -> String {
    let mebibyte = 1024 * 1024

    if limit >= mebibyte, limit % mebibyte == 0 { return "\(limit / mebibyte) MiB" }

    if limit >= 1024, limit % 1024 == 0 { return "\(limit / 1024) KiB" }

    return limit == 1 ? "1 byte" : "\(limit) bytes"
  }

  // MARK: Tab set

  /// The version-1 layout: the tag and the version first, so a reader of the first line knows the
  /// file, then the selection, then one tab per line. An entry holds `url` and `title` only when
  /// each is set.
  private func tabSetText() -> String {
    var text = "{\n"
    text += "  \"type\": \(Self.json(Self.typeTag)),\n"
    text += "  \"version\": \(Self.currentVersion),\n"
    text += "  \"selected\": \(selected),\n"
    text += "  \"tabs\": [\n"

    for (index, entry) in entries.enumerated() {
      var fields: [String] = []

      if let url = entry.url { fields.append("\"url\": \(Self.json(url))") }

      if let title = entry.title { fields.append("\"title\": \(Self.json(title))") }

      text += "    {" + fields.joined(separator: ", ") + "}"
      text += index == entries.count - 1 ? "\n" : ",\n"
    }

    text += "  ]\n}\n"

    return text
  }

  /// A JSON string literal. Quotes, backslashes, and control characters are escaped, and every
  /// other character is written as UTF-8.
  static func json(_ string: String) -> String {
    var out = "\""

    for scalar in string.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      default:
        if scalar.value < 0x20 {
          out += String(format: "\\u%04x", scalar.value)
        } else {
          out.unicodeScalars.append(scalar)
        }
      }
    }

    return out + "\""
  }

  // MARK: text/uri-list

  /// One URI per line, each line ended by CRLF, as RFC 2483 asks. A byte outside printable ASCII
  /// is percent-encoded, so no URI can break across lines or start a `#` comment.
  private func uriListText() throws(EncodeFailure) -> String {
    let urls = entries.compactMap(\.url)

    guard !urls.isEmpty else { throw .nothingStorable(.uriList) }

    return urls.map { Self.asciiURI($0) + "\r\n" }.joined()
  }

  static func asciiURI(_ url: String) -> String {
    var out = ""

    for byte in url.utf8 {
      if (0x21...0x7E).contains(byte) {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else {
        out += String(format: "%%%02X", byte)
      }
    }

    return out
  }

  // MARK: Netscape bookmark HTML

  /// The Netscape Bookmark File Format that browsers import: one flat list, each tab a link with
  /// its title. A tab with no title shows its URL. Every page-chosen value is HTML-escaped.
  private func bookmarkText() throws(EncodeFailure) -> String {
    let links = entries.compactMap { entry -> (url: String, title: String)? in
      guard let url = entry.url else { return nil }

      return (url, entry.title ?? url)
    }

    guard !links.isEmpty else { throw .nothingStorable(.bookmarks) }

    var text = """
      <!DOCTYPE NETSCAPE-Bookmark-file-1>
      <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
      <TITLE>Bookmarks</TITLE>
      <H1>Bookmarks</H1>
      <DL><p>

      """

    for link in links {
      text += "    <DT><A HREF=\"\(Self.html(link.url))\">\(Self.html(link.title))</A>\n"
    }

    text += "</DL><p>\n"

    return text
  }

  /// Text that is safe both between tags and inside a double-quoted attribute.
  ///
  /// It walks scalars, not characters. A quote followed by a combining mark is one character, and
  /// a walk by characters would let that quote through unescaped.
  static func html(_ string: String) -> String {
    var out = ""

    for scalar in string.unicodeScalars {
      switch scalar {
      case "&": out += "&amp;"
      case "<": out += "&lt;"
      case ">": out += "&gt;"
      case "\"": out += "&quot;"
      case "'": out += "&#39;"
      default: out.unicodeScalars.append(scalar)
      }
    }

    return out
  }
}
