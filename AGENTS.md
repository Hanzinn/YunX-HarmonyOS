# 云析 YunX 鸿蒙版 · 开发与发布规范 (AGENTS.md)

> **文档定位**：本仓库是 [CYQawa/YunX](https://github.com/CYQawa/YunX)（Android / Kotlin / Jetpack Compose）到 HarmonyOS 的移植工程。
> 本文档是本项目的**唯一协作基准**：任何 AI 智能体（DeepSeek Harness / Codex / Claude Code / Cursor / Copilot 等）或人类协作者，在动手改代码、构建、提交、发布之前**必须先完整读完本文档**。
> **同步要求（2026-12-04 起变更）**：**默认只在本地修改与构建，不推送 GitHub、不发 Release。**
> 只有用户明确说出「上传 / 推送 / 发布 / 发版到 GitHub」这类指令时，才执行 §2 的「提交 + 推送 + 发布 Release」三件套。
> 其余情况：改代码 → `build.bat assembleHap` 通过 → 更新本文档变更日志 → 停手汇报，等用户验收后再决定是否上传。

---

## 目录

1. [冻结事实清单](#0-冻结事实清单)
2. [构建与产物](#1-构建与产物)
3. [GitHub 同步与 Releases（仅在被要求时执行）](#2-github-同步与-releases仅在被要求时执行)
4. [代码结构与约定](#3-代码结构与约定)
5. [移植边界与已知缺口](#4-移植边界与已知缺口)
6. [协作红线](#5-协作红线)
7. [变更日志](#6-变更日志)

---

## 0. 冻结事实清单

> 以下为工程硬约束，**未经用户明确同意严禁修改**（改包名会导致已安装用户无法覆盖升级；改 SDK 版本会导致编译或装机失败）。

| 项目 | 锁定值 | 位置 |
| :--- | :--- | :--- |
| 应用包名 | `com.yunx.app` | `AppScope/app.json5` |
| 应用名称 | `云析` | `AppScope/resources/base/element/string.json`（`app_name`） |
| 版本号 | `versionName 1.0.29` / `versionCode 1000029` | `AppScope/app.json5` |
| 工程类型 | HarmonyOS NEXT HAP，Stage 模型，单 `entry` 模块 | `build-profile.json5` |
| targetSdkVersion | `6.1.1(24)` | `build-profile.json5` |
| compatibleSdkVersion | `5.0.0(12)` | `build-profile.json5` |
| runtimeOS | `HarmonyOS` | `build-profile.json5` |
| 主分支 | `master` | 远程 `origin` |
| 许可证 | AGPL-3.0（与上游一致，**不得更换**） | `LICENSE` |
| 上游项目 | `CYQawa/YunX` | README |

- **禁止变更包名**；如需实验性修改，必须另建分支并在 README 中注明。
- **禁止删除 `LICENSE` 或改写版权头**：每个 `.ets` 文件头部的 `Copyright (C) 2026 CYQawa (AGPL-3.0)` 注释为上游许可要求，新增文件沿用同一格式。

---

## 1. 构建与产物

### 1.1 工具链

```bat
:: 工程根目录执行
build.bat assembleHap   :: 编译 HAP
build.bat clean         :: 清理构建缓存
```

`build.bat` 内部绑定本机工具链（不要写死到其它路径）：

```bat
set "DEVECO=D:\Program Files\Huawei\DevEco Studio"
set "JAVA_HOME=%DEVECO%\jbr"
set "DEVECO_SDK_HOME=%DEVECO%\sdk"
node "%DEVECO%\tools\hvigor\bin\hvigorw.js" assembleHap --no-daemon
```

也可用 DevEco Studio 直接 `File > Open` 本目录构建。

### 1.2 产物路径

| 产物 | 路径 |
| :--- | :--- |
| 未签名 HAP | `entry/build/default/outputs/default/entry-default-unsigned.hap` |
| 签名 HAP（配置签名后） | `entry/build/default/outputs/default/entry-default-signed.hap` |

### 1.3 硬性规则

- **严禁把 HAP 复制到桌面 / 下载目录 / 仓库外任何位置**（沿用用户既有规定）。需要安装包时统一从 `entry/build/.../outputs/` 或 `release/` 取。
- 当前 `build-profile.json5` 的 `signingConfigs` 为空 → 产出为 **unsigned HAP**，可以直接下载但不能直接装真机。
- 需要可安装包时，在 DevEco 中 `Project Structure > Signing Configs > Automatically generate signature` 生成调试签名，或导入 AGC 发布证书（`.p12` + `.p7b` + `.cer`，profile 的 `bundle-name` 必须为 `com.yunx.app`），签名配置写回 `build-profile.json5` 后重新 `build.bat assembleHap`。
- `**/build` 已被 `.gitignore` 忽略，**构建中间物绝不入库**；只有 `release/` 下的安装包入库（见 §2.3）。

---

## 2. GitHub 同步与 Releases（**仅在被要求时执行**）

> ⚠️ **默认不推送。** 本节的提交 / 打 tag / 建 Release / 上传 HAP 全部属于**用户显式要求才做**的操作。
> 用户没说「上传」就只在本地改代码并编译验证，**不要 `git push`、不要 `git tag`、不要建 Release**。
> 需要本地留痕时只做 `git commit`（不 push）即可。

### 2.1 远程与提交

- **远程仓库**：`https://github.com/Hanzinn/YunX-HarmonyOS.git`
- **主分支**：`master`

仅在用户要求上传时执行：

```bash
git add .
git commit -m "feat(scope): 中文改动描述与影响范围 (vX.Y.Z)"
git push origin master
```

提交信息风格（与本账号其它车机项目保持一致）：

| 前缀 | 用途 |
| :--- | :--- |
| `feat(scope):` | 新功能 / 新平台接入 |
| `fix(scope):` | 缺陷修复 |
| `docs:` | 文档、注释 |
| `refactor(scope):` | 结构调整、无行为变化 |
| `release:` | 版本号提升与发版提交 |

`scope` 取值示例：`platform` / `video` / `download` / `ui` / `net` / `settings` / `docs` / `release`。

### 2.2 版本号与 tag

发版时三处必须同步，缺一视为发版失败：

1. `AppScope/app.json5`：`versionName`（展示版本，如 `1.0.1`）与 `versionCode`（整数，**只增不减**，规则 `major*1000000 + minor*1000 + patch`）；
2. `oh-package.json5`：`version`；
3. Git tag：`v<versionName>`（如 `v1.0.1`），与 Release 标题一致。

### 2.3 安装包入库

构建完成后，把本次安装包复制到 `release/` 并按版本命名，随代码一起提交：

```
release/YunX-HarmonyOS-v1.0.0-unsigned.hap
release/YunX-HarmonyOS-v1.0.0-signed.hap   （有签名时）
```

规则：

- **只保留最近的两个版本**，更早的从 `release/` 删除（历史包在 GitHub Releases 里仍可下载，仓库不留垃圾）。
- 文件名必须带版本号与签名状态；不要用 `entry-default-unsigned.hap` 这类无版本名提交。
- 校验信息（SHA-256、字节数）写进该次 Release 说明，便于用户核对。

### 2.4 发布 GitHub Release

每个版本都要建 Release（tag + 附件 HAP），让用户不克隆仓库也能直接下载安装包。

本机可用凭据（Git Credential Manager 已保存），发布脚本从凭据管理器取 token，**任何情况下不得把 token 写入仓库、日志或提交信息**：

```powershell
# 1) 取 token（Git Credential Manager）
$env:GIT_TERMINAL_PROMPT = '0'
$cred = "protocol=https`nhost=github.com`n`n" | git credential fill
$token = ($cred | Where-Object { $_ -like 'password=*' }) -replace '^password=', ''

$owner = 'Hanzinn'; $repo = 'YunX-HarmonyOS'; $tag = 'v1.0.0'
$headers = @{ Authorization = "Bearer $token"; 'User-Agent' = 'yunx-release'; Accept = 'application/vnd.github+json' }

# 2) 建 Release（已存在则先删/改，避免重复）
$body = @{ tag_name = $tag; name = "云析 HarmonyOS $tag"; target_commitish = 'master';
           body = "<发版说明>"; draft = $false; prerelease = $false } | ConvertTo-Json
$release = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$owner/$repo/releases" `
  -Headers $headers -ContentType 'application/json' -Body $body

# 3) 上传附件（用系统自带 curl.exe，二进制直传；勿用 HttpClient/Invoke-WebRequest，本机实测会挂起）
$name = 'YunX-HarmonyOS-v1.0.0-unsigned.hap'
$file = (Resolve-Path "release/$name").Path
curl.exe -sS --max-time 300 -X POST `
  -H "Authorization: Bearer $token" -H 'User-Agent: yunx-release' `
  -H 'Content-Type: application/octet-stream' `
  --data-binary "@$file" `
  "https://uploads.github.com/repos/$owner/$repo/releases/$($release.id)/assets?name=$name"
```

> 实测坑位（2026-12-02）：`System.Net.Http.HttpClient` + `MultipartFormDataContent` 上传 2MB HAP 时会永久挂起（无超时、无报错），改用 `curl.exe --data-binary` 秒级完成。上传成功返回 JSON 里 `state` 必须为 `uploaded`。

发布要点：

- `api.github.com` 匿名请求会被限流（返回 403），**必须带 token**；
- 附件地址走 `uploads.github.com`，方法为 `POST`，同名附件会冲突，重传前先删除旧 asset；
- Release 说明模板：版本亮点 → 产物清单（文件名 + SHA-256 + 大小）→ 安装说明（签名状态）→ 已知问题。

### 2.5 发版检查清单

- [ ] `build.bat assembleHap` 编译通过（无新增 ArkTS 报错）
- [ ] 版本号三处已同步（`app.json5` / `oh-package.json5` / tag）
- [ ] `release/` 已放入本次 HAP，旧版本已清理
- [ ] `AGENTS.md` 变更日志已追加本次条目
- [ ] `git push origin master` 成功
- [ ] GitHub Release 已建，HAP 已作为 asset 上传，SHA-256 已写入说明
- [ ] 仓库页面可正常看到源码与 `release/` 目录

---

## 3. 代码结构与约定

### 3.1 目录职责

| 路径 | 职责 | 禁止事项 |
| :--- | :--- | :--- |
| `entryability/EntryAbility.ets` | UIAbility 入口、窗口与日志初始化 | 不写业务逻辑 |
| `common/` | 日志 `Log.ets`、设置与 Cookie 存储 `SettingsStore.ets`、系统栏 | 不放平台协议 |
| `model/` | `SharePlatform` / `ShareFile` / `ShareDetail` / `DownloadEntry` 等纯数据模型 | 不 import UI |
| `network/` | `HttpClient.ets`（统一 UA / Referer / Cookie 注入点）、`ShareLinkParser.ets` | 平台实现不得直接调 `@ohos.net.http` |
| `download/` | `DownloadEngine.ets`：Range 分片并发、断点续传、任务持久化 | 不依赖具体平台 |
| `platform/` | 一个网盘一个 `*ApiImpl.ets`，实现 `NetdiskApi` 契约；`PlatformRegistry` 负责分发 | UI 不得直接 import 具体实现类 |
| `platform/video/` | 一个视频站一个 `*Parser.ets`，实现 `VideoParser`；`VideoRegistry` 分发 | 同上 |
| `view/` | 解析 / 下载 / 设置 / 登录四个视图 | 不放网络协议细节 |
| `pages/Index.ets` | Tabs 主框架 | 只做装配 |

### 3.2 接入新平台的步骤

网盘：

1. 新建 `platform/XxxApiImpl.ets`，实现 `NetdiskApi` 的 `platform / loginUrl / cookieDomain / checkLogin / resolveShare / listDir / getDownloadUrl`；
2. 在 `PlatformRegistry.apiFor` 与 `allPlatforms` 登记；
3. 在 `model/Platform.ets` 补枚举值与展示名/图标映射；
4. 放 `resources/base/media/logo_xxx.png`，并在 `main_pages`/视图中引用；
5. 在 `docs/移植说明.md` 的平台状态表补一行，写清「实现了什么 / 省略了什么 / 已知限制」。

视频站：新建 `platform/video/XxxParser.ets` 实现 `VideoParser`，注册到 `VideoRegistry`，其余同上。

### 3.3 ArkTS / ArkUI 约定

- 使用 **ArkTS 静态类型**：不用 `any`/`unknown`，JSON 响应一律定义 `interface` 后用 `JSON.parse(x) as SomeResp`，字段按需设 `?` 可选。
- **⚠️ 禁止把「构建 UI 的闭包」当参数传给 `@Builder`**（本项目踩过两次坑）：
  ```ts
  // ❌ 错误：sectionContent(title, body) 里 Column() { body() }
  // ArkTS 的 @Builder 不支持这种"内容回调"，多次调用会共用同一个闭包，
  // 结果每一组都把全部行渲染一遍（设置页整块内容重复两遍）。
  this.sectionContent('外观', () => { this.themeRow() })
  this.sectionContent('下载', () => { this.concurrencyRow() })   // ← 会渲染成两组都是全部内容

  // ✅ 正确：每组写一个独立 @Builder，内容直接内联
  this.appearanceSection()
  this.downloadSection()
  ```
  传**回调**（`onClick` / `onTap` / `onToggle`）是安全的，只有「用它来生成子组件」不行。
- 状态管理以现有代码为准：`@State / @Prop / @Link / @StorageLink`，可变业务数据放 `@Component` 的 `@State`，**不要用 `@Builder` 直接渲染会异步刷新的数据**（按值传参不刷新）。
- 资源与常量：颜色/字符串优先走 `resources/base/element/*.json`；协议常量集中在各 `*ApiImpl.ets` 顶部常量类中。
- **字号只用 `common/Type.ets` 的六级**：`Type.display(22)` 页面主标题 / `Type.title(20)` 二级页标题 / `Type.head(16)` 卡片主标题与平台名 / `Type.body(15)` 列表项主文字 / `Type.sub(13)` 次要信息 / `Type.cap(11)` 辅助标签。**禁止再写 `.fontSize(14)` 这类零散数字**（图标尺寸除外）。
- **同一个组件只能挂一个 `bindSheet`**：多个弹窗要靠一个 `sheetBuilder()` 内部 `if/else` 分流，连续写两次 `bindSheet` 后者会覆盖前者。
- 页面跳转、弹窗、Toast 统一走系统 `router` / `promptAction`，不自造全局单例 UI 控制器。
- 注释与文档语言：**中文**；函数级注释说明「做什么 / 为什么这样对齐 Android 端」。

### 3.4 日志、安全与隐私

- 统一用 `Log.ets`（`Log.info/warn/error/err`），**禁止 `console.log`**；
- 打印 Cookie / token / 直链签名参数前必须脱敏（只保留前 4~6 位 + 长度）；
- 用户 Cookie、账号、下载任务只落应用私有沙箱（`SettingsStore`），**严禁硬编码任何账号凭据、Cookie、token 或签名密钥**；
- 提交前自查：`git diff` 里不得出现真实 Cookie / `__puus` / `BDUSS` / `authorToken` 等敏感串。

---

## 4. 移植边界与已知缺口

完整逐项说明见 [`docs/移植说明.md`](docs/移植说明.md)，以下是发版说明与排查时必须知道的关键结论。

### 4.1 未移植（上游有、本工程无）

- **BT / 磁力链**：gopeed 内核为 Android JNI，鸿蒙无对应原生内核；
- **后台连续下载 + 前台通知**：仅预留 `KEEP_BACKGROUND_RUNNING` 权限，下载目前在前台运行；
- **各平台账号密码/短信登录、上传、转存后的目录管理、配额查询**：多数平台只实现了「匿名解析 + 取直链」；
- **HLS（m3u8）下载**：`DownloadEngine` 只做 Range 分片，不解析 m3u8。

### 4.2 待真机验证

- 全部 UI 交互（内嵌登录、Cookie 抓取、下载进度、断点续传）**尚未在真机跑通**，仅有编译与静态审查；
- 抖音解析缺 `a_bogus` 签名、小红书缺 `x-s`；B 站 DASH 未做音视频合轨。

### 4.3 平台差异陷阱（改代码前必读）

- **`JSON.parse` 后的 `as` 断言不做运行时类型转换**：123 的 `FileId` / `Size` 是数字，`115` 的 `fc` / `s` 可能是字符串。所有响应字段必须过 `text()` / `num()` 兜底，禁止直接对断言结果调 `.trim()` / `.split()`——1.0.0 的 `undefined is not callable` 就是这么来的（详见 `docs/移植说明.md` §10）。
- **登录态不等于 Cookie**：123 与迅雷的令牌在 `localStorage`，139 的令牌跨两个域，见 `docs/移植说明.md` §9 与 `common/LoginProfiles.ets`；不要再用「抓到 Cookie 就算登录」的判定。
- **`pwdId` 是不透明串**：123 / 蓝奏 / 迅雷 / 115 / 光鸭把「提取码 / 分享者 UID / 分享链接」编码进 `pwdId`（形如 `a|b`）。UI 只能原样透传，**不得解析或重组**。
- **夸克 / UC 的 `fids_token` 存在类静态缓存**里（`shareId|fid`），必须先调过 `resolveShare` / `listDir` 才能取链。
- **HTTP 层没有拦截器**：UA / Referer / Cookie / 平台签名头必须在每个平台实现里显式写入，改 `HttpClient` 默认头会影响所有平台。

---

## 5. 协作红线

1. **先读代码再动手**：不得凭外部 AI 推论或旧记忆直接改协议实现；改动前先核对 `docs/移植说明.md` 与对应 `*ApiImpl.ets` 中的注释证据。
2. **不得盲从**：任何「应该这样改」的建议都要能落到代码/抓包/文档证据上，无证据先加探测日志而不是改主流程。
3. **不得擅自改包名、改许可证、删上游版权头**。
4. **不得提交构建中间物**（`**/build`、`oh_modules`、`.hvigor`、`local.properties`）。
5. **不得提交任何真实凭据**（Cookie / token / 私钥 / 证书密码）。
6. **默认不上传**：改完代码编译通过、更新本文档变更日志即可，**不要 `git push` / `git tag` / 建 Release**；只有用户明确要求「上传」时才执行 §2（含 §2.5 清单逐条过）。
7. **改动必须留痕**：`AGENTS.md` 变更日志 + `docs/移植说明.md` 状态表同步更新。

---

## 6. 变更日志

| 版本 | 日期 | 类型 | 变更内容 |
| :--- | :--- | :--- | :--- |
| v1.0.0 | 2026-12-02 | release | 首版移植上传：10 个网盘（夸克 / UC / 123 / 百度 / 迅雷 / 115 / 139 / 光鸭 / 蓝奏 / 蓝奏优享）+ 7 个视频平台（抖音 / B 站 / 小红书 / 快手 / AcFun / 微博 / Pixiv）分享链接解析，Range 分片并发下载引擎；建立本协作规范与 Releases 发版流程 |
| v1.0.1 | 2026-12-02 | fix | 真机反馈修复：123 点「打开」目录抛 `undefined is not callable`（`FileId` 为数字未转字符串）、网盘登录「假成功」（改用桌面 UA + DOM Storage + 按平台读取 Cookie/localStorage 令牌 + `checkLogin` 校验）、剪贴板缺 `READ_PASTEBOARD` 权限、重启后下载任务方法丢失、图集文件名互相覆盖、视频整段文案被当 URL；补 123/百度/139 直链下载头 |
| v1.0.2 | 2026-12-02 | fix | 下载核心：`create()` 预塞占位分片导致永远只发一条整包请求、取链不回 size 导致「0B / 未知大小」、`pause()` 不销毁在途请求导致暂停无效；改用空分片规划 + 列表 size 兜底 + `destroy()` 中断 + 未知大小按字节显示。布局：状态栏高度改为首帧前同步测量（`applyAvoidAreas`），顶栏固定 statusBar+44、内容上边距 12；底栏完全对齐 PrefaceAuto（56 高 / 92% 宽 / 圆角 28 / 距底 `max(16, nav+8)`），三页底部留白统一走 `contentBottomPad()` |
| v1.0.3 | 2026-12-02 | fix | 下载 0B 的第二层根因：分片从 `requestInStream` + `dataReceive` 改为 `request()` + `ARRAY_BUFFER` 整块取回再落盘（真机上流式回调不触发、请求也不返回，导致永远 0B 且暂停无反应）；每次请求都有明确 `HTTP xxx` 错误；暂停时任何非 DONE 状态一律落 PAUSED；百度 dlink 的 `http://` 升级为 `https://` |
| v1.0.4 | 2026-12-02 | fix | 写盘偏移语义修正：`writeSync` 的 `offset` 是「文件指针 + offset」而非绝对偏移，单流回退路径复用 fd 会写错位；两条路径统一改 `fs.lseek(fd, 绝对位置)` + 顺序写 |
| v1.0.5 | 2026-12-02 | feat | 新增调试日志：`common/DebugLog.ets` 800 条环形缓冲（`Log.*` 双写 hilog + 内存），`pages/DebugLogPage.ets` 设置 → 关于 → 调试日志（每秒刷新、按级别着色、清空、导出 txt 到用户自选目录）；`DownloadEngine` 记录新建/开始/规划/探测/每个分片（bytes 区间 / HTTP 码 / 字节数 / 主机）/暂停/结束，`HttpClient` 记录 4xx/5xx |
| v1.0.6 | 2026-12-02 | fix | 真机日志确认「6 个分片请求全部发出但无一回包」（netstack 内挂起）：首轮改用 `resumeFrom` + `maxLimit` 的官方分段参数、失败回退手动 `Range`；强制 `usingProtocol: HTTP1_1`；超时收紧到 10s/25s 并记录 `cost`；日志页新增「复制」到剪贴板 |
| v1.0.7 | 2026-12-02 | fix | 日志出现 `Transferred a partial file`（2300018）证明 **CDN 忽略 Range、回 200 整包**，被本地 `maxLimit` 截断；改为「分片批次失败自动降级单连接整包」（≤100MB），2300018 立即触发降级不再空转重试，删除实测不可用的 `resumeFrom`，单连接 `maxLimit` 取整包大小、读超时 60s，默认并发 8→4，`plan()` 写回 `chunkSize` |
| v1.0.8 | 2026-12-02 | fix | 降级时旧 worker 未退出（日志里「策略=single 但 bytes 还是旧区间」）：引入 `rt.generation` 代次取消 + 销毁在途句柄；请求加 180s 总死线（netstack readTimeout 会被滴流续命，曾挂 10 分钟）；百度取链后不再立即删转存文件；百度直链头补 `Referer` / `Accept-Encoding: identity`；下载卡片新增「直链」按钮便于浏览器对照验证 |
| v1.0.9 | 2026-12-02 | feat | 浏览器能下、App 卡死后，新增**请求头变体自动探测**：任务首次开始用 1KB Range 依次试 `default` / `browser-ua` / `no-cookie` / `browser-ua-no-cookie` / `no-referer` 五套头（每套 10s 死线），结果逐条落日志并持久化选中变体；`MAX_RETRY` 4→2、单连接死线 180s→90s |
| v1.0.10 | 2026-12-02 | feat | 用户确认浏览器打开的就是**同一条 dlink**，问题锁定 netstack：探测升级为「协议 × 头」二维（`h1-default` / `h2-default` / `h2-browser-ua` / `h2-browser-full` / `h1-browser-full` / `h2-no-cookie`），探测出的 `useHttp2` 持久化并按之发下载请求，日志行尾加 `proto=h1/h2` |
| v1.0.11 | 2026-12-02 | fix | **0B 的最终答案：百度限速 ~82KB/s**（日志 `分片 2 HTTP 206 bytes=2097152 cost=25557ms`）。4 并发平分带宽 → 2MB 分片需 100s，必然撞 30s 读超时。改：默认并发 1、分片 2MB→1MB、读超时 30s→120s、单连接死线按大小估算（≥3min，上限 30min）、日志追加 `KB/s` |
| v1.0.12 | 2026-12-02 | fix | 真机已能下载（首片 2MB 成功、80KB/s、暂停后断点保留 2MB），剩「掉线白等 25s」：偏好键 `chunk_size` → `chunk_size_v2`（默认 1MB，避开历史 2MB 值），`MAX_RETRY` 2→3 |
| v1.0.13 | 2026-12-02 | fix | 夸克 761MB 下不了：`fetchChunk` 用「文件总大小 > 100MB 就流式」做分支，导致大文件全走本机不回包的 `requestInStream`。改为**先看 `rangeSupported`**：支持 Range 一律用缓冲式按分片取（与文件大小无关），只有「不支持 Range 且 > 100MB」才流式 |
| v1.0.14 | 2026-12-02 | fix | 暂停/进度不刷新：`ForEach` 的 key 只有 `task.id`，ArkUI 按 key 复用子节点，字段变化不重建（Compose 会自动重组、ArkUI V1 不会）。key 改为 `${id}_${status}_${downloaded}`；设置页「分片大小」现在对已暂停任务点「继续」时按新值重排并保留已完成前缀；视图初值 8/2 → 1/1 与存储一致，并补一行生效说明 |
| v1.0.15 | 2026-12-02 | fix | 下载页交互：删除改弹「二次确认」防误触（几百 MB 重下代价高）；「直链」调试按钮从卡片移除（确认 netstack 可用后不再需要）；QUEUED 状态也显示「继续」；「重试/继续」用主色实心、删除用危险色，层级更清晰 |
| v1.0.16 | 2026-12-02 | feat | 全 App 界面与交互：下载卡片**恢复「直链」按钮**（用户要求保留，方便浏览器下载）；解析页文件列表点「下载」**直接开始下载**（原需再去下载页手动点开始）；解析页输入卡片、下载卡片、设置页内容区统一加入场动画（淡入 + 轻微上浮） |
| v1.0.17 | 2026-12-02 | feat | **全面视觉重做**：下载页去 emoji 改用 sys.symbol 矢量图标（状态徽章 30×30 + 16px 图标），直链/删除改图标按钮；解析页文件图标 emoji → SymbolGlyph（图片/视频/音频/压缩包/安装包/文档各配矢量图标），文件夹用 folder_fill；登录横幅 🔐 → lock_fill；平台芯片去掉登录小绿点，字号统一；文件列表返回键改为 chevron_left 图标 |
| v1.0.18 | 2026-12-02 | feat | **信息架构重组**：新增「我的」Tab 替代设置 Tab——网盘平台/视频平台分组展示已登录数量、点平台行直接弹半屏登录；设置/关于/调试日志改为三个二级页（router.push）；解析页顶栏去渐变去 APP 图标、链接+平台识别信息合并到输入卡片、状态提示改顶部浮动条（不再插卡片推挤布局）；下载页暂停改图标按钮放直链左侧；设置页新增外观切换（浅色/深色/跟随系统占位） |
| v1.0.19 | 2026-12-02 | fix | 真机反馈九项：①暂停/继续改图标（pause/play，主色）；②状态提示从顶部移到**底部悬浮**（不遮挡内容、不推挤布局）；③解析按钮 `layoutWeight(1)` 拉长；④「xxx网盘·提取码」并入文件卡片头部（与路径同行）；⑤下载页顶栏去渐变、任务按 **进行中/已完成/失败** 三组分开；⑥我的页两个账号分组**默认折叠**（点标题展开）；⑦设置/关于/调试日志字号 14→15、图标 17→19、行高加大；⑧设置页合并「通用」到「下载」去掉重复分组；⑨底栏 92%→76%（只有 3 个 Tab） |
| v1.0.20 | 2026-12-02 | fix | 四项反馈：①设置页**删除「视频平台」分组**（与「我的」页重复），只留 外观/下载/通用；②「我的」页网盘+视频**合并到同一张卡片**（中间分隔线，两组各自可折叠）；③首页状态提示**改用 toast**（`@Watch('onStatusChange')`），彻底移除悬浮条与 Stack 包裹；④文件卡片头部改为**网盘名称做主标题**（15px 粗体，比文件名大），分享标题+目录做副标题，不再挤「· 提取码」 |
| v1.0.21 | 2026-12-02 | fix | **设置页内容重复两遍的根因**：`sectionContent(title, body)` 把「构建 UI 的闭包」传给 `@Builder`，ArkTS 不支持这种内容回调，多次调用共用同一闭包 → 每组都渲染全部行。改为 `appearanceSection()` / `downloadSection()` / `generalSection()` 三个独立 builder，内容各自内联；并写进 AGENTS.md §3.3 作为红线 |
| v1.0.22 | 2026-12-02 | feat | ①解析结果改 **bindSheet 弹窗**（不再往页面插卡片），网盘名 16px 粗体与文件夹标题 13px 副标题**分两行**；关掉弹窗后页面留一行「查看」入口可重开；同一组件只挂一个 bindSheet，登录/文件弹窗靠 `sheetBuilder()` 内部分流。②「我的」页重做：**账号中心卡片**（标题 + 说明 + 右侧「管理」按钮 + 两条统计行带细进度条），点管理进新二级页 `pages/AccountsPage` 看完整列表。③新增 `common/Type.ets` **六级字号体系**（22/20/16/15/13/11），全 App 统一替换，消除 9~19 之间的零散字号 |
| v1.0.23 | 2026-12-02 | feat | 全应用视觉与交互美化：①接通真实**浅色/深色/跟随系统**主题切换（持久化至 `SettingsStore` 并同步系统栏）；②统一卡片描边/微阴影与二级页顶栏（`DebugLogPage` 去渐变改统一返回栏）；③底栏选中态柔和胶囊底色与字号对齐 `Type.cap`；④解析页新增顶部已完成跳转胶囊、实时平台识别标签、登录提示横幅渲染、视频卡片矢量图标化与网盘登录态标识；⑤下载页新增分类筛选胶囊（全部/进行中/已完成/失败）、空态跳转按钮与状态标签；⑥「我的」页彩色图标徽章；⑦账号管理页新增**视频平台 Cookie 编辑弹窗**；⑧关于页支持复制原项目/鸿蒙仓库链接 |
| v1.0.24 | 2026-12-02 | feat | 补齐核心未移植功能：①新增 `HlsDownloader.ets`（支持 m3u8 主/子播放列表、AES-128 解密与暂停续传，直接救活 AcFun）；②新增 `BackgroundKeepAlive.ets`（`DATA_TRANSFER` 后台长时任务保活）；③新增 `GitHubApiImpl.ets`（支持仓库/Releases/源码ZIP/直链/用户主页解析）；④新增 `BookmarkStore.ets` 与解析历史/书签弹窗；⑤新增 `DouyinWebSheet.ets`（抖音纯 HTTP 受限时自动切 ArkWeb 过 JS 挑战提取）；⑥下载页新增已完成文件**媒体预览**（图片/视频）与**导出到公共下载目录**；⑦设置页开放 HTTP 代理配置 |
| v1.0.25 | 2026-12-02 | feat | 新增**个人云盘管理**：定义 `PersonalDriveApi.ets` 与 `PersonalDriveRegistry.ets`，为夸克 / UC / 百度 / 123 云盘 / 迅雷实现个人目录浏览、容量配额查询、直链下载、新建文件夹、重命名与删除；新增 `pages/CloudDrivePage.ets`（支持平台切换、搜索、面包屑导航与内嵌登录），并在「我的」页新增「个人云盘」入口 |
| v1.0.26 | 2026-12-02 | fix | 真机反馈五项交互与视觉精调：①「我的」页账号中心增加图标徽章、缩小统计行字号并收紧卡片高度；②解析结果弹窗改为半屏（`SheetSize.MEDIUM`），`showClose: false` 去掉系统重复关闭键，放大网盘标题与目录路径字号并拉开间距、缩小文件行图标与字号；③解析后固定显示「查看」入口条且移除首页右上角「xx 已完成」；④解析完成及弹窗关闭时自动 `clearFocus()` 去掉光标防止输入法重新弹出；⑤底栏取消常驻胶囊底色，恢复沉浸光感点击扩散光晕动效 |
| v1.0.27 | 2026-12-02 | feat | 对照文析助手（`z7786/wenxi` v2.4.5+245）补齐功能与修复缺口：①新增**阿里云盘**（`AliyunApiImpl.ets`）、**天翼云盘**（`TianyiApiImpl.ets`）、**城通网盘**（`CtfileApiImpl.ets`）三大分享解析平台；②账号管理页网盘行新增「退出」按钮，支持清除已登录凭据；③设置页新增 **GitHub 下载加速**（直连 / `ghfast` / `gh-proxy`），`GitHubApiImpl` 自动应用加速前缀 |
| v1.0.28 | 2026-12-04 | fix | ①**协作规则变更**：默认不再 push / 打 tag / 发 Release，只有用户明确要求「上传」才执行（§2、§5.6 已改）。②补 3 个缺失图标：`logo_aliyun.png` / `logo_tianyi.png` / `logo_ctfile.png`（此前阿里 / 天翼 / 城通落 `platformLogo` 的 `default` 分支显示成 APP 图标）。③首页平台芯片缩小（图标 18→14、字号 sub→cap、内距 10/12→8/10、圆角 16→12）。④**登录态抓取三处根因**：迅雷 `localStorage` 键名写死 `credentials_Xp6pAdwyJv9sQuoN`（网页换 clientId 即失效）→ 改为按前缀扫描全部键；`readScriptValue` 在 `JSON.parse` 失败时把令牌清空（迅雷存的是明文 token）→ 改为保留原串；139 `checkLogin` 要求 `Os_SSo_Sid` **且** `RMKEY`（RMKEY 常缺失）→ 改为有 `authorization` 或 `Os_SSo_Sid` 即通过。⑤登录弹窗新增「仍然保存（跳过校验）」：平台 `checkLogin` 多数要发网络请求，偶发超时/403 不再让用户白登录一次；并新增 Cookie 键名诊断日志（只记名不记值） |
| v1.0.29 | 2026-12-04 | feat | 相比 v1.0.28 更新：①新增小飞机盘、微云、联通沃盘、PikPak 与 WebDAV 及对应图标；②修复 139 登录态、123 个人云盘 404、迅雷取直链与自建分享问题；③接入抖音 ArkWeb 网页辅助解析（过滤过场动画）并修复应用内视频播放 URI 问题；④默认下载目录改为系统公共 `Download/com.yunx.app`（支持「自定义」），默认 8 并发/512KB 分片并补齐后台保活与剪贴板回前台自动检测；⑤账号中心合并为单行进度条并加粗。注：部分网盘及视频平台暂未测试，待完善 |

---

## 附：常用命令速查

```bash
# 日常（默认）：只编译验证，不推送
build.bat assembleHap

# 可选：本地留痕（不 push）
git add . && git commit -m "fix(net): 修正 xxx"

# ——— 以下仅在用户明确要求「上传」时执行 ———
git push origin master
git tag v1.0.1 && git push origin v1.0.1
# 取 GitHub token（仅用于本地发版，禁止外泄）
"protocol=https`nhost=github.com`n`n" | git credential fill
```
