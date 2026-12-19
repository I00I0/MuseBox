import Foundation
import Combine
import UIKit
import WebKit

final class BrowserController: NSObject, ObservableObject {
    static let shared = BrowserController()

    let store = AccountStore.shared
    @Published private(set) var webView: WKWebView

    @Published var usage: Double?
    @Published var history: [UsagePoint] = []
    @Published var status: String = ""
    @Published var isLoading = false
    @Published var currentHost = ""
    @Published var paused = UserDefaults.standard.bool(forKey: "musePaused")
    @Published var textSelectEnabled: Bool = (UserDefaults.standard.object(forKey: "museTextSelect") as? Bool) ?? true
    @Published var replayEnabled = UserDefaults.standard.bool(forKey: "museReplay")

    private var usageFile: URL
    private var replayTimer: Timer?
    private var switching = false
    /// 每个账号一个独立的非持久 WKWebsiteDataStore（切号重建 WebView，localStorage/IndexedDB/缓存互不串号）
    private var stores: [UUID: WKWebsiteDataStore] = [:]
    private var activeAccountID: UUID?
    /// 切号过程中被要求“删除当前账号后重建”，等切号收尾再执行
    private var pendingReload = false
    /// 没有账号时的访客存储，同样用非持久，避免残留旧的站点数据
    private let guestStore = WKWebsiteDataStore.nonPersistent()
    /// 当前 webView 里注入脚本所锁定的站点域名（改站点地址后需要重建 webView 才会生效）
    private var bootHost = ""

    private override init() {
        _webView = Published(initialValue: WKWebView())

        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        usageFile = dir.appendingPathComponent("usage.json")

        super.init()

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
        activeAccountID = store.currentID
        webView = makeWebView(for: store.currentAccount)
        if paused { status = "已暂停" }
    }

    private func dataStore(for accountID: UUID?) -> WKWebsiteDataStore {
        guard let id = accountID else { return guestStore }
        if let existing = stores[id] { return existing }
        let created = WKWebsiteDataStore.nonPersistent()
        stores[id] = created
        return created
    }

    private func makeWebView(for account: Account?) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = dataStore(for: account?.id)

        // 起始配置（文本选中 / 暂停 / 自动重放）在页面第一个脚本执行前就位，
        // 不依赖 didFinish 再补 evaluate，避免启动瞬间的扫描/动画先跑起来
        let host = (URL(string: store.homeURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "").lowercased()
        let boot: [String: Any] = [
            "textSelect": textSelectEnabled,
            "paused": paused,
            "replay": replayEnabled,
            "host": host
        ]
        let bootJSON = (try? JSONSerialization.data(withJSONObject: boot))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        bootHost = host
        let bootScript = WKUserScript(source: "window.__museBoot = \(bootJSON);",
                                      injectionTime: .atDocumentStart,
                                      forMainFrameOnly: true)

        let scriptController = WKUserContentController()
        config.userContentController = scriptController
        scriptController.add(self, name: "muse")
        scriptController.addUserScript(bootScript)
        scriptController.addUserScript(WKUserScript(source: InjectJS.textSelect,
                                                    injectionTime: .atDocumentStart,
                                                    forMainFrameOnly: true))
        scriptController.addUserScript(WKUserScript(source: InjectJS.pageBridge,
                                                    injectionTime: .atDocumentEnd,
                                                    forMainFrameOnly: true))

        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.scrollView.keyboardDismissMode = .none
        return view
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
        // 只检查当前 webView；回调里按实例校验，避免回前台瞬间刚切完号导致误重载
        let view = webView
        guard view.url != nil, !switching, !isLoading else { return }
        view.evaluateJavaScript("(function(){try{var b=document.body;if(!b)return '-1';return ((b.innerText||'').trim().length)+':'+b.childElementCount}catch(e){return '-1'}})()") { [weak self, weak view] result, error in
            guard let self = self, let view = view, view === self.webView else { return }
            if error != nil { return }
            if let s = result as? String, s == "0:0" {
                self.status = "页面空白，正在重新加载"
                view.reload()
            }
        }
    }

    // MARK: - 导航

