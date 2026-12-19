/*
 * YunX (云析) 鸿蒙版 - 内嵌登录页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端各 *LoginScreen 的做法：内嵌 Web 打开平台登录页，登录完成后取登录态保存。
 *
 * 与旧实现的三处关键差异（2026-12-02 真机问题修复）：
 * 1. 登录页用**桌面 UA**打开，并打开 DOM Storage：登录页都是 PC 页，移动 UA 会被
 *    引导到「下载 App」，且很多登录流程把令牌写在 localStorage 里，关着 DOM Storage
 *    就会出现「页面还没加载完就提示登录成功」的假成功。
 * 2. 登录态不只有 Cookie：123 云盘的 authorToken、迅雷的 access_token 都在 localStorage，
 *    必须跑一段 JS 取出来（见 common/LoginProfiles.ets）。
 * 3. 保存前先用平台自己的 checkLogin() 做一次真校验，校验不通过就不落库，
 *    避免存进一堆 _ga / __bid_n 之类无关 Cookie 后「显示已登录、实际全挂」。
 */

import { webview } from '@kit.ArkWeb';
import { promptAction } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { LoginProfile, LoginProfiles } from '../common/LoginProfiles';
import { SettingsStore } from '../common/SettingsStore';
import { AccountMonitor } from '../common/AccountMonitor';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { LineIcon } from '../common/LineIcon';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { PlatformRegistry } from '../platform/PlatformRegistry';

/** fetchCookie 在没有 Cookie 时抛 17100002，这个错误属于正常状态，不当失败处理 */
const ERR_NO_COOKIE: number = 17100002;
/** 自动探测的最小间隔：登录页会连续跳转，太频繁会打爆平台接口 */
const AUTO_PROBE_INTERVAL_MS: number = 4000;

/**
 * 自动探测节流时间戳，**模块级**而不是组件字段。
 *
 * 原因：登录页会随 iframe / 重定向不断触发 onPageEnd，弹窗组件被重建时
 * 实例字段会归零，导致同一秒内连发好几次探测（真机日志里出现过 200ms 连发 5 次），
 * 既刷屏又浪费请求。
 */
let lastAutoProbeAt: number = 0;

/**
 * 天翼云盘桌面登录页的窄屏适配脚本（参考文析助手 desktopLoginViewportScript）。
 *
 * 为什么需要：天翼 `/web/login.html` 是 400px 登录面板 + 超宽宣传背景的桌面页，
 * 而 LoginSheet 用桌面 UA（meta viewport 默认被 ArkWeb 关闭）打开后页面按 1280+ 布局，
 * 窄弹窗里登录面板被挤到右侧、拖动/缩放后只剩空白。文档开始时注入：
 * - viewport 固定 width=400 且允许缩放；
 * - 主页面隐藏背景/广告/导航，把 `.login-pannel` 改成普通流式居中；
 * - 登录 iframe（open.e.189.cn/api/logbox/...）也补 viewport，避免内部桌面布局被裁切。
 */
const TIANYI_VIEWPORT_SCRIPT: string =
  `(function(){` +
    `if (location.protocol !== 'https:' || window.__yunxTianyiViewport) return;` +
    `window.__yunxTianyiViewport = true;` +
    `var isTop = window.top === window;` +
    `var apply = function(){` +
      `if (!document.head) return;` +
      `var host = location.hostname, path = location.pathname;` +
      `var tianyiParent = isTop && host === 'cloud.189.cn' && path === '/web/login.html';` +
      `var tianyiFrame = !isTop && host === 'open.e.189.cn' && path.indexOf('/api/logbox/') === 0;` +
      `if (!tianyiParent && !tianyiFrame) return;` +
      `var content = 'width=400,minimum-scale=0.1,maximum-scale=8,user-scalable=yes';` +
      `var tags = Array.prototype.slice.call(document.head.querySelectorAll('meta[name="viewport"]'));` +
      `if (!tags.length) { var tag = document.createElement('meta'); tag.name = 'viewport';` +
        `document.head.appendChild(tag); tags = [tag]; }` +
      `for (var i = 0; i < tags.length; i++) {` +
        `if (tags[i].content !== content) tags[i].content = content; }` +
      `if (tianyiParent) {` +
        `document.documentElement.setAttribute('data-yunx-tianyi-login', '1');` +
        `if (!document.getElementById('yunx-tianyi-login-layout')) {` +
          `var style = document.createElement('style');` +
          `style.id = 'yunx-tianyi-login-layout';` +
          `style.textContent = 'html[data-yunx-tianyi-login] .main-contain{min-width:400px!important;width:100%!important;display:flex!important;justify-content:center!important;align-items:flex-start!important;box-sizing:border-box;margin:0!important;padding:24px 0!important}' +` +
            `'html[data-yunx-tianyi-login] .main-contain>.main-center,html[data-yunx-tianyi-login] .main-contain>.robot-bg{display:none!important}' +` +
            `'html[data-yunx-tianyi-login] .main-contain>.login-pannel{position:static!important;margin:0!important;transform:none!important;flex:none!important}' +` +
            `'html[data-yunx-tianyi-login] #J_narBar,html[data-yunx-tianyi-login] .behind-content,html[data-yunx-tianyi-login] .footer-container,html[data-yunx-tianyi-login] .ad-placeholder-blank{display:none!important}';` +
          `document.head.appendChild(style);` +
        `}` +
      `}` +
    `};` +
    `var install = function(){` +
      `if (!document.head) return;` +
      `apply();` +
      `new MutationObserver(apply).observe(document.head, {childList: true, subtree: true, attributes: true, attributeFilter: ['name', 'content']});` +
    `};` +
    `if (document.head) install(); else document.addEventListener('DOMContentLoaded', install, {once: true});` +
  `})();`;

