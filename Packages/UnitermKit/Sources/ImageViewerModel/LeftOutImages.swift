/// What the viewer says of the images a folder's listing leaves out.
public enum LeftOutImages {
  /// For a listing that shows the other images of the folder.
  public static func notice(_ count: Int) -> String {
    count == 1
      ? "1 image is not listed, since its name is not valid UTF-8."
      : "\(count.formatted()) images are not listed, since their names are not valid UTF-8."
  }

  /// For a folder with no image left to list.
  public static func noneListed(folder: String) -> String {
    "No image in \(folder) can be listed, since none of their names is valid UTF-8. Rename them to "
      + "see them."
  }
}
