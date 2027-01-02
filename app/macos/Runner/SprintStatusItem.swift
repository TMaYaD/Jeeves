import Cocoa
import FlutterMacOS

/// The running Sprint in the menu bar (#1487): the Mac's side of
/// `jeeves/sprint_indicator` (`lib/services/sprint_indicator_surface.dart`).
final class SprintStatusItem: NSObject {
  private let channel: FlutterMethodChannel
  private weak var window: NSWindow?

  private var item: NSStatusItem?
  private var summaryLine: NSMenuItem?

  /// Held while the item is up, so that App Nap does not delay the minutes of
  /// a Jeeves that is out of sight.
  private var activity: NSObjectProtocol?

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    channel = FlutterMethodChannel(name: "jeeves/sprint_indicator", binaryMessenger: messenger)
    self.window = window
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "show":
        guard let arguments = call.arguments as? [String: Any],
              let shortText = arguments["shortText"] as? String,
              let summary = arguments["summary"] as? String,
              let isBreak = arguments["isBreak"] as? Bool
        else {
          result(
            FlutterError(code: "sprint_indicator", message: "nothing to show", details: nil))
          return
        }
        self?.show(shortText: shortText, summary: summary, isBreak: isBreak)
        result(nil)
      case "hide":
        self?.hide()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func show(shortText: String, summary: String, isBreak: Bool) {
    let item = self.item ?? makeItem()
    if let button = item.button {
      let image = NSImage(
        systemSymbolName: isBreak ? "cup.and.saucer" : "timer", accessibilityDescription: nil)
      image?.isTemplate = true
      button.image = image
      button.imagePosition = .imageLeading
      button.title = shortText
      button.toolTip = summary
      button.setAccessibilityLabel(summary)
    }
    // Changed in place, so that an open menu does not close.
    summaryLine?.title = summary
    if activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "A Sprint is running")
    }
  }

  private func makeItem() -> NSStatusItem {
    let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    menu.autoenablesItems = false

    let line = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    line.isEnabled = false
    menu.addItem(line)
    menu.addItem(.separator())
    for (title, action) in [
      ("Open Focus Mode", #selector(openFocusMode)),
      ("Stop", #selector(stopSprint)),
    ] {
      let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
      entry.target = self
      menu.addItem(entry)
    }

    created.menu = menu
    item = created
    summaryLine = line
    return created
  }

  /// Harmless when nothing is up.
  private func hide() {
    if let item {
      NSStatusBar.system.removeStatusItem(item)
    }
    item = nil
    summaryLine = nil
    if let activity {
      ProcessInfo.processInfo.endActivity(activity)
    }
    activity = nil
  }

  @objc private func openFocusMode() {
    NSApp.unhide(nil)
    if let window, window.isMiniaturized {
      window.deminiaturize(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    channel.invokeMethod("open", arguments: nil)
  }

  @objc private func stopSprint() {
    channel.invokeMethod("stop", arguments: nil)
  }
}
