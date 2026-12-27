import AppKit
import UniformTypeIdentifiers

/// An image out of a share, copied to a file of the reader's own.
struct SharedImage {
  let file: URL
  let type: UTType?
}

/// What one share holds, in the terms of the share queue.
struct SharedItem {
  var text: String?
  var subject: String?
  var image: SharedImage?
}

enum SharedItemError: Error {
  /// No text, no subject and no image.
  case nothingToAdd
  /// Something that should have been readable was not.
  case unreadable
}

/// Reads what macOS hands a share extension.
///
/// Every load is awaited rather than waited on: `loadItem` may not answer a
/// blocked main thread at all.
@MainActor
enum SharedItemReader {
  /// Reads `items`, copying any image into `directory`. Throws when there is
  /// nothing to add.
  static func read(
    _ items: [NSExtensionItem],
    copyingInto directory: URL
  ) async throws -> SharedItem {
    // What the attachments say, and the same with each item that attached no
    // text given its content text instead.
    var texts: [String] = []
    var textsOrContent: [String] = []
    var image: SharedImage?
    var holdsLink = false
    var title: String?
    var content: String?

    for item in items {
      title = title ?? nonBlank(item.attributedTitle?.string)
      let itemContent = nonBlank(item.attributedContentText?.string)
      content = content ?? itemContent
      let textCountBefore = texts.count

      for provider in item.attachments ?? [] {
        if let type = imageType(of: provider) {
          if image == nil {
            image = try await loadImage(provider, type, into: directory)
          }
        } else if isLinkOrFile(provider) {
          // Before text: a link loads as text too, and so does a file.
          let url = try await loadURL(provider)
          if !url.isFileURL {
            texts.append(url.absoluteString)
            holdsLink = true
          } else if image == nil {
            image = try copyImageFile(url, into: directory)
          }
        } else if provider.canLoadObject(ofClass: NSString.self)
          || provider.hasItemConformingToTypeIdentifier(UTType.text.identifier)
        {
          if let text = nonBlank(try await loadText(provider)) {
            texts.append(text)
          }
        }
      }

      let attached = texts.dropFirst(textCountBefore)
      textsOrContent += attached.isEmpty ? [itemContent].compactMap { $0 } : Array(attached)
    }

    // Beside a link or an image the content text describes it. With neither,
    // an item with no text attached has it as its text.
    let describes = holdsLink || image != nil
    let shared = SharedItem(
      text: nonBlank((describes ? texts : textsOrContent).joined(separator: "\n")),
      subject: title ?? (describes ? content : nil),
      image: image)

    if shared.text == nil && shared.subject == nil && shared.image == nil {
      throw SharedItemError.nothingToAdd
    }
    return shared
  }

  private static func nonBlank(_ value: String?) -> String? {
    guard let value,
      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return value
  }

  /// Whether what was shared is a link or a file rather than a text.
  ///
  /// Asked of the types, not of what loads: macOS 26 also offers a text such as
  /// "Note: buy milk" as a URL. Types are listed most faithful first, so a text
  /// puts its text type first and a link its URL type. A file is a file however
  /// its contents are typed.
  private static func isLinkOrFile(_ provider: NSItemProvider) -> Bool {
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    if types.contains(where: { $0.conforms(to: .fileURL) }) { return true }
    let first = types.first { $0.conforms(to: .url) || $0.conforms(to: .text) }
    return first?.conforms(to: .url) == true
  }

  private static func imageType(of provider: NSItemProvider) -> String? {
    provider.registeredTypeIdentifiers.first {
      UTType($0)?.conforms(to: .image) == true
    }
  }

  private static func loadImage(
    _ provider: NSItemProvider,
    _ type: String,
    into directory: URL
  ) async throws -> SharedImage {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { file, error in
        guard let file else {
          continuation.resume(throwing: error ?? SharedItemError.unreadable)
          return
        }
        // The file is gone once this returns, so it is copied here.
        continuation.resume(
          with: Result { try copy(file, type: UTType(type), into: directory) })
      }
    }
  }

  /// The image a file link points at, or nil for a file that is not one.
  private static func copyImageFile(
    _ url: URL,
    into directory: URL
  ) throws -> SharedImage? {
    // Typed by the file the link leads to, not by the name of the link.
    guard let type = UTType(filenameExtension: url.resolvingSymlinksInPath().pathExtension),
      type.conforms(to: .image)
    else { return nil }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try copy(url, type: type, into: directory)
  }

  private nonisolated static func copy(
    _ file: URL,
    type: UTType?,
    into directory: URL
  ) throws -> SharedImage {
    // The contents are copied, never a symbolic link to them.
    let source = file.resolvingSymlinksInPath()
    guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw SharedItemError.unreadable }
    let files = FileManager.default
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let destination = directory.appendingPathComponent(UUID().uuidString)
    try files.copyItem(at: source, to: destination)
    return SharedImage(file: destination, type: type)
  }

  private static func loadURL(_ provider: NSItemProvider) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadObject(ofClass: NSURL.self) { object, error in
        guard let url = object as? NSURL else {
          continuation.resume(throwing: error ?? SharedItemError.unreadable)
          return
        }
        continuation.resume(returning: url as URL)
      }
    }
  }

  private static func loadText(_ provider: NSItemProvider) async throws -> String {
    // An item typed only `public.plain-text` fails here and still has its text.
    if provider.canLoadObject(ofClass: NSString.self),
      let text = try? await loadString(provider)
    {
      return text
    }
    let registered = provider.registeredTypeIdentifiers
    let type =
      registered.first { UTType($0)?.conforms(to: .plainText) == true }
      ?? registered.first { UTType($0)?.conforms(to: .text) == true }
      ?? UTType.text.identifier
    return try await loadTextItem(provider, type)
  }

  private static func loadString(_ provider: NSItemProvider) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadObject(ofClass: NSString.self) { object, error in
        guard let text = object as? NSString else {
          continuation.resume(throwing: error ?? SharedItemError.unreadable)
          return
        }
        continuation.resume(returning: text as String)
      }
    }
  }

  private static func loadTextItem(
    _ provider: NSItemProvider,
    _ type: String
  ) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
        switch item {
        case let text as String:
          continuation.resume(returning: text)
        case let text as NSAttributedString:
          continuation.resume(returning: text.string)
        case let data as Data:
          // Rich text arrives as its markup, which is not what was shared.
          let text =
            UTType(type)?.conforms(to: .rtf) == true
            ? NSAttributedString(rtf: data, documentAttributes: nil)?.string
            : String(data: data, encoding: .utf8)
          if let text {
            continuation.resume(returning: text)
          } else {
            continuation.resume(throwing: SharedItemError.unreadable)
          }
        default:
          continuation.resume(throwing: error ?? SharedItemError.unreadable)
        }
      }
    }
  }
}
