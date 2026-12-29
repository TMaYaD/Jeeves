import Cocoa
import FlutterMacOS

/// Keeps the sandboxed app's access to a folder the user picked (#1460).
///
/// macOS lets a sandboxed app use a picked folder only until it quits. A
/// security-scoped bookmark gives the access back at the next launch. Dart's
/// side is `mac_folder_access.dart`.
final class FolderAccess {
  private struct Unavailable: LocalizedError {
    var errorDescription: String? { "The folder is not where it was picked." }
  }

  /// Resolving a network folder can block, so no call runs on the main thread.
  /// Serial, so `openFolders` is only ever touched by one call at a time.
  private let queue = DispatchQueue(label: "jeeves.folder-access")

  /// The folders access is running for, by path.
  private var openFolders: [String: URL] = [:]

  /// The channel's handler holds this object, which keeps it alive.
  init(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "jeeves/mac_folder", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      self.queue.async {
        let answer = self.answer(to: call)
        DispatchQueue.main.async { result(answer) }
      }
    }
  }

  private func answer(to call: FlutterMethodCall) -> Any? {
    let arguments = call.arguments as? [String: Any]
    let path = arguments?["path"] as? String
    let bookmark = (arguments?["bookmark"] as? FlutterStandardTypedData)?.data
    do {
      switch (call.method, path, bookmark) {
      case ("createBookmark", let path?, _):
        return try createBookmark(path: path)
      case ("openFolder", let path?, let bookmark?):
        try openFolder(path: path, bookmark: bookmark)
        return nil
      default:
        return FlutterMethodNotImplemented
      }
    } catch {
      return FlutterError(
        code: "folder_unavailable", message: error.localizedDescription, details: nil)
    }
  }

  private func createBookmark(path: String) throws -> [String: Any] {
    let bookmark = try URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
      options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    // The path kept is the resolved one, which is what `openFolder` compares.
    return [
      "path": try resolve(bookmark).path,
      "bookmark": FlutterStandardTypedData(bytes: bookmark),
    ]
  }

  private func openFolder(path: String, bookmark: Data) throws {
    let folder = try resolve(bookmark)
    // A bookmark follows a folder that was moved, into the Trash too. A moved
    // folder needs attention instead, so the path has to be the same.
    guard folder.path == path, folder.startAccessingSecurityScopedResource() else {
      throw Unavailable()
    }
    // The new access starts before the old one stops.
    openFolders[path]?.stopAccessingSecurityScopedResource()
    openFolders[path] = folder
  }

  private func resolve(_ bookmark: Data) throws -> URL {
    var isStale = false
    return try URL(
      resolvingBookmarkData: bookmark,
      options: [.withSecurityScope, .withoutUI, .withoutMounting],
      relativeTo: nil,
      bookmarkDataIsStale: &isStale)
  }
}
