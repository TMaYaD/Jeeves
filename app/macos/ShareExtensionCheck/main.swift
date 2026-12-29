// Checks of what the Share extension does with a shared item (#1458): how it
// reads one and what it writes into the shared folder.
//
// A plain program rather than XCTest, so that `swiftc` alone can build it on a
// Mac with only the command line tools.
//
// Run by infra/ci/macos-share-queue-check.sh.
//
// Usage: check <fixtures-directory> <work-directory>

import AppKit
import Foundation

let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let work = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let files = FileManager.default

var failures: [String] = []
var current = ""

func expect<Value: Equatable>(_ actual: Value, _ expected: Value, _ what: String) {
  if actual != expected {
    failures.append("\(current): \(what): expected \(expected), got \(actual)")
  }
}

func expect(_ holds: Bool, _ what: String) {
  if !holds { failures.append("\(current): \(what)") }
}

// MARK: - The share as macOS hands it over

/// The providers the check being run has handed over.
var handedOver: [NSItemProvider] = []

/// What a provider offers. Printed for a check that fails: newer macOS offers
/// the same object differently, and CI is the only Mac that runs it.
func offer(_ provider: NSItemProvider) -> String {
  "types \(provider.registeredTypeIdentifiers), "
    + "public.url \(provider.hasItemConformingToTypeIdentifier("public.url")), "
    + "loads as NSURL \(provider.canLoadObject(ofClass: NSURL.self)), "
    + "as NSString \(provider.canLoadObject(ofClass: NSString.self))"
}

func extensionItem(
  _ attachments: [NSItemProvider],
  title: String? = nil,
  content: String? = nil
) -> NSExtensionItem {
  handedOver += attachments
  let item = NSExtensionItem()
  item.attachments = attachments
  item.attributedTitle = title.map { NSAttributedString(string: $0) }
  item.attributedContentText = content.map { NSAttributedString(string: $0) }
  return item
}

func textProvider(_ text: String) -> NSItemProvider {
  NSItemProvider(object: text as NSString)
}

func linkProvider(_ link: String) -> NSItemProvider {
  NSItemProvider(object: URL(string: link)! as NSURL)
}

func dataProvider(_ data: Data, type: String) -> NSItemProvider {
  let provider = NSItemProvider()
  provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { done in
    done(data, nil)
    return nil
  }
  return provider
}

let imageBytes = Data(
  base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
)!

let sources = work.appendingPathComponent("sources", isDirectory: true)
try files.createDirectory(at: sources, withIntermediateDirectories: true)

func sourceFile(_ name: String, _ data: Data) throws -> URL {
  let file = sources.appendingPathComponent(name)
  try data.write(to: file)
  return file
}

// MARK: - Reading and queueing

/// The queued JSON, its raw form and where it was written.
struct Queued {
  let folder: URL
  let json: [String: Any]

  var text: String? { json["text"] as? String }
  var subject: String? { json["subject"] as? String }
  var attachment: [String: Any]? { json["attachment"] as? [String: Any] }
  var relativePath: String? { attachment?["relativePath"] as? String }
  var mimeType: String? { attachment?["mimeType"] as? String }
}

var caseNumber = 0

func newFolder() -> URL {
  caseNumber += 1
  return work.appendingPathComponent("case-\(caseNumber)/shared", isDirectory: true)
}

