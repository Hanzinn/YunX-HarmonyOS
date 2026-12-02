/*
 * YunX (云析) 鸿蒙版 - 下载管理页
 * Copyright (C) 2026 CYQawa  (AGPL-3.0)
 *
 * 设计约定：
 * - 一律用 sys.symbol.* 矢量图标，不再用 emoji（各系统渲染差异太大）；
 * - 状态徽章 30×30 圆角底 + 16px 图标，语义色（成功/警告/危险/主色）；
 * - 顶栏无渐变背景；任务按状态分组：进行中（下载中/暂停）→ 已完成 → 失败；
 * - 暂停 / 继续 / 重试全部图标化，放在右侧操作区。
 */

import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { DownloadEngine, DownloadTask, TaskStatus } from '../download/DownloadEngine';
import { AppTheme, contentBottomPad, HEADER_CONTENT_HEIGHT } from '../common/SystemBar';
import { Type, Weight } from '../common/Type';

/** 状态 → 图标 / 颜色 / 底色的统一映射，避免散落在各 Builder 里 */
class TaskVisual {
  icon: Resource = $r('sys.symbol.clock');
  color: string = '#4C8BF5';
  bg: string = '#EEF3FC';
}

@Component
export struct DownloadView {
  @StorageProp('downloadTick') @Watch('onTick') tick: number = 0;
  @StorageProp('isDarkMode') isDark: boolean = false;
  @StorageProp('sys_status_bar_height') statusBarH: number = 38;
  @StorageProp('sys_nav_bar_height') navBarH: number = 20;
  @State tasks: DownloadTask[] = [];
  @State appeared: boolean = false;

