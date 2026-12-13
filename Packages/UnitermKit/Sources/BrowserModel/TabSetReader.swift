import Foundation

/// The tabs a tab file holds, as the records a browser pane opens with.
///
/// The URLs are not filtered by scheme. A tab keeps whatever address the file gave it. The scheme
/// policy decides at load, as it does for a restored tab, so a refused address keeps its tab and
/// its URL.
///
/// Only the layout's bounds apply here. A URL over 32 KiB is not stored, and a title is cut to 512
/// characters.
///
/// Every file a pane writes passes the save filter again.
public struct OpenedTabSet: Equatable, Sendable {
  public var tabs: [BrowserDescription.Tab]

  /// The index of the selected tab in `tabs`.
  public var selected: Int

  public init(tabs: [BrowserDescription.Tab], selected: Int) {
    self.tabs = tabs
    self.selected = selected
  }
}

/// Why a tab file was not opened.
public enum TabSetReadFailure: Error, Equatable, Sendable {
  /// The file is larger than `limit` bytes.
  case tooLarge(limit: Int)

  /// The file is neither of the formats uniterm reads tabs from.
  case unsupportedFormat

  /// A URI list that is not UTF-8 text.
  case notText

  /// A tab set whose JSON does not parse, or whose known keys hold the wrong kind of value.
  case malformed(String)

  /// A JSON file whose tag is missing or names another type.
  case notATabSet

  /// A tab set written by a newer build.
  case newerVersion(found: Int, supported: Int)

  /// A tab set with an empty tab list.
  case noTabs

  /// A tab set whose selected index is not one of its tabs.
  case selectedOutOfRange(selected: Int, count: Int)

  /// A URI list with no address in it, only comments and blank lines.
  case noAddresses

  /// What the user reads. The file's tag is never echoed, since the file chose it.
  public func message(fileName: String) -> String {
    let lead = "\u{201C}\(fileName)\u{201D} was not opened."

    switch self {
    case .tooLarge(let limit):
      return "\(lead) It is larger than \(TabSet.describe(limit: limit)), the limit for a tab file."

    case .unsupportedFormat:
      return "\(lead) It is not a tab set or a URI list."

    case .notText:
      return "\(lead) It is not UTF-8 text, so it is not a URI list."

    case .malformed(let reason):
      return "\(lead) It is not a readable tab set: \(reason)."

    case .notATabSet:
      return "\(lead) It is not a uniterm tab set."

    case .newerVersion(let found, let supported):
      return
        "\(lead) It is a version \(found) tab set, and this build of uniterm reads up to "
        + "version \(supported)."

    case .noTabs:
      return "\(lead) It lists no tabs."

    case .selectedOutOfRange(let selected, let count):
      return
        "\(lead) It selects tab \(selected), and its \(count) tab\(count == 1 ? "" : "s") are "
        + "numbered from 0."

    case .noAddresses:
      return "\(lead) It lists no web addresses."
    }
  }
}

extension TabSet {
  /// The format a file is read as, from the type the router gave it, or else from its extension.
  /// The extension covers a `.uris` file whose preferred type another app declares. The bookmark
  /// format is export-only, so nothing reads it.
  public static func readableFormat(forType type: String, fileExtension: String) -> TabSetFormat? {
    if let format = TabSetFormat(identifier: type), format != .bookmarks { return format }

    let ext = fileExtension.lowercased()

    for format in [TabSetFormat.tabSet, .uriList] where format.fileExtensions.contains(ext) {
      return format
    }

    return nil
  }

  /// The tabs a file of `format` holds.
  ///
  /// A tab set is checked in this order: it must parse, its tag must be this format's, and its
  /// version must be one this build reads. Only then are its tabs read, so a newer file reports its
  /// version and never reads as corrupt. Keys this build does not know are ignored at every level.
  public static func reading(
    _ data: Data, as format: TabSetFormat
  ) throws(TabSetReadFailure) -> OpenedTabSet {
    switch format {
    case .tabSet: return try readingTabSet(data)
    case .uriList: return try readingURIList(data)
    case .bookmarks: throw .unsupportedFormat
    }
  }

  /// The layout's bounds, and nothing more. An empty URL is no URL.
  static func opened(url: String?, title: String?) -> BrowserDescription.Tab {
    let kept = url.flatMap { url -> String? in
      guard !url.isEmpty, url.utf8.count <= BrowserDescription.maximumURLBytes else { return nil }

      return url
    }

    return BrowserDescription.Tab(url: kept, title: BrowserDescription.boundedTitle(title))
  }

  // MARK: Tab set

