# MuseBox — 对 MuseLauncher 的重写（站点无关的 WebView 增强容器）

一句话：把"写死某个站点、脚本乱注入、cookie 全共用"的临时工具，改成一个**站点可配置、默认只读、数据全本地**的干净容器。

## 先看原件：两个 IPA 的差别

| | A `MuseLauncher-unsigned.ipa` | B `MuseLauncher-unsigned(1).ipa` |
| --- | --- | --- |
| 版本 | 1.2 (Build 3) | **1.8 (Build 9)** |
| 大小 | 505 KB | 483 KB |
| 主二进制 | 811 KB | 959 KB |
| 最低系统 | 16.0 | 15.0 |
| entitlements | `application-groups` | **无（空）** |
| ShareExtension | 有（190 KB） | **已删除** |
| 文件带入 / 注入上传框 | 有 | **已删除** |
| URL scheme / 文档类型 / 文件共享 | 有 | 无（UIFileSharingEnabled 仍在） |
| 用量探测 | 180 s 刷新，无防打字打断，响应上限 2 MB | 600 s，**打字时不刷新**（延迟 30 s 补），上限 600 KB，路径白名单 `/usage|subscription|quota|billing` |
| 新增能力 | — | **暂停/恢复**（连 `<video>/<audio>` 一起暂停）、**解除文本选中限制**（CSS + 捕获阶段拦 `selectstart/contextmenu`）、编辑当前账号 |

结论：B 是后续版本，砍掉了分享扩展/文件带入那条线，把重心放在用量监控的稳定性和阅读体验上。两个包都是明文 Swift、无 URL/IP/第三方库，**都不是病毒**；B 更干净（连 app group 都没有了）。

---

## MuseBox 改了什么

原件的问题不在"能不能跑"，在于几个设计取舍会随时间变成坑。逐条对应：

| # | 原件做法 | MuseBox | 为什么 |
| --- | --- | --- | --- |
| 1 | 站点写死在代码里 | 「设置」里填站点 URL，持久化在本机 | 换站不用重编；也顺带证明注入脚本不绑定任何域名 |
| 2 | 所有账号共用一个 `WKWebsiteDataStore` | 每个账号存 **cookie 快照**（`getAllCookies` → 存 JSON），切号时存档→清空→回填→清 localStorage/sessionStorage→刷新 | 16.6 上没有按账号隔离的持久化 store，这是最省事又真的能隔离登录态的路子 |
| 3 | 用量刷新 10 分钟/3 分钟塞进页面定时器 | 默认**只被动读**（不重放）；重放做成开关，频率 10 分钟一次（与 v1.8 一致），打字中延后到下一轮；最短间隔在页面脚本里节流 | 重放的是站点自己的 `next-action` 请求，属于以你的身份发请求，默认关闭更稳 |
| 4 | 重放逻辑和数据抓取混在一个 `fetch` hook 里，异常直接吞 | hook 只挂链不替换返回值；同源校验 + 路径白名单 + `content-length` 600 KB 上限 + `.catch` 兜底；重放用 `rawFetch` 避免自我递归 | 一个 `try` 挂了整页 fetch 跟着挂的写法很危险 |
| 5 | 直接改写 `Event.prototype.preventDefault` 全局劫持 | 只做 CSS 覆盖 + 捕获阶段 `stopPropagation`，**不动原型链** | 改原型会让页面上别的 `preventDefault` 调用失效，是"修一个坏十个" |
| 6 | 账号信息（名字/头像/可能有凭据）明文放 UserDefaults + app group | 只存 `musebox.json`（名字/emoji/cookie），**不存密码**；不用 app group | app group 在 TrollStore + ad-hoc 签名下大概率不生效，分享扩展写不进去；干脆不依赖它 |
| 7 | 分享扩展写共享目录再读回来 | 改成 App 内「文件带入」：`fileImporter` 选文件（≤20 MB）+ 文本框带入；`DataTransfer` 注入 `input[type=file]`，没有上传框时回退 textarea | 功能等价，但不需要扩展和 app group |
| 8 | 脚本全塞在 `documentEnd` | 文本选中在 `documentStart`，业务桥在 `documentEnd`，都 `forMainFrameOnly` | 早注入的样式不会闪一下再被站点样式盖掉 |
| 9 | 无错误提示，注入失败静默 | 注入返回值走 `{ok, mode, count}`，状态栏直接显示「已填入上传框 · 2 个文件」「页面里没找到上传框」 | 失败要看得见 |
| 10 | 无用量历史 | 每次采集写入 `usage.json`（上限 2000 条），设置页画最近 24 次条形图，右上角圆环显示当前值 | 本来就只是为了看额度，不留历史等于白抓 |
| 11 | 无限定时刷新 | 再加一道：`paused` 状态、`document.hidden`、打字中（3 s 内有过 input 或焦点在输入框）都不扫 | 减少无谓的 DOM 扫描与重放 |
| 12 | 无权限清单意识 | entitlements 为空字典；全工程 0 处 `URLSession`，只有 WKWebView 走站点自己的域名 | 让静态扫描一眼能过 |

## 和原版 v1.8 的功能对照

