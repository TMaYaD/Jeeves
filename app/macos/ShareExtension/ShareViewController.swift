import AppKit

/// What the Share menu opens for Jeeves (#1458): it queues the shared item for
/// the app, says so and closes. It never opens Jeeves.
///
/// Nothing that was shared is written to a log.
@MainActor
final class ShareViewController: NSViewController {
  private let message = NSTextField(labelWithString: "Adding to Inbox…")
  private let closeButton = NSButton(title: "Close", target: nil, action: nil)
  private var failure: Error?

  override func loadView() {
    let size = NSSize(width: 300, height: 110)
    closeButton.target = self
    closeButton.action = #selector(close)
    closeButton.keyEquivalent = "\r"
    closeButton.isHidden = true

    let stack = NSStackView(views: [message, closeButton])
    stack.orientation = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false

    let content = NSView(frame: NSRect(origin: .zero, size: size))
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      content.widthAnchor.constraint(equalToConstant: size.width),
      content.heightAnchor.constraint(equalToConstant: size.height),
      stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
    ])
    view = content
    preferredContentSize = size
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    Task { await add() }
  }

  private func add() async {
    do {
      try await queueSharedItem()
      message.stringValue = "Added to Inbox"
      // Long enough to be read.
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    } catch {
      failure = error
      message.stringValue = "Couldn't add to Inbox"
      closeButton.isHidden = false
    }
  }

  private func queueSharedItem() async throws {
    // An image is copied here on its way to the shared folder.
    let received = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: received) }

    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let item = try await SharedItemReader.read(items, copyingInto: received)
    try SharedItemQueue(folder: SharedItemsFolder.url()).write(item)
  }

  @objc private func close() {
    extensionContext?.cancelRequest(withError: failure ?? SharedItemError.unreadable)
  }
}
