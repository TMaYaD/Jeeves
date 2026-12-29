import Foundation

/// Moves what the Share extension queued in the shared folder into the app's
/// own folder, where the share inbox drain turns it into Captures (#1458).
///
/// Every folder and file in the shared folder is opened without following
/// links, the folders once for the whole pass, and what is done is done to what
/// was opened. Only a plain file is taken, nothing the app already holds is
/// replaced, and the queued file the app gets is written from the values that
/// were checked.
///
/// Each image is moved before its item is written, and the item leaves the
/// shared folder last, so an app stopped in between finishes on a later pass.
/// An item that cannot be taken stays where it is and is reported; it does not
/// stop the others.
///
/// An extension stopped part way through a share leaves an image or a half
/// written queued file that nothing names. Those are removed once they are old
/// enough not to be on their way.
struct SharedItemCollector {
  /// The shared folder.
  let from: URL
  /// The app's own folder.
  let to: URL
  var now = Date()
  /// Called with the path, relative to `from` ("" is the folder itself), just
  /// before each use of it. Only the check program sets it.
  var beforeUse: (String) -> Void = { _ in }

  private static let queueName = "share_inbox"
  private static let attachmentsName = "capture_attachments"
  private static let shareIdPattern =
    "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
  /// The names the extension gives an image and a half written queued file.
  private static let imageNamePattern = "\(shareIdPattern)\\.[a-z0-9]+"
  private static let halfQueuedNamePattern = "\(shareIdPattern)\\.json\\.tmp"
  /// How long after its last change an unfinished share counts as abandoned.
  private static let abandonedAfter: TimeInterval = 24 * 60 * 60

  /// Version 1 of the share queue, as `SharedItemQueue` writes it.
  private struct QueuedShare: Codable {
    struct Attachment: Codable {
      let relativePath: String
      let mimeType: String
    }

    let version: Int
    let shareId: String
    let receivedAt: String
    let text: String?
    let subject: String?
    let attachment: Attachment?
  }

  /// Why an item was left behind. None of these quotes what was shared.
  private enum Refusal: String, Error {
    case notPlainFile = "not a plain file"
    case tooLarge = "too large"
    case notAShare = "not a share"
    case attachmentPath = "attachment path refused"
    case attachmentsFolder = "the attachments folder cannot be opened"
    case imageMissing = "the image is missing"
    case imageChanged = "the image changed as it was taken"
  }

  private enum Folder {
    case open(Int32)
    case missing
    case refused(Error)

    func close() {
      if case .open(let descriptor) = self { Darwin.close(descriptor) }
    }
  }

  /// Collects, then cleans up. Returns one line per thing left behind: its path relative to
  /// `from` and the kind of failure, never its contents.
  func run() -> [String] {
    let root: Int32
    do {
      beforeUse("")
      root = try SharedItemsFolder.openFolder(from.path)
    } catch let error as POSIXError where error.code == .ENOENT {
      return []
    } catch {
      return [line(".", error)]
    }
    defer { close(root) }

    let queue = folder(Self.queueName, in: root)
    defer { queue.close() }
    var queued: [String] = []
    switch queue {
    case .open(let descriptor):
      do {
        beforeUse(Self.queueName)
        queued = try names(in: descriptor).filter { $0.hasSuffix(".json") }
      } catch {
        return [line(Self.queueName, error)]
      }
    case .missing:
      break
    case .refused(let error):
      return [line(Self.queueName, error)]
    }

    // Opened after the queue is listed: an image is stored before its item.
    let attachments = folder(Self.attachmentsName, in: root)
    defer { attachments.close() }

    var left: [String] = []
    if case .open(let descriptor) = queue {
      for name in queued {
        do {
          try take(name, queue: descriptor, attachments: attachments)
        } catch {
          left.append(line("\(Self.queueName)/\(name)", error))
        }
      }
    }
    removeAbandoned(queue: queue, attachments: attachments, reportingTo: &left)
    return left
  }

  /// Removes what an unfinished share left. These are only ever the
  /// extension's copies, so what was shared is still where it was shared from.
  private func removeAbandoned(
    queue: Folder, attachments: Folder, reportingTo left: inout [String]
  ) {
    if case .open(let folder) = attachments {
      removeOld(in: folder, named: Self.attachmentsName, reportingTo: &left) { name in
        guard matches(name, Self.imageNamePattern) else { return false }
        return !isQueued(String(name.prefix { $0 != "." }), in: queue)
      }
    }
    if case .open(let folder) = queue {
      removeOld(in: folder, named: Self.queueName, reportingTo: &left) { name in
        matches(name, Self.halfQueuedNamePattern)
      }
    }
  }

