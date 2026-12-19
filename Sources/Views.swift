import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

struct ContentView: View {
    var body: some View {
        TabView {
            BrowserTab()
                .tabItem { Label("浏览", systemImage: "safari") }
            AccountsTab()
                .tabItem { Label("账号", systemImage: "person.2") }
            SettingsTab()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WebViewHost {
        let host = WebViewHost()
        host.attach(webView)
        return host
    }

    func updateUIView(_ uiView: WebViewHost, context: Context) {
        uiView.attach(webView)
    }
}

/// 承载当前 WKWebView；切号重建 WebView 时把旧的换下来、新的装上去
final class WebViewHost: UIView {
    private weak var current: WKWebView?

    func attach(_ wv: WKWebView) {
        guard current !== wv else { return }
        current?.removeFromSuperview()
        wv.frame = bounds
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(wv)
        current = wv
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        current?.frame = bounds
    }
}

// MARK: - 浏览

struct BrowserTab: View {
    private enum ActiveSheet: Identifiable {
        case text
        case switcher
        var id: Int {
            switch self {
            case .text: return 0
            case .switcher: return 1
            }
        }
    }

    @ObservedObject var browser = BrowserController.shared
    @ObservedObject var store = AccountStore.shared

    @State private var showFilePicker = false
    @State private var activeSheet: ActiveSheet?
    @State private var textDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.homeURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyState
            } else {
                ZStack(alignment: .top) {
                    WebViewContainer(webView: browser.webView)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if browser.isLoading {
                        ProgressView()
                            .padding(8)
                            .background(Color(UIColor.systemBackground).opacity(0.85))
                            .cornerRadius(8)
                            .padding(.top, 8)
                    }
                }
            }
            Divider()
            bottomBar
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear { browser.ensureStarted() }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                handleFiles(urls)
            case .failure(let error):
                browser.status = "选择失败：\(error.localizedDescription)"
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .text:
                textSheet
            case .switcher:
                AccountSwitcher()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { activeSheet = .switcher } label: {
                HStack(spacing: 6) {
                    Text(store.currentAccount?.emoji ?? "👤").font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.currentAccount?.name ?? "未选择账号")
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(browser.status.isEmpty
                             ? (browser.currentHost.isEmpty ? "—" : browser.currentHost)
                             : browser.status)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            UsageRing(percent: browser.usage)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Text("还没设置站点").font(.headline)
            Text("在「设置」里填站点地址（https:// 开头），App 只加载这一个站点。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            toolButton("文件", "folder") { showFilePicker = true }
            toolButton("文本", "text.cursor") { activeSheet = .text }
            toolButton(browser.paused ? "继续" : "暂停", browser.paused ? "play.fill" : "pause.fill") {
                browser.setPaused(!browser.paused)
            }
            toolButton("用量", "arrow.clockwise") { browser.replayUsage() }
            toolButton("刷新", "safari") { browser.reload() }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private func toolButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 16))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private var textSheet: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 8) {
                Text("把这段文字填进页面里的文本框（聊天框 / 输入框）")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                TextEditor(text: $textDraft)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    .frame(minHeight: 160)
            }
            .padding(12)
            .navigationTitle("带入文本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { activeSheet = nil }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("填入") {
                        let text = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            browser.inject(files: [.plainText(text)])
                        }
                        activeSheet = nil
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func handleFiles(_ urls: [URL]) {
        var files: [InjectedFile] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            if data.count > 20 * 1024 * 1024 {
                browser.status = "\(url.lastPathComponent) 超过 20MB，已跳过"
                continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(InjectedFile(name: url.lastPathComponent, mime: mime, data: data))
        }
        if !files.isEmpty {
            browser.inject(files: files)
        }
    }
}

// MARK: - 切换账号

struct AccountSwitcher: View {
    @Environment(\.presentationMode) private var presentationMode
    @ObservedObject var browser = BrowserController.shared
    @ObservedObject var store = AccountStore.shared

