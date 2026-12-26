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
}
