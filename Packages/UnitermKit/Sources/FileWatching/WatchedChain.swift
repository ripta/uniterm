/// The names on the way to a watched path, as far as a link makes them matter. No name is looked at
/// here.
///
/// A `..` names the parent of what stands before it, which is another folder when that is a link.
/// So it is dropped only behind names that were found to be no link, and otherwise stays with what
/// is left to walk.
enum WatchedChain {
  struct Step: Equatable {
    /// The next name to watch, as the components of its path. No link stands before its last one,
    /// once the walk has asked about them.
    var next: [String]

    /// What follows it once it is known what it is.
    var rest: [String]
  }

  static func components(_ path: String) -> [String] {
    path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
  }

  static func path(_ components: [String]) -> String {
    "/" + components.joined(separator: "/")
  }

  /// Takes `names` from `base`, whose components are all known to be no link.
  static func step(from base: [String], _ names: [String]) -> Step {
    var stack = base
    var known = base.count

    for (index, name) in names.enumerated() {
      switch name {
      case ".":
        continue

      case "..":
        if stack.count > known { return Step(next: stack, rest: Array(names[index...])) }

        if !stack.isEmpty { stack.removeLast() }

        known = stack.count

      default:
        stack.append(name)
      }
    }

    return Step(next: stack, rest: [])
  }

  /// Goes on from a link: `folder` holds it, and `target` is what it says it leads to.
  static func follow(_ target: String, in folder: [String], then rest: [String]) -> Step {
    step(from: target.hasPrefix("/") ? [] : folder, components(target) + rest)
  }
}
