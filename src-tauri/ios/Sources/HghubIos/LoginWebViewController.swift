// iOS 网页登录窗口，对应 android/LoginWebViewActivity.kt。
//
// 每次登录使用不落盘的独立 WKWebsiteDataStore，Cookie 与 localStorage 都不进入应用界面的
// 存储；这里不注入 Tauri 桥，网页内容接触不到应用命令。完成条件见协议 04 §12：主框架停在
// 起始 origin 的路径前缀内，且要求的 Cookie 全部出现。

import UIKit
import WebKit

struct LoginRequest: Decodable {
  struct Conditions: Decodable {
    var urlPrefix: String?
    var cookieNames: [String]?
  }
  let url: String
  var title: String?
  let doneWhen: Conditions
  let timeoutSec: Int
}

/// 交回 Rust 的会话快照，字段与 network::Network::replace_web_login 的校验一致。
struct LoginSnapshot: Encodable {
  struct Cookie: Encodable {
    let name: String
    let value: String
    let domain: String
    let hostOnly: Bool
    let path: String
    let secure: Bool
    let httpOnly: Bool
    var expiresAt: Int?
  }
  let finalUrl: String
  let cookies: [Cookie]
}

enum LoginOutcome {
  case completed(LoginSnapshot)
  case closed
  case failed
}

final class LoginWebViewController: UIViewController {
  private let start: URL
  private let prefix: URL?
  private let required: [String]
  private let web: WKWebView
  private let onFinish: (LoginOutcome) -> Void
  private var poll: DispatchSourceTimer?
  private var navigations = 0
  private var finished = false

  /// 起始地址已由 Rust 侧校验。
  init(request: LoginRequest, onFinish: @escaping (LoginOutcome) -> Void) {
    start = URL(string: request.url)!
    prefix = request.doneWhen.urlPrefix.flatMap { URL(string: $0) }
    required = request.doneWhen.cookieNames ?? []
    self.onFinish = onFinish
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.allowsInlineMediaPlayback = true
    web = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
    title = request.title ?? "网页登录"
  }

