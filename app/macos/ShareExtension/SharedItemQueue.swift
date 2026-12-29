import Foundation
import UniformTypeIdentifiers

/// The item is larger than the app takes.
struct SharedItemTooLarge: Error {}

/// Writes a shared item into the shared folder for the app to collect.
///
/// The format is version 1 of the share queue, as Android writes it; the
/// fixtures in `app/test/fixtures/share_inbox/` pin it and
/// `app/lib/capture/share_inbox.dart` reads it.
struct SharedItemQueue {
  let folder: URL

  /// Queues `item` and returns the file that says so. The image goes first and
  /// the JSON is renamed into place last, so the app never sees half a share.
  @discardableResult
  func write(_ item: SharedItem) throws -> URL {
    let shareId = UUID().uuidString.lowercased()
    var stored: URL?
    do {
      try SharedItemsFolder.create(at: folder)
      var attachment: Any = NSNull()
      if let image = item.image {
        let pathExtension = image.type?.preferredFilenameExtension ?? "bin"
        let relativePath = "capture_attachments/\(shareId).\(pathExtension)"
        let destination = folder.appendingPathComponent(relativePath)
        try makeDirectory(destination.deletingLastPathComponent())
        stored = destination
        try FileManager.default.moveItem(at: image.file, to: destination)
        try flush(destination)
        attachment = [
          "relativePath": relativePath,
          "mimeType": image.type?.preferredMIMEType ?? "image/*",
        ]
      }

      let receivedAt = ISO8601DateFormatter()
      receivedAt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let json: [String: Any] = [
        "version": 1,
        "shareId": shareId,
        "receivedAt": receivedAt.string(from: Date()),
        "text": item.text ?? NSNull(),
        "subject": item.subject ?? NSNull(),
        "attachment": attachment,
      ]
      let data = try JSONSerialization.data(withJSONObject: json)
      // The app refuses a larger one, so it is not accepted here either.
      guard data.count <= SharedItemsFolder.largestQueuedFileBytes else {
        throw SharedItemTooLarge()
      }
      return try publish(data, as: "\(shareId).json")
    } catch {
      if let stored { try? FileManager.default.removeItem(at: stored) }
      throw error
    }
  }

  private func publish(_ data: Data, as name: String) throws -> URL {
    let queue = folder.appendingPathComponent("share_inbox", isDirectory: true)
    try makeDirectory(queue)
    let temporary = queue.appendingPathComponent("\(name).tmp")
    let file = queue.appendingPathComponent(name)
    do {
      try data.write(to: temporary)
      try flush(temporary)
      try FileManager.default.moveItem(at: temporary, to: file)
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
    return file
  }

  private func makeDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
  }

  /// Waits until what was written to `url` is on disk. Opened for reading: an
  /// image copied from a read-only source is read-only too.
  private func flush(_ url: URL) throws {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    try handle.synchronize()
  }
}
