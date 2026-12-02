/*
 * YunX (云析) 鸿蒙版 - 设置页（二级）
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 从「我的 → 设置」进入。只保留真正的设置项：
 * 外观（浅色/深色/跟随系统）、下载并发、分片大小、保存目录、
 * 剪贴板自动检测、视频平台 Cookie。
 */

import { promptAction, router } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme } from '../common/SystemBar';
import { VideoPlatform, videoPlatformDisplayName } from '../platform/NetdiskApi';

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
  @State cookieVersion: number = 0;
  @State editingVideo: VideoPlatform = VideoPlatform.BILIBILI;
  @State videoCookieText: string = '';

  aboutToAppear(): void {
    const s = SettingsStore.get();
    this.concurrency = s.concurrency;
    this.chunkMb = Math.max(1, Math.round(s.chunkSize / (1024 * 1024)));
    this.saveDir = s.saveDir;
    this.clipboardDetect = s.clipboardDetect;
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 14 }) {
          this.sectionContent('外观', () => {
            this.themeRow()
          })
          this.sectionContent('下载', () => {
            this.concurrencyRow()
            this.chunkSizeRow()
            this.saveDirRow()
          })
          this.sectionContent('通用', () => {
            this.clipboardRow()
          })
          this.sectionContent('视频平台', () => {
            this.videoCookieRows()
          })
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
            .fontSize(18)
            .fontColor([AppTheme.textPrimary(this.isDark)])
        }
        .width(32)
        .height(32)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          router.back();
        })
        Text('设置')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(48)
      .padding({ left: 8, right: 16 })
    }
    .width('100%')
  }

  /** 通用分组容器 */
  @Builder
  section(title: string, content: () => void) {
    Column({ space: 0 }) {
      Text(title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width('100%')
        .padding({ left: 4, bottom: 8 })
    }
    .width('100%')
  }

  /** 通用分组容器（带内容） */
  @Builder
  sectionContent(title: string, body: () => void) {
    Column({ space: 0 }) {
      Text(title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .width('100%')
        .padding({ left: 4, bottom: 8 })
      Column() {
        this.themeRow()
        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
        this.concurrencyRow()
        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
        this.chunkSizeRow()
        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
        this.saveDirRow()
        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
        this.clipboardRow()
      }
      .width('100%')
      .backgroundColor(AppTheme.cardBg(this.isDark))
      .borderRadius(14)
      .clip(true)
    }
    .width('100%')
  }

  /** 外观：浅色 / 深色 / 跟随系统 */
  @Builder
  themeRow() {
    Row({ space: 8 }) {
      Text('外观')
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      ForEach(['浅色', '深色', '跟随系统'], (mode: string) => {
        Text(mode)
          .fontSize(12)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .backgroundColor(this.themeMode === mode ? $r('app.color.brand_primary') : AppTheme.chipBg(this.isDark))
          .fontColor(this.themeMode === mode ? Color.White : AppTheme.textPrimary(this.isDark))
          .borderRadius(14)
          .onClick(() => {
            this.themeMode = mode;
            promptAction.showToast({ message: '主题切换将在后续版本生效' });
          })
      }, (mode: string) => mode)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
  }

  @Builder
  concurrencyRow() {
    Column({ space: 6 }) {
      Row() {
        Text('并发分片数')
          .fontSize(14)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text(`${this.concurrency}`)
          .fontSize(14)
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
    .padding({ left: 14, right: 14, top: 12, bottom: 8 })
  }

  @Builder
  chunkSizeRow() {
    Row() {
      Text('分片大小')
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      Row({ space: 6 }) {
        ForEach([1, 2, 4], (mb: number) => {
          Text(`${mb}MB`)
            .fontSize(12)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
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
    .padding({ left: 14, right: 14, top: 10, bottom: 12 })
  }

  @Builder
  saveDirRow() {
    Row({ space: 8 }) {
      Text('保存目录')
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .layoutWeight(1)
      Text(this.shortDir())
        .fontSize(11)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
  }

  @Builder
  clipboardRow() {
    Row({ space: 8 }) {
      Text('剪贴板自动检测')
        .fontSize(14)
        .fontColor(AppTheme.textPrimary(this.isDark))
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
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
  }

  @Builder
  videoCookieRows() {
    ForEach(this.videoPlatforms(), (p: VideoPlatform, index: number) => {
      Row({ space: 10 }) {
        Text(videoPlatformDisplayName(p))
          .fontSize(14)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .layoutWeight(1)
        Text(SettingsStore.get().getVideoCookie(p).length > 0 ? '已设置' : '未设置')
          .fontSize(11)
          .fontColor(SettingsStore.get().getVideoCookie(p).length > 0 ? $r('app.color.success') : AppTheme.textSecondary(this.isDark))
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .onClick(() => {
        this.editingVideo = p;
        this.videoCookieText = SettingsStore.get().getVideoCookie(p);
        this.showVideoSheet();
      })
      if (index < this.videoPlatforms().length - 1) {
        Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 14 })
      }
    }, (p: VideoPlatform) => `${p}_${this.cookieVersion}`)
  }

  private showVideoSheet(): void {
    // 简化为弹窗编辑
    promptAction.showDialog({
      title: `${videoPlatformDisplayName(this.editingVideo)} Cookie`,
      message: '请到浏览器复制 Cookie 后粘贴到下方输入框',
      buttons: [{ text: '取消', color: '#8A93A6' }]
    }).catch(() => {
    });
  }

  private shortDir(): string {
    const dir = this.saveDir;
    if (dir.length <= 36) {
      return dir;
    }
    return `…${dir.substring(dir.length - 34)}`;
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
}
