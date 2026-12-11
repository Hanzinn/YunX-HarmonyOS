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
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT, onContentScroll, setTabBarVisible } from '../common/SystemBar';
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
        Column({ space: 14 }) {
          this.accountCenterCard()
          this.entryCard()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: this.bottomPad() })
        .opacity(this.appeared ? 1 : 0)
        .translate({ y: this.appeared ? 0 : 10 })
        .animation({ duration: 260, curve: Curve.EaseOut })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      // 底栏显隐：上滑看更多 → 隐藏；下拉 / 滚到顶底 → 立刻恢复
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
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
  }

  /** 账号中心：图标 + 标题 + 管理按钮，下面是紧凑的两条统计行 */
  @Builder
  accountCenterCard() {
    Column({ space: 0 }) {
      // 第一层：图标 + 标题 + 管理
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.person_fill'))
            .fontSize(17)
            .fontColor([$r('app.color.brand_primary')])
        }
        .width(34)
        .height(34)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(AppTheme.brandTint(this.isDark))
        .borderRadius(10)

        Column({ space: 2 }) {
          Text('账号中心')
            .fontSize(Type.head)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
          if (this.invalidCount > 0) {
            Text(`有 ${this.invalidCount} 个账号已失效，点击管理重新登录`)
              .fontSize(Type.cap)
              .fontColor($r('app.color.danger'))
          } else {
            Text('登录后可解析对应平台及管理云盘')
              .fontSize(Type.cap)
              .fontColor(AppTheme.textSecondary(this.isDark))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        // 标题与副标题区域整块可点：直接进账号管理，不用非得去点右边的小按钮
        .onClick(() => {
          router.pushUrl({ url: 'pages/AccountsPage' });
        })

        Button() {
          Row({ space: 4 }) {
            Text('管理')
              .fontSize(Type.cap)
              .fontWeight(Weight.medium)
              .fontColor($r('app.color.brand_primary'))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(12)
              .fontColor([$r('app.color.brand_primary')])
          }
        }
        .height(28)
        .padding({ left: 6, right: 2 })
        // 无底色：纯文字 + 箭头，不再是一颗胶囊按钮
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          router.pushUrl({ url: 'pages/AccountsPage' });
        })
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 12, bottom: 10 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 4, right: 4 })

      // 第二层：网盘 + 视频平台合并同一行（直接内联避免 @Builder 按值传参不刷新）
      Row({ space: 12 }) {
        Row({ space: 8 }) {
          Text('网盘')
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))

          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(5)
              .backgroundColor(AppTheme.divider(this.isDark))
              .borderRadius(4)
            if (this.netdiskCount > 0) {
              Row()
                .width(`${Math.max(18, Math.round(this.netdiskCount / Math.max(1, PlatformRegistry.allPlatforms().length) * 100))}%`)
                .height(5)
                .backgroundColor($r('app.color.brand_primary'))
                .borderRadius(4)
            }
          }
          .width(56)
          .height(5)
          .borderRadius(4)
          .clip(true)

          Text(`${this.netdiskCount}/${PlatformRegistry.allPlatforms().length}`)
            .fontSize(Type.sub)
            .fontWeight(Weight.medium)
            .fontColor(this.netdiskCount > 0 ? $r('app.color.success') : AppTheme.textPrimary(this.isDark))
        }
        .layoutWeight(1)

        Divider()
          .vertical(true)
          .height(14)
          .color(AppTheme.divider(this.isDark))

        Row({ space: 8 }) {
          Text('视频')
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))

          Stack({ alignContent: Alignment.Start }) {
            Row()
              .width('100%')
              .height(5)
              .backgroundColor(AppTheme.divider(this.isDark))
              .borderRadius(4)
            if (this.videoCount > 0) {
              Row()
                .width(`${Math.max(18, Math.round(this.videoCount / Math.max(1, this.videoPlatforms().length) * 100))}%`)
                .height(5)
                .backgroundColor($r('app.color.brand_primary'))
                .borderRadius(4)
            }
          }
          .width(56)
          .height(5)
          .borderRadius(4)
          .clip(true)

          Text(`${this.videoCount}/${this.videoPlatforms().length}`)
            .fontSize(Type.sub)
            .fontWeight(Weight.medium)
            .fontColor(this.videoCount > 0 ? $r('app.color.success') : AppTheme.textPrimary(this.isDark))
        }
        .layoutWeight(1)
      }
      .width('100%')
      // 左内距 50 = 图标 34 + 间距 12 + 页边距 4：网盘 / 视频与「账号中心」标题左对齐
      .padding({ left: 50, right: 4, top: 10, bottom: 10 })
    }
    .width('100%')
    // 化繁为简：不要卡片底 / 描边 / 圆角 / 阴影，直接平铺，靠分隔线分组
  }

  /** 个人云盘 / 设置 / 调试日志 / 关于 */
  @Builder
  entryCard() {
    Column() {
      this.entryRow($r('sys.symbol.folder_fill'), '#0EA5E9', 0,
        '个人云盘', '浏览个人网盘文件、容量配额、新建/重命名/删除', () => {
        router.pushUrl({ url: 'pages/CloudDrivePage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 50 })
      this.entryRow($r('sys.symbol.gearshape_fill'), '#4C8BF5', 0,
        '设置', '外观、下载并发、分片大小、剪贴板', () => {
        router.pushUrl({ url: 'pages/SettingsPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 50 })
      this.entryRow($r('sys.symbol.doc_text_fill'), '#D97706', 1,
        '调试日志', '查看解析与下载过程，可复制或导出', () => {
        router.pushUrl({ url: 'pages/DebugLogPage' });
      })
      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 50 })
      this.entryRow($r('sys.symbol.info_circle_fill'), '#059669', 2,
        '关于', '版本信息、上游对照与开源许可', () => {
        router.pushUrl({ url: 'pages/AboutPage' });
      })
    }
    .width('100%')
    // 化繁为简：不要卡片底 / 描边 / 圆角 / 阴影，直接平铺，靠分隔线分组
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
  entryRow(icon: Resource, iconColor: string, bgKind: number, title: string, desc: string, onTap: () => void) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(icon)
          .fontSize(17)
          .fontColor([iconColor])
      }
      .width(34)
      .height(34)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.entryIconBg(bgKind))
      .borderRadius(10)

      Column({ space: 2 }) {
        Text(title)
          .fontSize(Type.body)
          .fontWeight(Weight.medium)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text(desc)
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(Type.sub)
        .fontColor([AppTheme.textSecondary(this.isDark)])
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 13, bottom: 13 })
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
