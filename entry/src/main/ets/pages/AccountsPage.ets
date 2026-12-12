/*
 * YunX (云析) 鸿蒙版 - 账号管理（二级页）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 从「我的 → 账号中心 → 管理」进入。
 * 网盘平台 / 视频平台 两个分组，各自列出全部平台，点行直接登录。
 */

import { promptAction, router } from '@kit.ArkUI';
import { AppTheme, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { GlassBackground } from '../common/GlassBackground';
import { LineIcon } from '../common/LineIcon';
import { platformDisplayName, platformLogo, SharePlatform } from '../model/Platform';
import { VideoPlatform, videoPlatformDisplayName } from '../platform/NetdiskApi';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { SettingsStore } from '../common/SettingsStore';
import { AccountMonitor } from '../common/AccountMonitor';
import { LoginSheet } from '../view/LoginSheet';

@Entry
@Component
struct AccountsPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @StorageProp('accountStatusTick') statusTick: number = 0;
  @State cookieVersion: number = 0;
  @State showLogin: boolean = false;
  @State loginPlatform: SharePlatform = SharePlatform.QUARK;
  @State showVideoCookie: boolean = false;
  @State editingVideoPlatform: VideoPlatform = VideoPlatform.BILIBILI;
  @State videoCookieInput: string = '';

  aboutToAppear(): void {
    AccountMonitor.get().checkAll(false);
  }

  private async runManualCheck(): Promise<void> {
    const summary = await AccountMonitor.get().checkAll(true);
    if (summary.total === 0) {
      promptAction.showToast({ message: '当前没有已登录的网盘账号' });
    } else if (summary.invalid > 0) {
      promptAction.showToast({ message: `检测完成：${summary.invalid} 个账号已失效，请重新登录` });
    } else {
      promptAction.showToast({ message: `检测完成：全部 ${summary.total} 个账号有效` });
    }
  }

  build() {
    Stack() {
      GlassBackground()
      Column() {
        this.header()
        Scroll() {
          Column({ space: 20 }) {
            this.netdiskGroup()
            this.videoGroup()
          }
          .width('100%')
          .padding({ left: 24, right: 24, top: 8, bottom: Math.max(32, this.navBarH + 12) })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .bindSheet(this.showLogin || this.showVideoCookie, this.sheetBuilder(), {
      height: SheetSize.LARGE,
      showClose: false,
      dragBar: true,
      backgroundColor: AppTheme.cardBg(this.isDark),
      onDisappear: () => {
        this.showLogin = false;
        this.showVideoCookie = false;
      }
    })
  }

  @Builder
  sheetBuilder() {
    if (this.showLogin) {
      this.loginSheetBuilder()
    } else {
      this.videoCookieSheet()
    }
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Button() {
          LineIcon({ name: 'back', iconSize: 18, tone: 'muted' })
        }
        .width(34)
        .height(34)
        .padding(0)
        .backgroundColor(AppTheme.glassBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .onClick(() => {
          router.back();
        })
        Text('账号管理')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        Row({ space: 5 }) {
          if (AccountMonitor.get().isChecking() && this.statusTick >= 0) {
            LoadingProgress()
              .width(14)
              .height(14)
              .color(AppTheme.brand(this.isDark))
          } else {
            LineIcon({ name: 'refresh', iconSize: 14, tone: 'muted' })
          }
          Text(AccountMonitor.get().isChecking() && this.statusTick >= 0 ? '检测中' : '检测状态')
            .fontSize(Type.cap)
            .fontWeight(Weight.medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
        }
        .padding({ left: 10, right: 12, top: 6, bottom: 6 })
        .backgroundColor(AppTheme.glassBg(this.isDark))
        .borderRadius(16)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .onClick(() => {
          this.runManualCheck();
        })
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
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
          Row({ space: 10 }) {
            Image(platformLogo(p))
              .width(32)
              .height(32)
              .borderRadius(9)
            Column({ space: 5 }) {
              Text(platformDisplayName(p))
                .fontSize(Type.body)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              if (SettingsStore.get().getCookie(p).length > 0) {
                if (this.statusTick >= 0 && AccountMonitor.get().stateOf(p) === 'invalid') {
                  Text('已失效')
                    .fontSize(Type.cap)
                    .fontWeight(Weight.medium)
                    .fontColor($r('app.color.danger'))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(AppTheme.dangerBg(this.isDark))
                    .borderRadius(10)
                } else if (this.statusTick >= 0 && AccountMonitor.get().stateOf(p) === 'checking') {
                  Text('校验中')
                    .fontSize(Type.cap)
                    .fontColor(AppTheme.textSecondary(this.isDark))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(AppTheme.chipBg(this.isDark))
                    .borderRadius(10)
                } else if (this.statusTick >= 0 && AccountMonitor.get().stateOf(p) === 'unknown') {
                  Text('待验证')
                    .fontSize(Type.cap)
                    .fontColor($r('app.color.warning'))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(AppTheme.warningBg(this.isDark))
                    .borderRadius(10)
                } else {
                  Text('已登录')
                    .fontSize(Type.cap)
                    .fontWeight(Weight.medium)
                    .fontColor($r('app.color.success'))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(AppTheme.successBg(this.isDark))
                    .borderRadius(10)
                }
              } else {
                Text('未登录')
                  .fontSize(Type.cap)
                  .fontColor(AppTheme.textMuted(this.isDark))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            if (SettingsStore.get().getCookie(p).length > 0) {
              Button('退出')
                .fontSize(Type.cap)
                .height(26)
                .padding({ left: 10, right: 10 })
                .backgroundColor(AppTheme.dangerBg(this.isDark))
                .fontColor($r('app.color.danger'))
                .borderRadius(10)
                .onClick(() => {
                  SettingsStore.get().clearCookie(p);
                  LoginSheet.clearPlatformWebState(p);
                  AccountMonitor.get().clearStatus(p);
                  this.cookieVersion++;
                  const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
                  AppStorage.setOrCreate('accountVersion', v);
                  promptAction.showToast({ message: `已退出${platformDisplayName(p)}` });
                })
            }
            LineIcon({ name: 'arrow', iconSize: 15, tone: 'muted' })
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick(() => {
            this.loginPlatform = p;
            this.showLogin = true;
          })

          if (index < PlatformRegistry.allPlatforms().length - 1) {
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 58 })
          }
        }, (p: SharePlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
      .backgroundColor(AppTheme.glassBg(this.isDark))
      .borderRadius(18)
      .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
      .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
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
          Row({ space: 10 }) {
            Image(this.videoIcon(p))
              .width(32)
              .height(32)
              .borderRadius(9)
            Column({ space: 5 }) {
              Text(videoPlatformDisplayName(p))
                .fontSize(Type.body)
                .fontColor(AppTheme.textPrimary(this.isDark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              if (SettingsStore.get().getVideoCookie(p).length > 0) {
                Text('已设置')
                  .fontSize(Type.cap)
                  .fontWeight(Weight.medium)
                  .fontColor($r('app.color.success'))
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .backgroundColor(AppTheme.successBg(this.isDark))
                  .borderRadius(10)
              } else {
                Text('未设置')
                  .fontSize(Type.cap)
                  .fontColor(AppTheme.textSecondary(this.isDark))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            LineIcon({ name: 'arrow', iconSize: 15, tone: 'muted' })
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 13, bottom: 13 })
          .onClick(() => {
            this.editingVideoPlatform = p;
            this.videoCookieInput = SettingsStore.get().getVideoCookie(p);
            this.showVideoCookie = true;
          })

          if (index < this.videoPlatforms().length - 1) {
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 58 })
          }
        }, (p: VideoPlatform) => `${p}_${this.cookieVersion}`)
      }
      .width('100%')
      .backgroundColor(AppTheme.glassBg(this.isDark))
      .borderRadius(18)
      .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
      .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
      .clip(true)
    }
    .width('100%')
  }

  @Builder
  videoCookieSheet() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        Image(this.videoIcon(this.editingVideoPlatform))
          .width(26)
          .height(26)
          .borderRadius(7)
        Text(`${videoPlatformDisplayName(this.editingVideoPlatform)} Cookie`)
          .fontSize(Type.head)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Button() {
          LineIcon({ name: 'close', iconSize: 16, tone: 'muted' })
        }
        .width(30)
        .height(30)
        .padding(0)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(9)
        .onClick(() => {
          this.showVideoCookie = false;
        })
      }
      .width('100%')

      Text('从浏览器开发者工具复制该站点的 Cookie 请求头粘贴到下方，用于高清画质或登录态解析。')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width('100%')

      TextArea({ text: this.videoCookieInput, placeholder: '粘贴 Cookie 字符串（留空保存即清除）' })
        .height(140)
        .backgroundColor(AppTheme.inputBg(this.isDark))
        .borderRadius(12)
        .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .placeholderColor(AppTheme.textSecondary(this.isDark))
        .placeholderFont({ size: Type.sub, weight: Weight.normal })
        .padding(12)
        .onChange((val: string) => {
          this.videoCookieInput = val;
        })

      Row({ space: 10 }) {
        Button('清除')
          .fontSize(Type.body)
          .height(42)
          .padding({ left: 18, right: 18 })
          .backgroundColor(AppTheme.dangerBg(this.isDark))
          .fontColor($r('app.color.danger'))
          .borderRadius(12)
          .onClick(() => {
            SettingsStore.get().setVideoCookie(this.editingVideoPlatform, '');
            this.cookieVersion++;
            const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
            AppStorage.setOrCreate('accountVersion', v);
            this.showVideoCookie = false;
            promptAction.showToast({ message: '已清除 Cookie' });
          })

        Button('保存')
          .fontSize(Type.body)
          .fontWeight(Weight.medium)
          .height(42)
          .backgroundColor(AppTheme.buttonBg(this.isDark))
          .fontColor(Color.White)
          .borderRadius(12)
          .layoutWeight(1)
          .onClick(() => {
            const trimmed = this.videoCookieInput.trim();
            SettingsStore.get().setVideoCookie(this.editingVideoPlatform, trimmed);
            this.cookieVersion++;
            const v = (AppStorage.get<number>('accountVersion') ?? 0) + 1;
            AppStorage.setOrCreate('accountVersion', v);
            this.showVideoCookie = false;
            promptAction.showToast({ message: trimmed.length > 0 ? 'Cookie 已保存' : '已清除 Cookie' });
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 16, bottom: Math.max(24, this.navBarH + 12) })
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
