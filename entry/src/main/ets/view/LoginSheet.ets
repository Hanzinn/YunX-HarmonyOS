/*
 * YunX (云析) 鸿蒙版 - 内嵌登录页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 对齐 Android 端各 *LoginScreen 的做法：内嵌 Web 打开平台登录页，
 * 用户登录完成后抓取 Cookie 保存。鸿蒙侧用 WebCookieManager.fetchCookie。
 */

import { webview } from '@kit.ArkWeb';
import { promptAction } from '@kit.ArkUI';
import { Log } from '../common/Log';
import { AppTheme } from '../common/SystemBar';

@Component
export struct LoginSheet {
  @Prop sheetTitle: string = '';
  @Prop loginUrl: string = '';
  @Prop cookieDomain: string = '';
  onSaved: (cookie: string) => void = () => {
  };
  onClose: () => void = () => {
  };
  @StorageProp('isDarkMode') isDark: boolean = false;
  @State cookieLength: number = 0;
  @State reading: boolean = false;
  private controller: webview.WebviewController = new webview.WebviewController();

  build() {
    Column() {
      Row() {
        Text(this.sheetTitle)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Button('关闭')
          .fontSize(14)
          .backgroundColor(Color.Transparent)
          .fontColor($r('app.color.brand_primary'))
          .onClick(() => {
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 8, top: 8, bottom: 8 })

      Web({ src: this.loginUrl, controller: this.controller })
        .width('100%')
        .layoutWeight(1)
        .onPageEnd(() => {
          this.readCookie(true);
        })
        .onErrorReceive((event) => {
          Log.warn(`登录页加载失败：${event.request.getRequestUrl()}`);
        })

      Row() {
        Text(this.cookieLength > 0 ? `已捕获 Cookie（${this.cookieLength} 字符）` : '登录完成后点右侧按钮保存')
          .fontSize(12)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Button(this.reading ? '读取中…' : '保存登录')
          .enabled(!this.reading)
          .onClick(() => {
            this.readCookie(false);
          })
      }
      .width('100%')
      .padding(16)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
  }

  /** 读取当前域的 Cookie；silent 为 true 时只在首次拿到 Cookie 时提示 */
  private async readCookie(silent: boolean): Promise<void> {
    if (this.reading) {
      return;
    }
    this.reading = true;
    try {
      const cookie = await webview.WebCookieManager.fetchCookie(this.cookieDomain);
      if (cookie.length === 0) {
        if (!silent) {
          promptAction.showToast({ message: '还没有拿到 Cookie，请先完成登录' });
        }
        return;
      }
      this.cookieLength = cookie.length;
      this.onSaved(cookie);
      if (!silent) {
        promptAction.showToast({ message: '登录信息已保存' });
      }
    } catch (e) {
      const err = e as Error;
      Log.err('读取 Cookie 失败', err);
      if (!silent) {
        promptAction.showToast({ message: `读取失败：${err.message}` });
      }
    } finally {
      this.reading = false;
    }
  }
}
