import Foundation
import PathNames

/// What an exec driver runs, as a pane declares it. It is inert: it names a program and runs
/// nothing, and a layout saves it as it is.
///
/// A declaration names either a bare executable or a package folder. The arguments of a bare
/// executable are literal argv, with an absolute executable first. No shell reads them. The
/// arguments of a package are the ones after its entry, since the package fixes the entry and the
/// app spawns a verified copy of it. The directory is absolute, or nil for the user's home. The
/// environment keys are the names of the variables the driver needs. Their values are never part of
/// a declaration, so a layout never holds one.
public struct ExecDeclaration: Sendable, Hashable {
  /// What the declaration starts. The two cases are never read alike: a bare executable is run as
  /// named, and a package is verified and its snapshot's entry is run.
  public enum Program: Sendable, Hashable {
    case executable(String)

    /// The package folder's absolute path.
    case package(String)
  }

  public let program: Program
  public let arguments: [String]
  public let directory: String?
  public let environmentKeys: [String]

  /// Member names that would put an interpreter path in a declaration. A package's interpreter is
  /// the user's own choice at launch, so a declaration, a layout file, and a program's layout
  /// request never carry one, and a reader refuses a declaration that names one.
  public static let interpreterFieldNames = ["interpreter", "interpreter-path"]

  public static let maxArguments = 256
  public static let maxArgumentBytes = 4096
  public static let maxEnvironmentKeys = 64
  public static let maxKeyBytes = 128
  public static let maxValueBytes = 4096

  /// Checks every field. The keys come back sorted, with no repeat.
  public init(arguments: [String], directory: String?, environmentKeys: [String])
    throws(ExecDeclarationError)
  {
    guard let executable = arguments.first, !executable.isEmpty else { throw .noProgram }

    guard PathNames.isAbsolute(executable) else { throw .relativeProgram(executable) }

    try self.init(
      program: .executable(executable), arguments: arguments, directory: directory,
      environmentKeys: environmentKeys)
  }

  /// A declaration that names a package folder. `arguments` are the ones after the package's entry.
  /// A key the loader reads is refused here, so no declaration from a layout file or a program
  /// reaches a spawn with one.
  public init(
    package: String, arguments: [String], directory: String?, environmentKeys: [String]
  ) throws(ExecDeclarationError) {
    guard !package.isEmpty else { throw .noProgram }

    guard PathNames.isAbsolute(package) else { throw .relativeProgram(package) }

    guard package.utf8.count <= Self.maxArgumentBytes else { throw .tooLong("the package") }
    guard !package.utf8.contains(0) else { throw .nulByte }

    if let loader = environmentKeys.first(where: { $0.hasPrefix("DYLD_") }) {
      throw .loaderKey(loader)
    }

    try self.init(
      program: .package(package), arguments: arguments, directory: directory,
      environmentKeys: environmentKeys)
  }

  private init(
    program: Program, arguments: [String], directory: String?, environmentKeys: [String]
  ) throws(ExecDeclarationError) {
    guard arguments.count <= Self.maxArguments else { throw .tooMany("arguments") }

    for argument in arguments {
      guard argument.utf8.count <= Self.maxArgumentBytes else { throw .tooLong("an argument") }
      guard !argument.utf8.contains(0) else { throw .nulByte }
    }

    if let directory {
      guard PathNames.isAbsolute(directory) else { throw .relativeDirectory(directory) }
      guard directory.utf8.count <= Self.maxArgumentBytes else { throw .tooLong("the directory") }
      guard !directory.utf8.contains(0) else { throw .nulByte }
    }

    let keys = Array(Set(environmentKeys)).sorted()

    guard keys.count <= Self.maxEnvironmentKeys else { throw .tooMany("environment keys") }

    for key in keys {
      guard Self.isVariableName(key) else { throw .badKey(key) }
    }

    self.program = program
    self.arguments = arguments
    self.directory = directory
    self.environmentKeys = keys
  }

