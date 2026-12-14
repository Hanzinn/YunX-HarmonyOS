# 云析 · YunX 鸿蒙版（HarmonyOS HAP）

把 [CYQawa/YunX](https://github.com/CYQawa/YunX)（Android / Kotlin / Jetpack Compose 的网盘与视频解析下载应用）移植到 HarmonyOS 的 Stage 模型工程。

- **工程类型**：HarmonyOS NEXT HAP（Stage 模型，单 entry 模块）
- **目标 SDK**：`6.1.1(24)`（DevEco Studio 6.1.1 自带 SDK，apiVersion 24）
- **最低兼容**：`5.0.0(12)`
- **语言 / UI**：ArkTS + ArkUI 声明式
- **包名**：`com.yunx.app`
- **许可证**：AGPL-3.0（与原项目一致，见 `LICENSE`）

## 构建

工具链已按本机实际安装位置绑定（`build.bat`）：

```bat
build.bat assembleHap          :: 产出 entry/build/default/outputs/default/entry-default-unsigned.hap
build.bat clean                :: 清理
```

`build.bat` 内部使用：

```bat
set "DEVECO=D:\Program Files\Huawei\DevEco Studio"
set "JAVA_HOME=%DEVECO%\jbr"
set "DEVECO_SDK_HOME=%DEVECO%\sdk"
node "%DEVECO%\tools\hvigor\bin\hvigorw.js" assembleHap --no-daemon
```

也可以直接用 DevEco Studio 打开本目录（`File > Open`），IDE 会自动识别 hvigor 配置。

未配置签名，因此产物是 unsigned HAP。装真机前需要在 `build-profile.json5` 的 `signingConfigs` 里配置调试证书，或用 DevEco 的自动签名（`Project Structure > Signing Configs > Automatically generate signature`）。

## 目录结构

```
entry/src/main/ets
├── entryability/EntryAbility.ets      UIAbility 入口
├── common/
│   ├── Log.ets                        hilog 封装
│   └── SettingsStore.ets              preferences：设置项 / 各平台 Cookie
├── model/
│   ├── Platform.ets                   SharePlatform 枚举、ParsedShare、平台名与图标
│   └── ShareModels.ets                ShareFile / ShareDetail / DownloadEntry
├── network/
│   ├── HttpClient.ets                 @ohos.net.http 封装（统一 UA/Referer/Cookie 注入点）
│   └── ShareLinkParser.ets            分享链接 → 平台 + shareId + 提取码
├── download/DownloadEngine.ets        Range 分片并发 + 断点续传 + 任务持久化
├── platform/                          各平台协议实现（一个平台一个文件）
│   ├── NetdiskApi.ets                 网盘 / 视频解析接口契约
│   ├── PlatformRegistry.ets           平台 → 实现分发
│   └── video/VideoRegistry.ets        视频解析器注册
├── view/                              解析页 / 下载页 / 设置页 / 登录页
└── pages/Index.ets                    Tabs 主框架
```

## 从 Android 到鸿蒙的映射

| Android 端 | 鸿蒙端 | 说明 |
| --- | --- | --- |
| OkHttp + Interceptor | `@ohos.net.http`（`network/HttpClient.ets`） | 请求头、Cookie、Referer 由各平台实现显式注入；没有拦截器链 |
| Room + DAO | `preferences` 存 JSON（`SettingsStore` / `DownloadEngine`） | 任务表与账号 Cookie 都落在应用私有沙箱 |
| Jetpack Compose | ArkUI 声明式组件 | `MainScreen` 的底部三 Tab 结构保留 |
| WebView + CookieManager | `Web` 组件 + `WebCookieManager.fetchCookie` | 平台登录页内嵌，登录后抓 Cookie |
| DownloadManager + ChunkDownloader | `DownloadEngine`（`requestInStream` + `fileIo` 偏移写） | 固定分片规划、超时重试、暂停续传 |
| ClipboardManager | `pasteboard` | 复制分享链接后回应用自动提示 |
| gopeed 内核 / 磁力链 | 未移植 | 鸿蒙端没有对应原生内核，本版本不支持 BT/磁力 |
| 后台 Service + 前台通知 | 未移植（预留 `KEEP_BACKGROUND_RUNNING`） | 目前下载在前台运行；后台连续任务需接 `backgroundTaskManager` |

## 移植状态

详见 `docs/移植说明.md`。功能裁剪与已知缺口也记录在该文件里，包括：转存链路、视频签名（抖音 `a_bogus` / 小红书 `x-s`）、B 站 DASH 合轨、导出到公共下载目录等。

## 赞助支持

本软件基于 AGPL-3.0 协议完全免费开源。如果项目对你有所帮助，欢迎通过爱发电自愿赞助支持日常适配与维护：

- 爱发电主页：https://afdian.com/a/hanx591

## 免责声明

本项目仅为原 Android 应用的平台移植，不提供任何网盘账号或破解能力；解析结果受各平台接口策略变化影响，可能随时失效。请遵守各平台服务条款，勿用于侵犯版权的内容分发。
