/*
 * YunX (云析) 鸿蒙版 - 关于页（二级）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { router } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { AppTheme } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';

@Entry
@Component
struct AboutPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 8 }) {
            Image($r('app.media.app_icon'))
              .width(64)
              .height(64)
              .borderRadius(16)
            Text('云析 YunX · 鸿蒙版')
              .fontSize(Type.head)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.textPrimary(this.isDark))
            Text(`${this.appVersion()} · 移植自 Android 版`)
              .fontSize(Type.sub)
              .fontColor(AppTheme.textSecondary(this.isDark))
          }
          .width('100%')
          .padding({ top: 24, bottom: 16 })

          Column() {
            this.infoRow('原项目', 'github.com/CYQawa/YunX');
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
            this.infoRow('开源协议', 'AGPL-3.0');
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
            this.infoRow('已知限制', 'BT/磁力、HLS 分片、B 站合轨、上传转存清理未移植');
          }
          .width('100%')
          .backgroundColor(AppTheme.cardBg(this.isDark))
          .borderRadius(14)
          .clip(true)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 32 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.pageBg(this.isDark))
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 8 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(Type.head)
            .fontColor([AppTheme.textPrimary(this.isDark)])
        }
        .width(32)
        .height(32)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          router.back();
        })
        Text('关于')
          .fontSize(Type.title)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(48)
      .padding({ left: 8, right: 16 })
    }
    .width('100%')
  }

  @Builder
  infoRow(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width(70)
      Text(value)
        .fontSize(Type.sub)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
        .maxLines(2)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 13, bottom: 13 })
  }

  private appVersion(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName;
    } catch (e) {
      return '未知';
    }
  }
}
