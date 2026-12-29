// Checks of how the app collects what the Share extension queued (#1458): what
// arrives in the app's folder and what stays in the shared folder.
//
// A plain program rather than XCTest, like ShareExtensionCheck, over real files.
//
// Run by infra/ci/macos-share-queue-check.sh.
//
// Usage: check <fixtures-directory> <work-directory>

import Foundation
import UniformTypeIdentifiers

let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let work = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let files = FileManager.default

// A check that waits for ever, as on a pipe nobody writes to, fails the script.
alarm(120)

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

func check(_ name: String, _ body: () throws -> Void) {
  current = name
  do {
    try body()
  } catch {
    failures.append("\(name): \(error)")
  }
}

// MARK: - A shared folder and the app's own

let imageId = "44444444-4444-4444-8444-444444444444"
let textId = "11111111-1111-4111-8111-111111111111"
let imagePath = "capture_attachments/\(imageId).png"
let imageBytes = Data([1, 2, 3, 4])

struct Folders {
  let root: URL
  var shared: URL { root.appendingPathComponent("shared", isDirectory: true) }
  var app: URL { root.appendingPathComponent("app", isDirectory: true) }

  func inShared(_ path: String) -> URL { shared.appendingPathComponent(path) }
  func inApp(_ path: String) -> URL { app.appendingPathComponent(path) }

  func collect() -> [String] {
    SharedItemCollector(from: shared, to: app).run()
  }
}

var caseNumber = 0

func newFolders() throws -> Folders {
  caseNumber += 1
  let folders = Folders(root: work.appendingPathComponent("case-\(caseNumber)", isDirectory: true))
  try files.createDirectory(at: folders.shared, withIntermediateDirectories: true)
  try files.createDirectory(at: folders.app, withIntermediateDirectories: true)
  return folders
}

@discardableResult
func write(_ data: Data, to file: URL) throws -> URL {
  try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  try data.write(to: file)
  return file
}

@discardableResult
func write(_ contents: String, to file: URL) throws -> URL {
  try write(Data(contents.utf8), to: file)
}

func link(_ file: URL, to target: URL) throws {
  try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  try files.createSymbolicLink(atPath: file.path, withDestinationPath: target.path)
}

/// Whether anything is at `url` itself, a link included.
func isThere(_ url: URL) -> Bool {
  var info = stat()
  return lstat(url.path, &info) == 0
}

func isPlainFile(_ url: URL) -> Bool {
  var info = stat()
  return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
}

func contents(_ url: URL) -> String? {
  isPlainFile(url) ? (try? String(contentsOf: url, encoding: .utf8)) : nil
}

