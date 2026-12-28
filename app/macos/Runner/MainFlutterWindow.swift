import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // No smaller than a phone: the layout is the phone's.
    self.contentMinSize = NSSize(width: 360, height: 560)

    RegisterGeneratedPlugins(registry: flutterViewController)
    answerDeviceName(on: flutterViewController.engine.binaryMessenger)
    nameSharedItemsFolder(to: flutterViewController.engine.binaryMessenger)
    _ = FolderAccess(messenger: flutterViewController.engine.binaryMessenger)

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

  /// Answers where the Share extension leaves shared items (#1458): inside the
  /// sandbox Dart cannot work out the real home folder.
  private func nameSharedItemsFolder(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "jeeves/shared_items", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "getFolderPath" else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        let folder = try SharedItemsFolder.url()
        try SharedItemsFolder.create(at: folder)
        result(folder.path)
      } catch {
        result(
          FlutterError(
            code: "shared_items_folder", message: error.localizedDescription, details: nil))
      }
    }
  }
}
