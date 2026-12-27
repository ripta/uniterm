/// The titles of a pane's tabs, worked out from the text of their folders' paths alone.
///
/// A tab is titled with its folder's name. Tabs whose titles match while their folders differ each
/// show one more of the folders above, until the titles differ. A tab with none left to add shows
/// its whole path. Tabs on one path keep one title, since no path tells them apart.
enum FolderTabTitles {
  static func titles(for paths: [String]) -> [String] {
    let components = paths.map(FolderPath.components(of:))

    // How many of the trailing folders each title shows. One past all of them is the whole path.
    var shown = [Int](repeating: 1, count: paths.count)

    func title(_ index: Int) -> String {
      let parts = components[index]

      guard shown[index] <= parts.count else { return "/" + parts.joined(separator: "/") }

      return parts.suffix(shown[index]).joined(separator: "/")
    }

    var grew = true

    while grew {
      grew = false

      let groups = Dictionary(grouping: paths.indices, by: title)

      for group in groups.values {
        guard let one = group.first,
          group.contains(where: { !FolderPath.same(paths[$0], paths[one]) })
        else { continue }

        for index in group where shown[index] <= components[index].count {
          shown[index] += 1
          grew = true
        }
      }
    }

    return paths.indices.map(title)
  }
}