| 原版 v1.8 功能 | MuseBox | 说明 |
| --- | --- | --- |
| 多账号切换（cookie 快照） | 有 | `switchTo`：存档当前 cookie → 清空 → 回填目标 cookie → 清 localStorage/sessionStorage → 刷新 |
| 账号编辑 | 有 | 账号页左滑「编辑」：名称 / emoji / 备注 |
| 页面用量读取 | 有 | 同源 fetch 响应 + DOM 文案双通道，右上角圆环 + 状态栏 |
| 自动刷新用量（600 s） | 有，默认关 | 设置里打开「自动重放请求刷新用量」，10 分钟一次，打字中延后 |
| 暂停 / 恢复（含暂停 media） | 有 | 底栏「暂停」，同时停掉扫描、重放和页面里的 `<video>/<audio>` |
| 解除文本选中限制 | 有 | documentStart 注入 CSS + 捕获阶段拦 `selectstart/contextmenu`，不动 `Event.prototype` |
| 文件 / 文本带入 | 有（原版 v1.8 已删分享扩展） | App 内 `fileImporter`（≤20 MB）+ 文本框，`DataTransfer` 注入 `input[type=file]` |
| iOS 16.6 运行 | 目标最低 iOS 15.0 | 未在真机实测（本机无法编译），只用 iOS 15 及更早的公开 API |

## 结构

```
MuseBox/
├── Sources/
│   ├── Models.swift             # Account / CookieRecord / UsagePoint / InjectedFile
│   ├── AccountStore.swift       # 账号 + cookie 快照 + homeURL 持久化（musebox.json）
│   ├── InjectJS.swift           # 两段注入脚本（原样可读，无混淆）
│   ├── BrowserController.swift  # WKWebView、cookie 快照/回填、注入调用、用量记录
│   ├── Views.swift              # 浏览 / 账号 / 设置 三页 + 用量环、条形图
│   └── App.swift
├── entitlements/TrollStore.entitlements   # 空字典
├── scripts/build_ipa.sh
├── .github/workflows/build-ipa.yml
└── Resources/Assets.xcassets
```

## 注入脚本速览

两段都在 `InjectJS.swift` 里，纯明文：

1. **文本选中**（`documentStart`）：注入一条 `*{-webkit-user-select:text!important}` 样式，捕获阶段拦 `selectstart/contextmenu`。
2. **页面桥**（`documentEnd`）：
   - `window.fetch` 挂钩：同源 + 路径/方法白名单才检查响应，抓 `"percentUsed"\s*:\s*(\d+)`，命中就 `webkit.messageHandlers.muse.postMessage({type:'usage', value, source})`
   - DOM 兜底：`已用 xx%` / `xx% used` 之类文案
   - `__museInject(items)`：文件走 base64 → `DataTransfer` → `input.files`，文本走 textarea/contenteditable
   - `__museReplayUsage()`：只在 `replayEnabled` 时由原生层调用，15 s 节流
   - `__museSetPaused(on)` / `__museSetReplay(on)`：开关

## 出包

Windows 本机没有 iOS SDK，**编不了**（没有 Xcode / swiftc），走 GitHub Actions 免费 macOS 机器：

**方式一：网页上传（不用装 Git）**
1. GitHub 新建仓库（Public 即可）→ `Add file` → `Upload files`
2. 把 MuseBox 文件夹里的 `Sources`、`Resources`、`entitlements`、`scripts`、`.github`、`project.yml` 整个拖进去（`.github` 是隐藏目录，必须拖进去，否则没有 workflow）
3. Actions → `build-ipa` → `Run workflow`
4. 等 2–4 分钟 → 点进最新一次运行 → 底部 `Artifacts` 下载 `MuseBox-ipa.zip` → 解压得 `MuseBox.ipa` → 传手机用 TrollStore 装

**方式二：命令行推送**
```bash
git init && git add -A && git commit -m "init"
git branch -M main
git remote add origin git@github.com:<你的账号>/MuseBox.git
git push -u origin main
```

**方式三：有 Mac**
```bash
cd MuseBox && ./scripts/build_ipa.sh
```

图标：`Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` 是从原版 IPA 的 `Assets.car` 解出来的 1024×1024 官方 M 图标（6 段 LZFSE 中取前 3 段 1024×341 纵拼）。

装完三步：
1. 进「设置」填站点地址（`https://` 开头）→ 保存
2. 进「账号」点 `+` 建一个账号 → 自动成为当前账号
3. 回「浏览」在页面里正常登录；切到别的账号时 cookie 会存到那个账号名下

## 已知限制

- 16.6 上无法给每个账号分配独立持久 store，切号靠 cookie 快照 + 清 `localStorage`；站点若把会话存在 IndexedDB 里，切号会掉登录（可在「设置」里看到 cookie 条数，为 0 就是没抓到）
- 用量抓取依赖站点响应里出现 `percentUsed` 或页面文案，站点改版就失效，不会崩但没数
- 没做后台保活：App 不进前台就不跑脚本，属有意取舍（本机有自动锁屏，后台计时器会被挂起）
- `InjectedFile` 走 base64，20 MB 文件会让 JS 字符串到约 27 MB，超大文件不建议带入
