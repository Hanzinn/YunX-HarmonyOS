/*
 * YunX (云析) 鸿蒙版 - 我的页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 账号中心卡片、独立账号统计与工具列表，按冰蓝玻璃参考的层次排布。
 * 账号列表不在这里展开，点「管理」进入 pages/AccountsPage。
 */

import { router } from '@kit.ArkUI';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT, onContentScroll, setTabBarVisible } from '../common/SystemBar';
import { LineIcon } from '../common/LineIcon';
import { Type, Weight } from '../common/Type';
import { PlatformRegistry } from '../platform/PlatformRegistry';
import { VideoPlatform } from '../platform/NetdiskApi';
import { SettingsStore } from '../common/SettingsStore';

@Component
export struct ProfileView {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @StorageLink('accountVersion') @Watch('onAccountChanged') cookieVersion: number = 0;
  @StorageLink('accountInvalidCount') invalidCount: number = 0;
  /** 登录计数放 @State：@Builder 里直接调方法不会随 StorageLink 变化刷新 */
  @State netdiskCount: number = 0;
  @State videoCount: number = 0;
  @State appeared: boolean = false;

  aboutToAppear(): void {
    this.refreshCounts();
    animateTo({ duration: 260, curve: Curve.EaseOut }, () => {
      this.appeared = true;
    });
  }

  onAccountChanged(): void {
    this.refreshCounts();
  }

