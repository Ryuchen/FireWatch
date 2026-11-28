import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    let channel = FlutterMethodChannel(
      name: "firewatcher/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "title", let title = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.title = title
      if let appItem = NSApp.mainMenu?.items.first, let appMenu = appItem.submenu {
        appItem.title = title
        appMenu.title = title
        let chinese = title == "吹哨人"
        for item in appMenu.items {
          switch item.action.map(NSStringFromSelector) {
          case "orderFrontStandardAboutPanel:": item.title = chinese ? "关于" + title : "About " + title
          case "hide:": item.title = chinese ? "隐藏" + title : "Hide " + title
          case "terminate:": item.title = chinese ? "退出" + title : "Quit " + title
          default: break
          }
        }
      }
      result(nil)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