@Component
export struct LoginSheet {
  /** 要登录哪个平台（登录页、要抓的域、取令牌脚本都由 LoginProfiles 决定） */
  @Prop platform: SharePlatform = SharePlatform.QUARK;
  onSaved: (cookie: string) => void = () => {
  };
  onClose: () => void = () => {
  };
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State statusText: string = '';
  @State statusIsError: boolean = false;
  @State busy: boolean = false;
  @State loading: boolean = false;
  @State captured: boolean = false;
  /** 平台校验失败但已抓到凭据时，允许用户跳过校验强制保存 */
  @State canForceSave: boolean = false;
  @State forceCredential: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();
  private profile: LoginProfile = new LoginProfile();
  private autoTimer: number = -1;

  aboutToAppear(): void {
    this.profile = LoginProfiles.of(this.platform);
    // 已退出登录的平台，打开登录页前先清掉 WebView 里残留的旧 Cookie / localStorage，防止自动复登原账号
    if (SettingsStore.get().getCookie(this.platform).length === 0) {
      LoginSheet.clearPlatformWebState(this.platform);
    }
    if (this.profile.url.length > 0) {
      this.autoTimer = setInterval(() => {
        if (!this.busy && !this.canForceSave) {
          this.probe(true);
        }
      }, 2500);
    }
  }