func names(in directory: URL) -> [String] {
  ((try? files.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
}

/// Reads the items and queues the result, as the extension does.
@MainActor
func share(_ items: [NSExtensionItem]) async throws -> Queued {
  let folder = newFolder()
  let received = folder.deletingLastPathComponent().appendingPathComponent("received")
  let item = try await SharedItemReader.read(items, copyingInto: received)
  let file = try SharedItemQueue(folder: folder).write(item)
  let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
  let queued = Queued(folder: folder, json: object as! [String: Any])

  let shareId = queued.json["shareId"] as? String ?? ""
  expect(shareId, shareId.lowercased(), "shareId is lower case")
  expect(UUID(uuidString: shareId) != nil, "shareId is a UUID")
  expect(file.lastPathComponent, "\(shareId).json", "the file is named for its shareId")
  expect(names(in: folder.appendingPathComponent("share_inbox")), ["\(shareId).json"],
         "only the queued file is left, no .tmp")
  return queued
}

@MainActor
func expectRefused(_ items: [NSExtensionItem]) async {
  let folder = newFolder()
  let received = folder.deletingLastPathComponent().appendingPathComponent("received")
  do {
    let item = try await SharedItemReader.read(items, copyingInto: received)
    failures.append("\(current): expected a refusal, read \(item)")
  } catch {
    expect(names(in: folder), [], "nothing is queued")
  }
}

func expectImage(_ queued: Queued, extension pathExtension: String, mimeType: String) {
  let shareId = queued.json["shareId"] as? String ?? ""
  expect(queued.relativePath ?? "", "capture_attachments/\(shareId).\(pathExtension)",
         "attachment path")
  expect(queued.mimeType ?? "", mimeType, "attachment type")
  let stored = queued.folder.appendingPathComponent(queued.relativePath ?? "missing")
  expect((try? Data(contentsOf: stored)) == imageBytes, "the image is stored byte for byte")
}

/// What a JSON value is, so two documents can be compared by shape.
func shape(_ value: Any) -> String {
  switch value {
  case is NSNull: return "null"
  case is String: return "string"
  case is NSNumber: return "number"
  case let object as [String: Any]:
    return "{" + object.keys.sorted().map { "\($0):\(shape(object[$0]!))" }.joined(separator: ",") + "}"
  default: return "other"
  }
}

func expectShape(_ queued: Queued, of fixture: String) throws {
  let data = try Data(contentsOf: fixtures.appendingPathComponent(fixture))
  let expected = try JSONSerialization.jsonObject(with: data)
  expect(shape(queued.json), shape(expected), "keys and value types of \(fixture)")
}

func mode(_ url: URL) -> Int {
  let attributes = try? files.attributesOfItem(atPath: url.path)
  return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@MainActor
func check(_ name: String, _ body: () async throws -> Void) async {
  current = name
  handedOver = []
  let failuresBefore = failures.count
  do {
    try await body()
  } catch {
    failures.append("\(name): \(error)")
  }
  if failures.count > failuresBefore {
    failures += handedOver.map { "\(name): offered \(offer($0))" }
  }
}

// MARK: - The checks

await check("plain text") {
  let queued = try await share([extensionItem([textProvider("Call the plumber")])])
  expect(queued.text ?? "", "Call the plumber", "text")
  expect(queued.subject == nil, "no subject")
  expect(queued.attachment == nil, "no attachment")
  expect(queued.json["version"] as? Int ?? 0, 1, "version")
  let receivedAt = queued.json["receivedAt"] as? String ?? ""
  expect(receivedAt.hasSuffix("Z") && receivedAt.contains("T"), "receivedAt is ISO 8601 in UTC")
  try expectShape(queued, of: "text.json")
}

await check("a sentence that could pass for a link") {
  let queued = try await share([extensionItem([textProvider("Note: buy milk")])])
  expect(queued.text ?? "", "Note: buy milk", "text stays as written")
}

// macOS 26 offers such a sentence as a URL too, after the text it came from.
// Built by hand, so an older macOS checks it as well.
await check("a text also offered as a URL") {
  let provider = textProvider("Note: buy milk")
  provider.registerDataRepresentation(
    forTypeIdentifier: "public.url", visibility: .all
  ) { done in
    done(Data("Note:%20buy%20milk".utf8), nil)
    return nil
  }
  let queued = try await share([extensionItem([provider])])
  expect(queued.text ?? "", "Note: buy milk", "text stays as written")
}

await check("an item typed public.plain-text") {
  let provider = NSItemProvider(item: "typed text" as NSString,
                                typeIdentifier: "public.plain-text")
  let queued = try await share([extensionItem([provider])])
  expect(queued.text ?? "", "typed text", "text")
}

await check("rich text offered only as data") {
  let rich = NSAttributedString(string: "bold words")
  let data = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:])!
  let queued = try await share([extensionItem([dataProvider(data, type: "public.rtf")])])
  expect(queued.text ?? "", "bold words", "the words, not the markup")
}

await check("text with no attachment") {
  let queued = try await share([extensionItem([], content: "selected words")])
  expect(queued.text ?? "", "selected words", "the content text is the text")
  expect(queued.subject == nil, "no subject")
}

await check("several items with only content text") {
  let queued = try await share([
    extensionItem([], content: "first"),
    extensionItem([textProvider("second")], content: "about the second"),
    extensionItem([], content: "third"),
  ])
  expect(queued.text ?? "", "first\nsecond\nthird", "every item's text, in order")
  expect(queued.subject == nil, "no subject")
}

await check("several texts") {
  let queued = try await share([
    extensionItem([textProvider("first"), textProvider("second")])
  ])
  expect(queued.text ?? "", "first\nsecond", "joined with a newline")
}

await check("a web link with a title") {
  let queued = try await share([
    extensionItem([linkProvider("https://example.com/article")],
                  title: "An interesting article")
  ])
  expect(queued.text ?? "", "https://example.com/article", "the link is the text")
  expect(queued.subject ?? "", "An interesting article", "subject")
  expect(queued.attachment == nil, "no attachment")
  try expectShape(queued, of: "url_with_subject.json")
}

await check("a web link titled by its content text") {
  let queued = try await share([
    extensionItem([linkProvider("https://example.com/a")], content: "Page title")
  ])
  expect(queued.text ?? "", "https://example.com/a", "the link is the text")
  expect(queued.subject ?? "", "Page title", "subject")
}

await check("an image file") {
  let file = try sourceFile("photo.png", imageBytes)
  let queued = try await share([extensionItem([NSItemProvider(contentsOf: file)!])])
  expect(queued.text == nil, "no text")
  expect(queued.subject == nil, "no subject")
  expectImage(queued, extension: "png", mimeType: "image/png")
  try expectShape(queued, of: "image.json")
}

await check("PNG data") {
  let queued = try await share([
    extensionItem([dataProvider(imageBytes, type: "public.png")])
  ])
  expectImage(queued, extension: "png", mimeType: "image/png")
}

await check("an image of no particular type") {
  let queued = try await share([
    extensionItem([dataProvider(imageBytes, type: "public.image")])
  ])
  expectImage(queued, extension: "bin", mimeType: "image/*")
}

await check("a link to an image file") {
  let file = try sourceFile("linked.png", imageBytes)
  let queued = try await share([extensionItem([NSItemProvider(object: file as NSURL)])])
  expect(queued.text == nil, "a file link never becomes text")
  expectImage(queued, extension: "png", mimeType: "image/png")
}

await check("a link to a symbolic link to an image") {
  let target = try sourceFile("target.png", imageBytes)
  let alias = sources.appendingPathComponent("alias.png")
  try files.createSymbolicLink(at: alias, withDestinationURL: target)
  let queued = try await share([extensionItem([NSItemProvider(object: alias as NSURL)])])
  expectImage(queued, extension: "png", mimeType: "image/png")
  let stored = queued.folder.appendingPathComponent(queued.relativePath ?? "missing")
  let type = try files.attributesOfItem(atPath: stored.path)[.type] as? FileAttributeType
  expect(type == .typeRegular, "the image is stored, not a link to it")
}

// A copy keeps its source's permissions, as of an image on a disk image.
await check("a link to a read-only image file") {
  let file = try sourceFile("read-only.png", imageBytes)
  try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
  let queued = try await share([extensionItem([NSItemProvider(object: file as NSURL)])])
  expectImage(queued, extension: "png", mimeType: "image/png")
}

await check("a link named as an image to a file that is not one") {
  let target = try sourceFile("private.txt", Data("file contents".utf8))
  let alias = sources.appendingPathComponent("disguised.png")
  try files.createSymbolicLink(at: alias, withDestinationURL: target)
  await expectRefused([extensionItem([NSItemProvider(object: alias as NSURL)])])
}

await check("a link to a file that is not an image") {
  let file = try sourceFile("notes.txt", Data("file contents".utf8))
  await expectRefused([extensionItem([NSItemProvider(object: file as NSURL)])])
  await expectRefused([extensionItem([NSItemProvider(contentsOf: file)!])])
}

await check("an empty share") {
  await expectRefused([])
  await expectRefused([extensionItem([])])
  await expectRefused([extensionItem([textProvider("  \n ")], title: " ")])
}

await check("the JSON cannot be written") {
  let folder = newFolder()
  try files.createDirectory(at: folder, withIntermediateDirectories: true)
  // A file where the queue folder belongs.
  try Data().write(to: folder.appendingPathComponent("share_inbox"))
  let image = SharedImage(file: try sourceFile("doomed.png", imageBytes), type: .png)
  do {
    try SharedItemQueue(folder: folder)
      .write(SharedItem(text: nil, subject: nil, image: image))
    failures.append("\(current): expected the write to fail")
  } catch {}
  expect(names(in: folder.appendingPathComponent("capture_attachments")), [],
         "the image is removed")
}

await check("the folder is the user's alone") {
  let queued = try await share([extensionItem([textProvider("private")])])
  expect(mode(queued.folder), 0o700, "a folder the queue made")

  let loose = newFolder()
  try files.createDirectory(at: loose, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o755])
  try SharedItemsFolder.create(at: loose)
  expect(mode(loose), 0o700, "a folder that was already there")

  let nested = newFolder()
  try SharedItemsFolder.create(at: nested)
  expect(mode(nested), 0o700, "a folder whose parent was missing")
}

