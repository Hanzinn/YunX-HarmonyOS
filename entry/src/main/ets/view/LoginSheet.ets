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
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { PlatformRegistry } from '../platform/PlatformRegistry';

/** fetchCookie 在没有 Cookie 时抛 17100002，这个错误属于正常状态，不当失败处理 */
const ERR_NO_COOKIE: number = 17100002;
/** 自动探测的最小间隔：登录页会连续跳转，太频繁会打爆平台接口 */
const AUTO_PROBE_INTERVAL_MS: number = 4000;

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
  private controller: webview.WebviewController = new webview.WebviewController();
  private profile: LoginProfile = new LoginProfile();
  private lastProbe: number = 0;

  aboutToAppear(): void {
    this.profile = LoginProfiles.of(this.platform);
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
            .zoomAccess(false)
            .onControllerAttached(() => {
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
            })
            .onPageEnd(() => {
              this.loading = false;
              this.probe(true);
            })
            .onErrorReceive(() => {
              this.loading = false;
              this.statusText = '登录页加载失败，请检查网络后重试';
              this.statusIsError = true;
            })
          if (this.loading) {
            LoadingProgress()
              .width(28)
              .height(28)
              .color($r('app.color.brand_primary'))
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
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(Type.body)
              .fontColor([AppTheme.textSecondary(this.isDark)])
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
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(Type.body)
            .fontColor([AppTheme.textSecondary(this.isDark)])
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
    .padding({ left: 16, right: 16, top: 14, bottom: 10 })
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
      Row({ space: 10 }) {
        Text(this.captured ? '已拿到登录态，正在校验…' : '登录完成后点右侧按钮保存')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Button(this.busy ? '读取中…' : '保存登录')
          .fontSize(Type.body)
          .height(38)
          .enabled(!this.busy)
          .backgroundColor($r('app.color.brand_primary'))
          .onClick(() => {
            this.probe(false);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 16 })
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
      if (now - this.lastProbe < AUTO_PROBE_INTERVAL_MS) {
        return;
      }
      this.lastProbe = now;
    }
    this.busy = true;
    this.statusText = auto ? '' : '正在读取登录态…';
    this.statusIsError = false;
    try {
      const cookie: string = await this.readCookies();
      const token: string = await this.readScriptValue();
      const credential: string = token.length > 0 ? token : cookie;
      this.captured = credential.length > 0;

      if (!this.looksLoggedIn(credential, cookie)) {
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
        if (!auto) {
          this.statusText = '平台校验未通过：可能还没登录完成，或登录态不完整，请稍后重试';
          this.statusIsError = true;
        }
        return;
      }
      this.statusText = '登录成功';
      this.statusIsError = false;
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
      try {
        const parsed: Record<string, string> = JSON.parse(text) as Record<string, string>;
        const field: string | undefined = parsed[this.profile.scriptField];
        text = field === undefined ? '' : `${field}`;
      } catch (e) {
        text = '';
      }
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
}

/** 只取 BusinessError 里的 code/message，避免 import 额外模块 */
interface BusinessErrorLike {
  code: number;
  message: string;
}