  aboutToDisappear(): void {
    if (this.autoTimer >= 0) {
      clearInterval(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  build() {
    Column() {
      this.header()
      if (this.profile.url.length === 0) {
        this.emptyNotice()
      } else {
        Stack() {
          Web({ src: this.profile.url, controller: this.controller })
            .width('100%')
            .height('100%')
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .fileAccess(true)
            .imageAccess(true)
            .onlineImageAccess(true)
            .mixedMode(MixedMode.All)
            .zoomAccess(true)
            // 桌面 UA 下 ArkWeb 默认不解析 meta viewport；天翼登录页需要它才能按 400px 窄屏布局
            .metaViewport(this.platform === SharePlatform.TIANYI)
            .javaScriptOnDocumentStart(this.loginScripts())
            .onControllerAttached(() => {
              if (SettingsStore.get().getCookie(this.platform).length === 0) {
                LoginSheet.clearPlatformWebState(this.platform);
              }
              // userAgent() 属性自 API 10 起废弃，官方要求走 controller.setCustomUserAgent
              try {
                this.controller.setCustomUserAgent(this.profile.userAgent);
              } catch (e) {
                const err = e as Error;
                Log.warn(`设置登录页 UA 失败：${err.message}`);
              }
            })
            .onPageBegin(() => {
              this.loading = true;
              if (this.statusIsError) {
                this.statusText = '';
                this.statusIsError = false;
              }
            })
            .onPageEnd(() => {
              this.loading = false;
              this.probe(true);
            })
            .onErrorReceive((event) => {
              // 仅主文档加载失败才提示，忽略子资源/埋点脚本报错
              if (event && event.request && event.request.isMainFrame()) {
                this.loading = false;
                this.statusText = '登录页加载失败，请检查网络后重试';
                this.statusIsError = true;
              }
            })
          if (this.loading) {
            LoadingProgress()
              .width(28)
              .height(28)
              .color(AppTheme.brand(this.isDark))
          }
        }
        .width('100%')
        .layoutWeight(1)
      }
      this.footer()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
  }

  /** 文档开始时注入的脚本：目前只有天翼桌面登录页需要窄屏 viewport/布局修正 */
  private loginScripts(): ScriptItem[] {
    if (this.platform !== SharePlatform.TIANYI) {
      return [];
    }
    const item: ScriptItem = {
      script: TIANYI_VIEWPORT_SCRIPT,
      scriptRules: ['*']
    };
    return [item];
  }

  @Builder
  header() {
    Column({ space: 6 }) {
      Row({ space: 10 }) {
        Image(platformLogo(this.platform))
          .width(24)
          .height(24)
          .borderRadius(6)
        Text(`登录${platformDisplayName(this.platform)}`)
          .fontSize(Type.head)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        if (this.profile.url.length > 0) {
          Button() {
            LineIcon({ name: 'refresh', iconSize: Type.body, tone: 'muted' })
          }
          .width(30)
          .height(30)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .borderRadius(9)
          .onClick(() => {
            try {
              this.controller.refresh();
            } catch (e) {
            }
          })
        }
        Button() {
          LineIcon({ name: 'close', iconSize: Type.body, tone: 'muted' })
        }
        .width(30)
        .height(30)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(9)
        .onClick(() => {
          this.onClose();
        })
      }
      .width('100%')

      if (this.profile.hint.length > 0) {
        Text(this.profile.hint)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 14, bottom: 10 })
  }

  @Builder
  emptyNotice() {
    Column({ space: 10 }) {
      Text('该平台没有网页登录入口')
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('请到设置页粘贴该平台的 access token / Cookie。')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  footer() {
    Column({ space: 8 }) {
      if (this.statusText.length > 0) {
        Text(this.statusText)
          .fontSize(Type.sub)
          .fontColor(this.statusIsError ? $r('app.color.danger') : $r('app.color.success'))
          .width('100%')
      }
      // 平台校验失败但确实抓到了凭据：允许强制保存。
      // 多数平台的 checkLogin 要发网络请求，偶发超时/403 不该让用户白登录一次。
      if (this.canForceSave) {
        Button('仍然保存（跳过校验）')
          .fontSize(Type.sub)
          .height(34)
          .width('100%')
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textPrimary(this.isDark))
          .onClick(() => {
            this.canForceSave = false;
            promptAction.showToast({ message: '已保存，若解析失败请重新登录' });
            this.onSaved(this.forceCredential);
          })
      }
      Row({ space: 10 }) {
        Text(this.captured ? '已拿到登录态，正在校验…' : '登录完成后点右侧按钮保存')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Button(this.busy ? '读取中…' : '保存登录')
          .fontSize(Type.body)
          .height(38)
          .enabled(!this.busy)
          .backgroundColor(AppTheme.buttonBg(this.isDark))
          .fontColor(Color.White)
          .borderRadius(12)
          .padding({ left: 16, right: 16 })
          .onClick(() => {
            this.probe(false);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 10, bottom: 16 })
  }

  /**
   * 读登录态并校验。
   * auto=true 表示页面跳转结束后自动探测：只在「看起来已登录且距上次探测 >4s」时执行，
   * 且不弹失败提示，避免登录过程中反复打扰。
   */
  private async probe(auto: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    if (auto) {
      const now: number = Date.now();
      if (now - lastAutoProbeAt < AUTO_PROBE_INTERVAL_MS) {
        return;
      }
      lastAutoProbeAt = now;
    }
    this.busy = true;
    this.canForceSave = false;
    this.forceCredential = '';
    this.statusText = auto ? '' : '正在读取登录态…';
    this.statusIsError = false;
    try {
      const cookie: string = await this.readCookies();
      const token: string = await this.readScriptValue();
      const credential: string = token.length > 0 ? token : cookie;
      const logged: boolean = this.looksLoggedIn(credential, cookie);
      this.captured = logged;

      // 诊断：只记 Cookie 名与值长度，不记值（值里有登录态，不能落日志）
      Log.info(`登录探测 ${platformDisplayName(this.platform)}：` +
        `cookie=[${LoginSheet.cookieSummary(cookie).join(',')}] ` +
        `令牌=${token.length > 0 ? `有(${token.length}字符)` : '无'} ` +
        `凭据=${credential.length}字符`);

      if (!logged) {
        if (!auto) {
          this.statusText = '还没有检测到登录信息，请先在网页里完成登录';
          this.statusIsError = true;
        }
        return;
      }

      const api = PlatformRegistry.apiFor(this.platform);
      let valid: boolean = true;
      if (api !== null) {
        this.statusText = '正在向平台校验登录态…';
        valid = await api.checkLogin(credential);
      }
      if (!valid) {
        this.captured = false;
        // 抓到了凭据但校验没过：多半是平台接口偶发失败（超时 / 403 / 风控），
        // 给出「仍然保存」出口，避免用户反复登录。
        this.canForceSave = true;
        this.forceCredential = credential;
        if (!auto) {
          this.statusText = '平台校验未通过（可能是网络问题），可点下方「仍然保存」';
          this.statusIsError = true;
        }
        Log.warn(`${platformDisplayName(this.platform)} 登录校验未通过，已提供强制保存入口`);
        return;
      }
      this.statusText = '登录成功';
      this.statusIsError = false;
      AccountMonitor.get().markValid(this.platform);
      promptAction.showToast({ message: `${platformDisplayName(this.platform)}登录成功` });
      this.onSaved(credential);
    } catch (e) {
      const err = e as Error;
      Log.err('读取登录态失败', err);
      if (!auto) {
        this.statusText = `读取登录态失败：${err.message}`;
        this.statusIsError = true;
      }
    } finally {
      this.busy = false;
    }
  }

  /** 按 profile 声明的域名逐个抓 Cookie，同名只保留第一个非空值 */
  private async readCookies(): Promise<string> {
    const order: string[] = [];
    const values: Map<string, string> = new Map<string, string>();
    for (let i = 0; i < this.profile.domains.length; i++) {
      const domain: string = LoginSheet.normalizeUrl(this.profile.domains[i]);
      let raw: string = '';
      try {
        raw = await webview.WebCookieManager.fetchCookie(domain);
      } catch (e) {
        const err = e as BusinessErrorLike;
        if (err.code === ERR_NO_COOKIE) {
          continue;
        }
        Log.warn(`读取 Cookie 失败 ${domain}: ${err.message}`);
        continue;
      }
      const pairs: string[] = raw.split(';');
      for (let j = 0; j < pairs.length; j++) {
        const pair: string = pairs[j].trim();
        if (pair.length === 0) {
          continue;
        }
        const eq: number = pair.indexOf('=');
        const name: string = eq > 0 ? pair.substring(0, eq).trim() : pair;
        if (!values.has(name)) {
          order.push(name);
          values.set(name, pair);
        }
      }
    }
    const out: string[] = [];
    for (let i = 0; i < order.length; i++) {
      out.push(values.get(order[i]) as string);
    }
    return out.join('; ');
  }

  /** 执行 profile 里的取令牌脚本（123 / 迅雷这类登录态不在 Cookie 里的平台） */
  private async readScriptValue(): Promise<string> {
    if (this.profile.script.length === 0) {
      return '';
    }
    let raw: string = '';
    try {
      raw = await this.controller.runJavaScript(this.profile.script);
    } catch (e) {
      const err = e as Error;
      Log.warn(`执行取令牌脚本失败：${err.message}`);
      return '';
    }
    let text: string = LoginSheet.unquote(raw);
    if (this.profile.scriptField.length > 0 && text.length > 0) {
      const trimmed: string = text.trim();
      if (trimmed.startsWith('{')) {
        // 值是 JSON（123 / 阿里）：取声明字段
        try {
          const parsed: Record<string, string> = JSON.parse(trimmed) as Record<string, string>;
          const field: string | undefined = parsed[this.profile.scriptField];
          text = field === undefined ? '' : `${field}`;
        } catch (e) {
          text = '';
        }
      }
      // 不是 JSON 说明 localStorage 里存的就是令牌明文（迅雷部分版本如此），原样使用。
      // 旧实现在这里一律 text='' ，导致迅雷「登录成功却抓不到 access_token」。
    }
    if (text.length === 0) {
      return '';
    }
    if (this.profile.scriptPrefix.length > 0) {
      return `${this.profile.scriptPrefix}${text}`;
    }
    return text;
  }

  /** 「看起来已登录」的最小判定：拿不到令牌直接 false；声明了必需 Cookie 字段就必须都有 */
  private looksLoggedIn(credential: string, cookie: string): boolean {
    if (credential.length === 0) {
      return false;
    }
    if (this.profile.cookieKeys.length === 0) {
      return true;
    }
    for (let i = 0; i < this.profile.cookieKeys.length; i++) {
      const key: string = this.profile.cookieKeys[i];
      const hitCookie: boolean = cookie.indexOf(key) >= 0;
      const hitCredential: boolean = credential.indexOf(key) >= 0;
      if (!hitCookie && !hitCredential) {
        return false;
      }
    }
    return true;
  }

  /**
   * 生成 Cookie 摘要：`名字(值长度)`。
   *
   * 只记名字和长度，不记值（值就是登录态，不能落日志）。
   * 带长度是因为「有这个名字」和「值非空」是两件事——139 真机日志里
   * `authorization` 存在但值为空，只看名字会误判成已登录。
   */
  private static cookieSummary(cookie: string): string[] {
    const out: string[] = [];
    if (cookie.length === 0) {
      return out;
    }
    const parts: string[] = cookie.split(';');
    for (let i = 0; i < parts.length; i++) {
      const pair: string = parts[i].trim();
      if (pair.length === 0) {
        continue;
      }
      const eq: number = pair.indexOf('=');
      const name: string = eq > 0 ? pair.substring(0, eq).trim() : pair;
      const valueLen: number = eq > 0 ? pair.substring(eq + 1).trim().length : 0;
      if (name.length > 0) {
        out.push(`${name}(${valueLen})`);
      }
    }
    return out;
  }

  /** 去掉 runJavaScript 返回值外面的 JSON 引号 */
  private static unquote(raw: string): string {
    let text: string = raw === undefined || raw === null ? '' : raw.trim();
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        const parsed: string = JSON.parse(text) as string;
        return parsed;
      } catch (e) {
        return text.substring(1, text.length - 1);
      }
    }
    if (text === 'null' || text === 'undefined') {
      return '';
    }
    return text;
  }

  /** fetchCookie 需要带协议的 URL；有的平台常量只写了域名 */
  private static normalizeUrl(domain: string): string {
    const text: string = domain.trim();
    if (text.length === 0) {
      return '';
    }
    if (text.indexOf('://') >= 0) {
      return text;
    }
    return `https://${text}`;
  }

  /**
   * 退出登录时彻底清理该平台在 ArkWeb 里的 Cookie 与 localStorage，
   * 避免下次打开登录页时直接复用旧会话自动登录回原账号。
   */
  static clearPlatformWebState(platform: SharePlatform): void {
    const profile: LoginProfile = LoginProfiles.of(platform);
    const urls: string[] = [];
    const addUrl = (raw: string): void => {
      const u: string = LoginSheet.normalizeUrl(raw);
      if (u.length > 0 && urls.indexOf(u) < 0) {
        urls.push(u);
      }
    };
    addUrl(profile.url);
    for (let i = 0; i < profile.domains.length; i++) {
      addUrl(profile.domains[i]);
    }
    if (platform === SharePlatform.BAIDU) {
      addUrl('https://baidu.com');
      addUrl('https://yun.baidu.com');
      addUrl('https://wappass.baidu.com');
    }

    // 所有已登录账号的凭据均保存在 SettingsStore 中，退出登录时直接清空 WebView Cookie 池，
    // 彻底避免 HttpOnly / SameSite=None / 跨子域 SSO Cookie（如百度 BDUSS_BFESS/PTOKEN）残留导致免密复登。
    try {
      webview.WebCookieManager.clearAllCookiesSync();
    } catch (_e) {
    }

    for (let i = 0; i < urls.length; i++) {
      const u: string = urls[i];
      const hostMatch: RegExpExecArray | null = /^https?:\/\/([^/:?#]+)/i.exec(u);
      const host: string = hostMatch !== null && hostMatch.length > 1 ? hostMatch[1].toLowerCase() : '';
      const origin: string = host.length > 0 ? `https://${host}` : u;

      try {
        webview.WebStorage.deleteOrigin(origin);
      } catch (_e) {
      }
    }

    try {
      webview.WebCookieManager.saveCookieAsync();
    } catch (_e) {
    }
  }
}

/** 只取 BusinessError 里的 code/message，避免 import 额外模块 */
interface BusinessErrorLike {
  code: number;
  message: string;
}