    var body: some View {
        NavigationView {
            List {
                if store.accounts.isEmpty {
                    Text("还没有账号，去「账号」页添加").foregroundColor(.secondary)
                }
                ForEach(store.accounts) { account in
                    Button {
                        browser.switchTo(account)
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Text(account.emoji).font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.name).foregroundColor(.primary)
                                Text("cookie \(account.cookies.count) 条")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if store.currentID == account.id {
                                Image(systemName: "checkmark").foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("切换账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 账号页

struct AccountsTab: View {
    @ObservedObject var store = AccountStore.shared
    @ObservedObject var browser = BrowserController.shared

    private enum ActiveSheet: Identifiable {
        case add
        case edit(Account)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let account): return account.id.uuidString
            }
        }
    }

    @State private var activeSheet: ActiveSheet?

    var body: some View {
        NavigationView {
            List {
                if store.accounts.isEmpty {
                    Text("点右上角 + 添加账号。这里只保存名字、头像和该账号的 cookie 快照，不保存密码。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                ForEach(store.accounts) { account in
                    HStack(spacing: 10) {
                        Text(account.emoji).font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                            Text("cookie \(account.cookies.count) 条 · \(dateText(account.createdAt))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            if !account.note.isEmpty {
                                Text(account.note)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if store.currentID == account.id {
                            Text("当前").font(.caption).foregroundColor(.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { browser.switchTo(account) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            let wasCurrent = (store.currentID == account.id)
                            browser.forgetAccount(account.id)
                            store.remove(account)
                            if wasCurrent {
                                browser.reloadForCurrentAccount()
                            }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            activeSheet = .edit(account)
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
            .navigationTitle("账号")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        activeSheet = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .add:
                    addSheet
                case .edit(let account):
                    EditAccountSheet(account: account)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var addSheet: some View {
        AddAccountSheet { account in
            activeSheet = nil
            browser.switchTo(account)
        }
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// 账号 emoji 选项：只留 6 个，点一行就选中（列表本身不自己持有 TextField 状态）
private let accountEmojiChoices = ["🙂", "😎", "🐱", "🦊", "🐼", "🚀"]

/// 添加账号弹窗：所有输入状态都挂在这个小结构里，TextField 绑定本地 @State。
/// 之前把状态放在 AccountsTab 上，每次输入一个字符都会让整个 Tab body 重算，
/// 弹窗里的 TextField / ScrollView 跟着重建，中文输入法拼音还没上屏就被打断成「断字符号」。
struct AddAccountSheet: View {
    var onAdd: (Account) -> Void
    @ObservedObject private var store = AccountStore.shared
    @State private var name = ""
    @State private var emoji = "🙂"

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("名称").font(.footnote).foregroundColor(.secondary)
                        TextField("账号名", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("头像 emoji（点一个选择）")
                            .font(.footnote).foregroundColor(.secondary)
                        TextField("emoji", text: $emoji)
                            .textFieldStyle(.roundedBorder)
                        EmojiChoiceGrid(selection: $emoji, choices: accountEmojiChoices)
                    }
                }
                .padding(16)
            }
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("添加") {
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
                        let account = store.add(name: trimmedName, emoji: trimmedEmoji.isEmpty ? "🙂" : trimmedEmoji)
                        onAdd(account)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @Environment(\.presentationMode) private var presentationMode
    private func dismiss() { presentationMode.wrappedValue.dismiss() }
}

struct EditAccountSheet: View {
    let account: Account
    @ObservedObject var store = AccountStore.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var name: String
    @State private var emoji: String
    @State private var note: String

    init(account: Account) {
        self.account = account
        _name = State(initialValue: account.name)
        _emoji = State(initialValue: account.emoji)
        _note = State(initialValue: account.note)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("名称").font(.footnote).foregroundColor(.secondary)
                        TextField("账号名", text: $name)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("头像 emoji（点一个选择）")
                            .font(.footnote).foregroundColor(.secondary)
                        TextField("emoji", text: $emoji)
                            .textFieldStyle(.roundedBorder)
                        EmojiChoiceGrid(selection: $emoji, choices: accountEmojiChoices)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注（可选）").font(.footnote).foregroundColor(.secondary)
                        TextField("备注", text: $note)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(16)
            }
            .navigationTitle("编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        var updated = account
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.name = trimmed.isEmpty ? account.name : trimmed
                        updated.emoji = trimmedEmoji.isEmpty ? "🙂" : trimmedEmoji
                        updated.note = note
                        store.update(updated)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 设置

struct SettingsTab: View {
    @ObservedObject var browser = BrowserController.shared
    @ObservedObject var store = AccountStore.shared

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("站点地址（https://…）", text: $store.homeURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("加载 / 重新加载站点") { browser.loadHome() }
                } header: {
                    Text("站点")
                } footer: {
                    Text("只加载这一个站点，注入脚本也只对它生效。地址存在本机，不上传。")
                }

                Section {
                    Toggle("允许选中 / 复制页面文本", isOn: Binding(
                        get: { browser.textSelectEnabled },
                        set: { browser.setTextSelect($0) }
                    ))
                    Toggle("自动重放请求刷新用量", isOn: Binding(
                        get: { browser.replayEnabled },
                        set: { browser.setReplay($0) }
                    ))
                    Toggle("暂停注入与用量刷新", isOn: Binding(
                        get: { browser.paused },
                        set: { browser.setPaused($0) }
                    ))
                } header: {
                    Text("注入脚本")
                } footer: {
                    Text("「自动重放」与「暂停」保持关闭即可：App 不会向站点发任何额外请求，用量只在页面自己请求时被动读取，最安全。打开「自动重放」才会每 10 分钟复用一次站点自己的 next-action 请求，可能增加风控风险。")
                }

                Section("用量") {
                    UsageBar(percent: browser.usage)
                }

                Section("数据") {
                    Text("账号 \(store.accounts.count) 个 · 当前 \(store.currentAccount?.name ?? "未选择")")
                    Text("全部数据只存在本机 Application Support（musebox.json / usage.json），没有联网上报代码。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button("清理网页缓存（保留登录态）") { browser.clearWebCache() }
                }

                Section("关于") {
                    Text("MuseBox v\(appVersion)")
                        .font(.subheadline)
                    Text("站点无关的 WebView 增强容器（默认只读，不主动发送请求）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
        }
        .navigationViewStyle(.stack)
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.5"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "9"
        return "\(short) (\(build))"
    }
}

// MARK: - 小组件

/// 头像选择器：6 个 emoji 一排 3 个，每格是独立点击区（contentShape + .plain 按钮），
/// 不再用 Form/List 行内多按钮（那种会被合并成整行、点哪个都命中最后一项）。
struct EmojiChoiceGrid: View {
    @Binding var selection: String
    let choices: [String]

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(choices, id: \.self) { choice in
                Button {
                    selection = choice
                } label: {
                    Text(choice)
                        .font(.title2)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(choice == selection ? Color.accentColor.opacity(0.28) : Color.secondary.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(choice == selection ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice)
            }
        }
    }
}

struct UsageRing: View {
    let percent: Double?

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(min(max((percent ?? 0) / 100.0, 0), 1)))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(percent.map { "\(Int($0))%" } ?? "--")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
        }
        .frame(width: 34, height: 34)
    }

    private var ringColor: Color {
        let value = percent ?? 0
        if value >= 90 { return .red }
        if value >= 70 { return .orange }
        return .green
    }
}

struct UsageBar: View {
    let percent: Double?

    var body: some View {
        let value = min(max(percent ?? 0, 0), 100)
        let tint = percent == nil ? Color.secondary : barColor(value)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本周已用")
                    .font(.subheadline)
                Spacer()
                Text(percent.map { "\(Int($0))%" } ?? "--")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(tint)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(tint)
                        .frame(width: value <= 0 ? 0 : max(6, geo.size.width * CGFloat(value) / 100))
                }
            }
            .frame(height: 8)
            if percent == nil {
                Text("还没读到用量：在网页里打开 设置 → General → Usage 后回来点底部「用量」")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func barColor(_ value: Double) -> Color {
        if value >= 90 { return .red }
        if value >= 70 { return .orange }
        return .green
    }
}
