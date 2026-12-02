/*
 * YunX (云析) 鸿蒙版 - 下载管理页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 */

import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { DownloadEngine, DownloadTask, TaskStatus } from '../download/DownloadEngine';
import { SettingsStore } from '../common/SettingsStore';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';

@Component
export struct DownloadView {
  @StorageProp('downloadTick') @Watch('onTick') tick: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State tasks: DownloadTask[] = [];
  @State cardAppeared: boolean = false;

  aboutToAppear(): void {
    DownloadEngine.get().load();
    this.refresh();
  }

  onTick(): void {
    this.refresh();
  }

  private refresh(): void {
    const engine = DownloadEngine.get();
    engine.tasks.forEach((t: DownloadTask) => {
      t.recalc();
    });
    this.tasks = engine.tasks.slice(0);
  }

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }

  build() {
    Column() {
      this.header()

      if (this.tasks.length === 0) {
        this.emptyState()
      } else {
        List({ space: 12 }) {
          ForEach(this.tasks, (task: DownloadTask) => {
            ListItem() {
              this.taskCard(task)
            }
          // key 里必须带 status / downloaded：ForEach 只按 key 复用子节点，
          // 只用 task.id 的话「状态变了/字节变了」不会重建卡片 —— 表现就是
          // 点暂停界面没反应、下载中进度不动，杀进程重进才刷新。
          }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 12, bottom: this.bottomPad() })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row() {
        Column({ space: 1 }) {
          Text('下载')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
          Text(`${this.tasks.length} 个任务 · 并发 ${SettingsStore.get().concurrency}`)
            .fontSize(11)
            .fontColor(AppTheme.headerSubText())
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.tasks.length > 0) {
          Button('全部暂停')
            .fontSize(12)
            .height(30)
            .backgroundColor('#33FFFFFF')
            .fontColor(Color.White)
            .borderRadius(9)
            .onClick(() => {
              DownloadEngine.get().pauseAll();
              this.refresh();
            })
        }
      }
      .width('100%')
      .height(HEADER_CONTENT_HEIGHT)
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
    .linearGradient({
      angle: 135,
      colors: [[$r('app.color.brand_primary'), 0.0], [AppTheme.gradientEnd(this.isDark), 1.0]]
    })
  }

  @Builder
  emptyState() {
    Column({ space: 12 }) {
      Text('📥')
        .fontSize(48)
      Text('还没有下载任务')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('去解析页粘贴分享链接开始下载')
        .fontSize(12)
        .fontColor(AppTheme.textSecondary(this.isDark))
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  taskCard(task: DownloadTask) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column() {
          Text(this.statusEmoji(task))
            .fontSize(18)
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.statusBg(task))
        .borderRadius(10)

        Column({ space: 3 }) {
          Text(task.name)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitle(task))
            .fontSize(11)
            .fontColor(task.status === TaskStatus.FAILED ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(task.sizeKnown() ? `${task.progress()}%` : '—')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.statusColor(task))
      }
      .width('100%')

      if (task.sizeKnown()) {
        Progress({ value: task.progress(), total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(6)
          .color(this.statusColor(task))
          .backgroundColor(AppTheme.divider(this.isDark))
      } else {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(this.statusColor(task))
          Text(this.unknownSizeText(task))
            .fontSize(11)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .width('100%')
      }

      Row({ space: 8 }) {
        if (task.status === TaskStatus.DOWNLOADING) {
          Text(`⚡ ${DownloadEngine.formatSpeed(DownloadEngine.get().speedOf(task.id))}`)
            .fontSize(11)
            .fontColor($r('app.color.brand_primary_dark'))
            .layoutWeight(1)
        } else {
          Blank().layoutWeight(1)
        }

        // 直链：用户明确要保留——复制后可以在浏览器里自行下载（浏览器走 ArkWeb 栈，不限速）
        Button('直链')
          .fontSize(12)
          .height(30)
          .backgroundColor(AppTheme.chipBg(this.isDark))
          .fontColor(AppTheme.textPrimary(this.isDark))
          .borderRadius(8)
          .onClick(() => {
            this.copyLink(task);
          })

        // 删除先弹确认：误触一次就要重下几百 MB，代价太大
        Button('删除')
          .fontSize(12)
          .height(30)
          .backgroundColor(AppTheme.dangerBg(this.isDark))
          .fontColor($r('app.color.danger'))
          .borderRadius(8)
          .onClick(() => {
            this.confirmDelete(task);
          })

        if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.QUEUED) {
          Button('暂停')
            .fontSize(13)
            .height(30)
            .padding({ left: 16, right: 16 })
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.textPrimary(this.isDark))
            .borderRadius(8)
            .onClick(() => {
              DownloadEngine.get().pause(task.id);
              this.refresh();
            })
        }
        if (task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED ||
          task.status === TaskStatus.QUEUED) {
          Button(task.status === TaskStatus.FAILED ? '重试' : '继续')
            .fontSize(13)
            .height(30)
            .padding({ left: 18, right: 18 })
            .backgroundColor($r('app.color.brand_primary'))
            .fontColor(Color.White)
            .borderRadius(8)
            .onClick(() => {
              DownloadEngine.get().start(task.id);
              this.refresh();
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(16)
    // 入场：淡入 + 轻微上浮，卡片出现时更柔和
    .opacity(this.cardAppeared ? 1 : 0)
    .translate({ y: this.cardAppeared ? 0 : 14 })
    .animation({ duration: 260, curve: Curve.EaseOut })
    .onAppear(() => {
      animateTo({ duration: 260, curve: Curve.EaseOut }, () => {
        this.cardAppeared = true;
      });
    })
  }

  /** 复制任务直链：用户可用浏览器（ArkWeb 栈，通常不限速）自行下载 */
  private async copyLink(task: DownloadTask): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, task.url);
      await pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({ message: '直链已复制，可到浏览器粘贴下载' });
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `复制失败：${err.message}` });
    }
  }

  /** 删除前二次确认，避免手滑重下大文件 */
  private confirmDelete(task: DownloadTask): void {
    promptAction.showDialog({
      title: '删除任务',
      message: `确定要删除「${task.name}」吗？已下载的文件会一并清除。`,
      buttons: [
        { text: '取消', color: AppTheme.textSecondary(this.isDark) },
        { text: '删除', color: $r('app.color.danger') }
      ]
    }).then((data) => {
      if (data.index === 1) {
        DownloadEngine.get().remove(task.id, true);
        this.refresh();
        promptAction.showToast({ message: '任务已删除' });
      }
    }).catch(() => {
      // 用户点外部关闭，不处理
    });
  }

  private statusEmoji(task: DownloadTask): string {
    switch (task.status) {
      case TaskStatus.DONE:
        return '✅';
      case TaskStatus.DOWNLOADING:
        return '⬇️';
      case TaskStatus.PAUSED:
        return '⏸️';
      case TaskStatus.FAILED:
        return '❌';
      default:
        return '🕐';
    }
  }

  private statusBg(task: DownloadTask): ResourceColor {
    switch (task.status) {
      case TaskStatus.DONE:
        return AppTheme.statusDoneBg(this.isDark);
      case TaskStatus.FAILED:
        return AppTheme.dangerBg(this.isDark);
      default:
        return AppTheme.chipBg(this.isDark);
    }
  }

  private statusColor(task: DownloadTask): ResourceColor {
    switch (task.status) {
      case TaskStatus.DONE:
        return $r('app.color.success');
      case TaskStatus.FAILED:
        return $r('app.color.danger');
      case TaskStatus.PAUSED:
        return $r('app.color.warning');
      default:
        return $r('app.color.brand_primary');
    }
  }

  private subtitle(task: DownloadTask): string {
    const total = DownloadEngine.formatSize(task.totalSize);
    const done = DownloadEngine.formatSize(task.downloaded);
    if (!task.sizeKnown()) {
      // 服务器没回 Content-Length：绝不能拼成「0 B / 未知大小」，只报已下载量
      switch (task.status) {
        case TaskStatus.DONE:
          return `已完成 · ${done}`;
        case TaskStatus.FAILED:
          return task.error.length > 0 ? task.error : `失败 · 已下载 ${done}`;
        case TaskStatus.PAUSED:
          return `已暂停 · 已下载 ${done} · 大小未知`;
        default:
          return `下载中 · 已下载 ${done} · 大小未知`;
      }
    }
    switch (task.status) {
      case TaskStatus.DONE:
        return `已完成 · ${total}`;
      case TaskStatus.DOWNLOADING:
        return `${done} / ${total}`;
      case TaskStatus.PAUSED:
        return `已暂停 · ${done} / ${total}`;
      case TaskStatus.FAILED:
        return task.error.length > 0 ? task.error : `失败 · ${done} / ${total}`;
      default:
        return `等待中 · ${total}`;
    }
  }

  /** 大小未知时的进度行（用转圈表示进度不可计算） */
  private unknownSizeText(task: DownloadTask): string {
    if (task.status === TaskStatus.PAUSED) {
      return '已暂停';
    }
    if (task.status === TaskStatus.FAILED) {
      return '已失败';
    }
    return `流式下载 · 已写入 ${DownloadEngine.formatSize(task.downloaded)}`;
  }
}