  aboutToAppear(): void {
    DownloadEngine.get().load();
    this.refresh();
    animateTo({ duration: 260, curve: Curve.EaseOut }, () => {
      this.appeared = true;
    });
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

  // ---------- 状态分组 ----------

  private activeTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.DOWNLOADING || t.status === TaskStatus.QUEUED ||
        t.status === TaskStatus.PAUSED;
    });
  }

  private doneTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.DONE;
    });
  }

  private failedTasks(): DownloadTask[] {
    return this.tasks.filter((t) => {
      return t.status === TaskStatus.FAILED;
    });
  }

  build() {
    Column() {
      this.header()

      if (this.tasks.length === 0) {
        this.emptyState()
      } else {
        List({ space: 10 }) {
          // 进行中
          if (this.activeTasks().length > 0) {
            this.groupTitle('进行中')
            ForEach(this.activeTasks(), (task: DownloadTask) => {
              ListItem() {
                this.taskCard(task)
              }
            }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
          }

          // 已完成
          if (this.doneTasks().length > 0) {
            this.groupTitle('已完成')
            ForEach(this.doneTasks(), (task: DownloadTask) => {
              ListItem() {
                this.taskCard(task)
              }
            }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
          }

          // 失败
          if (this.failedTasks().length > 0) {
            this.groupTitle('失败')
            ForEach(this.failedTasks(), (task: DownloadTask) => {
              ListItem() {
                this.taskCard(task)
              }
            }, (task: DownloadTask) => `${task.id}_${task.status}_${task.downloaded}`)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 12, bottom: this.bottomPad() })
        .scrollBar(BarState.Off)
        // 列表入场：整体淡入
        .opacity(this.appeared ? 1 : 0)
        .animation({ duration: 260, curve: Curve.EaseOut })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 分组标题：小字 + 分隔线 */
  @Builder
  groupTitle(title: string) {
    Text(title)
      .fontSize(Type.cap)
      .fontWeight(FontWeight.Medium)
      .fontColor(AppTheme.textSecondary(this.isDark))
      .padding({ left: 4, top: 6, bottom: 2 })
  }

  @Builder
  header() {
    Column() {
      Blank().height(this.statusBarH).hitTestBehavior(HitTestMode.None)
      Row() {
        Column({ space: 2 }) {
          Text('下载')
            .fontSize(Type.display)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.textPrimary(this.isDark))
          Text(`${this.tasks.length} 个任务`)
            .fontSize(Type.sub)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.activeTasks().length > 0) {
          Button('全部暂停')
            .fontSize(Type.sub)
            .height(30)
            .padding({ left: 14, right: 14 })
            .backgroundColor(AppTheme.chipBg(this.isDark))
            .fontColor(AppTheme.textPrimary(this.isDark))
            .borderRadius(15)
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
  }

  @Builder
  emptyState() {
    Column({ space: 12 }) {
      SymbolGlyph($r('sys.symbol.arrow_down_circle'))
        .fontSize(44)
        .fontColor([$r('app.color.brand_primary')])
      Text('还没有下载任务')
        .fontSize(Type.body)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppTheme.textPrimary(this.isDark))
      Text('去解析页粘贴分享链接，点「下载」直接开始')
        .fontSize(Type.sub)
        .fontColor(AppTheme.textSecondary(this.isDark))
        .textAlign(TextAlign.Center)
        .padding({ left: 32, right: 32 })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .opacity(this.appeared ? 1 : 0)
    .animation({ duration: 260, curve: Curve.EaseOut })
  }

  @Builder
  taskCard(task: DownloadTask) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        this.statusBadge(task)

        Column({ space: 2 }) {
          Text(task.name)
            .fontSize(Type.body)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppTheme.textPrimary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subtitle(task))
            .fontSize(Type.cap)
            .fontColor(task.status === TaskStatus.FAILED ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text(task.sizeKnown() ? `${task.progress()}%` : '—')
          .fontSize(Type.head)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.visualOf(task).color)
      }
      .width('100%')

      // 进度条
      if (task.sizeKnown()) {
        Progress({ value: task.progress(), total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(4)
          .color(this.visualOf(task).color)
          .backgroundColor(AppTheme.divider(this.isDark))
          .borderRadius(2)
      } else if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.QUEUED) {
        Row({ space: 6 }) {
          LoadingProgress()
            .width(12)
            .height(12)
            .color(this.visualOf(task).color)
          Text('大小未知 · 下载中')
            .fontSize(Type.cap)
            .fontColor(AppTheme.textSecondary(this.isDark))
        }
        .width('100%')
      }

      // 底部行：速度 + 操作
      Row({ space: 6 }) {
        if (task.status === TaskStatus.DOWNLOADING) {
          SymbolGlyph($r('sys.symbol.bolt_fill'))
            .fontSize(Type.sub)
            .fontColor([$r('app.color.brand_primary')])
          Text(DownloadEngine.formatSpeed(DownloadEngine.get().speedOf(task.id)))
            .fontSize(Type.cap)
            .fontColor($r('app.color.brand_primary_dark'))
            .layoutWeight(1)
        } else {
          Blank().layoutWeight(1)
        }

        // 暂停 / 继续（图标化，放在直链左侧）
        if (task.status === TaskStatus.DOWNLOADING || task.status === TaskStatus.QUEUED) {
          this.iconAction($r('sys.symbol.pause'), '暂停', () => {
            DownloadEngine.get().pause(task.id);
            this.refresh();
          })
        }
        if (task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED ||
          task.status === TaskStatus.QUEUED) {
          this.iconAction($r('sys.symbol.play'), task.status === TaskStatus.FAILED ? '重试' : '继续', () => {
            DownloadEngine.get().start(task.id);
            this.refresh();
          }, false, true)
        }

        // 复制直链（浏览器下载）
        this.iconAction($r('sys.symbol.link'), '复制直链', () => {
          this.copyLink(task);
        })

        // 删除（二次确认）
        this.iconAction($r('sys.symbol.trash'), '删除', () => {
          this.confirmDelete(task);
        }, true)
      }
      .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor(AppTheme.cardBg(this.isDark))
    .borderRadius(14)
  }

  /** 状态徽章：30×30 圆角底 + 16px 图标 */
  @Builder
  statusBadge(task: DownloadTask) {
    Column() {
      SymbolGlyph(this.visualOf(task).icon)
        .fontSize(Type.body)
        .fontColor([this.visualOf(task).color])
    }
    .width(30)
    .height(30)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.badgeBg(task))
    .borderRadius(9)
  }

  /** 图标化次操作：28×28 圆角按钮 + 提示 */
  @Builder
  iconAction(icon: Resource, tip: string, onTap: () => void, danger: boolean = false,
    primary: boolean = false) {
    Column() {
      SymbolGlyph(icon)
        .fontSize(Type.body)
        .fontColor([
          primary ? $r('app.color.brand_primary') : (danger ? $r('app.color.danger') : AppTheme.textSecondary(this.isDark))
        ])
    }
    .width(28)
    .height(28)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(danger ? AppTheme.dangerBg(this.isDark) : AppTheme.chipBg(this.isDark))
    .borderRadius(8)
    .onClick(() => {
      onTap();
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

  private visualOf(task: DownloadTask): TaskVisual {
    const v = new TaskVisual();
    switch (task.status) {
      case TaskStatus.DONE:
        v.icon = $r('sys.symbol.checkmark_circle_fill');
        v.color = '#059669';
        break;
      case TaskStatus.DOWNLOADING:
        v.icon = $r('sys.symbol.arrow_down_circle');
        v.color = '#4C8BF5';
        break;
      case TaskStatus.PAUSED:
        v.icon = $r('sys.symbol.pause_circle_fill');
        v.color = '#D97706';
        break;
      case TaskStatus.FAILED:
        v.icon = $r('sys.symbol.exclamationmark_triangle_fill');
        v.color = '#DC2626';
        break;
      default:
        v.icon = $r('sys.symbol.clock_fill');
        v.color = '#8A93A6';
    }
    return v;
  }

  private badgeBg(task: DownloadTask): string {
    switch (task.status) {
      case TaskStatus.DONE:
        return this.isDark ? '#17362B' : '#E8F8F2';
      case TaskStatus.DOWNLOADING:
        return this.isDark ? '#1E3A63' : '#E3EDFD';
      case TaskStatus.PAUSED:
        return this.isDark ? '#3A2C14' : '#FDF3E3';
      case TaskStatus.FAILED:
        return this.isDark ? '#3A1D1D' : '#FEF2F2';
      default:
        return this.isDark ? '#262C38' : '#F0F4FA';
    }
  }

  private subtitle(task: DownloadTask): string {
    const total = DownloadEngine.formatSize(task.totalSize);
    const done = DownloadEngine.formatSize(task.downloaded);
    if (!task.sizeKnown()) {
      if (task.status === TaskStatus.DONE) {
        return `已完成 · ${done}`;
      }
      if (task.status === TaskStatus.FAILED) {
        return task.error.length > 0 ? task.error : `失败 · 已下载 ${done}`;
      }
      return `已下载 ${done}`;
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

  private bottomPad(): number {
    return contentBottomPad(this.navBarH);
  }
}
