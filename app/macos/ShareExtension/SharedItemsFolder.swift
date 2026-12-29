import Foundation

/// The one folder the app and its Share extension are both given access to.
///
/// The builds carry no Team ID, so an App Group is closed to the extension
/// (#1458). The folder is laid out like the app's own: `share_inbox` and
/// `capture_attachments`.
enum SharedItemsFolder {
  /// A development build has a folder of its own, so it never takes what was
  /// shared to the real Inbox (#1596). The entitlements name the same one.
  #if JEEVES_DEV
    private static let name = "loonyb.in.jeeves.dev.shared"
  #else
    private static let name = "loonyb.in.jeeves.shared"
  #endif

  /// The largest queued file either program takes. Images are files of their
  /// own and are not counted.
  static let largestQueuedFileBytes = 4 * 1024 * 1024

  /// Opens the folder at `path` itself: a link there is not followed. A
  /// relative path is looked up in the open folder `parent`. The caller closes
  /// the descriptor.
  static func openFolder(_ path: String, in parent: Int32 = AT_FDCWD) throws -> Int32 {
    var path = path
    // A trailing slash would have a link followed after all.
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    let folder = openat(parent, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard folder >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return folder
  }

  /// The folder, under the user's real home folder. Inside the sandbox
  /// `NSHomeDirectory()` is the program's own container instead.
  static func url() throws -> URL {
    guard let user = getpwuid(getuid()), let home = user.pointee.pw_dir else {
      throw CocoaError(.fileNoSuchFile)
    }
    return URL(fileURLWithPath: String(cString: home), isDirectory: true)
      .appendingPathComponent(
        "Library/Application Support/\(name)", isDirectory: true)
  }

  /// Makes `url` if it is not there, readable by the user alone. Either of the
  /// two programs may be the first to need it, so both make it here.
  static func create(at url: URL) throws {
    // `mkdir` takes the mode itself. The parent is touched only when it is
    // missing: the sandbox may deny the program anything more there.
    var made = mkdir(url.path, 0o700)
    if made != 0 && errno == ENOENT {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      made = mkdir(url.path, 0o700)
    }
    if made != 0 && errno != EEXIST {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // One that was already there is closed to other users as well. The mode is
    // set on the folder itself: a link in its place is refused.
    let folder = try openFolder(url.path)
    defer { close(folder) }
    guard fchmod(folder, 0o700) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
