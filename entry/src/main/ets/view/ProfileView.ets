/*
 * YunX (云析) 鸿蒙版 - 我的页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 「我的」替代原设置 Tab：
 * - 顶部是账号分组：网盘平台 / 视频平台，每组显示已登录数量，点平台行直接弹半屏登录；
 * - 下方是入口列表：设置 / 关于 / 调试日志，均为二级页（router.push）。
 */

import { promptAction, router } from '@kit.ArkUI';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { VideoPlatform, videoPlatformDisplayName } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { SettingsStore } from '../common/SettingsStore';
import { LoginSheet } from './LoginSheet';

@Component
export struct ProfileView {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State cookieVersion: number = 0;
  @State showLogin: boolean = false;
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;
  @State netdiskExpanded: boolean = false;
  @State videoExpanded: boolean = false;

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 14 }) {
          this.netdiskSection()
          this.videoSection()
          this.entrySection()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: this.bottomPad() })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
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
      Row() {
        Text('我的')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 20, right: 20 })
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
        this.showLogin = false;
        promptAction.showToast({ message: `${platformDisplayName(this.loginPlatform)}登录成功` });
      },
      onClose: () => {
        this.showLogin = false;
      }
    })
  }

  // ---------- 网盘平台分组（默认折叠） ----------

  @Builder
  netdiskSection() {
    Column({ space: 0 }) {
      this.sectionHeader(
        '网盘平台',
        `${this.loggedNetdiskCount()} / ${PlatformRegistry.allPlatforms().length} 已登录`,
        this.netdiskExpanded,
        () => {
          this.netdiskExpanded = !this.netdiskExpanded;
        }
      )

      if (this.netdiskExpanded) {
        Column() {
          ForEach(PlatformRegistry.allPlatforms(), (p: SharePlatform, index: number) => {
            this.accountRow(
              platformLogo(p),
              platformDisplayName(p),
              SettingsStore.get().getCookie(p).length > 0,
              () => {
                this.loginPlatform = p;
                this.showLogin = true;
              }
            )
            if (index < PlatformRegistry.allPlatforms().length - 1) {
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 52 })
            }
          }, (p: SharePlatform) => `${p}_${this.cookieVersion}`)
        }
        .width('100%')
        .backgroundColor(AppTheme.cardBg(this.isDark))
        .borderRadius(14)
        .clip(true)
      }
    }
    .width('100%')
  }

  // ---------- 视频平台分组（默认折叠） ----------

  @Builder
  videoSection() {
    Column({ space: 0 }) {
      this.sectionHeader(
        '视频平台',
        `${this.loggedVideoCount()} / ${this.videoPlatforms().length} 已设置`,
        this.videoExpanded,
        () => {
          this.videoExpanded = !this.videoExpanded;
        }
      )

      if (this.videoExpanded) {
        Column() {
          ForEach(this.videoPlatforms(), (p: VideoPlatform, index: number) => {
            this.accountRow(
              this.videoIcon(p),
              videoPlatformDisplayName(p),
              SettingsStore.get().getVideoCookie(p).length > 0,
              () => {
                promptAction.showToast({ message: '请到「设置 → 视频平台」粘贴 Cookie' });
              }
            )
            if (index < this.videoPlatforms().length - 1) {
              Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 52 })
            }
          }, (p: VideoPlatform) => `${p}_${this.cookieVersion}`)
        }
        .width('100%')
        .backgroundColor(AppTheme.cardBg(this.isDark))
        .borderRadius(14)
        .clip(true)
      }
    }
    .width('100%')
  }

  // ---------- 分组头（可折叠） ----------

  @Builder
  sectionHeader(title: string, count: string, expanded: boolean, onToggle: () => void) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .layoutWeight(1)
      Text(count)
        .fontSize(11)
        .fontColor(AppTheme.textSecondary(this.isDark))
      SymbolGlyph(expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
        .fontSize(14)
        .fontColor([AppTheme.textSecondary(this.isDark)])
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 10, bottom: 10 })
    .onClick(() => {
      onToggle();
    })
  }

  // ---------- 账号行 ----------

  @Builder
  accountRow(icon: Resource, name: string, loggedIn: boolean, onTap: () => void) {
    Row({ space: 12 }) {
      Image(icon)
        .width(28)
        .height(28)
        .borderRadius(7)
      Text(name)
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      Text(loggedIn ? '已登录' : '未登录')
        .fontSize(11)
        .fontColor(loggedIn ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([AppTheme.textSecondary(this.isDark)])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .onClick(() => {
      onTap();
    })
  }

  // ---------- 设置 / 关于 / 调试日志 ----------

  @Builder
  entrySection() {
    Column() {
      this.entryRow($r('sys.symbol.gearshape'), '设置', () => {
        router.pushUrl({ url: 'pages/SettingsPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 52 })
      this.entryRow($r('sys.symbol.info_circle'), '关于', () => {
        router.pushUrl({ url: 'pages/AboutPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 52 })
      this.entryRow($r('sys.symbol.doc_text'), '调试日志', () => {
        router.pushUrl({ url: 'pages/DebugLogPage' });
      })
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(14)
    .clip(true)
  }

  @Builder
  entryRow(icon: Resource, title: string, onTap: () => void) {
    Row({ space: 12 }) {
      SymbolGlyph(icon)
        .fontSize(19)
        .fontColor([AppTheme.textPrimary(this.isDark)])
      Text(title)
        .fontSize(15)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([AppTheme.textSecondary(this.isDark)])
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 15, bottom: 15 })
    .onClick(() => {
      onTap();
    })
  }

  // ---------- 工具方法 ----------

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

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }
}
