/*
 * YunX (云析) 鸿蒙版 - 关于页（二级）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { promptAction, router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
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
        Column({ space: 14 }) {
          Column({ space: 8 }) {
            Image($r('app.media.app_icon'))
              .width(72)
              .height(72)
              .borderRadius(18)
              .shadow({ radius: 16, color: AppTheme.cardShadow(this.isDark), offsetY: 4 })
            Text('云析 YunX · 鸿蒙版')
              .fontSize(Type.title)
              .fontWeight(Weight.strong)
              .fontColor(AppTheme.textPrimary(this.isDark))
              .margin({ top: 4 })
            Text(`v${this.appVersion()} · 移植自 Android 版`)
              .fontSize(Type.cap)
              .fontWeight(Weight.medium)
              .fontColor($r('app.color.brand_primary'))
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
              .backgroundColor(AppTheme.brandTint(this.isDark))
              .borderRadius(12)
          }
          .width('100%')
          .padding({ top: 24, bottom: 16 })

          Column() {
            this.infoRow('原项目', 'github.com/CYQawa/YunX', true)
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
            this.infoRow('鸿蒙仓库', 'github.com/Hanzinn/YunX-HarmonyOS', true)
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
            this.infoRow('开源协议', 'AGPL-3.0', false)
            Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })
            this.infoRow('已知限制', 'BT/磁力、HLS 分片、B 站合轨、个人云盘/上传转存管理未移植', false)
          }
          .width('100%')
          .backgroundColor(AppTheme.cardBg(this.isDark))
          .borderRadius(16)
          .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
          .shadow({ radius: 12, color: AppTheme.cardShadow(this.isDark), offsetY: 2 })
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
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row({ space: 10 }) {
        Button() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(Type.head)
            .fontColor([AppTheme.textPrimary(this.isDark)])
        }
        .width(34)
        .height(34)
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .borderRadius(10)
        .onClick(() => {
          router.back();
        })
        Text('关于')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(48)
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
  }

  @Builder
  infoRow(label: string, value: string, copyable: boolean) {
    Row({ space: 10 }) {
      Text(label)
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width(68)
      Text(value)
        .fontSize(Type.sub)
        .fontColor(copyable ? $r('app.color.brand_primary') : AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
        .maxLines(2)
      if (copyable) {
        SymbolGlyph($r('sys.symbol.doc_text'))
          .fontSize(Type.sub)
          .fontColor([AppTheme.textSecondary(this.isDark)])
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .onClick(() => {
      if (copyable) {
        const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, `https://${value}`);
        pasteboard.getSystemPasteboard().setData(data).then(() => {
          promptAction.showToast({ message: '链接已复制' });
        }).catch(() => {
        });
      }
    })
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
