// iOS 原生屏幕方向，对应 android/OrientationPlugin.kt。
//
// WKWebView 没有 screen.orientation.lock()。横屏视频进入全屏时由这里驱动系统旋转：
// 先把根控制器支持的方向收窄为横屏（tao 的根控制器在运行时声明了可写的方向遮罩），
// 再用 iOS 16+ 的几何更新接口完成这一次旋转；iOS 15 没有该接口，只能伪装一次设备横置。
// 退出全屏时恢复原遮罩：设备正竖直拿着就请求回到竖屏，否则保持现状交给系统。

import Tauri
import UIKit

struct OrientationArgs: Decodable {
  var landscape: Bool = false
}

class OrientationPlugin: Plugin {
  /// 锁定前应用自己的方向遮罩；nil 表示当前没有锁定。
  private static var appMask: UIInterfaceOrientationMask?

  @objc public func setOrientation(_ invoke: Invoke) {
    let args: OrientationArgs
    do {
      args = try invoke.parseArgs(OrientationArgs.self)
    } catch {
      invoke.reject("\(error)")
      return
    }
    Task { @MainActor in
      // Tauri 把承载 WebView 的根控制器交给每个插件。
      let root = self.manager.viewController
      let failure = args.landscape
        ? OrientationPlugin.lockLandscape(root: root)
        : OrientationPlugin.release(root: root)
      if let failure = failure {
        invoke.reject(failure)
      } else {
        invoke.resolve()
      }
    }
  }

  // 以下函数只在主线程调用，返回 nil 表示成功。

  private static func lockLandscape(root: UIViewController?) -> String? {
    guard let controller = root ?? keyWindow()?.rootViewController else {
      return "无法访问应用窗口"
    }
    if appMask == nil {
      appMask = mask(of: controller) ?? .allButUpsideDown
    }
    var applied = setMask(.landscape, on: controller)
    if #available(iOS 16.0, *) {
      controller.setNeedsUpdateOfSupportedInterfaceOrientations()
      if let scene = keyWindow()?.windowScene {
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        applied = true
      }
    } else {
      // iOS 15：伪装一次设备横置，让 UIKit 按新遮罩重新选择方向。
      UIDevice.current.setValue(UIDeviceOrientation.landscapeRight.rawValue, forKey: "orientation")
      UIViewController.attemptRotationToDeviceOrientation()
      applied = true
    }
    return applied ? nil : "无法切换屏幕方向"
  }

  private static func release(root: UIViewController?) -> String? {
    guard let previous = appMask else { return nil }
    appMask = nil
    if let controller = root ?? keyWindow()?.rootViewController {
      setMask(previous, on: controller)
      if #available(iOS 16.0, *) {
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
      }
    }
    // 设备本身横置时保持现状，转回竖直后由系统自动旋转。
    guard previous.contains(.portrait), UIDevice.current.orientation.isPortrait else { return nil }
    if #available(iOS 16.0, *) {
      keyWindow()?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) {
        _ in
      }
    } else {
      UIDevice.current.setValue(UIDeviceOrientation.portrait.rawValue, forKey: "orientation")
      UIViewController.attemptRotationToDeviceOrientation()
    }
    return nil
  }

  private static func keyWindow() -> UIWindow? {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
  }

  /// tao 的根控制器在运行时声明了方向遮罩属性，Swift 侧看不到声明，按选择子取 IMP 调用。
  private static func mask(of controller: UIViewController) -> UIInterfaceOrientationMask? {
    let selector = NSSelectorFromString("supportedInterfaceOrientations")
    guard controller.responds(to: selector) else { return nil }
    typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
    let read = unsafeBitCast(controller.method(for: selector), to: Getter.self)
    return UIInterfaceOrientationMask(rawValue: read(controller, selector))
  }

  @discardableResult
  private static func setMask(
    _ mask: UIInterfaceOrientationMask, on controller: UIViewController
  ) -> Bool {
    let selector = NSSelectorFromString("setSupportedInterfaceOrientations:")
    guard controller.responds(to: selector) else { return false }
    typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
    let write = unsafeBitCast(controller.method(for: selector), to: Setter.self)
    write(controller, selector, mask.rawValue)
    return true
  }
}

@_cdecl("init_plugin_hghub_orientation")
public func initOrientationPlugin() -> Plugin {
  OrientationPlugin()
}
