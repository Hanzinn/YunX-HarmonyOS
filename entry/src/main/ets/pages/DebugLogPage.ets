/*
 * YunX (云析) 鸿蒙版 - 调试日志页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 用途：真机出问题时不用连 USB 抓 hilog——这里直接看内存里的运行日志（Log.* 全量进缓冲），
 * 也能一键导出成 txt（系统文件选择器，默认保存在「下载 / Documents」，位置由用户自选）。
 *
 * 约定：
 * - 每 1 秒刷新一次并自动滚到底部，便于盯着看下载过程；
 * - 导出内容带 App 版本、机型、导出时间头，日志正文逐行原样；
 * - 只读展示，不提供写入/删除（清空只是清内存缓冲）。
 */

import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { common, bundleManager } from '@kit.AbilityKit';
import { promptAction, router } from '@kit.ArkUI';
import { pasteboard, deviceInfo } from '@kit.BasicServicesKit';
import { DebugLog } from '../common/DebugLog';
import { AppTheme, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';
import { Log } from '../common/Log';

@Entry
@Component
struct DebugLogPage {
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @State lines: string[] = [];
  @State exporting: boolean = false;
  private timer: number = -1;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.refresh();
    this.timer = setInterval(() => {
      this.refresh();
    }, 1000);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  build() {
    Column() {
      this.header()
      if (this.lines.length === 0) {
        Column({ space: 10 }) {
          Text('还没有日志')
            .fontSize(Type.body)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text('去解析页点一次下载，再回来这里看请求过程')
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 0, scroller: this.scroller }) {
          ForEach(this.lines, (line: string, index: number) => {
            ListItem() {
              Text(line)
                .fontSize(Type.cap)
                .fontFamily('monospace')
                .fontColor(this.lineColor(line))
                .width('100%')
                .padding({ left: 12, right: 12, top: 2, bottom: 2 })
            }
          }, (line: string, index: number) => `${index}_${line.length}`)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .backgroundColor(this.isDark ? '#0F1319' : '#F7F9FC')
      }
      this.footer()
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
        Column({ space: 1 }) {
          Text('调试日志')
            .fontSize(Type.title)
            .fontWeight(Weight.strong)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text(`${this.lines.length} 行 · 每秒刷新`)
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('清空')
          .fontSize(Type.sub)
          .height(32)
          .padding({ left: 14, right: 14 })
          .backgroundColor(AppTheme.dangerBg(this.isDark))
          .fontColor($r('app.color.danger'))
          .borderRadius(16)
          .onClick(() => {
            DebugLog.clear();
            this.refresh();
            promptAction.showToast({ message: '已清空内存日志' });
          })
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
  }

  @Builder
  footer() {
    Row({ space: 8 }) {
      Text('导出位置自选（默认下载/Documents）')
        .fontSize(Type.cap)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .layoutWeight(1)
        .maxLines(2)
      Button('复制')
        .fontSize(Type.sub)
        .height(38)
        .padding({ left: 16, right: 16 })
        .backgroundColor(AppTheme.chipBg(this.isDark))
        .fontColor(AppTheme.textPrimary(this.isDark))
        .borderRadius(12)
        .onClick(() => {
          this.copyAll();
        })
      Button(this.exporting ? '导出中…' : '导出')
        .fontSize(Type.body)
        .fontWeight(Weight.medium)
        .height(38)
        .padding({ left: 18, right: 18 })
        .enabled(!this.exporting)
        .backgroundColor($r('app.color.brand_primary'))
        .fontColor(Color.White)
        .borderRadius(12)
        .onClick(() => {
          this.exportLog();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 20 })
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .border({ width: { top: 1 }, color: AppTheme.divider(this.isDark) })
  }

  /** 复制全部日志到剪贴板：短日志直接粘贴给开发者，不用先导出文件 */
  private async copyAll(): Promise<void> {
    if (this.lines.length === 0) {
      promptAction.showToast({ message: '没有日志可复制' });
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.lines.join('\n'));
      const board = pasteboard.getSystemPasteboard();
      await board.setData(data);
      promptAction.showToast({ message: `已复制 ${this.lines.length} 行日志` });
    } catch (e) {
      const err = e as Error;
      Log.err('复制日志失败', err);
      promptAction.showToast({ message: `复制失败：${err.message}` });
    }
  }

  private refresh(): void {
    const next = DebugLog.snapshot();
    // 行数或最后一行变了才赋值，避免每秒无意义重建列表
    if (next.length !== this.lines.length ||
      (next.length > 0 && next[next.length - 1] !== this.lines[this.lines.length - 1])) {
      this.lines = next;
      this.scrollToBottom();
    }
  }

  private scrollToBottom(): void {
    try {
      this.scroller.scrollEdge(Edge.Bottom);
    } catch (e) {
      // 列表还没挂载时忽略
    }
  }

  private lineColor(line: string): ResourceColor {
    if (line.indexOf('][E]') >= 0) {
      return $r('app.color.danger');
    }
    if (line.indexOf('][W]') >= 0) {
      return $r('app.color.warning');
    }
    return AppTheme.textPrimary(this.isDark);
  }

  /** 生成导出正文：头部元信息 + 全量日志 */
  private buildExportText(): string {
    const header: string[] = [];
    header.push('云析 YunX 鸿蒙版 · 调试日志');
    header.push(`导出时间: ${DebugLogPage.stamp()}`);
    header.push(`App 版本: ${this.appVersion()}`);
    try {
      header.push(`设备: ${deviceInfo.brand} ${deviceInfo.productModel} · ` +
        `${deviceInfo.osFullName} ${deviceInfo.displayVersion}`);
    } catch (e) {
      header.push(`设备: ${deviceInfo.productModel}`);
    }
    header.push(`日志行数: ${this.lines.length}`);
    header.push('----------------------------------------');
    return `${header.join('\n')}\n${this.lines.join('\n')}\n`;
  }

  private async exportLog(): Promise<void> {
    if (this.exporting) {
      return;
    }
    if (this.lines.length === 0) {
      promptAction.showToast({ message: '没有日志可导出' });
      return;
    }
    this.exporting = true;
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [`yunx-log-${DebugLogPage.fileStamp()}.txt`];
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0) {
        promptAction.showToast({ message: '已取消导出' });
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, this.buildExportText());
      } finally {
        fs.closeSync(file);
      }
      promptAction.showToast({ message: '日志已导出' });
      Log.info('调试日志已导出');
    } catch (e) {
      const err = e as Error;
      Log.err('导出调试日志失败', err);
      promptAction.showToast({ message: `导出失败：${err.message}` });
    } finally {
      this.exporting = false;
    }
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

  private static stamp(): string {
    const d = new Date();
    const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ` +
      `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
  }

  private static fileStamp(): string {
    const d = new Date();
    const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}_` +
      `${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
  }
}
