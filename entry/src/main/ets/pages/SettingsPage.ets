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
import { AppTheme, applyThemeMode, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { HttpClient } from '../network/HttpClient';
import { Type, Weight } from '../common/Type';
import { GlassBackground } from '../common/GlassBackground';
import { LineIcon } from '../common/LineIcon';

@Entry
@Component
struct SettingsPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State concurrency: number = 8;
  @State chunkKb: number = 512;
  @State saveDir: string = '';
  @State clipboardDetect: boolean = true;
  @State themeMode: string = 'system';
  @State proxyHost: string = '';
  @State proxyPortText: string = '';
  @State githubMirror: string = '';

  aboutToAppear(): void {
    const s = SettingsStore.get();
    this.concurrency = s.concurrency;
    this.chunkKb = Math.max(256, Math.round(s.chunkSize / 1024));
    this.saveDir = s.saveDir;
    this.clipboardDetect = s.clipboardDetect;
    this.themeMode = s.themeMode;
    this.proxyHost = s.proxyHost;
    this.proxyPortText = s.proxyPort > 0 ? `${s.proxyPort}` : '';
    this.githubMirror = s.githubMirror;
  }

  build() {
    Stack() {
      GlassBackground()
      Column() {
        this.header()
        Scroll() {
          Column({ space: 14 }) {
            this.appearanceSection()
            this.downloadSection()
            this.generalSection()
          }
          .width('100%')
          .padding({ left: 24, right: 24, top: 12, bottom: Math.max(32, this.navBarH + 12) })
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
        Text('设置')
          .fontSize(Type.title)
          .fontWeight(Weight.strong)
          .fontColor(AppTheme.textPrimary(this.isDark))
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 24, right: 24 })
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

    Column({ space: 10 }) {
      Text('主题')
        .fontSize(Type.body)
        .fontColor(AppTheme.textPrimary(this.isDark))
        .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(['light', 'dark', 'system'], (mode: string) => {
          Text(this.themeLabel(mode))
            .fontSize(Type.sub)
            .fontWeight(this.themeMode === mode ? Weight.medium : Weight.normal)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .margin({ right: 6, bottom: 4 })
            .backgroundColor(this.themeMode === mode ? AppTheme.buttonBg(this.isDark) : AppTheme.chipBg(this.isDark))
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
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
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
            .fontColor(AppTheme.brand(this.isDark))
        }
        .width('100%')
        Slider({ value: this.concurrency, min: 1, max: 32, step: 1, style: SliderStyle.OutSet })
          .width('100%')
          .selectedColor(AppTheme.brand(this.isDark))
          .trackColor(AppTheme.divider(this.isDark))
          .blockColor(AppTheme.brand(this.isDark))
          .onChange((value: number) => {
            this.concurrency = Math.round(value);
            const s = SettingsStore.get();
            s.concurrency = this.concurrency;
            s.save();
          })
        Text('迅雷/部分网盘对单连接限速约 150KB/s，提高并发数可明显提速（最高 32）')
          .fontSize(Type.cap)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      // 分片大小
      Column({ space: 10 }) {
        Text('分片大小')
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach([256, 512, 1024, 2048], (kb: number) => {
            Text(kb >= 1024 ? `${kb / 1024}MB` : `${kb}KB`)
              .fontSize(Type.sub)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .margin({ right: 6, bottom: 4 })
              .backgroundColor(this.chunkKb === kb ? AppTheme.buttonBg(this.isDark) : AppTheme.chipBg(this.isDark))
              .fontColor(this.chunkKb === kb ? Color.White : AppTheme.textPrimary(this.isDark))
              .borderRadius(14)
              .onClick(() => {
                this.chunkKb = kb;
                const s = SettingsStore.get();
                s.chunkSize = kb * 1024;
                s.save();
              })
          }, (kb: number) => `${kb}`)
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      // 保存目录
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text('保存目录')
            .fontSize(Type.body)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .layoutWeight(1)
          Button('自定义')
            .fontSize(Type.cap)
            .height(26)
            .padding({ left: 12, right: 12 })
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.brand(this.isDark))
            .borderRadius(13)
            .onClick(() => {
              this.pickDownloadDir();
            })
        }
        .width('100%')

        Text(this.shortDir())
          .fontSize(Type.sub)
          .fontColor(AppTheme.textSecondary(this.isDark))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    }
    .width('100%')
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
    .clip(true)
  }

  // ==================== 通用 ====================

  @Builder
  generalSection() {
    Text('通用与网络')
      .fontSize(Type.sub)
      .fontWeight(Weight.medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .width('100%')
      .padding({ left: 4, bottom: 8 })

    Column() {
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
          .selectedColor(AppTheme.brand(this.isDark))
          .switchPointColor(Color.White)
          .onChange((isOn: boolean) => {
            this.clipboardDetect = isOn;
            const s = SettingsStore.get();
            s.clipboardDetect = isOn;
            s.save();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      Column({ space: 8 }) {
        Row() {
          Text('HTTP 代理（留空直连）')
            .fontSize(Type.body)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .layoutWeight(1)
          Button('应用')
            .fontSize(Type.cap)
            .height(28)
            .padding({ left: 12, right: 12 })
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.brand(this.isDark))
            .borderRadius(14)
            .onClick(() => {
              const host = this.proxyHost.trim();
              const port = Number.parseInt(this.proxyPortText.trim(), 10);
              const validPort = !Number.isNaN(port) && port >= 1 && port <= 65535 ? port : 0;
              const s = SettingsStore.get();
              s.proxyHost = host;
              s.proxyPort = host.length > 0 ? validPort : 0;
              s.save();
              HttpClient.setProxy(s.proxyHost, s.proxyPort);
              promptAction.showToast({
                message: s.proxyHost.length > 0 && s.proxyPort > 0
                  ? `代理已设为 ${s.proxyHost}:${s.proxyPort}` : '已恢复直连'
              });
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          TextInput({ text: this.proxyHost, placeholder: '主机地址，如 127.0.0.1' })
            .height(38)
            .layoutWeight(1)
            .backgroundColor(AppTheme.inputBg(this.isDark))
            .borderRadius(10)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .fontSize(Type.sub)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .placeholderColor(AppTheme.textSecondary(this.isDark))
            .placeholderFont({ size: Type.sub, weight: Weight.normal })
            .onChange((v: string) => {
              this.proxyHost = v;
            })

          TextInput({ text: this.proxyPortText, placeholder: '端口' })
            .height(38)
            .width(84)
            .type(InputType.Number)
            .backgroundColor(AppTheme.inputBg(this.isDark))
            .borderRadius(10)
            .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
            .fontSize(Type.sub)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .placeholderColor(AppTheme.textSecondary(this.isDark))
            .placeholderFont({ size: Type.sub, weight: Weight.normal })
            .onChange((v: string) => {
              this.proxyPortText = v;
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })

      Divider().color(AppTheme.divider(this.isDark)).strokeWidth(1).margin({ left: 16 })

      // GitHub 下载加速
      Column({ space: 8 }) {
        Text('GitHub 下载加速')
          .fontSize(Type.body)
          .fontColor(AppTheme.textPrimary(this.isDark))
          .width('100%')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(['', 'https://ghfast.top/', 'https://gh-proxy.com/'], (mirror: string) => {
            Text(mirror.length === 0 ? '直连' : (mirror.indexOf('ghfast') >= 0 ? 'ghfast' : 'gh-proxy'))
              .fontSize(Type.cap)
              .fontWeight(this.githubMirror === mirror ? Weight.medium : Weight.normal)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ right: 6, bottom: 4 })
              .backgroundColor(this.githubMirror === mirror ? AppTheme.buttonBg(this.isDark) : AppTheme.chipBg(this.isDark))
              .fontColor(this.githubMirror === mirror ? Color.White : AppTheme.textPrimary(this.isDark))
              .borderRadius(14)
              .onClick(() => {
                this.githubMirror = mirror;
                const s = SettingsStore.get();
                s.githubMirror = mirror;
                s.save();
                promptAction.showToast({ message: mirror.length === 0 ? '已设为 GitHub 直连' : '已开启 GitHub 下载加速' });
              })
          }, (mirror: string) => mirror.length === 0 ? 'direct' : mirror)
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
    }
    .width('100%')
    .backgroundColor(AppTheme.glassBg(this.isDark))
    .borderRadius(18)
    .border({ width: 1, color: AppTheme.glassBorder(this.isDark) })
    .shadow({ radius: 14, color: AppTheme.glassShadow(this.isDark), offsetY: 3 })
    .clip(true)
  }

  private shortDir(): string {
    const dir = this.saveDir;
    const prefix = '/storage/Users/currentUser/';
    const idx = dir.indexOf(prefix);
    if (idx >= 0) {
      return dir.substring(idx + prefix.length);
    }
    if (dir.indexOf('/data/storage/') >= 0) {
      return 'Download/com.yunx.app（未授权，暂存沙箱）';
    }
    if (dir.length <= 46) {
      return dir;
    }
    return `…${dir.substring(dir.length - 44)}`;
  }

  private async pickDownloadDir(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const dir = await SettingsStore.get().pickCustomDownloadDir(ctx);
      if (dir.length > 0) {
        this.saveDir = dir;
        promptAction.showToast({ message: `保存目录已更新：${this.shortDir()}` });
      }
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `选择保存目录失败：${err.message}` });
    }
  }
}
