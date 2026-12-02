/*
 * YunX (云析) 鸿蒙版 - 账号管理（二级页）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 从「我的 → 账号中心 → 管理」进入。
 * 网盘平台 / 视频平台 两个分组，各自列出全部平台，点行直接登录。
 */

import { promptAction, router } from '@kit.ArkUI';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { VideoPlatform, videoPlatformDisplayName } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { SettingsStore } from '../common/SettingsStore';
import { LoginSheet } from '../view/LoginSheet';

@Entry
@Component
struct AccountsPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @State cookieVersion: number = 0;
  @State showLogin: boolean = false;
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 20 }) {
          this.netdiskGroup()
          this.videoGroup()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 32 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .bindSheet(this.showLogin, this.loginSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark)
    })
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 6 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(18)
            .fontColor([AppTheme.textPrimary(this.isDark)])
        }
        .width(32)
        .height(32)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          router.back();
        })
        Text('账号管理')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(48)
      .padding({ left: 8, right: 16 })
    }
    .width('100%')
  }

  @Builder
  loginSheetBuilder() {
    LoginSheet({
      platform: this.loginPlatform,
      onSaved: (cookie: string) => {
        SettingsStore.get().setCookie(this.loginPlatform, cookie);
        this.cookieVersion++;
        // 通知「我的」页刷新登录计数
        const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
        AppStorage.setOrCreate('accountVersion', v);
        this.showLogin = false;
        promptAction.showToast({ message: `${platformDisplayName(this.loginPlatform)}登录成功` });
      },
      onClose: () => {
        this.showLogin = false;
      }
    })
  }

  // ---------- 网盘平台 ----------

  @Builder
  netdiskGroup() {
    Column({ space: 8 }) {
      Row() {
        Text('网盘平台')
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Text(`${this.loggedNetdiskCount()} / ${PlatformRegistry.allPlatforms().length} 已登录`)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      Column() {
        ForEach(PlatformRegistry.allPlatforms(), (p: SharePlatform, index: number) => {
          Row({ space: 12 }) {
            Image(platformLogo(p))
              .width(30)
              .height(30)
              .borderRadius(8)
            Text(platformDisplayName(p))
              .fontSize(Type.body)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Text(SettingsStore.get().getCookie(p).length > 0 ? '已登录' : '未登录')
              .fontSize(Type.cap)
              .fontColor(SettingsStore.get().getCookie(p).length > 0
                ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([AppTheme.textSecondary(this.isDark)])
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick(() => {
            this.loginPlatform = p;
            this.showLogin = true;
          })

          if (index < PlatformRegistry.allPlatforms().length - 1) {
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 56 })
          }
        }, (p: SharePlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
      .backgroundColor(AppTheme.cardBg(this.isDark))
      .borderRadius(14)
      .clip(true)
    }
    .width('100%')
  }

  // ---------- 视频平台 ----------

  @Builder
  videoGroup() {
    Column({ space: 8 }) {
      Row() {
        Text('视频平台')
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .layoutWeight(1)
        Text(`${this.loggedVideoCount()} / ${this.videoPlatforms().length} 已设置`)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      Column() {
        ForEach(this.videoPlatforms(), (p: VideoPlatform, index: number) => {
          Row({ space: 12 }) {
            Image(this.videoIcon(p))
              .width(30)
              .height(30)
              .borderRadius(8)
            Text(videoPlatformDisplayName(p))
              .fontSize(Type.body)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .layoutWeight(1)
            Text(SettingsStore.get().getVideoCookie(p).length > 0 ? '已设置' : '未设置')
              .fontSize(Type.cap)
              .fontColor(SettingsStore.get().getVideoCookie(p).length > 0
                ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })

          if (index < this.videoPlatforms().length - 1) {
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 56 })
          }
        }, (p: VideoPlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
      .backgroundColor(AppTheme.cardBg(this.isDark))
      .borderRadius(14)
      .clip(true)
    }
    .width('100%')
  }

  // ---------- 数据 ----------

  private loggedNetdiskCount(): number {
    let n = 0;
    const all = PlatformRegistry.allPlatforms();
    for (let i = 0; i < all.length; i++) {
      if (SettingsStore.get().getCookie(all[i]).length > 0) {
        n++;
      }
    }
    return n;
  }

  private loggedVideoCount(): number {
    let n = 0;
    const list = this.videoPlatforms();
    for (let i = 0; i < list.length; i++) {
      if (SettingsStore.get().getVideoCookie(list[i]).length > 0) {
        n++;
      }
    }
    return n;
  }

  private videoPlatforms(): VideoPlatform[] {
    return [
      VideoPlatform.BILIBILI,
      VideoPlatform.XHS,
      VideoPlatform.PIXIV,
      VideoPlatform.DOUYIN,
      VideoPlatform.KUAISHOU,
      VideoPlatform.WEIBO,
      VideoPlatform.ACFUN
    ];
  }

  private videoIcon(p: VideoPlatform): Resource {
    switch (p) {
      case VideoPlatform.BILIBILI:
        return $r('app.media.logo_bilibili');
      case VideoPlatform.XHS:
        return $r('app.media.logo_xhs');
      case VideoPlatform.PIXIV:
        return $r('app.media.logo_pixiv');
      case VideoPlatform.DOUYIN:
        return $r('app.media.logo_douyin');
      case VideoPlatform.KUAISHOU:
        return $r('app.media.logo_kuaishou');
      case VideoPlatform.WEIBO:
        return $r('app.media.logo_weibo');
      case VideoPlatform.ACFUN:
        return $r('app.media.logo_acfun');
      default:
        return $r('app.media.app_icon');
    }
  }
}
