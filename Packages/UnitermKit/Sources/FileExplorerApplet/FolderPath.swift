/// A folder's place worked out from the text of its path alone. Nothing here reads the disk, so a
/// link keeps its own path, and a folder on a dead mount costs nothing.
struct FolderPath: Equatable {
  /// One folder on the way to the current one, the current one included.
  struct Crumb: Equatable {
    var name: String
    var path: String
  }

  private let components: [String]

  private init(_ components: [String]) {
    self.components = components
  }

  /// The place of `path`. Cutting the text of a path with `.` or `..` in it names the wrong parent,
  /// so such a folder stands where its listing found it, at `realPath`. It is nil until that is
  /// known.
  static func standing(at path: String, realPath: String?) -> FolderPath? {
    let typed = components(of: path)

    if isLiteral(typed) { return FolderPath(typed) }

    guard let realPath else { return nil }

    let found = components(of: realPath)

    return isLiteral(found) ? FolderPath(found) : nil
  }

  /// Cut at each slash byte. A name that starts with a combining mark makes one character with the
  /// slash before it, so a cut by characters would join the two folders.
  static func components(of path: String) -> [String] {
    path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
  }

  private static func isLiteral(_ components: [String]) -> Bool {
    !components.contains { $0 == "." || $0 == ".." }
  }

  /// Every folder from the root down to this one.
  var crumbs: [Crumb] {
    var path = ""
    var crumbs = [Crumb(name: "/", path: "/")]

    for component in components {
      path += "/" + component
      crumbs.append(Crumb(name: component, path: path))
    }

    return crumbs
  }

  /// The path of the folder that holds this one, or nil for the root.
  var enclosing: String? {
    guard !components.isEmpty else { return nil }

    return "/" + components.dropLast().joined(separator: "/")
  }

  /// The name of the entry of `ancestor` that leads to this folder, or nil when `ancestor` does not
  /// hold it. Names are compared by their bytes, as the listing's pick is.
  func child(of ancestor: String) -> String? {
    let above = Self.components(of: ancestor)

    guard components.count > above.count,
      zip(above, components).allSatisfy({ $0.utf8.elementsEqual($1.utf8) })
    else { return nil }

    return components[above.count]
  }

  static func appending(_ name: String, to path: String) -> String {
    path.utf8.last == UInt8(ascii: "/") ? path + name : "\(path)/\(name)"
  }

  /// True when the two paths are the same text, apart from repeated and trailing slashes.
  static func same(_ lhs: String, _ rhs: String) -> Bool {
    components(of: lhs).map { Array($0.utf8) } == components(of: rhs).map { Array($0.utf8) }
  }
}
