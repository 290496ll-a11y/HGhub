// iOS 网页登录插件，对应 android/LoginWebViewPlugin.kt。命令名与参数和 Android 一致，
// 由 Rust 侧的 mobile_login 通过 Tauri 移动插件桥调用；同一时间只允许一个登录窗口。

import Tauri
import UIKit

final class LoginWebViewPlugin: Plugin {
  private struct OpenArgs: Decodable {
    let session: String
    let request: LoginRequest
  }

  private struct CancelArgs: Decodable {
    let session: String
  }

  private struct Session {
    let id: String
    let invoke: Invoke
    let page: LoginWebViewController
    let window: UINavigationController
  }

  private var active: Session?

  @objc public func supported(_ invoke: Invoke) {
    invoke.resolve(true)
  }

  @objc public func openLogin(_ invoke: Invoke) throws {
    let args = try invoke.parseArgs(OpenArgs.self)
    Task { @MainActor in
      if self.active != nil {
        invoke.reject("请先关闭当前网页登录窗口", code: "RATE_LIMITED")
        return
      }
      guard let root = self.manager.viewController else {
        invoke.reject("无法打开登录窗口")
        return
      }
      let page = LoginWebViewController(request: args.request) { [weak self] outcome in
        self?.complete(outcome)
      }
      let window = UINavigationController(rootViewController: page)
      window.modalPresentationStyle = .fullScreen
      window.isModalInPresentation = true
      self.active = Session(id: args.session, invoke: invoke, page: page, window: window)
      // 文档选择器等可能还坐在前台，从最上层控制器弹出。
      var presenter = root
      while let presented = presenter.presentedViewController {
        presenter = presented
      }
      presenter.present(window, animated: true)
    }
  }

  @objc public func cancelLogin(_ invoke: Invoke) {
    let id = (try? invoke.parseArgs(CancelArgs.self))?.session
    Task { @MainActor in
      if let session = self.active, session.id == id {
        session.page.close()
      }
      invoke.resolve()
    }
  }

  private func complete(_ outcome: LoginOutcome) {
    guard let session = active else { return }
    active = nil
    session.window.dismiss(animated: true)
    switch outcome {
    case .completed(let snapshot):
      session.invoke.resolve(snapshot)
    case .closed:
      session.invoke.reject("已关闭登录窗口", code: "CANCELLED")
    case .failed:
      session.invoke.reject("登录页面加载失败", code: "NETWORK")
    }
  }
}

@_cdecl("init_plugin_hghub_web_login")
public func initLoginPlugin() -> Plugin {
  LoginWebViewPlugin()
}
