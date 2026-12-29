import Foundation
import SourceAccess

/// Reads a Markdown file in full, and finds the folder its images resolve against. The text is never
/// parsed here. WebKit's content process parses it.
///
/// A file a program sent has no folder, the same as Markdown a program sent inline. The program chose
/// the bytes and the name, never the place, so its images cannot climb out of the folder uniterm
/// keeps its sent content in.
enum MarkdownLoading {
  /// It reads the file's drive and looks up its folder, so it runs inside the file's turn.
  static func load(
    _ checked: CheckedFile, path: String, limit: Int, sentByProgram: Bool = false,
    images: DocumentImages, isCancelled: () -> Bool = { false }
  ) -> Result<MarkdownDocument, FileReadError> {
    let read = RegularFile.readAll(checked, path: path, limit: limit, isCancelled: isCancelled)

    switch read {
    case .failure(let error):
      return .failure(error)

    case .success(let data):
      if sentByProgram {
        return .success(MarkdownDocument(text: data, folder: nil, isInline: true))
      }

      let folder = try? ConfinedFile.Folder.at(path: (path as NSString).deletingLastPathComponent)
        .get()

      return .success(MarkdownDocument(text: data, folder: folder, images: images))
    }
  }
}
