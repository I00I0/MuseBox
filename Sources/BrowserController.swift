import Foundation
import Combine
import UIKit
import WebKit

final class BrowserController: NSObject, ObservableObject {
    static let shared = BrowserController()

    let store = AccountStore.shared
    let webView: WKWebView

    @Published var usage: Double?
    @Published var history: [UsagePoint] = []
    @Published var status: String = ""
    @Published var isLoading = false
    @Published var currentHost = ""
    @Published var paused = false
    @Published var textSelectEnabled: Bool = (UserDefaults.standard.object(forKey: "museTextSelect") as? Bool) ?? true
    @Published var replayEnabled = false
    @Published var probeText = ""
    @Published var appearanceMode: String = UserDefaults.standard.string(forKey: "museAppearanceMode") ?? "system"

    private var usageFile: URL
    private var replayTimer: Timer?
    private var switching = false

    private override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .default()
        let scriptController = WKUserContentController()
        config.userContentController = scriptController
        webView = WKWebView(frame: .zero, configuration: config)

        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        usageFile = dir.appendingPathComponent("usage.json")

        super.init()

        scriptController.add(self, name: "muse")
        scriptController.addUserScript(WKUserScript(source: InjectJS.textSelect,
                                                    injectionTime: .atDocumentStart,
                                                    forMainFrameOnly: true))
        scriptController.addUserScript(WKUserScript(source: InjectJS.appearance,
                                                    injectionTime: .atDocumentStart,
                                                    forMainFrameOnly: true))
        scriptController.addUserScript(WKUserScript(source: InjectJS.pageBridge,
                                                    injectionTime: .atDocumentEnd,
                                                    forMainFrameOnly: true))
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.keyboardDismissMode = .none
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardWillHide),
                                               name: UIResponder.keyboardWillHideNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(saveCurrentCookies),
                                               name: UIApplication.willResignActiveNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(saveCurrentCookies),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(saveCurrentCookies),
                                               name: UIApplication.willTerminateNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(checkPageAlive),
                                               name: UIApplication.didBecomeActiveNotification,
                                               object: nil)

        loadUsageHistory()
        startReplayTimer()
    }

    @objc private func keyboardWillHide() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.webView.setNeedsLayout()
            self.webView.layoutIfNeeded()
        }
    }

    @objc private func saveCurrentCookies() {
        snapshotCurrent {}
    }

    /// 从后台回来时检查页面是否变成空白/进程挂了，必要时自动重载
    @objc private func checkPageAlive() {
        guard webView.url != nil, !switching, !isLoading else { return }
        webView.evaluateJavaScript("(function(){try{var b=document.body;return b?((b.innerText||'').trim().length)+':'+b.childElementCount):'-1'}catch(e){return '-1'}})()") { [weak self] result, error in
            guard let self = self else { return }
            if error != nil { return }
            if let s = result as? String, s == "0:0" {
                self.status = "页面空白，正在重新加载"
                self.webView.reload()
            }
        }
    }

    // MARK: - 导航

    func ensureStarted() {
        guard webView.url == nil else { return }
        if let account = store.currentAccount, !account.cookies.isEmpty {
            applyCookies(account.cookies) { [weak self] in self?.loadHome() }
        } else {
            // 没有存档就沿用 WebKit 自己的持久 cookie，不要清空
            loadHome()
        }
    }

    func loadHome(reloadCache: Bool = false) {
        let raw = store.homeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else {
            status = "站点地址无效，去「设置」填 https:// 开头的地址"
            return
        }
        status = "加载 \(host)"
        var request = URLRequest(url: url)
        if reloadCache { request.cachePolicy = .reloadIgnoringLocalCacheData }
        webView.load(request)
    }

    func reload() {
        webView.reload()
    }

    // MARK: - 账号切换 + cookie 快照

    /// 切号：存档当前账号 cookie → 清旧页面本地存储 → 换目标账号 cookie/IndexedDB → 回站点首页
    func switchTo(_ account: Account) {
        if account.id == store.currentID, webView.url != nil {
            snapshotCurrent {}
            status = "已是当前账号 \(account.emoji) \(account.name)"
            return
        }
        guard !switching else { return }
        switching = true
        webView.stopLoading()
        snapshotCurrent { [weak self] in
            guard let self = self else { return }
            let swap: () -> Void = { [weak self] in
                guard let self = self else { return }
                self.applyCookies(account.cookies, wipeStorage: true) { [weak self] in
                    guard let self = self else { return }
                    self.store.select(account.id)
                    self.status = "已切换到 \(account.emoji) \(account.name)"
                    self.loadHome(reloadCache: true)
                    self.switching = false
                }
            }
            if self.webView.url != nil {
                self.webView.evaluateJavaScript("try{localStorage.clear();sessionStorage.clear();}catch(e){}") { _, _ in swap() }
            } else {
                swap()
            }
        }
    }

    /// 删除当前账号后调用：清掉旧会话并按新的当前账号重新加载
    func reloadForCurrentAccount() {
        guard !switching else { return }
        switching = true
        webView.stopLoading()
        applyCookies(store.currentAccount?.cookies ?? [], wipeStorage: true) { [weak self] in
            self?.loadHome(reloadCache: true)
            self?.switching = false
        }
    }

    func snapshotCurrent(completion: @escaping () -> Void) {
        guard let id = store.currentID else {
            completion()
            return
        }
        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        cookieStore.getAllCookies { [weak self] cookies in
            guard let self = self else {
                completion()
                return
            }
            let records = cookies.compactMap { CookieRecord($0) }
            self.store.mutate(id: id) { account in
                account.cookies = records
            }
            completion()
        }
    }

    private func applyCookies(_ records: [CookieRecord], wipeStorage: Bool = false, completion: @escaping () -> Void) {
        let dataStore = webView.configuration.websiteDataStore
        let cookieStore = dataStore.httpCookieStore
        var types: Set<String> = [WKWebsiteDataTypeCookies]
        if wipeStorage {
            types.insert(WKWebsiteDataTypeLocalStorage)
            types.insert(WKWebsiteDataTypeIndexedDBDatabases)
        }
        dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) {
            let group = DispatchGroup()
            for record in records {
                guard let cookie = record.httpCookie else { continue }
                group.enter()
                cookieStore.setCookie(cookie) { group.leave() }
            }
            group.notify(queue: .main) { completion() }
        }
    }

    // MARK: - 注入控制

    func setTextSelect(_ on: Bool) {
        textSelectEnabled = on
        UserDefaults.standard.set(on, forKey: "museTextSelect")
        let js = on
            ? "window.__museEnableTextSelect && window.__museEnableTextSelect()"
            : "window.__museDisableTextSelect && window.__museDisableTextSelect()"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func setAppearance(_ mode: String) {
        let value = (mode == "dark" || mode == "light") ? mode : "system"
        appearanceMode = value
        UserDefaults.standard.set(value, forKey: "museAppearanceMode")
        webView.evaluateJavaScript("window.__museSetAppearance && window.__museSetAppearance('\(value)')", completionHandler: nil)
    }

    func clearWebCache() {
        let dataStore = webView.configuration.websiteDataStore
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache]
        dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) {
            DispatchQueue.main.async { [weak self] in
                self?.status = "已清理网页缓存（登录态保留）"
            }
        }
    }

    func setReplay(_ on: Bool) {
        replayEnabled = on
        let lit = on ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetReplay && window.__museSetReplay(\(lit))", completionHandler: nil)
    }

    func setPaused(_ on: Bool) {
        paused = on
        let lit = on ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetPaused && window.__museSetPaused(\(lit))", completionHandler: nil)
        status = on ? "已暂停" : "已恢复"
    }

    func replayUsage() {
        webView.evaluateJavaScript("window.__museScanNow ? window.__museScanNow() : false") { [weak self] result, _ in
            guard let self = self else { return }
            if let found = result as? Bool, found {
                self.status = "已从当前页面读取用量"
                return
            }
            self.webView.evaluateJavaScript("window.__museReplayUsage ? window.__museReplayUsage() : false") { [weak self] result, error in
                guard let self = self else { return }
                if error != nil {
                    self.status = "页面还没准备好"
                    return
                }
                if let ok = result as? Bool, !ok {
                    self.status = "没读到用量：可在网页里打开 设置 → General → Usage 后再点这里"
                }
            }
        }
    }

    // MARK: - 文件 / 文本注入

    func inject(files: [InjectedFile]) {
        var payload: [[String: Any]] = []
        for file in files {
            if let text = file.text {
                payload.append(["text": text])
            } else {
                payload.append([
                    "name": file.name,
                    "mime": file.mime,
                    "b64": file.data?.base64EncodedString() ?? ""
                ])
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            status = "内容序列化失败"
            return
        }
        let js = "window.__museInject ? window.__museInject(\(json)) : {ok:false, mode:'no-script'};"
        webView.evaluateJavaScript(js) { [weak self] result, error in
            guard let self = self else { return }
            if let error = error {
                self.status = "注入失败：\(error.localizedDescription)"
                return
            }
            let dict = result as? [String: Any]
            let ok = (dict?["ok"] as? Bool) ?? false
            let mode = (dict?["mode"] as? String) ?? "?"
            if ok {
                if mode == "text" {
                    self.status = "已填入文本框"
                } else {
                    let count = (dict?["count"] as? Int) ?? files.count
                    self.status = "已填入上传框 · \(count) 个文件"
                }
            } else {
                self.status = mode == "no-input" ? "页面里没找到上传框" : "注入失败（\(mode)）"
            }
        }
    }

    // MARK: - 用量记录

    private func startReplayTimer() {
        replayTimer?.invalidate()
        // 30s tick；真正的频率由页面脚本里的 10 分钟节流 + 打字延后决定
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            guard let self = self, self.replayEnabled, !self.paused else { return }
            self.webView.evaluateJavaScript("window.__museReplayUsage && window.__museReplayUsage()", completionHandler: nil)
        }
        RunLoop.main.add(timer, forMode: .common)
        replayTimer = timer
    }

    private func loadUsageHistory() {
        guard let data = try? Data(contentsOf: usageFile),
              let points = try? JSONDecoder().decode([UsagePoint].self, from: data) else { return }
        history = points
    }

    private func saveUsageHistory() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? data.write(to: usageFile, options: .atomic)
    }

    private func record(usage value: Double, source: String) {
        usage = value
        if let last = history.last, Int(last.percent) == Int(value) {
            // 同一整数百分比不重复记历史
        } else {
            history.append(UsagePoint(date: Date(), percent: value))
            if history.count > 2000 {
                history.removeFirst(history.count - 2000)
            }
            saveUsageHistory()
        }
        status = "用量 \(Int(value))% · 来自 \(source)"
    }

    func clearHistory() {
        history = []
        usage = nil
        saveUsageHistory()
    }
}