  /// Whether the item `shareId` may still be waiting in the queue.
  private func isQueued(_ shareId: String, in queue: Folder) -> Bool {
    guard case .open(let folder) = queue else { return false }
    let name = "\(shareId).json"
    var info = stat()
    beforeUse("\(Self.queueName)/\(name)")
    return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
  }

  /// Deletes the plain files in the open folder that `isUnfinished` names and
  /// that have not changed for `abandonedAfter`.
  private func removeOld(
    in folder: Int32,
    named folderName: String,
    reportingTo left: inout [String],
    _ isUnfinished: (String) -> Bool
  ) {
    let found: [String]
    do {
      beforeUse(folderName)
      found = try names(in: folder)
    } catch {
      left.append(line(folderName, error))
      return
    }
    for name in found where isUnfinished(name) {
      let path = "\(folderName)/\(name)"
      do {
        var info = stat()
        beforeUse(path)
        try succeeded(fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW))
        // The time of the last change, not of the last write: a copy keeps the
        // write time of the file it was made from.
        let age = now.timeIntervalSince1970 - TimeInterval(info.st_ctimespec.tv_sec)
        guard isPlainFile(info), age >= Self.abandonedAfter else { continue }
        beforeUse(path)
        try succeeded(unlinkat(folder, name, 0))
      } catch {
        left.append(line(path, error))
      }
    }
  }

  /// Moves one queued item. Throws, leaving its queued file where it is, when
  /// it cannot.
  private func take(_ name: String, queue: Int32, attachments: Folder) throws {
    let path = "\(Self.queueName)/\(name)"
    let share = try queuedShare(name, at: path, in: queue)
    if let attachment = share.attachment {
      try takeImage(attachment.relativePath, from: attachments)
    }
    try publish(share, as: name)
    beforeUse(path)
    try succeeded(unlinkat(queue, name, 0))
  }

  private func queuedShare(_ name: String, at path: String, in queue: Int32) throws -> QueuedShare {
    let (file, _) = try openPlainFile(name, at: path, in: queue)
    defer { close(file) }

    // Read to the limit rather than asking the size: the file can grow.
    let limit = SharedItemsFolder.largestQueuedFileBytes
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    beforeUse(path)
    while data.count <= limit {
      let count = read(file, &buffer, min(buffer.count, limit + 1 - data.count))
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw lastError()
      }
      data.append(contentsOf: buffer[0..<count])
    }
    guard data.count <= limit else { throw Refusal.tooLarge }

    guard let share = try? JSONDecoder().decode(QueuedShare.self, from: data),
      share.version == 1,
      isShareId(share.shareId),
      isTime(share.receivedAt)
    else { throw Refusal.notAShare }
    return share
  }

  /// Moves the image an item names, or finds it already moved.
  private func takeImage(_ relativePath: String, from attachments: Folder) throws {
    // The only path taken is the attachments folder plus one plain file name.
    let parts = relativePath.utf8.split(
      separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    guard parts.count == 2, String(parts[0]) == Self.attachmentsName,
      let name = String(parts[1]), !["", ".", ".."].contains(name), !name.utf8.contains(0)
    else { throw Refusal.attachmentPath }

    let path = "\(Self.attachmentsName)/\(name)"
    let directory = to.appendingPathComponent(Self.attachmentsName, isDirectory: true)
    let destination = "\(directory.path)/\(name)"
    // A pass that stopped between the image and its item moved it already.
    func expectMovedAlready() throws {
      guard let arrived = status(of: destination), isPlainFile(arrived) else {
        throw Refusal.imageMissing
      }
    }

    let folder: Int32
    switch attachments {
    case .open(let descriptor): folder = descriptor
    case .missing: return try expectMovedAlready()
    case .refused: throw Refusal.attachmentsFolder
    }
    let image: Int32
    let opened: stat
    do {
      (image, opened) = try openPlainFile(name, at: path, in: folder)
    } catch let error as POSIXError where error.code == .ENOENT {
      return try expectMovedAlready()
    }
    // Held open until the check below, so that its number cannot be reused.
    defer { close(image) }

    try makeDirectory(directory)
    beforeUse(path)
    try succeeded(renameatx_np(folder, name, AT_FDCWD, destination, UInt32(RENAME_EXCL)))
    let arrived = status(of: destination)
    guard arrived?.st_dev == opened.st_dev, arrived?.st_ino == opened.st_ino else {
      beforeUse(path)
      if renameatx_np(AT_FDCWD, destination, folder, name, UInt32(RENAME_EXCL)) != 0 {
        unlink(destination)
      }
      throw Refusal.imageChanged
    }
  }

  /// Writes the item into the app's queue, whole or not at all: the drain reads
  /// only names ending in `.json`.
  private func publish(_ share: QueuedShare, as name: String) throws {
    let queue = to.appendingPathComponent(Self.queueName, isDirectory: true)
    try makeDirectory(queue)
    let file = "\(queue.path)/\(name)"
    let temporary = "\(file).tmp"
    // An app stopped part way through an earlier pass leaves one behind.
    unlink(temporary)
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw lastError() }
    do {
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try handle.write(contentsOf: JSONEncoder().encode(share))
      try handle.synchronize()
      try handle.close()
      try succeeded(renamex_np(temporary, file, UInt32(RENAME_EXCL)))
    } catch {
      unlink(temporary)
      throw error
    }
  }

  private func folder(_ name: String, in parent: Int32) -> Folder {
    do {
      beforeUse(name)
      return .open(try SharedItemsFolder.openFolder(name, in: parent))
    } catch let error as POSIXError where error.code == .ENOENT {
      return .missing
    } catch {
      return .refused(error)
    }
  }

  /// The names in the open folder, sorted so that a pass is repeatable.
  private func names(in folder: Int32) throws -> [String] {
    // A descriptor of its own for the listing, which closes it.
    let copy = openat(folder, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard copy >= 0 else { throw lastError() }
    guard let stream = fdopendir(copy) else {
      let error = lastError()
      close(copy)
      throw error
    }
    defer { closedir(stream) }
    var names: [String] = []
    while true {
      // Only `errno` tells a failed read from the end of the listing.
      errno = 0
      guard let entry = readdir(stream) else { break }
      let name = withUnsafePointer(to: &entry.pointee.d_name) {
        String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
      }
      if name != "." && name != ".." { names.append(name) }
    }
    if errno != 0 { throw lastError() }
    return names.sorted()
  }

  /// Opens `name` in the open folder, refusing anything but a plain file. It
  /// does not wait on a pipe. The caller closes the descriptor.
  private func openPlainFile(_ name: String, at path: String, in folder: Int32) throws -> (
    Int32, stat
  ) {
    beforeUse(path)
    let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard file >= 0 else { throw lastError() }
    var info = stat()
    beforeUse(path)
    guard fstat(file, &info) == 0, isPlainFile(info) else {
      close(file)
      throw Refusal.notPlainFile
    }
    return (file, info)
  }

  /// What is at `path` itself: a link is reported as a link.
  private func status(of path: String) -> stat? {
    var info = stat()
    return lstat(path, &info) == 0 ? info : nil
  }

  private func isPlainFile(_ info: stat) -> Bool {
    info.st_mode & S_IFMT == S_IFREG
  }

  private func isShareId(_ value: String) -> Bool {
    matches(value, Self.shareIdPattern)
  }

  /// Whether the whole of `value` matches `pattern`.
  private func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression)
      == value.startIndex..<value.endIndex
  }

  /// Whether `value` is an ISO 8601 time, with or without fractional seconds.
  private func isTime(_ value: String) -> Bool {
    let format = ISO8601DateFormatter()
    if format.date(from: value) != nil { return true }
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return format.date(from: value) != nil
  }

  private func makeDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  private func succeeded(_ result: Int32) throws {
    if result != 0 { throw lastError() }
  }

  private func lastError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private func line(_ path: String, _ error: Error) -> String {
    let kind: String
    switch error {
    case let refusal as Refusal: kind = refusal.rawValue
    case let posix as POSIXError: kind = String(cString: strerror(posix.code.rawValue))
    default: kind = String(describing: type(of: error))
    }
    return "\(path): \(kind)"
  }
}
