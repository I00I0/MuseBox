# MuseBox

MuseBox 是一个面向 iOS 的独立 WebView 增强容器应用：在原生壳里运行 [muse.ai](https://muse.ai)，并补齐移动端浏览器不方便做的几件事——多账号切换、用量显示、文件/文本带入、暂停与文本选择解锁。

- 最低系统：iOS 15.0（iPhone / iPad）
- 技术栈：SwiftUI + WKWebView
- 无第三方依赖、无分析 SDK、无联网上报
- 安装方式：未签名 IPA，通过 TrollStore（巨魔）安装

---

## 功能

### 多账号管理
- 账号列表保存在本机，每个账号独立保存一份 cookie 快照，并使用独立的网页数据存储（切换账号时重建 WebView），localStorage / IndexedDB / 缓存互不串号
- 切换账号时自动完成：存档当前 cookie → 清空站点数据 → 回填目标账号 cookie → 清 `localStorage` / `sessionStorage` → 刷新页面
- 支持新建、编辑（名称 / emoji / 备注）、删除、左滑操作
- 不保存账号密码，登录凭据只以 cookie 形式留在本机

### 用量显示
- 从同源网络响应中识别用量百分比（`percentUsed` 等字段），页面文案（「已用 xx%」）作为兜底
- 右上角圆环实时显示当前用量，≥70% 橙色、≥90% 红色
- 设置页用一条进度条显示当前用量百分比，顶部显示具体数值
- 每次变化仍写入本机 `usage.json` 作为历史记录
- 「设置 → 自动重放请求刷新用量」默认关闭；开启后按 10 分钟间隔复用站点自己的请求刷新一次，输入过程中自动延后

### 内容带入
- **文件**：通过系统文件选择器选取文件（单个 ≤ 20 MB，可多选），注入到页面的上传控件
- **文本**：打开文本面板输入/粘贴内容，一键填入当前页面的输入框或聊天框

### 阅读与操作体验
- **解除文本选中限制**：允许长按选中、复制页面文本，不劫持页面事件原型，并定期清理页面内联的 `oncontextmenu` / `onselectstart`
- **暂停 / 恢复**：一键停止脚本的用量采集与自动刷新，暂停页面内 `<video>` / `<audio>` 与 CSS 动画
- **自动恢复**：网页内容进程被系统回收或回到前台发现白屏时自动重新加载
- **清理网页缓存**：只清磁盘/内存/离线缓存，保留登录态与本地存储
- **站点可配置**：站点地址在设置页填写并持久化，默认 `https://muse.ai` 亦可改为其他地址
- 底部工具栏：文件 · 文本 · 暂停/继续 · 用量 · 刷新

---

## 界面

应用分为三个标签页：

| 标签 | 内容 |
| --- | --- |
| 浏览 | 顶部当前账号 + 状态栏 + 用量圆环；中间网页；底部五个快捷按钮 |
| 账号 | 账号列表（左侧 emoji、名称、cookie 条数、创建时间、备注），右上角 `+` 添加 |
| 设置 | 站点地址、注入脚本开关（文本选中 / 自动刷新 / 暂停）、用量进度条、数据与清理缓存、关于（含版本号） |

---

## 使用

1. 首次打开，进入「设置」，填写站点地址（默认 `https://muse.ai`），点「加载 / 重新加载站点」。
2. 到「账号」页点右上角 `+` 添加一个账号，自动设为当前账号。
3. 回到「浏览」，在页面里正常登录。
4. 需要多账号时，再添加新账号并点击切换；切换时当前登录态会自动存到原账号名下。
5. 需要带入文件或文本时，用底部「文件」/「文本」按钮。
6. 想看用量时，保持页面在前台即可；右上角圆环会随页面请求自动更新。

---

## 构建

项目使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成工程，`project.yml` 为唯一配置源。

### GitHub Actions（推荐，无需 Mac）

仓库已内置 `.github/workflows/build-ipa.yml`：

1. 打开仓库 **Actions** → 选择 `build-ipa` → **Run workflow**
2. 等待 macOS runner 完成（约 2~4 分钟）
3. 在运行记录底部 **Artifacts** 下载 `MuseBox-ipa`
4. 解压得到 `MuseBox.ipa`，传到手机用 TrollStore 安装

也可以直接推送 `main` 分支触发构建。

### 本地 macOS

```bash
# 依赖：Xcode、xcodegen、ldid
brew install xcodegen
# ldid 从 https://github.com/ProcursusTeam/ldid/releases 获取

./scripts/build_ipa.sh              # 产物：out/MuseBox.ipa
./scripts/build_ipa.sh com.abc.app  # 自定义 Bundle ID
```

脚本流程：`xcodegen generate` → `xcodebuild -sdk iphoneos` 无签名构建 → 拷贝到 `Payload/` → `ldid -S` 注入 entitlements → 打包 IPA。

---

## 目录结构

```
MuseBox/
├── Sources/
│   ├── App.swift                 # 入口
│   ├── Models.swift              # Account / CookieRecord / UsagePoint / InjectedFile
│   ├── AccountStore.swift        # 账号与设置持久化（musebox.json）
│   ├── BrowserController.swift   # WKWebView 管理、cookie 快照、注入调用、用量记录
│   ├── InjectJS.swift            # 注入到页面的两段脚本
│   └── Views.swift               # 浏览 / 账号 / 设置界面与组件
├── Resources/
│   └── Assets.xcassets           # AppIcon（1024×1024）
├── entitlements/
│   └── TrollStore.entitlements   # 空字典（应用不使用任何受限权限）
├── scripts/build_ipa.sh          # macOS 本地出包脚本
├── .github/workflows/build-ipa.yml
└── project.yml                   # XcodeGen 工程定义
```

---

## 隐私与数据

| 项目 | 说明 |
| --- | --- |
| 数据存储位置 | 本机 `Application Support/musebox.json`（账号、cookie、站点地址）与 `usage.json`（用量历史） |
| 是否上传 | 否。应用内没有 `URLSession` 上报逻辑，只有 WKWebView 访问你填写的站点 |
| 系统权限 | 无。entitlements 为空字典，不申请相册、定位、通讯录等任何权限 |
| 页面脚本 | 仅对填入的站点主文档注入；网络 hook 只处理同源请求，不发跨域请求 |

---

## 已知限制

- 每个账号的数据存储是非持久的（iOS 16 及以下没有按账号持久化的公开接口）：App 重启后登录态由 cookie 快照恢复，但各账号的 localStorage / IndexedDB 会清空重来；若站点将来把登录会话放进 IndexedDB，重启后可能需要重新登录。
- 用量识别依赖站点响应中出现用量字段或页面文案，站点改版后可能暂时读不到，但不会影响正常浏览。
- 自动刷新用量默认关闭，开启后属于以当前账号身份向站点发请求，请按需使用。
- 文件带入走 base64 注入，超大文件会占用较多内存，不建议超过 20 MB。

---

## 版本

- **0.3.0 (4)** — 每个账号使用独立的内存数据存储（cookie 快照恢复），切换账号时重建 WebView，localStorage / IndexedDB / 缓存彻底隔离、互不串号；删除账号时释放对应存储。
- 0.2.1 (3) — 移除对站点无效的「网页外观」和调试用的「诊断」区块；页面加载完成后状态栏不再长期停在「加载 muse.ai」；保留回前台/进程退出自动恢复、清理网页缓存、文本选中持久化、用量读取（进度条 / XHR / 手动扫描）、文本注入兼容 React 受控输入框。
- 0.2.0 (2) — 增加回前台/进程退出自动恢复、清理网页缓存、文本选中持久化；优化用量读取与文本注入；修复重启掉登录、多账号切换串号等若干问题。
- 0.1.0 (1) — 首个版本：多账号切换、用量显示、文件/文本带入、暂停恢复、文本选中解锁、官方图标、GitHub Actions 自动出包。
