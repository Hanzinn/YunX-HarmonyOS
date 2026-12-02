/*
 * YunX (云析) 鸿蒙版 - 我的页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 结构：
 *   账号中心（标题 + 管理按钮 + 两条统计行，横线分隔）
 *   设置 / 关于 / 调试日志（三个二级页入口）
 *
 * 账号列表本身不在这里展开，点「管理」进 pages/AccountsPage 看完整列表，
 * 避免首页被十几个平台行撑长。
 */

import { router } from '@kit.ArkUI';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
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
  /** 登录计数放 @State：@Builder 里直接调方法不会随 StorageLink 变化刷新 */
  @State netdiskCount: number = 0;
  @State videoCount: number = 0;

  aboutToAppear(): void {
    this.refreshCounts();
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
        Column({ space: 16 }) {
          this.accountCenterCard()
          this.entryCard()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: this.bottomPad() })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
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
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
  }

  /** 账号中心：标题 + 管理按钮，下面是两条统计行 */
  @Builder
  accountCenterCard() {
    Column({ space: 0 }) {
      // 第一层：标题 + 管理
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text('账号中心')
            .fontSize(Type.head)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text('登录后可直接解析对应平台的分享')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Button('管理')
          .fontSize(Type.cap)
          .height(30)
          .padding({ left: 14, right: 14 })
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor($r('app.color.brand_primary'))
          .borderRadius(15)
          .onClick(() => {
            router.pushUrl({ url: 'pages/AccountsPage' });
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 14 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16, right: 16 })

      // 第二层：网盘平台统计
      this.statRow('网盘平台', this.netdiskCount, PlatformRegistry.allPlatforms().length, '已登录')

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16, right: 16 })

      // 第三层：视频平台统计
      this.statRow('视频平台', this.videoCount, this.videoPlatforms().length, '已设置')
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    .clip(true)
  }

  /** 统计行：名称 + 已登录/总数 + 细进度条 */
  @Builder
  statRow(label: string, done: number, total: number, unit: string) {
    Row({ space: 12 }) {
      Text(label)
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)

      Text(`${done} / ${total} ${unit}`)
        .fontSize(Type.sub)
        .fontColor(done > 0 ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))

      // 细进度条，直观看出登录了几个
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(4)
          .backgroundColor(AppTheme.divider(this.isDark))
          .borderRadius(2)
        Row()
          .width(total > 0 ? `${Math.round(done / total * 100)}%` : '0%')
          .height(4)
          .backgroundColor($r('app.color.brand_primary'))
          .borderRadius(2)
      }
      .width(48)
      .height(4)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
  }

  /** 设置 / 关于 / 调试日志 */
  @Builder
  entryCard() {
    Column() {
      this.entryRow($r('sys.symbol.gearshape'), '设置', '外观、下载参数、剪贴板', () => {
        router.pushUrl({ url: 'pages/SettingsPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 54 })
      this.entryRow($r('sys.symbol.info_circle'), '关于', '版本信息与开源许可', () => {
        router.pushUrl({ url: 'pages/AboutPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 54 })
      this.entryRow($r('sys.symbol.doc_text'), '调试日志', '查看解析与下载过程，可导出', () => {
        router.pushUrl({ url: 'pages/DebugLogPage' });
      })
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    .clip(true)
  }

  @Builder
  entryRow(icon: Resource, title: string, desc: string, onTap: () => void) {
    Row({ space: 12 }) {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor([AppTheme.textPrimary(this.isDark)])
      Column({ space: 2 }) {
        Text(title)
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text(desc)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([AppTheme.textSecondary(this.isDark)])
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 13, bottom: 13 })
    .onClick(() => {
      onTap();
    })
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
