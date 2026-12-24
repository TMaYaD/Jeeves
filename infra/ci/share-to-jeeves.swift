// Shares one thing into Jeeves through the real macOS Share service (#1458).
//
// A small app with one window, because the Share service gives an extension a
// window to appear over. It finds the service titled "Jeeves", performs it and
// reports what macOS says.
//
// Compiled and run by infra/ci/macos-share-check.sh.
//
// Usage: share-to-jeeves text <string> | link <url> | file <path>
//
// Exit status: 0 when macOS reports the share done, 1 when it does not, when
// Jeeves is not offered or after 30 seconds, 2 when called wrongly.

import AppKit

func stop(_ status: Int32, _ message: String) -> Never {
  print(message)
  exit(status)
}

func itemsToShare(_ arguments: [String]) -> [Any] {
  guard arguments.count == 2 else {
    stop(2, "usage: share-to-jeeves text <string> | link <url> | file <path>")
  }
  switch arguments[0] {
  case "text":
    return [arguments[1] as NSString]
  case "link":
    guard let url = URL(string: arguments[1]) else { stop(2, "not a URL: \(arguments[1])") }
    return [url as NSURL]
  case "file":
    return [URL(fileURLWithPath: arguments[1]) as NSURL]
  default:
    stop(2, "not a kind of item: \(arguments[0])")
  }
}

final class Sharer: NSObject, NSApplicationDelegate, NSSharingServiceDelegate {
  private let items: [Any]
  private let window = NSWindow(
    contentRect: NSRect(x: 200, y: 200, width: 480, height: 320),
    styleMask: [.titled], backing: .buffered, defer: false)
  // The service is kept alive until it reports back.
  private var service: NSSharingService?

  init(items: [Any]) {
    self.items = items
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    window.title = "Share to Jeeves"
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
      stop(1, "macOS did not report the share within 30 seconds")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.share() }
  }

  private func share() {
    let offered = NSSharingService.sharingServices(forItems: items)
    guard let jeeves = offered.first(where: { $0.title == "Jeeves" }) else {
      stop(1, "Jeeves is not offered. Offered: \(offered.map(\.title).joined(separator: ", "))")
    }
    service = jeeves
    jeeves.delegate = self
    jeeves.perform(withItems: items)
  }

  func sharingService(
    _ sharingService: NSSharingService,
    sourceWindowForShareItems items: [Any],
    sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
  ) -> NSWindow? {
    window
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    stop(0, "macOS reports the share done")
  }

  func sharingService(
    _ sharingService: NSSharingService,
    didFailToShareItems items: [Any],
    error: Error
  ) {
    stop(1, "macOS reports the share failed: \(error)")
  }
}

// Each line is out as it is written, so a killed run still says how far it got.
setvbuf(stdout, nil, _IONBF, 0)

let sharer = Sharer(items: itemsToShare(Array(CommandLine.arguments.dropFirst())))
let application = NSApplication.shared
application.setActivationPolicy(.regular)
application.delegate = sharer
application.run()
