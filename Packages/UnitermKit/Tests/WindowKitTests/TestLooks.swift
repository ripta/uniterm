import AppletKit
import FileRouting
import Foundation

@testable import WindowKit

/// A looker for a test of routing and placement. It looks with the system's own calls, so a test
/// says what it sees through `pathKind` and `types`. The helper's own look has tests of its own.
func testLook(
  types: any ContentTypeSystem = SystemContentTypes(),
  pathKind: @escaping PathKindReader = PathInspector.kind
) -> FileLooker {
  { file, _ in await look(at: file, types: types, pathKind: pathKind) }
}

@concurrent
private func look(at file: URL, types: any ContentTypeSystem, pathKind: PathKindReader) async
  -> FileLook
{
  switch pathKind(file) {
  case .failure(let refusal):
    return .refused(refusal)

  case .success(let kind):
    let target = file.resolvingSymlinksInPath()

    return .found(
      FileFacts(
        kind: kind, type: types.identifier(of: target), targetExtension: target.pathExtension))
  }
}

/// A patience that does not run out in a test's lifetime, so a slow machine never turns a healthy
/// file into one that waits.
let patient: OpenPatience = {
  try? await Task.sleep(for: .seconds(3600))
}
