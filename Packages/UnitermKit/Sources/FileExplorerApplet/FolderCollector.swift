import LookupWire
import UniformTypeIdentifiers

/// Turns what a helper listed into rows. It looks at nothing itself. One serves one listing, since
/// it remembers which content types are packages.
struct FolderCollector {
  private var folderTypes: [String: Bool] = [:]

  /// Every entry is a row, hidden ones included.
  mutating func entries(_ found: [LookupEntry]) -> [FolderEntry] {
    found.map { entry($0) }
  }

  private mutating func entry(_ found: LookupEntry) -> FolderEntry {
    let bytes = [UInt8](found.name)
    let (name, isExact) = FolderEntry.text(of: bytes)
    let modified = found.details.map {
      Double($0.modifiedSeconds) + Double($0.modifiedNanoseconds) / 1_000_000_000
    }
    let size = found.details.map { Int64(clamping: $0.size) }

    if found.kind == .link {
      return FolderEntry(
        link: name, modified: modified, ownSize: size, hasExactName: isExact, nameBytes: bytes)
    }

    let isDirectory = found.kind == .folder
    let isFolder = isDirectory && isFolderType(found.contentType)

    return FolderEntry(
      name: name, isFolder: isFolder, modified: modified, size: isDirectory ? nil : size,
      hasExactName: isExact, nameBytes: bytes)
  }

  private mutating func isFolderType(_ identifier: String?) -> Bool {
    guard let identifier else { return true }

    if let known = folderTypes[identifier] { return known }

    let answer = Self.isFolderType(identifier)
    folderTypes[identifier] = answer

    return answer
  }

  /// True for a directory that is a folder to the catalog and not a package. A directory whose type
  /// cannot be read counts as a folder. This asks the type database, and no file.
  static func isFolderType(_ identifier: String?) -> Bool {
    identifier.flatMap { UTType($0) }?.conforms(to: .folder) ?? true
  }
}