func names(in directory: URL) -> [String] {
  ((try? files.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
}

func json(_ file: URL) -> [String: Any] {
  guard let data = try? Data(contentsOf: file),
    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { return [:] }
  return object
}

/// A queued file as the drain reads it, `null` and absent being the same.
func values(_ file: URL) -> NSDictionary {
  func present(_ object: [String: Any]) -> [String: Any] {
    object.compactMapValues { value in
      if value is NSNull { return nil }
      return (value as? [String: Any]).map(present) ?? value
    }
  }
  return present(json(file)) as NSDictionary
}

func quoted(_ value: String?) -> String {
  value.map { "\"\($0)\"" } ?? "null"
}

func shareJson(
  _ shareId: String,
  text: String? = nil,
  attachmentPath: String? = nil,
  receivedAt: String = "2026-11-11T08:00:00Z"
) -> String {
  let attachment = attachmentPath.map {
    "{\"relativePath\":\(quoted($0)),\"mimeType\":\"image/png\"}"
  }
  return "{\"version\":1,\"shareId\":\(quoted(shareId)),\"receivedAt\":\(quoted(receivedAt)),"
    + "\"text\":\(quoted(text)),\"subject\":null,\"attachment\":\(attachment ?? "null")}"
}

@discardableResult
func queueImage(_ folders: Folders, attachmentPath: String = imagePath) throws -> URL {
  try write(shareJson(imageId, attachmentPath: attachmentPath),
            to: folders.inShared("share_inbox/image.json"))
}

@discardableResult
func queueText(_ folders: Folders) throws -> URL {
  try write(shareJson(textId, text: "Call the plumber"),
            to: folders.inShared("share_inbox/text.json"))
}

// MARK: - What arrives

check("what the extension queues arrives as written") {
  let folders = try newFolders()
  let queue = SharedItemQueue(folder: folders.shared)
  let photo = try write(imageBytes, to: folders.root.appendingPathComponent("photo.png"))
  let written = [
    try queue.write(SharedItem(text: "https://example.com/a", subject: "A page", image: nil)),
    try queue.write(SharedItem(text: nil, subject: nil,
                               image: SharedImage(file: photo, type: .png))),
  ]
  let queued = written.map { (name: $0.lastPathComponent, values: values($0)) }

  expect(folders.collect(), [], "nothing is left behind")

  for item in queued {
    let arrived = folders.inApp("share_inbox/\(item.name)")
    expect(isPlainFile(arrived), "the item arrives")
    expect(values(arrived), item.values, "with the same values")
  }
  let image = folders.inApp("share_inbox/\(written[1].lastPathComponent)")
  let attachment = json(image)["attachment"] as? [String: Any]
  let relativePath = attachment?["relativePath"] as? String ?? "missing"
  expect((try? Data(contentsOf: folders.inApp(relativePath))) == imageBytes,
         "the image arrives byte for byte")
  expect(names(in: folders.inShared("share_inbox")), [], "the queue is left empty")
  expect(names(in: folders.inShared("capture_attachments")), [], "and so are the attachments")
  expect(names(in: folders.inApp("share_inbox")).count, 2, "no temporary file is left")
}

check("the version 1 fixtures are taken and the pushed ones are left") {
  let folders = try newFolders()
  let taken = ["image.json", "text.json", "url_only.json", "url_with_subject.json"]
  let left = ["pushed_full.json", "pushed_text_only.json", "pushed_with_sender_label.json"]
  for name in taken + left {
    try write(try Data(contentsOf: fixtures.appendingPathComponent(name)),
              to: folders.inShared("share_inbox/\(name)"))
  }
  try write(imageBytes, to: folders.inShared(imagePath))

  let lines = folders.collect()

  expect(names(in: folders.inApp("share_inbox")), taken, "taken")
  expect(names(in: folders.inShared("share_inbox")), left, "left")
  expect(lines.count, left.count, "each one left is reported")
  for name in taken {
    expect(values(folders.inApp("share_inbox/\(name)")),
           values(fixtures.appendingPathComponent(name)), "\(name) keeps its values")
  }
}

check("an image moved by an earlier pass is not lost") {
  let folders = try newFolders()
  let queued = try queueImage(folders)
  try write(imageBytes, to: folders.inApp(imagePath))

  expect(folders.collect(), [], "nothing is left behind")

  expect(isPlainFile(folders.inApp("share_inbox/image.json")), "the item arrives")
  expect(!isThere(queued), "and leaves the queue")
}

check("an item whose image is nowhere waits") {
  let folders = try newFolders()
  let queued = try queueImage(folders)

  expect(folders.collect().count, 1, "reported")

  expect(isThere(queued), "it stays")
  expect(!isThere(folders.inApp("share_inbox/image.json")), "it does not arrive")
}

check("a temporary file left in the app folder is replaced") {
  let folders = try newFolders()
  try queueText(folders)
  try write("{\"vers", to: folders.inApp("share_inbox/text.json.tmp"))

  expect(folders.collect(), [], "nothing is left behind")

  expect(names(in: folders.inApp("share_inbox")), ["text.json"], "the item arrives")
}

check("a folder with nothing in it yet is fine") {
  let folders = try newFolders()
  expect(folders.collect(), [], "an empty folder")
  try files.removeItem(at: folders.shared)
  expect(folders.collect(), [], "no folder")
}

// MARK: - What is refused

check("a path that climbs out of the folder is refused") {
  let folders = try newFolders()
  let outside = try write("secret", to: folders.root.appendingPathComponent("secret.png"))
  try write(imageBytes, to: folders.inShared("capture_attachments/nested/\(imageId).png"))
  try write(imageBytes, to: folders.inShared("share_inbox/\(imageId).png"))
  for path in [
    "../secret.png",
    "capture_attachments/../../secret.png",
    "capture_attachments/..",
    "capture_attachments/.",
    "capture_attachments/",
    "capture_attachments/nested/\(imageId).png",
    "share_inbox/\(imageId).png",
    "capture_attachments/\(imageId).png\\u0000.json",
    outside.path,
  ] {
    let queued = try queueImage(folders, attachmentPath: path)

    let lines = folders.collect()

    expect(lines.count, 1, "\(path) is reported")
    expect(isThere(queued), "\(path): the item stays")
    expect(!isThere(folders.inApp("share_inbox/image.json")), "\(path): it does not arrive")
    expect(contents(outside) == "secret", "\(path): the file outside is untouched")
  }
}

check("a queued file that is already a link is not followed") {
  let folders = try newFolders()
  let target = try write(shareJson(textId, text: "Elsewhere"),
                         to: folders.root.appendingPathComponent("elsewhere.json"))
  try link(folders.inShared("share_inbox/linked.json"), to: target)

  expect(folders.collect().count, 1, "reported")

  expect(isThere(folders.inShared("share_inbox/linked.json")), "the link stays")
  expect(!isThere(folders.inApp("share_inbox/linked.json")), "nothing arrives")
  expect(isThere(target), "the file it names is untouched")
}

check("an image that is already a link is not followed") {
  let folders = try newFolders()
  let target = try write("secret", to: folders.root.appendingPathComponent("secret.png"))
  let queued = try queueImage(folders)
  try link(folders.inShared(imagePath), to: target)

  expect(folders.collect().count, 1, "reported")

  expect(isThere(queued), "the item stays")
  expect(isThere(folders.inShared(imagePath)), "the link stays")
  expect(!isThere(folders.inApp(imagePath)), "nothing arrives")
  expect(contents(target) == "secret", "the file it names is untouched")
}

check("a queue folder that is already a link is not followed") {
  let folders = try newFolders()
  let elsewhere = folders.root.appendingPathComponent("elsewhere")
  let target = try write(shareJson(textId, text: "Elsewhere"),
                         to: elsewhere.appendingPathComponent("text.json"))
  try link(folders.inShared("share_inbox"), to: elsewhere)

  expect(folders.collect().count, 1, "reported")

  expect(isThere(target), "the file stays")
  expect(!isThere(folders.inApp("share_inbox/text.json")), "nothing arrives")
}

check("a shared folder that is already a link is not followed") {
  let folders = try newFolders()
  let elsewhere = folders.root.appendingPathComponent("elsewhere")
  let target = try write(shareJson(textId, text: "Elsewhere"),
                         to: elsewhere.appendingPathComponent("share_inbox/text.json"))
  try files.removeItem(at: folders.shared)
  try link(folders.root.appendingPathComponent("shared"), to: elsewhere)

  expect(folders.collect().count, 1, "reported")
  // A trailing slash would have the link followed, were it not taken off.
  for path in [folders.root.path + "/shared", folders.root.path + "/shared//"] {
    do {
      close(try SharedItemsFolder.openFolder(path))
      failures.append("\(current): \(path) was opened")
    } catch {}
  }

  expect(isThere(target), "the file stays")
  expect(!isThere(folders.inApp("share_inbox/text.json")), "nothing arrives")
}

check("an attachments folder that is already a link does not stop a text item") {
  let folders = try newFolders()
  let elsewhere = folders.root.appendingPathComponent("elsewhere")
  let image = try write(imageBytes, to: elsewhere.appendingPathComponent("\(imageId).png"))
  try link(folders.inShared("capture_attachments"), to: elsewhere)
  let queued = try queueImage(folders)
  try queueText(folders)

  expect(folders.collect().count, 1, "the image item is reported")

  expect(isThere(image), "the image stays")
  expect(isThere(queued), "its item stays")
  expect(!isThere(folders.inApp(imagePath)), "no image arrives")
  expect(isPlainFile(folders.inApp("share_inbox/text.json")), "the text item arrives")
}

check("a named pipe is refused without waiting on it") {
  let folders = try newFolders()
  try files.createDirectory(at: folders.inShared("share_inbox"), withIntermediateDirectories: true)
  try files.createDirectory(at: folders.inShared("capture_attachments"),
                            withIntermediateDirectories: true)
  expect(mkfifo(folders.inShared("share_inbox/pipe.json").path, 0o600) == 0, "a pipe")
  expect(mkfifo(folders.inShared(imagePath).path, 0o600) == 0, "a pipe")
  try queueImage(folders)

  expect(folders.collect().count, 2, "both reported")

  expect(names(in: folders.inApp("share_inbox")), [], "nothing arrives")
  expect(!isThere(folders.inApp(imagePath)), "no image arrives")
}

check("nothing the app holds is overwritten") {
  let folders = try newFolders()
  let stored = try write("already stored", to: folders.inApp(imagePath))
  let queued = try queueImage(folders)
  try write(imageBytes, to: folders.inShared(imagePath))
  let held = try write("already queued", to: folders.inApp("share_inbox/text.json"))
  let text = try queueText(folders)

  expect(folders.collect().count, 2, "both reported")

  expect(contents(stored) == "already stored", "the image stays as it was")
  expect(contents(held) == "already queued", "the queued file stays as it was")
  expect(isThere(queued) && isThere(text), "both items wait")
  expect(isThere(folders.inShared(imagePath)), "the image waits")
  expect(names(in: folders.inApp("share_inbox")), ["text.json"], "no temporary file is left")
}

check("a bad item stays, the good one beside it is taken, and no text is reported") {
  let folders = try newFolders()
  let shared = "zebra-quartz-42"
  let unreadable = "{\"version\":1,\"text\":\"\(shared)\" oops"
  let bad = try write(unreadable, to: folders.inShared("share_inbox/bad.json"))
  try write(shareJson(textId, text: shared, receivedAt: shared),
            to: folders.inShared("share_inbox/dated.json"))
  try write("{\"version\":1,\"shareId\":\"\(textId)\",\"receivedAt\":\"2026-11-11T08:00:00Z\","
              + "\"text\":{\"\(shared)\":1}}",
            to: folders.inShared("share_inbox/typed.json"))
  try queueText(folders)

  let lines = folders.collect()

  expect(lines.count, 3, "each bad item is reported")
  expect(!lines.joined(separator: "\n").contains(shared), "without what was shared")
  expect(contents(bad) == unreadable, "it stays as it was")
  expect(names(in: folders.inApp("share_inbox")), ["text.json"], "the good one arrives")
}

check("a shareId that is not a lower case UUID is refused") {
  let folders = try newFolders()
  let upper = "AAAAAAAA-4444-4444-8444-444444444444"
  for (index, shareId) in ["", "not-a-uuid", upper, textId + "\\n", textId + "\\u0000x"].enumerated() {
    try write(shareJson(shareId, text: "Call"),
              to: folders.inShared("share_inbox/\(index).json"))
  }

  expect(folders.collect().count, 5, "each reported")

  expect(names(in: folders.inApp("share_inbox")), [], "none arrives")
}

check("a queued file over the limit is refused and one at the limit is taken") {
  let folders = try newFolders()
  let limit = 4 * 1024 * 1024
  let shell = shareJson(textId, text: "").utf8.count
  for (name, size) in [("at", limit), ("over", limit + 1)] {
    try write(shareJson(textId, text: String(repeating: "a", count: size - shell)),
              to: folders.inShared("share_inbox/\(name).json"))
  }

  expect(folders.collect().count, 1, "one reported")

  expect(names(in: folders.inApp("share_inbox")), ["at.json"], "the one at the limit arrives")
  expect(names(in: folders.inShared("share_inbox")), ["over.json"], "the one over it stays")
}

check("what is published holds only the values that were checked") {
  let folders = try newFolders()
  let other = "22222222-2222-4222-8222-222222222222"
  try write(imageBytes, to: folders.inShared(imagePath))
  try write("{\"version\":1,\"shareId\":\"\(textId)\",\"shareId\":\"\(other)\","
              + "\"receivedAt\":\"2026-11-11T08:00:00.123Z\",\"extra\":true,"
              + "\"attachment\":{\"relativePath\":\"\(imagePath)\","
              + "\"relativePath\":\"capture_attachments/other.png\",\"mimeType\":\"image/png\"}}",
            to: folders.inShared("share_inbox/twice.json"))

  let lines = folders.collect()

  let arrived = contents(folders.inApp("share_inbox/twice.json")) ?? ""
  if lines.isEmpty {
    expect(arrived.components(separatedBy: "\"shareId\"").count, 2, "one shareId")
    expect(arrived.components(separatedBy: "\"relativePath\"").count, 2, "one relativePath")
    expect(!arrived.contains("extra"), "nothing unknown is carried over")
    let published = json(folders.inApp("share_inbox/twice.json"))
    let path = (published["attachment"] as? [String: Any])?["relativePath"] as? String ?? ""
    expect(isPlainFile(folders.inApp(path)), "the published image path is the one taken")
  } else {
    failures.append("\(current): refused: \(lines)")
  }
}

// MARK: - What a share stopped part way leaves behind

let orphanId = "66666666-6666-4666-8666-666666666666"

/// Collects as if two days have passed.
func collectTwoDaysLater(_ folders: Folders) -> [String] {
  SharedItemCollector(from: folders.shared, to: folders.app,
                      now: Date().addingTimeInterval(2 * 24 * 60 * 60)).run()
}

func leftovers(_ folders: Folders) throws -> (image: URL, half: URL) {
  (try write(imageBytes, to: folders.inShared("capture_attachments/\(orphanId).png")),
   try write("{\"version\":1", to: folders.inShared("share_inbox/\(orphanId).json.tmp")))
}

check("an unfinished share is removed once it is a day old") {
  let folders = try newFolders()
  let left = try leftovers(folders)

  expect(collectTwoDaysLater(folders), [], "nothing is reported")

  expect(!isThere(left.image), "the image is removed")
  expect(!isThere(left.half), "the half written file is removed")
}

check("an orphan image is removed where there is no queue folder") {
  let folders = try newFolders()
  let image = try write(imageBytes, to: folders.inShared("capture_attachments/\(orphanId).png"))

  expect(collectTwoDaysLater(folders), [], "nothing is reported")

  expect(!isThere(image), "the image is removed")
}

check("an unfinished share stays while it may still be on its way") {
  let folders = try newFolders()
  let left = try leftovers(folders)

  expect(folders.collect(), [], "nothing is reported")

  expect(isThere(left.image), "the image stays")
  expect(isThere(left.half), "the half written file stays")
}

check("the image of an item still queued is never removed") {
  let folders = try newFolders()
  // An item that cannot be taken: the app already holds its image name.
  try write("already stored", to: folders.inApp(imagePath))
  let queued = try write(shareJson(imageId, attachmentPath: imagePath),
                         to: folders.inShared("share_inbox/\(imageId).json"))
  let image = try write(imageBytes, to: folders.inShared(imagePath))

  expect(collectTwoDaysLater(folders).count, 1, "the item is reported")

  expect(isThere(queued), "the item stays")
  expect(isThere(image), "and so does its image")
}

check("a file the extension did not name is never removed") {
  let folders = try newFolders()
  let others = [
    try write(imageBytes, to: folders.inShared("capture_attachments/holiday.png")),
    try write("{", to: folders.inShared("share_inbox/notes.json.tmp")),
  ]

  expect(collectTwoDaysLater(folders), [], "nothing is reported")

  expect(others.allSatisfy(isThere), "both stay")
}

// MARK: - Links that appear during a pass

/// Every path under `root`, with its mode and what it holds or names.
func snapshot(_ root: URL) -> [String: String] {
  var found: [String: String] = [:]
  let paths = [""] + (files.enumerator(atPath: root.path)?.allObjects as? [String] ?? [])
  for path in paths {
    let file = path.isEmpty ? root.path : "\(root.path)/\(path)"
    var info = stat()
    guard lstat(file, &info) == 0 else { continue }
    let held: String
    switch info.st_mode & S_IFMT {
    case S_IFLNK: held = "link to " + ((try? files.destinationOfSymbolicLink(atPath: file)) ?? "")
    case S_IFREG: held = (files.contents(atPath: file) ?? Data()).base64EncodedString()
    default: held = "folder"
    }
    found[path] = "\(info.st_mode) \(held)"
  }
  return found
}

/// A queued text item, a queued image item, an old orphan image and an old half
/// written file, each holding `mark`.
func fill(_ folder: URL, mark: String) throws {
  try write(shareJson(textId, text: mark),
            to: folder.appendingPathComponent("share_inbox/\(textId).json"))
  try write(shareJson(imageId, text: mark, attachmentPath: imagePath),
            to: folder.appendingPathComponent("share_inbox/\(imageId).json"))
  try write("\(mark) image", to: folder.appendingPathComponent(imagePath))
  try write("\(mark) orphan",
            to: folder.appendingPathComponent("capture_attachments/\(orphanId).png"))
  try write("\(mark) half",
            to: folder.appendingPathComponent("share_inbox/\(orphanId).json.tmp"))
}

/// Runs a pass two days on over fresh folders, calling `during` before each use
/// of the shared folder. Returns the folders and the one outside them.
func pass(during: @escaping (Folders, URL, String) -> Void) throws -> (Folders, URL, [String: String]) {
  let folders = try newFolders()
  let outside = folders.root.appendingPathComponent("outside", isDirectory: true)
  try fill(folders.shared, mark: "INSIDE")
  try fill(outside, mark: "OUTSIDE")
  let before = snapshot(outside)
  var collector = SharedItemCollector(from: folders.shared, to: folders.app)
  collector.now = Date().addingTimeInterval(2 * 24 * 60 * 60)
  collector.beforeUse = { during(folders, outside, $0) }
  _ = collector.run()
  return (folders, outside, before)
}

check("a link is never followed, whenever it takes the place of a file or folder") {
  var uses: [String] = []
  _ = try pass { _, _, path in uses.append(path) }

  for used in [
    "", "share_inbox", "capture_attachments", "share_inbox/\(textId).json", imagePath,
    "capture_attachments/\(orphanId).png", "share_inbox/\(orphanId).json.tmp",
  ] {
    expect(uses.contains(used), "\"\(used)\" is announced before it is used")
  }

  for (index, used) in uses.enumerated() {
    // What is about to be used, and each folder on the way to it.
    var targets = [""]
    for part in used.split(separator: "/") {
      targets.append(targets.last!.isEmpty ? String(part) : "\(targets.last!)/\(part)")
    }
    for target in targets {
      let when = "\"\(target)\" swapped before use \(index) (\"\(used)\")"
      var count = 0
      var swapped = false
      let (folders, outside, before) = try pass { folders, outside, _ in
        defer { count += 1 }
        guard count == index else { return }
        let real = target.isEmpty ? folders.shared : folders.inShared(target)
        let namesake = target.isEmpty ? outside : outside.appendingPathComponent(target)
        do {
          if isThere(real) {
            try files.moveItem(at: real, to: folders.root.appendingPathComponent("aside"))
          }
          try link(real, to: namesake)
          swapped = true
        } catch {
          failures.append("\(current): \(when): could not swap: \(error)")
        }
      }

      expect(swapped, "\(when): the swap happened")
      expect(snapshot(outside) == before, "\(when): nothing outside changes")
      for (path, held) in snapshot(folders.app) {
        expect(!held.contains(" link to "), "\(when): no link arrives at \(path)")
        let bytes = held.split(separator: " ").last.flatMap { Data(base64Encoded: String($0)) }
        expect(bytes?.range(of: Data("OUTSIDE".utf8)) == nil,
               "\(when): nothing from outside arrives at \(path)")
      }
    }
  }
}

if failures.isEmpty {
  print("The shared item collecting checks passed (\(caseNumber) folders).")
  exit(0)
}
for failure in failures { print("FAIL \(failure)") }
exit(1)