  required init?(coder: NSCoder) {
    fatalError("LoginWebViewController 不从 storyboard 创建")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "关闭", style: .done, target: self, action: #selector(close))
    navigationItem.prompt = LoginWebViewController.origin(start)
    web.navigationDelegate = self
    web.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(web)
    NSLayoutConstraint.activate([
      web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: DispatchTime.now() + 0.35, repeating: 0.35)
    timer.setEventHandler { [weak self] in
      guard let self = self else { return }
      Task { @MainActor in await self.inspect() }
    }
    timer.resume()
    poll = timer
    web.load(URLRequest(url: start))
  }

  @objc func close() {
    end(.closed)
  }

  private func end(_ outcome: LoginOutcome) {
    guard !finished else { return }
    finished = true
    poll?.cancel()
    poll = nil
    web.stopLoading()
    web.navigationDelegate = nil
    onFinish(outcome)
  }

  private func inspect() async {
    guard !finished, let page = web.url, LoginWebViewController.allowed(page),
      LoginWebViewController.origin(page) == LoginWebViewController.origin(start)
    else { return }
    if let prefix = prefix {
      let match = prefix.path.isEmpty ? "/" : prefix.path
      let path = page.path.isEmpty ? "/" : page.path
      let within = path == match
        || path.hasPrefix(match)
          && (match.hasSuffix("/") || path.dropFirst(match.count).hasPrefix("/"))
      guard within else { return }
    }
    let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
    guard !finished else { return }
    let applicable = cookies.compactMap {
      LoginWebViewController.snapshot($0, page: page)
    }
    // 起始页首次加载还没有 Cookie 时，不能仅凭地址条件完成。
    if applicable.isEmpty && navigations < 2 && page == start { return }
    guard required.allSatisfy({ name in applicable.contains { $0.name == name } }) else {
      return
    }
    end(.completed(LoginSnapshot(finalUrl: page.absoluteString, cookies: applicable)))
  }

  private static func allowed(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
      && url.user == nil && url.password == nil
  }

  /// 子框架可以内嵌 about:/data:/blob: 内容；其余非 HTTPS 跳转一律拦截。
  private static func embedded(_ url: URL) -> Bool {
    ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
  }

  private static func origin(_ url: URL) -> String {
    let port = url.port ?? 443
    return "https://" + (url.host ?? "").lowercased() + (port == 443 ? "" : ":\(port)")
  }

  /// 返回 nil 表示这条 Cookie 不会发给当前页面，或宿主不接受它的名称和值。
  /// 分区 Cookie 不属于第一方会话；domain 去掉前导点，hostOnly 由原 domain 是否带点判定。
  private static func snapshot(_ cookie: HTTPCookie, page: URL) -> LoginSnapshot.Cookie? {
    let partitioned =
      cookie.properties?[HTTPCookiePropertyKey(rawValue: "Partitioned")] as? Bool ?? false
    let dotted = cookie.domain.hasPrefix(".")
    let domain = (dotted ? String(cookie.domain.dropFirst()) : cookie.domain).lowercased()
    let host = (page.host ?? "").lowercased()
    let path = page.path.isEmpty ? "/" : page.path
    let cookiePath = cookie.path.hasPrefix("/") ? cookie.path : "/"
    let pathMatches = path == cookiePath
      || path.hasPrefix(cookiePath)
        && (cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).hasPrefix("/"))
    let name = cookie.name
    let value = cookie.value
    // 与 Rust 侧一致：名称和值不得含控制字符，名称不得含 ";= "，值不得含 ";"。
    let control = CharacterSet.controlCharacters
    guard
      !partitioned,
      host == domain || host.hasSuffix("." + domain),
      pathMatches,
      !name.isEmpty,
      name.utf8.count + value.utf8.count <= 16384,
      !name.unicodeScalars.contains(where: control.contains),
      !name.contains(where: { ";= ".contains($0) }),
      !value.unicodeScalars.contains(where: control.contains),
      !value.contains(";"),
      (cookie.expiresDate.map { $0 > Date() } ?? true)
    else { return nil }
    return LoginSnapshot.Cookie(
      name: name,
      value: value,
      domain: domain,
      hostOnly: !dotted && host == domain,
      path: cookiePath,
      secure: cookie.isSecure,
      httpOnly: cookie.isHTTPOnly,
      expiresAt: cookie.expiresDate.map { Int($0.timeIntervalSince1970 * 1000) })
  }
}

extension LoginWebViewController: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    let url = navigationAction.request.url
    if navigationAction.targetFrame == nil {
      // 新窗口没有目标框架，改在本窗口打开，仍受主框架的地址限制。
      if let url = url, LoginWebViewController.allowed(url) {
        webView.load(navigationAction.request)
      }
      decisionHandler(.cancel)
      return
    }
    guard navigationAction.targetFrame?.isMainFrame == true else {
      let permitted =
        url.map { LoginWebViewController.allowed($0) || LoginWebViewController.embedded($0) }
        ?? false
      decisionHandler(permitted ? .allow : .cancel)
      return
    }
    // 非 HTTPS 跳转（含第三方 App Scheme）只拦截，不结束登录，与 Android 一致。
    guard let url = url, LoginWebViewController.allowed(url) else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    navigations += 1
    if let url = webView.url {
      navigationItem.prompt = LoginWebViewController.origin(url)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task { @MainActor in await self.inspect() }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    fail(error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    fail(error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    end(.failed)
  }

  /// 我方取消的导航（关闭窗口、拦截跳转、接管新窗口）也会上报失败，不算加载失败。
  private func fail(_ error: Error) {
    let nsError = error as NSError
    let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    // 102 是 WebKit 的 “Frame load interrupted”，不在公开枚举里，只会由本窗口取消导航引起。
    let interrupted = nsError.domain == WKError.errorDomain && nsError.code == 102
    if !cancelled && !interrupted {
      end(.failed)
    }
  }
}
