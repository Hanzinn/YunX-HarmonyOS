/*
 * YunX (云析) 鸿蒙版 - 设置页（二级）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 从「我的 → 设置」进入。三组设置，各自独立成 builder：
 * 外观 / 下载 / 通用。
 *
 * ⚠️ 踩坑记录（v1.0.20 之前）：
 * 曾经写成 `sectionContent(title, body)` 把内容用箭头函数传给 @Builder，
 * 但 ArkTS 的 @Builder 只支持**一个**尾随闭包参数，多次调用会共用同一个闭包，
 * 结果每组都把全部行渲染一遍（设置页整块内容重复两遍）。
 * 因此这里**禁止**用「@Builder + 函数参数」的方式复用分组容器，
 * 每组内容都直接写在自己的 builder 里。
 */

import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, applyThemeMode } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';

@Entry
@Component
struct SettingsPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @State concurrency: number = 1;
  @State chunkMb: number = 1;
  @State saveDir: string = '';
  @State clipboardDetect: boolean = true;
  @State themeMode: string = 'system';

  aboutToAppear(): void {
    const s = SettingsStore.get();
    this.concurrency = s.concurrency;
    this.chunkMb = Math.max(1, Math.round(s.chunkSize / (1024 * 1024)));
    this.saveDir = s.saveDir;
    this.clipboardDetect = s.clipboardDetect;
    this.themeMode = s.themeMode;
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 14 }) {
          this.appearanceSection()
          this.downloadSection()
          this.generalSection()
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
        Text('设置')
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

  // ==================== 外观 ====================

  @Builder
  appearanceSection() {
    Text('外观')
      .fontSize(Type.sub)
      .fontWeight(Weight.medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .width('100%')
      .padding({ left: 4, bottom: 8 })

    Row({ space: 8 }) {
      Text('主题')
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      ForEach(['light', 'dark', 'system'], (mode: string) => {
        Text(this.themeLabel(mode))
          .fontSize(Type.sub)
          .fontWeight(this.themeMode === mode ? Weight.medium : Weight.normal)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor(this.themeMode === mode ? $r('app.color.brand_primary') : AppTheme.chipBg(this.isDark))
          .fontColor(this.themeMode === mode ? Color.White : AppTheme.textPrimary(this.isDark))
          .borderRadius(14)
          .onClick(() => {
            this.themeMode = mode;
            const s = SettingsStore.get();
            s.themeMode = mode;
            s.save();
            const ctx = getContext(this) as common.UIAbilityContext;
            applyThemeMode(ctx, mode);
            promptAction.showToast({ message: `已切换为${this.themeLabel(mode)}主题` });
          })
      }, (mode: string) => mode)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
    .shadow({ radius: 12, color: AppTheme.cardShadow(this.isDark), offsetY: 2 })
  }

  private themeLabel(mode: string): string {
    if (mode === 'light') {
      return '浅色';
    }
    if (mode === 'dark') {
      return '深色';
    }
    return '跟随系统';
  }

  // ==================== 下载 ====================

  @Builder
  downloadSection() {
    Text('下载')
      .fontSize(Type.sub)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .width('100%')
      .padding({ left: 4, bottom: 8 })

    Column() {
      // 并发分片数
      Column({ space: 4 }) {
        Row() {
          Text('并发分片数')
            .fontSize(Type.body)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .layoutWeight(1)
          Text(`${this.concurrency}`)
            .fontSize(Type.body)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.brand_primary'))
        }
        .width('100%')
        Slider({ value: this.concurrency, min: 1, max: 8, step: 1, style: SliderStyle.OutSet })
          .width('100%')
          .onChange((value: number) => {
            this.concurrency = Math.round(value);
            const s = SettingsStore.get();
            s.concurrency = this.concurrency;
            s.save();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      // 分片大小
      Row({ space: 8 }) {
        Text('分片大小')
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Row({ space: 6 }) {
          ForEach([1, 2, 4], (mb: number) => {
            Text(`${mb}MB`)
              .fontSize(Type.sub)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(this.chunkMb === mb ? $r('app.color.brand_primary') : AppTheme.chipBg(this.isDark))
              .fontColor(this.chunkMb === mb ? Color.White : AppTheme.textPrimary(this.isDark))
              .borderRadius(14)
              .onClick(() => {
                this.chunkMb = mb;
                const s = SettingsStore.get();
                s.chunkSize = mb * 1024 * 1024;
                s.save();
              })
          }, (mb: number) => `${mb}`)
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      // 保存目录
      Row({ space: 8 }) {
        Text('保存目录')
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text(this.shortDir())
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    }
    .width('100%')
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
    .shadow({ radius: 12, color: AppTheme.cardShadow(this.isDark), offsetY: 2 })
    .clip(true)
  }

  // ==================== 通用 ====================

  @Builder
  generalSection() {
    Text('通用')
      .fontSize(Type.sub)
      .fontWeight(Weight.medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .width('100%')
      .padding({ left: 4, bottom: 8 })

    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text('剪贴板自动检测')
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
        Text('复制分享链接后回到应用自动识别')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.clipboardDetect })
        .onChange((isOn: boolean) => {
          this.clipboardDetect = isOn;
          const s = SettingsStore.get();
          s.clipboardDetect = isOn;
          s.save();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    .border({ width: 1, color: AppTheme.cardBorder(this.isDark) })
    .shadow({ radius: 12, color: AppTheme.cardShadow(this.isDark), offsetY: 2 })
  }

  private shortDir(): string {
    const dir = this.saveDir;
    if (dir.length <= 34) {
      return dir;
    }
    return `…${dir.substring(dir.length - 32)}`;
  }
}