// MARK: - WKScriptMessageHandler

extension BrowserController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let value = body["value"] as? Double
        let source = (body["source"] as? String) ?? "dom"
        let text = (body["text"] as? String) ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if type == "usage", let v = value {
                self.record(usage: v, source: source)
            } else if type == "log" {
                self.status = text
            } else if type == "probe" {
                self.probeText = text
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension BrowserController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentHost = webView.url?.host ?? ""
        let pausedLit = paused ? "true" : "false"
        let replayLit = replayEnabled ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetPaused && window.__museSetPaused(\(pausedLit))", completionHandler: nil)
        webView.evaluateJavaScript("window.__museSetReplay && window.__museSetReplay(\(replayLit))", completionHandler: nil)
        webView.evaluateJavaScript("window.__museSetAppearance && window.__museSetAppearance('\(appearanceMode)')", completionHandler: nil)
        let selectJS = textSelectEnabled
            ? "window.__museEnableTextSelect && window.__museEnableTextSelect()"
            : "window.__museDisableTextSelect && window.__museDisableTextSelect()"
        webView.evaluateJavaScript(selectJS, completionHandler: nil)
        snapshotCurrent {}
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        handle(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        handle(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !switching else { return }
        status = "页面进程已退出，正在重新加载"
        if webView.url != nil {
            webView.reload()
        } else {
            loadHome()
        }
    }

    private func handle(_ error: Error) {
        let ns = error as NSError
        guard ns.code != NSURLErrorCancelled else { return }
        status = "加载失败：\(ns.localizedDescription)"
    }
}
