import Foundation
import Combine

final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published private(set) var accounts: [Account] = []
    @Published var currentID: UUID?
    @Published var homeURL: String = "https://muse.ai" {
        didSet { if homeURL != oldValue { persist() } }
    }

    private struct Snapshot: Codable {
        var accounts: [Account]
        var currentID: UUID?
        var homeURL: String
    }

    private let fileURL: URL
    private var loading = false

    private init() {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("musebox.json")
        load()
    }

    var currentAccount: Account? {
        guard let id = currentID else { return nil }
        return accounts.first { $0.id == id }
    }

    // MARK: - 持久化

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        loading = true
        accounts = snap.accounts
        currentID = snap.currentID
        homeURL = snap.homeURL
        loading = false
    }

    private func persist() {
        if loading { return }
        let snap = Snapshot(accounts: accounts, currentID: currentID, homeURL: homeURL)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - 账号操作

    @discardableResult
    func add(name: String, emoji: String, note: String = "") -> Account {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = Account(name: trimmed.isEmpty ? "未命名" : trimmed,
                              emoji: emoji.isEmpty ? "🙂" : emoji,
                              note: note)
        accounts.append(account)
        if currentID == nil { currentID = account.id }
        persist()
        return account
    }

    /// 只更新名称/头像/备注，不整体替换 account（避免用列表里的旧快照覆盖已更新的 cookies）
    func update(_ account: Account) {
        mutate(id: account.id) { existing in
            existing.name = account.name
            existing.emoji = account.emoji
            existing.note = account.note
        }
    }

    /// 主线程外调用会自动切回主线程，避免在 WebKit 回调线程直接改 @Published
    func mutate(id: UUID, _ body: @escaping (inout Account) -> Void) {
        let work: () -> Void = { [weak self] in
            guard let self = self,
                  let index = self.accounts.firstIndex(where: { $0.id == id }) else { return }
            body(&self.accounts[index])
            self.persist()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func remove(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        if currentID == account.id { currentID = accounts.first?.id }
        persist()
    }

    func select(_ id: UUID?) {
        currentID = id
        persist()
    }
}