  private static func readingTabSet(_ data: Data) throws(TabSetReadFailure) -> OpenedTabSet {
    let file: TabSetDocument

    do {
      file = try JSONDecoder().decode(TabSetDocument.self, from: data)
    } catch let failure as TabSetReadFailure {
      throw failure
    } catch let DecodingError.typeMismatch(_, context) {
      throw .malformed(Self.reason(context, "holds the wrong kind of value"))
    } catch let DecodingError.keyNotFound(key, context) {
      throw .malformed(
        context.codingPath.isEmpty
          ? "it has no \u{201C}\(key.stringValue)\u{201D} list"
          : Self.reason(context, "is missing \u{201C}\(key.stringValue)\u{201D}"))
    } catch let DecodingError.valueNotFound(_, context) {
      throw .malformed(Self.reason(context, "is null"))
    } catch {
      throw .malformed("it is not valid JSON")
    }

    guard !file.tabs.isEmpty else { throw .noTabs }

    guard file.tabs.indices.contains(file.selected) else {
      throw .selectedOutOfRange(selected: file.selected, count: file.tabs.count)
    }

    return OpenedTabSet(tabs: file.tabs, selected: file.selected)
  }

  private static func reason(_ context: DecodingError.Context, _ problem: String) -> String {
    let path = context.codingPath.map { key in
      key.intValue.map { "tab \($0)" } ?? "\u{201C}\(key.stringValue)\u{201D}"
    }

    return path.isEmpty ? "its top level \(problem)" : "\(path.joined(separator: ", ")) \(problem)"
  }

  // MARK: text/uri-list

  /// RFC 2483: one URI per line, and a line that starts with `#` is a comment. A line ends with
  /// CRLF or LF. Spaces and tabs around a line are dropped, and blank lines are skipped. A lone CR
  /// stays in its line, which then holds no address that loads.
  private static func readingURIList(_ data: Data) throws(TabSetReadFailure) -> OpenedTabSet {
    guard var text = String(data: data, encoding: .utf8) else { throw .notText }

    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

    var tabs: [BrowserDescription.Tab] = []

    for raw in text.split(omittingEmptySubsequences: true, whereSeparator: Self.isLineEnd) {
      let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))

      guard !line.isEmpty, !line.hasPrefix("#") else { continue }

      tabs.append(opened(url: line, title: nil))
    }

    guard !tabs.isEmpty else { throw .noAddresses }

    return OpenedTabSet(tabs: tabs, selected: 0)
  }

  /// A Swift string holds CRLF as one character, so both line ends are matched as characters.
  private static func isLineEnd(_ character: Character) -> Bool {
    character == "\n" || character == "\r\n"
  }
}

/// A tab-set file as version 1 reads it. The tag and the version are checked before anything else.
private struct TabSetDocument: Decodable {
  let tabs: [BrowserDescription.Tab]
  let selected: Int

  private enum Keys: String, CodingKey {
    case type, version, selected, tabs
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Keys.self)

    guard try container.decodeIfPresent(String.self, forKey: .type) == TabSet.typeTag else {
      throw TabSetReadFailure.notATabSet
    }

    guard let version = try Self.version(in: container), version >= 1 else {
      throw TabSetReadFailure.malformed("it has no version from 1 up")
    }

    guard version <= TabSet.currentVersion else {
      throw TabSetReadFailure.newerVersion(found: version, supported: TabSet.currentVersion)
    }

    selected = try container.decodeIfPresent(Int.self, forKey: .selected) ?? 0
    tabs = try container.decode([TabSetEntry].self, forKey: .tabs).map(\.tab)
  }

  /// The file's version as a whole number, or nil when it has none.
  ///
  /// A number that does not fit a whole number is read again as a double, so the message says what
  /// is wrong with the version and never calls the file invalid JSON. A version too large to hold
  /// is past any this build reads. A negative one is no version from 1 up.
  private static func version(in container: KeyedDecodingContainer<Keys>) throws -> Int? {
    do {
      return try container.decodeIfPresent(Int.self, forKey: .version)
    } catch {
      // Foundation reports such a number with an error of its own, not a `DecodingError`.
      guard let number = try? container.decode(Double.self, forKey: .version) else { throw error }

      if number > Double(Int.max) {
        throw TabSetReadFailure.malformed(
          "its version is larger than any this build of uniterm reads")
      }

      if number < 1 { return nil }

      throw TabSetReadFailure.malformed("its version is not a whole number")
    }
  }
}

/// One entry of a tab set. A missing, null, or empty `url` is a tab with nothing to load.
private struct TabSetEntry: Decodable {
  let tab: BrowserDescription.Tab

  private enum Keys: String, CodingKey {
    case url, title
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Keys.self)

    tab = TabSet.opened(
      url: try container.decodeIfPresent(String.self, forKey: .url),
      title: try container.decodeIfPresent(String.self, forKey: .title))
  }
}