await check("a link where the folder belongs is refused") {
  let folder = newFolder()
  let target = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")
  try files.createDirectory(at: target, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o755])
  try files.createSymbolicLink(at: folder, withDestinationURL: target)
  do {
    try SharedItemsFolder.create(at: folder)
    failures.append("\(current): expected a refusal")
  } catch {}
  expect(mode(target), 0o755, "what the link names keeps its mode")
}

await check("an item too large for the app is refused") {
  let folder = newFolder()
  let image = SharedImage(file: try sourceFile("large.png", imageBytes), type: .png)
  let text = String(repeating: "a", count: SharedItemsFolder.largestQueuedFileBytes)
  do {
    try SharedItemQueue(folder: folder)
      .write(SharedItem(text: text, subject: nil, image: image))
    failures.append("\(current): expected a refusal")
  } catch {}
  expect(names(in: folder.appendingPathComponent("share_inbox")), [], "nothing is queued")
  expect(names(in: folder.appendingPathComponent("capture_attachments")), [],
         "the image is removed")
}

await check("where the folder is") {
  let folder = try SharedItemsFolder.url()
  expect(folder.path,
         NSHomeDirectory() + "/Library/Application Support/loonyb.in.jeeves.shared",
         "path under the real home folder")
}

if failures.isEmpty {
  print("The shared item checks passed (\(caseNumber) shares).")
  exit(0)
}
for failure in failures { print("FAIL \(failure)") }
exit(1)
