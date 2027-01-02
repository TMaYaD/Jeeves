import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var sprintStatusItem: SprintStatusItem?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // No smaller than a phone: the layout is the phone's.
    self.contentMinSize = NSSize(width: 360, height: 560)

    RegisterGeneratedPlugins(registry: flutterViewController)
    answerDeviceName(on: flutterViewController.engine.binaryMessenger)
    answerSharedItems(to: flutterViewController.engine.binaryMessenger)
    _ = FolderAccess(messenger: flutterViewController.engine.binaryMessenger)
    sprintStatusItem = SprintStatusItem(
      messenger: flutterViewController.engine.binaryMessenger, window: self)

    super.awakeFromNib()
  }

  // The Mac's side of `platform_device_name_io.dart`: the computer name.
  private func answerDeviceName(on messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "jeeves/device_name", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "getDeviceName":
          result(Host.current().localizedName)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  /// Answers for what the Share extension queued (#1458): where it is, and a
  /// pass that moves it into the app's own folder. Inside the sandbox Dart
  /// cannot work out the real home folder.
  private func answerSharedItems(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "jeeves/shared_items", binaryMessenger: messenger)
    // One pass at a time, off the main thread so that the window does not stall.
    let passes = DispatchQueue(label: "jeeves.shared_items", qos: .userInitiated)
    let failure = { (error: Error) in
      FlutterError(code: "shared_items_folder", message: error.localizedDescription, details: nil)
    }
    let sharedFolder = { () throws -> URL in
      let folder = try SharedItemsFolder.url()
      try SharedItemsFolder.create(at: folder)
      return folder
    }
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getFolderPath":
        do {
          result(try sharedFolder().path)
        } catch {
          result(failure(error))
        }
      case "collect":
        guard let into = (call.arguments as? [String: Any])?["into"] as? String else {
          result(
            FlutterError(code: "shared_items_folder", message: "no folder to collect into",
                         details: nil))
          return
        }
        passes.async {
          let answer: Any
          do {
            answer = SharedItemCollector(
              from: try sharedFolder(), to: URL(fileURLWithPath: into, isDirectory: true)
            ).run()
          } catch {
            answer = failure(error)
          }
          DispatchQueue.main.async { result(answer) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
