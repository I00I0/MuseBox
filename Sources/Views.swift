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

    func makeUIView(context: Context) -> WKWebView {
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 浏览

struct BrowserTab: View {
    @ObservedObject var browser = BrowserController.shared
    @ObservedObject var store = AccountStore.shared

    @State private var showFilePicker = false
    @State private var showTextSheet = false
    @State private var showSwitcher = false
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
        .sheet(isPresented: $showTextSheet) { textSheet }
        .sheet(isPresented: $showSwitcher) { AccountSwitcher() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { showSwitcher = true } label: {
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
            toolButton("文本", "text.cursor") { showTextSheet = true }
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
                    Button("取消") { showTextSheet = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("填入") {
                        let text = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            browser.inject(files: [.plainText(text)])
                        }
                        showTextSheet = false
                    }
                }
            }
        }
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

    @State private var showAdd = false
    @State private var newName = ""
    @State private var newEmoji = "🙂"
    @State private var editing: Account?

    private let emojiChoices = ["🙂", "😎", "🐱", "🦊", "🐼", "🚀", "🍀", "⭐️"]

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
                            store.remove(account)
                            if wasCurrent {
                                browser.reloadForCurrentAccount()
                            }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            editing = account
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
                        newName = ""
                        newEmoji = "🙂"
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAdd) { addSheet }
            .sheet(item: $editing) { account in
                EditAccountSheet(account: account)
            }
        }
        .navigationViewStyle(.stack)
    }

    private var addSheet: some View {
        NavigationView {
            Form {
                Section("名称") {
                    TextField("账号名", text: $newName)
                }
                Section("头像") {
                    TextField("emoji", text: $newEmoji)
                    HStack(spacing: 10) {
                        ForEach(emojiChoices, id: \.self) { choice in
                            Button(choice) { newEmoji = choice }.font(.title3)
                        }
                    }
                }
            }
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { showAdd = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("添加") {
                        let account = store.add(name: newName, emoji: newEmoji)
                        showAdd = false
                        browser.switchTo(account)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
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
            Form {
                Section("名称") {
                    TextField("账号名", text: $name)
                }
                Section("头像") {
                    TextField("emoji", text: $emoji)
                }
                Section("备注") {
                    TextField("备注（可选）", text: $note)
                }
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
                        updated.name = trimmed.isEmpty ? account.name : trimmed
                        updated.emoji = emoji.isEmpty ? "🙂" : emoji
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
                    Text("两个开关都保持关闭即可：不会向站点发任何额外请求，用量只在页面自己请求时被动读取，最安全。打开「自动重放」才会每 10 分钟复用一次站点自己的 next-action 请求，可能增加风控风险。")
                }

                Section("用量") {
                    UsageBar(percent: browser.usage)
                }

                Section("诊断") {
                    Text(browser.probeText.isEmpty ? "暂无诊断数据" : browser.probeText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(8)
                        .textSelection(.enabled)
                }

                Section("数据") {
                    Text("账号 \(store.accounts.count) 个 · 当前 \(store.currentAccount?.name ?? "未选择")")
                    Text("全部数据只存在本机 Application Support（musebox.json / usage.json），没有联网上报代码。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("关于") {
                    Text("MuseBox 0.1.0 · 站点无关的 WebView 增强容器（默认只读，不主动发送请求）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 小组件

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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本周已用")
                    .font(.subheadline)
                Spacer()
                Text(percent.map { "\(Int($0))%" } ?? "--")
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(barColor(value))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(barColor(value))
                        .frame(width: max(6, geo.size.width * CGFloat(value) / 100))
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