    func ensureStarted() {
        guard webView.url == nil, !switching else { return }
        if let account = store.currentAccount, !account.cookies.isEmpty {
            restoreCookies(account.cookies, into: webView.configuration.websiteDataStore) { [weak self] in
                self?.loadHome()
            }
        } else {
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
        // 站点域名变了：注入脚本按域名锁定，需要重建 webView 让新域名生效
        if host.lowercased() != bootHost, !switching {
            switching = true
            installFresh(for: store.currentAccount) { [weak self] in
                self?.finishSwitch()
            }
            return
        }
        var request = URLRequest(url: url)
        if reloadCache { request.cachePolicy = .reloadIgnoringLocalCacheData }
        webView.load(request)
    }

    func reload() {
        // 站点地址的域名改过：按新域名重建页面，而不是 reload 旧地址
        let targetHost = (URL(string: store.homeURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "").lowercased()
        if !targetHost.isEmpty, targetHost != bootHost {
            loadHome()
            return
        }
        // 还没成功加载过（url 为空）时 reload() 什么都不做，直接回首页
        if webView.url == nil {
            loadHome()
        } else {
            webView.reload()
        }
    }

    // MARK: - 账号切换 + cookie 快照

    /// 切号：存档旧账号 cookie → 换用目标账号独立的 Store/WebView 并回填 cookie → 回站点首页
    func switchTo(_ account: Account) {
        if account.id == store.currentID, activeAccountID == account.id, webView.url != nil {
            snapshotCurrent {}
            status = "已是当前账号 \(account.emoji) \(account.name)"
            return
        }
        guard !switching else {
            status = "正在切换账号，请稍候"
            return
        }
        switching = true
        let wasGuest = activeAccountID == nil
        let guestView = webView
        // 先把待切账号读出来；若等待快照期间账号被删，就直接结束
        snapshotCurrent { [weak self] in
            guard let self = self else { return }
            guard let latest = self.store.accounts.first(where: { $0.id == account.id }) else {
                // 目标账号已不存在：回退到当前账号重建 WebView，避免界面停在旧账号
                self.installFresh(for: self.store.currentAccount) { [weak self] in
                    self?.finishSwitch()
                }
                return
            }
            if wasGuest, latest.cookies.isEmpty, guestView.url != nil, guestView === self.webView {
                // 访客页面已登录后第一次添加/切换账号：把访客的 cookie 接给目标账号，免得重新登录
                self.collectCookies(from: guestView.configuration.websiteDataStore) { [weak self] records in
                    guard let self = self else { return }
                    self.store.mutate(id: latest.id) { $0.cookies = records }
                    var target = latest
                    target.cookies = records
                    self.installSwitch(to: target)
                }
            } else {
                self.installSwitch(to: latest)
            }
        }
    }

    /// 换用目标账号的 Store/WebView、回填 cookie、回首页
    private func installSwitch(to account: Account) {
        let newWeb = makeWebView(for: account)
        restoreCookies(account.cookies, into: newWeb.configuration.websiteDataStore) { [weak self] in
            guard let self = self else { return }
            // 等待回填 cookie 期间目标账号可能已被删除：不能把 currentID 指回已删除的账号
            guard let still = self.store.accounts.first(where: { $0.id == account.id }) else {
                self.installFresh(for: self.store.currentAccount) { [weak self] in
                    self?.finishSwitch()
                }
                return
            }
            self.webView = newWeb
            self.activeAccountID = still.id
            self.store.select(still.id)
            self.usage = nil
            self.status = "已切换到 \(still.emoji) \(still.name)"
            self.loadHome(reloadCache: true)
            self.finishSwitch()
        }
    }

    /// 读取某个存储里的 cookie 并转成快照记录
    private func collectCookies(from dataStore: WKWebsiteDataStore, completion: @escaping ([CookieRecord]) -> Void) {
        dataStore.httpCookieStore.getAllCookies { cookies in
            let records = cookies.compactMap { CookieRecord($0) }
            if Thread.isMainThread {
                completion(records)
            } else {
                DispatchQueue.main.async { completion(records) }
            }
        }
    }

    /// 删除当前账号后调用：换成新当前账号（或访客）的 Store/WebView 并重新加载
    func reloadForCurrentAccount() {
        guard !switching else {
            pendingReload = true
            return
        }
        switching = true
        installFresh(for: store.currentAccount) { [weak self] in
            self?.finishSwitch()
        }
    }

    private func finishSwitch() {
        switching = false
        if pendingReload {
            pendingReload = false
            reloadForCurrentAccount()
        }
    }

    /// 用给定账号的存储新建 WebView、回填 cookie、装回容器并重新加载首页
    private func installFresh(for account: Account?, completion: @escaping () -> Void) {
        let newWeb = makeWebView(for: account)
        restoreCookies(account?.cookies ?? [], into: newWeb.configuration.websiteDataStore) { [weak self] in
            guard let self = self else { return }
            self.webView = newWeb
            self.activeAccountID = account?.id
            self.usage = nil
            self.status = ""
            self.loadHome(reloadCache: true)
            completion()
        }
    }

    /// 账号被删除时释放它占用的内存数据存储
    func forgetAccount(_ id: UUID) {
        stores.removeValue(forKey: id)
    }

    func snapshotCurrent(completion: @escaping () -> Void) {
        // 同步取当前 WebView：切号时调用方拿到的仍是旧账号那一个，cookie 不会写错账号
        let view = webView
        // 当前 WebView 必须确实属于 currentID 这个账号（例如刚添加首个账号时 currentID 已指向新账号，
        // 但容器里还是访客 WebView，此时不能把访客 cookie 存进新账号）
        guard let id = store.currentID, activeAccountID == id, view.url != nil else {
            completion()
            return
        }
        collectCookies(from: view.configuration.websiteDataStore) { [weak self] records in
            guard let self = self else {
                completion()
                return
            }
            self.store.mutate(id: id) { account in
                account.cookies = records
            }
            completion()
        }
    }

    private func restoreCookies(_ records: [CookieRecord], into store: WKWebsiteDataStore, completion: @escaping () -> Void) {
        let cookieStore = store.httpCookieStore
        let group = DispatchGroup()
        for record in records {
            guard let cookie = record.httpCookie else { continue }
            group.enter()
            cookieStore.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) { completion() }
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

    func clearWebCache() {
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache]
        // 每个账号的独立存储都清，避免只清了当前账号
        var targets = Array(stores.values)
        targets.append(webView.configuration.websiteDataStore)
        targets.append(guestStore)
        let group = DispatchGroup()
        for target in targets {
            group.enter()
            target.removeData(ofTypes: types, modifiedSince: .distantPast) { group.leave() }
        }
        group.notify(queue: .main) { [weak self] in
            self?.status = "已清理网页缓存（登录态保留）"
        }
    }

    func setReplay(_ on: Bool) {
        replayEnabled = on
        UserDefaults.standard.set(on, forKey: "museReplay")
        let lit = on ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetReplay && window.__museSetReplay(\(lit))", completionHandler: nil)
    }

    func setPaused(_ on: Bool) {
        paused = on
        UserDefaults.standard.set(on, forKey: "musePaused")
        let lit = on ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetPaused && window.__museSetPaused(\(lit))", completionHandler: nil)
        status = on ? "已暂停" : "已恢复"
    }

    func replayUsage() {
        // 页面没加载完/加载失败时 evaluate 会静默返回 nil，这里直接给出明确提示
        guard webView.url != nil, !switching, !isLoading else {
            status = "页面还没准备好"
            return
        }
        if paused {
            status = "已暂停：先取消「暂停注入与用量刷新」再读取"
            return
        }
        webView.evaluateJavaScript("window.__museScanNow ? window.__museScanNow() : false") { [weak self] result, _ in
            guard let self = self else { return }
            if let found = result as? Bool, found {
                self.status = "已从当前页面读取用量"
                return
            }
            self.webView.evaluateJavaScript("window.__museReplayUsage ? window.__museReplayUsage() : 'no-script'") { [weak self] result, error in
                guard let self = self else { return }
                if error != nil {
                    self.status = "页面还没准备好"
                    return
                }
                let state = (result as? String) ?? "no-script"
                switch state {
                case "sent":
                    self.status = "已发送刷新请求，稍等片刻看结果"
                case "throttled":
                    self.status = "10 分钟内已刷新过，稍后再试"
                case "typing":
                    self.status = "正在输入，稍后再试"
                case "paused":
                    self.status = "已暂停：先取消「暂停注入与用量刷新」再读取"
                case "no-script":
                    self.status = "页面还没准备好"
                default:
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
            guard let self = self, self.replayEnabled, !self.paused, !self.switching else { return }
            self.webView.evaluateJavaScript("window.__museReplayUsage && window.__museReplayUsage()", completionHandler: nil)
        }
        RunLoop.main.add(timer, forMode: .common)
        replayTimer = timer
    }

    private func loadUsageHistory() {
        guard let data = try? Data(contentsOf: usageFile),
              let points = try? JSONDecoder().decode([UsagePoint].self, from: data) else { return }
        // 历史是跨账号混着记的，只用于留档，不在启动时拿来占位（否则可能显示成别的账号的用量）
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
}

// MARK: - WKScriptMessageHandler

extension BrowserController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        // 切号重建期间，旧页面残留的消息一律丢弃，绝不写进新账号/当前账号
        guard !switching, message.webView === webView else { return }
        let value = body["value"] as? Double
        let source = (body["source"] as? String) ?? "dom"
        let text = (body["text"] as? String) ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if type == "usage", let v = value {
                self.record(usage: v, source: source)
            } else if type == "log" {
                self.status = text
            }
        }
    }
}

// MARK: - WKNavigationDelegate

extension BrowserController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 旧 WebView 的迟到回调不能覆盖新 WebView 的状态
        guard webView === self.webView else { return }
        isLoading = false
        currentHost = webView.url?.host ?? ""
        if status.hasPrefix("加载 ") { status = "" }
        let pausedLit = paused ? "true" : "false"
        let replayLit = replayEnabled ? "true" : "false"
        webView.evaluateJavaScript("window.__museSetPaused && window.__museSetPaused(\(pausedLit))", completionHandler: nil)
        webView.evaluateJavaScript("window.__museSetReplay && window.__museSetReplay(\(replayLit))", completionHandler: nil)
        let selectJS = textSelectEnabled
            ? "window.__museEnableTextSelect && window.__museEnableTextSelect()"
            : "window.__museDisableTextSelect && window.__museDisableTextSelect()"
        webView.evaluateJavaScript(selectJS, completionHandler: nil)
        snapshotCurrent {}
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        isLoading = false
        handle(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        isLoading = false
        handle(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView, !switching else { return }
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
