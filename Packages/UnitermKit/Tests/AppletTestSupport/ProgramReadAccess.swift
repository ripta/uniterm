import SourceAccess

/// What a program that holds `directories` may read, as the app builds it: with where each
/// directory leads, since a pane also judges a program by the real paths of the files it read.
public func programReadAccess(_ directories: [String]) throws -> ReadAccess {
  let scope = try ReadScope(directories: directories)

  return ReadAccess(scope: scope, resolvedDirectories: scope.resolvedDirectories())
}