  private refreshCounts(): void {
    this.netdiskCount = this.loggedNetdiskCount();
    this.videoCount = this.loggedVideoCount();
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 0 }) {
          this.accountCenterCard()
          this.entryCard()
          this.profileFooter()
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 10, bottom: this.bottomPad() })
        .opacity(this.appeared ? 1 : 0)
        .translate({ y: this.appeared ? 0 : 10 })
        .animation({ duration: 260, curve: Curve.EaseOut })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .onScroll((xOffset: number, yOffset: number) => {
        onContentScroll(yOffset);
      })
      .onScrollEdge((side: Edge) => {
        if (side === Edge.Top || side === Edge.Bottom) {
          setTabBarVisible(true);
        }
      })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row() {
        Text('我的')
          .fontSize(Type.display)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
  }

  /** 账号入口 + 内嵌统计：上半是图标/标题/管理，下半是网盘与视频数量。 */
  @Builder
  accountCenterCard() {
    Column() {
      Row({ space: 12 }) {
      Column() {
        LineIcon({ name: 'person', iconSize: 24, tone: 'brand' })
      }
      .width(45)
      .height(45)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(AppTheme.brandTint(this.isDark))
      .borderRadius(15)

      Column({ space: 4 }) {
        Text('账号中心')
          .fontSize(Type.head)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
        if (this.invalidCount > 0) {
          Text(`有 ${this.invalidCount} 个账号已失效，点击管理重新登录`)
            .fontSize(Type.cap)
            .fontColor($r('app.color.danger'))
        } else {
          Text('连接你的平台，内容触手可及')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textMuted(this.isDark))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        router.pushUrl({ url: 'pages/AccountsPage' });
      })

      Button() {
        Row({ space: 3 }) {
          Text('管理')
            .fontSize(Type.cap)
            .fontWeight(Weight.normal)
            .fontColor(AppTheme.brand(this.isDark))
          LineIcon({ name: 'arrow', iconSize: 12, tone: 'brand' })
        }
      }
      .height(32)
      .padding({ left: 6, right: 4 })
      .backgroundColor(Color.Transparent)
      .onClick(() => {
        router.pushUrl({ url: 'pages/AccountsPage' });
      })
      }
      .width('100%')

      Divider()
        .color(AppTheme.divider(this.isDark))
        .strokeWidth(1)
        .margin({ top: 14 })

      this.accountStats()
    }
    .width('100%')
    .padding({ left: 13, right: 13, top: 14, bottom: 12 })
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
  }

  /** 卡片内统计行：短进度条允许收缩，不扩展为通栏长条。 */
  @Builder
  accountStats() {
    Row({ space: 16 }) {
      Row({ space: 7 }) {
        Text('网盘')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
          .maxLines(1)
          .flexShrink(0)
        Stack({ alignContent: Alignment.Start }) {
          Row()
            .width('100%')
            .height(4)
            .backgroundColor(AppTheme.divider(this.isDark))
            .borderRadius(4)
          if (this.netdiskCount > 0) {
            Row()
              .width(`${Math.round(this.netdiskCount / Math.max(1, PlatformRegistry.allPlatforms().length) * 100)}%`)
              .height(4)
              .backgroundColor(AppTheme.brand(this.isDark))
              .borderRadius(4)
          }
        }
        .width(40)
        .height(4)
        .flexShrink(1)
        .borderRadius(4)
        .clip(true)
        Text(`${this.netdiskCount}/${PlatformRegistry.allPlatforms().length}`)
          .fontSize(Type.cap)
          .fontWeight(Weight.normal)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .flexShrink(0)
      }
      .layoutWeight(1)

      Row({ space: 7 }) {
        Text('视频')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
          .maxLines(1)
          .flexShrink(0)
        Stack({ alignContent: Alignment.Start }) {
          Row()
            .width('100%')
            .height(4)
            .backgroundColor(AppTheme.divider(this.isDark))
            .borderRadius(4)
          if (this.videoCount > 0) {
            Row()
              .width(`${Math.round(this.videoCount / Math.max(1, this.videoPlatforms().length) * 100)}%`)
              .height(4)
              .backgroundColor(AppTheme.brand(this.isDark))
              .borderRadius(4)
          }
        }
        .width(40)
        .height(4)
        .flexShrink(1)
        .borderRadius(4)
        .clip(true)
        Text(`${this.videoCount}/${this.videoPlatforms().length}`)
          .fontSize(Type.cap)
          .fontWeight(Weight.normal)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .maxLines(1)
          .flexShrink(0)
      }
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 12 })
  }

  /** 个人云盘、设置、日志和关于沿用现有二级页面跳转。 */
  @Builder
  entryCard() {
    Column({ space: 0 }) {
      this.entryRow('folder', 'brand', 0, '个人云盘', '网盘列表、登录状态、容量与文件', () => {
        router.pushUrl({ url: 'pages/CloudDriveListPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)
      this.entryRow('gear', 'brand', 0, '设置', '外观、下载与剪贴板偏好', () => {
        router.pushUrl({ url: 'pages/SettingsPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)
      this.entryRow('file', 'amber', 1, '调试日志', '查看、复制与导出异常日志', () => {
        router.pushUrl({ url: 'pages/DebugLogPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1)
      this.entryRow('info', 'green', 2, '关于云析', '版本信息与开源许可', () => {
        router.pushUrl({ url: 'pages/AboutPage' });
      })
    }
    .width('100%')
    .padding({ left: 12, right: 12 })
    .margin({ top: 16 })
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
  }

  private entryIconBg(kind: number): string {
    if (kind === 1) {
      return AppTheme.warningBg(this.isDark);
    }
    if (kind === 2) {
      return AppTheme.successBg(this.isDark);
    }
    return AppTheme.brandTint(this.isDark);
  }

  @Builder
  entryRow(icon: string, tone: string, bgKind: number, title: string, desc: string, onTap: () => void) {
    Row({ space: 12 }) {
      Column() {
        LineIcon({ name: icon, iconSize: 17, tone: tone })
      }
      .width(33)
      .height(33)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.entryIconBg(bgKind))
      .borderRadius(10)

      Column({ space: 5 }) {
        Text(title)
          .fontSize(Type.sub)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text(desc)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textMuted(this.isDark))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      LineIcon({ name: 'arrow', iconSize: 13, tone: 'muted' })
    }
    .width('100%')
    .padding({ top: 20, bottom: 20 })
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  profileFooter() {
    Column({ space: 8 }) {
      LineIcon({ name: 'cloud', iconSize: 21, tone: 'brand' })
        .opacity(0.5)
      Text('云析 · 让内容自由抵达')
        .fontSize(Type.cap)
        .fontWeight(Weight.normal)
        .fontColor(AppTheme.textMuted(this.isDark))
        .letterSpacing(1)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .margin({ top: 40 })
  }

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

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }
}