  /// The bare executable, or nil for a package. A package has no executable to read: what runs is
  /// the verified copy of its entry.
  public var executable: String? {
    if case .executable(let path) = program { return path }

    return nil
  }

  /// The package folder, or nil for a bare executable.
  public var package: String? {
    if case .package(let path) = program { return path }

    return nil
  }

  /// The name the pane shows before the program has an identity of its own: the last component of
  /// the executable or of the package folder.
  public var programName: String {
    switch program {
    case .executable(let path), .package(let path):
      return (path as NSString).lastPathComponent
    }
  }

  /// A name is a letter or underscore, then letters, digits, and underscores, as a shell names a
  /// variable.
  public static func isVariableName(_ key: String) -> Bool {
    let bytes = Array(key.utf8)

    guard let first = bytes.first, bytes.count <= maxKeyBytes else { return false }

    func isLetter(_ byte: UInt8) -> Bool {
      (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F
    }

    return isLetter(first) && bytes.allSatisfy { isLetter($0) || ($0 >= 0x30 && $0 <= 0x39) }
  }
}

public enum ExecDeclarationError: Error, Sendable, Equatable, CustomStringConvertible {
  case noProgram
  case relativeProgram(String)
  case relativeDirectory(String)
  case badKey(String)
  case nulByte
  case tooLong(String)
  case tooMany(String)
  case missingValue(String)
  case undeclaredValue(String)

  /// A package declaration names an environment key the loader reads.
  case loaderKey(String)

  public var description: String {
    switch self {
    case .noProgram: return "the driver names no program"
    case .relativeProgram(let path): return "the program \(path) is not an absolute path"
    case .relativeDirectory(let path): return "the directory \(path) is not an absolute path"
    case .badKey(let key): return "\(key) is not an environment variable name"
    case .nulByte: return "an argument holds a NUL byte"
    case .tooLong(let what): return "\(what) is too long"
    case .tooMany(let what): return "the driver names too many \(what)"
    case .missingValue(let key): return "the driver needs a value for \(key)"
    case .undeclaredValue(let key): return "\(key) is not one of the driver's environment keys"
    case .loaderKey(let key):
      return "\(key) is read by the loader to load code the package does not hold, so a package "
        + "declaration never names it"
    }
  }
}

/// One launch, with every input resolved: the declaration, the directory it runs in, and a value
/// for each environment key. An approval for one launch binds exactly these inputs.
public struct ExecLaunch: Sendable, Hashable {
  public let declaration: ExecDeclaration
  public let directory: String
  public let environment: [String: String]

  /// `home` is the directory a declaration with none runs in. Every declared key needs a value,
  /// and a value for a key the declaration does not name is refused.
  public init(declaration: ExecDeclaration, environment: [String: String], home: String)
    throws(ExecDeclarationError)
  {
    for key in declaration.environmentKeys where environment[key] == nil {
      throw .missingValue(key)
    }

    for (key, value) in environment {
      guard declaration.environmentKeys.contains(key) else { throw .undeclaredValue(key) }
      guard value.utf8.count <= ExecDeclaration.maxValueBytes else { throw .tooLong(key) }
      guard !value.utf8.contains(0) else { throw .nulByte }
    }

    self.declaration = declaration
    directory = declaration.directory ?? home
    self.environment = environment
  }

  public var arguments: [String] { declaration.arguments }

  /// The absolute path a driver means by `path`. A relative path names a place under the folder
  /// the driver started in, the way it does for any program. An absolute path stays as written.
  ///
  /// The change is lexical. Empty and `.` components go, and a `..` stays, so the scope check
  /// refuses it as it refuses one in an absolute path. An empty path stays empty and names nothing.
  public func resolving(_ path: String) -> String {
    guard !path.isEmpty, !PathNames.isAbsolute(path) else { return path }

    let names = PathNames.droppingEmpty(path).filter { $0 != "." }.joined(separator: "/")

    guard !names.isEmpty else { return directory }

    return PathNames.keepingEmpty(directory).last == ""
      ? directory + names : directory + "/" + names
  }
}
